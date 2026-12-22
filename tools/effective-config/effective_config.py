#!/usr/bin/env python3
"""Effective client configs of Kafka Connect connectors, read from the worker logs.

Kafka clients log their whole config when they start ("ProducerConfig values:", "ConsumerConfig values:",
"AdminClientConfig values:"). This tool finds those blocks for the clients of a connector (task producer / consumer /
admin, dead letter queue producer and admin, connector-level clients, and other clients created under the connector's
log context such as license managers or schema history clients), keeps the last block of each client, and tells where
each value comes from, following Worker.java (Apache Kafka 4.1):

- producer / consumer: values set by Connect, then worker `producer.*` / `consumer.*`, then connector
  `producer.override.*` / `consumer.override.*`. The top-level worker settings are NOT inherited (bootstrap.servers
  excepted).
- admin: values set by Connect, then every top-level worker setting (not prefixed by admin./producer./consumer.), then
  worker `admin.*`, then connector `admin.override.*`.

Usage: effective_config.py --log <file> [--log <file>...] [--connector c] [--client producer|consumer|admin|dlq|other|all]
                           [--task N] [--key pattern...] [--all] [--worker-config f.properties] [--connector-config f.json]
                           [--json]
"""
import argparse
import json
import os
import re
import sys

HEADER_RE = re.compile(r"\b(ProducerConfig|ConsumerConfig|AdminClientConfig|DistributedConfig|StandaloneConfig) values:\s*$")
VALUE_RE = re.compile(r"^\s+([A-Za-z0-9_.\-]+) = ?(.*)$")
TS_RE = re.compile(r"(\d{4}-\d\d-\d\d[ T]\d\d:\d\d:\d\d(?:[,.]\d+)?)")
CONTEXT_RE = re.compile(r"\[([^\[\]|]+)\|(task-\d+|worker|offsets)\]")
CLIENT_ID_RE = re.compile(
    r"^connector-(dlq-producer|dlq-adminclient|offset-producer|worker-adminclient|producer|consumer|adminclient)-(.+)$")

KIND_OF_TYPE = {"ProducerConfig": "producer", "ConsumerConfig": "consumer", "AdminClientConfig": "admin"}

# values Connect puts in the client configs before applying the worker and connector settings (Worker.java)
CONNECT_SET = {
    "producer": {
        "bootstrap.servers": None,
        "key.serializer": "org.apache.kafka.common.serialization.ByteArraySerializer",
        "value.serializer": "org.apache.kafka.common.serialization.ByteArraySerializer",
        "max.block.ms": str(2 ** 63 - 1),
        "enable.idempotence": "false",
        "acks": "all",
        "max.in.flight.requests.per.connection": "1",
        "delivery.timeout.ms": str(2 ** 31 - 1),
        "client.id": None,
    },
    "consumer": {
        "group.id": None,
        "client.id": None,
        "bootstrap.servers": None,
        "enable.auto.commit": "false",
        "auto.offset.reset": "earliest",
        "key.deserializer": "org.apache.kafka.common.serialization.ByteArrayDeserializer",
        "value.deserializer": "org.apache.kafka.common.serialization.ByteArrayDeserializer",
    },
    "admin": {"bootstrap.servers": None, "client.id": None},
}
# with exactly.once.source.support=enabled, Connect also sets these
CONNECT_SET_EOS = {"producer": {"enable.idempotence": "true", "transactional.id": None},
                   "consumer": {"isolation.level": "read_committed"}}

# top-level worker settings that are not meant for the connector clients (or that Connect sets itself), so a different
# value in a producer / consumer block is expected
NOT_INHERITED_EXPECTED = {
    "bootstrap.servers", "client.id", "group.id", "key.serializer", "value.serializer", "key.deserializer",
    "value.deserializer", "metric.reporters", "metrics.num.samples", "metrics.recording.level",
    "metrics.sample.window.ms", "auto.include.jmx.reporter", "config.providers", "session.timeout.ms",
    "heartbeat.interval.ms", "rebalance.timeout.ms", "enable.auto.commit", "auto.offset.reset",
}
SECURITY_KEY_RE = re.compile(r"^(security\.protocol|sasl\..*|ssl\..*)$")


def norm(value):
    """Normalize a value so that a .properties / JSON value compares with what a Kafka client logs."""
    if value is None:
        return ""
    v = str(value).strip()
    if v.startswith("class "):
        v = v[len("class "):]
    if v.startswith("[") and v.endswith("]"):
        v = v[1:-1]
    v = ",".join(p.strip() for p in v.split(",")) if "," in v else v
    if v == "null":
        v = ""
    return v


def same(logged, configured, key=None):
    if logged.strip() == "[hidden]":
        return True
    a, b = norm(logged), norm(configured)
    if key == "acks":
        a, b = ("-1" if a == "all" else a), ("-1" if b == "all" else b)
    return a == b


def parse_blocks(path, source_name):
    """Yield the config blocks of a log file: {type, ts, context, config, source, line}."""
    blocks = []
    with open(path, "r", errors="replace") as fh:
        lines = fh.read().splitlines()
    i = 0
    n = len(lines)
    while i < n:
        m = HEADER_RE.search(lines[i])
        if not m:
            i += 1
            continue
        header = lines[i]
        ts = TS_RE.search(header)
        ctx = CONTEXT_RE.search(header)
        config = {}
        j = i + 1
        while j < n:
            vm = VALUE_RE.match(lines[j])
            if not vm or not lines[j][:1].isspace() or lines[j].startswith(" ("):
                break
            config[vm.group(1)] = vm.group(2)
            j += 1
        blocks.append({
            "type": m.group(1),
            "ts": ts.group(1) if ts else "",
            "context": (ctx.group(1), ctx.group(2)) if ctx else None,
            "config": config,
            "source": source_name,
            "line": i + 1,
        })
        i = j
    return blocks


def identify(block, known_connectors):
    """Return (connector, task, kind, client_id) of a client block, or None when it is not a connector client."""
    kind = KIND_OF_TYPE.get(block["type"])
    if kind is None:
        return None
    client_id = block["config"].get("client.id", "")
    m = CLIENT_ID_RE.match(client_id)
    ctx = block["context"]
    if m:
        prefix, rest = m.group(1), m.group(2)
        connector, task = None, None
        if ctx and (rest == ctx[0] or rest.startswith(ctx[0] + "-")):
            connector = ctx[0]
            suffix = rest[len(connector):].lstrip("-")
            task = suffix if suffix else ("worker" if ctx[1] == "worker" else None)
        else:
            for c in sorted(known_connectors, key=len, reverse=True):
                if rest == c or (rest.startswith(c + "-") and rest[len(c) + 1:].isdigit()):
                    connector = c
                    task = rest[len(c) + 1:] or "worker"
                    break
            if connector is None:
                tm = re.match(r"^(.+)-(\d+)$", rest)
                connector, task = (tm.group(1), tm.group(2)) if tm else (rest, "worker")
        if prefix in ("dlq-producer", "dlq-adminclient"):
            kind = "dlq-" + ("producer" if prefix == "dlq-producer" else "admin")
        elif prefix in ("offset-producer", "worker-adminclient"):
            task = "worker"
        return connector, task if task is not None else "worker", kind, client_id
    if ctx:
        # a client the connector code created itself (license manager, schema history, ...)
        task = ctx[1][len("task-"):] if ctx[1].startswith("task-") else ctx[1]
        return ctx[0], task, "other-" + kind, client_id
    return None


def read_properties(path):
    props = {}
    with open(path, "r", errors="replace") as fh:
        for raw in fh:
            line = raw.strip()
            if not line or line.startswith("#") or line.startswith("!"):
                continue
            m = re.match(r"^([^=:\s]+)\s*[=:]\s*(.*)$", line)
            if m:
                props[m.group(1)] = m.group(2)
    return props


def describe_tasks(tasks):
    if tasks == ["worker"]:
        return "the connector"
    nums = [t for t in tasks if t != "worker"]
    text = ("task " if len(nums) == 1 else "tasks ") + ", ".join(nums) if nums else ""
    if "worker" in tasks:
        text += " and the connector"
    return text


def base_kind(kind):
    k = kind.split("-")[-1]
    return k


def origin_of(key, value, kind, worker, worker_top, connector_cfg, eos, worker_top_from_log=False):
    """Where a logged value comes from: (origin, configured value, stale?)."""
    bk = base_kind(kind)
    if kind.startswith("other-"):
        return None
    prefix = {"producer": "producer", "consumer": "consumer", "admin": "admin"}[bk]
    candidates = []
    if connector_cfg is not None and (prefix + ".override." + key) in connector_cfg:
        candidates.append(("connector " + prefix + ".override." + key, connector_cfg[prefix + ".override." + key]))
    if worker is not None and (prefix + "." + key) in worker:
        candidates.append(("worker " + prefix + "." + key, worker[prefix + "." + key]))
    # a DistributedConfig block also logs the defaults of the worker definition, so from a log only the security
    # settings are attributed to the worker (a worker file holds what was really set)
    if bk == "admin" and worker_top is not None and key in worker_top and not key.startswith(("admin.", "producer.", "consumer.")) \
            and (not worker_top_from_log or SECURITY_KEY_RE.match(key)):
        candidates.append(("worker " + key + " (top level, inherited by the admin clients)", worker_top[key]))
    if eos and key in CONNECT_SET_EOS.get(bk, {}):
        candidates.append(("set by Connect (exactly-once source)", CONNECT_SET_EOS[bk][key]))
    if key in CONNECT_SET[bk]:
        candidates.append(("set by Connect", CONNECT_SET[bk][key]))
    if not candidates:
        return None
    label, configured = candidates[0]
    differs = configured is not None and not same(value, configured, key)
    if label.startswith("set by Connect"):
        if differs:
            # Connect sets it first, then the worker producer.* / consumer.* or a connector override replaced it
            return {"origin": f"set by Connect to {configured}, replaced by the worker or a connector override",
                    "configured": configured, "stale": False, "connect_default": False}
        return {"origin": label, "configured": configured, "stale": False, "connect_default": True}
    return {"origin": label, "configured": configured, "stale": differs, "connect_default": False}


def analyze(blocks, connector=None, client="all", task=None, key_patterns=None, show_all=False,
            worker=None, connector_configs=None):
    connector_configs = connector_configs or {}
    known = set(connector_configs.keys())
    if connector:
        known.add(connector)
    for b in blocks:
        if b["context"]:
            known.add(b["context"][0])

    worker_top = None
    worker_blocks = [b for b in blocks if b["type"] in ("DistributedConfig", "StandaloneConfig")]
    if worker is not None:
        worker_top = {k: v for k, v in worker.items()}
    elif worker_blocks:
        worker_top = dict(worker_blocks[-1]["config"])

    clients = {}
    for b in blocks:
        ident = identify(b, known)
        if ident is None:
            continue
        conn, tsk, kind, client_id = ident
        if connector and conn != connector:
            continue
        if task is not None and tsk != str(task):
            continue
        if client != "all":
            if client == "dlq" and not kind.startswith("dlq-"):
                continue
            if client == "other" and not kind.startswith("other-"):
                continue
            if client in ("producer", "consumer", "admin") and kind != client:
                continue
        k = (conn, tsk, kind, client_id, b["source"])
        clients.setdefault(k, []).append(b)

    patterns = [re.compile(p) for p in (key_patterns or [])]
    results = []
    findings = []
    not_inherited = {}
    stale = {}
    for (conn, tsk, kind, client_id, source), blist in sorted(clients.items(), key=lambda kv: (kv[0][0], str(kv[0][1]).zfill(4), kv[0][2], kv[0][3])):
        last = blist[-1]
        config = last["config"]
        ccfg = connector_configs.get(conn)
        eos = bool(worker_top and norm(worker_top.get("exactly.once.source.support", "")) == "enabled")
        changes = []
        # a connector client logs its config again when the task restarts; the clients the connector code creates
        # often reuse one client.id for several clients, so their blocks are not restarts
        if len(blist) > 1 and not kind.startswith("other-"):
            prev = blist[-2]["config"]
            for key in sorted(set(prev) | set(config)):
                if prev.get(key) != config.get(key) and key != "client.id":
                    changes.append({"key": key, "before": prev.get(key), "after": config.get(key)})
        rows = []
        for key in sorted(config):
            value = config[key]
            o = origin_of(key, value, kind, worker, worker_top, ccfg, eos, worker_top_from_log=worker is None)
            if patterns:
                selected = any(p.search(key) for p in patterns)
            else:
                # the values Connect always sets are noise: shown with --all only
                selected = show_all or (o is not None and not o["connect_default"])
            if selected:
                rows.append({"key": key, "value": value,
                             "origin": o["origin"] if o else None,
                             "configured": o["configured"] if o else None,
                             "stale": bool(o and o["stale"])})
            if o and o["stale"]:
                stale.setdefault((conn, kind, key, o["origin"], o["configured"], value), []).append(tsk)
        # top-level worker settings that the producer / consumer do not inherit
        bk = base_kind(kind)
        if worker_top and bk in ("producer", "consumer") and not kind.startswith("other-"):
            for key, wval in sorted(worker_top.items()):
                if key in NOT_INHERITED_EXPECTED or key not in config or key.startswith(("producer.", "consumer.", "admin.")):
                    continue
                if (worker is not None and (bk + "." + key) in worker) or (ccfg and (bk + ".override." + key) in ccfg):
                    continue
                if same(config[key], wval, key):
                    continue
                security = bool(SECURITY_KEY_RE.match(key))
                if not security and worker is None:
                    # from a DistributedConfig block: only the worker keys of the definition, defaults included, are
                    # logged, so a different non security value is usually just the worker default
                    continue
                not_inherited.setdefault((conn, kind, key, wval, config[key], security, bk), []).append(tsk)
        results.append({
            "connector": conn, "task": tsk, "client": kind, "client_id": client_id, "source": source,
            "logged_at": last["ts"], "line": last["line"], "blocks": len(blist), "changes": changes,
            "config": config, "rows": rows,
        })

    for (conn, kind, key, origin, configured, value), tasks in sorted(stale.items(), key=lambda kv: str(kv[0])):
        findings.append({
            "severity": "MEDIUM", "connector": conn, "task": tasks[0] if len(tasks) == 1 else None, "tasks": tasks,
            "client": kind, "key": key, "configured": configured, "value": value,
            "message": f"{conn}: {origin} is {configured} but the {KIND_LABEL.get(kind, kind)} of "
                       f"{describe_tasks(tasks)} runs with {value}: the setting changed after the client started "
                       f"(restart the task), or another layer overrides it",
        })
    for (conn, kind, key, wval, value, security, bk), tasks in sorted(not_inherited.items(), key=lambda kv: str(kv[0])):
        label = KIND_LABEL.get(kind, kind)
        where = describe_tasks(tasks)
        findings.append({
            "severity": "HIGH" if security else "INFO", "connector": conn, "task": tasks[0] if len(tasks) == 1 else None,
            "tasks": tasks, "client": kind, "key": key, "worker_value": wval, "value": value,
            "message": f"{conn}: the worker sets {key}={wval} at the top level, but the {label} of {where} uses "
                       f"{value}: top-level worker settings are not inherited by the connector producers and "
                       f"consumers. Set {bk}.{key} in the worker, or {bk}.override.{key} in the connector",
        })

    # the same key with different values across the tasks of one connector (a restart that did not reach every task)
    by_conn_kind = {}
    for r in results:
        if r["client"].startswith("other-"):
            continue
        by_conn_kind.setdefault((r["connector"], r["client"]), []).append(r)
    for (conn, kind), rs in sorted(by_conn_kind.items()):
        task_rs = [r for r in rs if r["task"] != "worker"]
        if len(task_rs) < 2:
            continue
        for key in sorted(set().union(*[set(r["config"]) for r in task_rs])):
            if key in ("client.id", "transactional.id"):
                continue
            values = {r["task"]: r["config"].get(key) for r in task_rs}
            if len({norm(v) for v in values.values()}) > 1:
                findings.append({
                    "severity": "LOW", "connector": conn, "task": None, "client": kind, "key": key,
                    "message": f"{conn}: the tasks run their {KIND_LABEL.get(kind, kind)} with different {key}: "
                               + ", ".join(f"task {t}={v}" for t, v in sorted(values.items())),
                })
    order = {"HIGH": 0, "MEDIUM": 1, "LOW": 2, "INFO": 3}
    findings.sort(key=lambda f: (order[f["severity"]], f["connector"], str(f["task"]), f["key"]))
    return {"clients": results, "findings": findings,
            "worker_config_source": "file" if worker is not None else ("log" if worker_top else None)}


ICON = {"HIGH": "🔴", "MEDIUM": "🟠", "LOW": "🟡", "INFO": "🔵"}
KIND_LABEL = {"producer": "producer", "consumer": "consumer", "admin": "admin client",
              "dlq-producer": "dead letter queue producer", "dlq-admin": "dead letter queue admin client"}


def print_text(result, show_all, key_patterns):
    clients = [r for r in result["clients"] if not r["client"].startswith("other-") or show_all or key_patterns]
    others = [r for r in result["clients"] if r["client"].startswith("other-") and not (show_all or key_patterns)]
    for r in clients:
        label = KIND_LABEL.get(r["client"], r["client"].replace("other-", "") + " (created by the connector)")
        where = "connector level" if r["task"] == "worker" else f"task {r['task']}"
        extra = f", {r['blocks']} blocks (latest shown)" if r["blocks"] > 1 else ""
        print(f"🔌 {r['connector']} {where}: {label}  client.id={r['client_id']}")
        print(f"   logged {r['logged_at'] or '(no timestamp)'} in {r['source']}:{r['line']}{extra}")
        if r["changes"]:
            print(f"   🔁 changed since the previous start: "
                  + ", ".join(f"{c['key']} {c['before']} → {c['after']}" for c in r["changes"][:8])
                  + (" …" if len(r["changes"]) > 8 else ""))
        rows = r["rows"]
        if not rows:
            print("   (nothing set by the worker or a connector override: Connect and client defaults; --all to list them)")
        else:
            width = min(max(len(x["key"]) for x in rows), 48)
            vwidth = min(max(len(x["value"]) for x in rows), 40)
            for x in rows:
                value = x["value"] if len(x["value"]) <= 60 else x["value"][:57] + "..."
                origin = x["origin"] or ("client default or connector code" if show_all or key_patterns else "")
                flag = "  ⚠️ configured: " + str(x["configured"]) if x["stale"] else ""
                print(f"   {x['key']:<{width}}  {value:<{vwidth}}  {origin}{flag}")
        print()
    if others:
        print("🧩 Other clients created by the connector code (--client other --all, or --key, to see their values)")
        for r in others:
            where = "connector level" if r["task"] == "worker" else f"task {r['task']}"
            label = r["client"].replace("other-", "")
            print(f"   {r['connector']} {where}: {label} client.id={r['client_id']} ({r['blocks']} block(s), last {r['logged_at']})")
        print()
    if result["findings"]:
        print("🔎 Findings")
        for f in result["findings"]:
            print(f"  {ICON[f['severity']]} {f['severity']} {f['message']}")
    else:
        print("✅ no inconsistency found between the worker settings, the connector overrides and the logged values")
    if result["worker_config_source"] is None:
        print("ℹ️  worker settings unknown (no DistributedConfig block in the logs, no --worker-config): origins of "
              "worker producer.* / consumer.* / admin.* not shown")


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--log", action="append", required=True, help="worker log file (repeatable), name=path to label it")
    ap.add_argument("--connector")
    ap.add_argument("--client", default="all", choices=["all", "producer", "consumer", "admin", "dlq", "other"])
    ap.add_argument("--task")
    ap.add_argument("--key", action="append", default=[])
    ap.add_argument("--all", action="store_true")
    ap.add_argument("--worker-config")
    ap.add_argument("--connector-config", action="append", default=[], help="name=file.json (repeatable)")
    ap.add_argument("--json", action="store_true")
    a = ap.parse_args(argv)

    blocks = []
    for spec in a.log:
        name, _, path = spec.partition("=") if "=" in spec and not os.path.exists(spec) else (os.path.basename(spec), "", spec)
        if not os.path.isfile(path):
            print(f"❌ log file not found: {path}", file=sys.stderr)
            return 2
        blocks.extend(parse_blocks(path, name))
    worker = read_properties(a.worker_config) if a.worker_config else None
    connector_configs = {}
    for spec in a.connector_config:
        name, _, path = spec.partition("=")
        with open(path) as fh:
            try:
                connector_configs[name] = json.load(fh)
            except ValueError:
                continue
    task = a.task
    if task is not None and task.startswith("task-"):
        task = task[len("task-"):]
    result = analyze(blocks, a.connector, a.client, task, a.key, a.all, worker, connector_configs)
    if not result["clients"]:
        if a.json:
            print(json.dumps(result, indent=2))
        print("❌ no client config block found" + (f" for connector {a.connector}" if a.connector else "")
              + ": the clients log their config when they start (INFO level of org.apache.kafka.common.config."
                "AbstractConfig); a restart of the task logs them again", file=sys.stderr)
        return 1
    if a.json:
        for r in result["clients"]:
            if not a.all:
                del r["config"]
        print(json.dumps(result, indent=2))
    else:
        print_text(result, a.all, a.key)
    return 0


if __name__ == "__main__":
    sys.exit(main())
