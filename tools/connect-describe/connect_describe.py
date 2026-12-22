#!/usr/bin/env python3
"""playground connect describe / config-topic: the worker group and the config topic of a Connect cluster.

    connect_describe.py describe --dir <folder> [--now <epoch ms>] [--json]
    connect_describe.py config-topic --records <file> [--connector c] [--limit n] [--now <epoch ms>] [--json]

describe reads the folder the CLI filled:
    workers/<name>/properties   worker properties
    workers/<name>/log          the group lines of its log (Joined group, Rebalance started, Kafka Connect started...)
    rest.json                   GET /connectors?expand=status (optional)
    topics.txt                  kafka-topics --describe of the internal topics (optional)
    brokers                     number of brokers (optional)
    config.records              the config topic, raw kafka-console-consumer lines (optional: session key)

config-topic reads the raw kafka-console-consumer lines of the config topic (print.timestamp, print.partition,
print.offset, print.key with key.separator='|') and prints one line per record, with the anomalies.
Standard library only, so it runs with python3 -I.
"""
import argparse
import calendar
import json
import os
import re
import sys
import time

ICONS = {"ok": "✅", "fail": "❌", "warn": "⚠️ ", "info": "ℹ️ "}
PROTOCOLS = {0: "eager", 1: "compatible", 2: "sessioned"}
LOG_TS = re.compile(r"^\[(\d{4}-\d{2}-\d{2} \d{2}:\d{2}:\d{2}),(\d{3})\]")
JOINED = re.compile(
    r"Joined group at generation (?P<gen>-?\d+) with protocol version (?P<proto>\d+) and got assignment: "
    r"Assignment\{error=(?P<error>-?\d+), leader='(?P<leader>[^']*)', leaderUrl='(?P<leader_url>[^']*)', "
    r"offset=(?P<offset>-?\d+), connectorIds=\[(?P<connectors>[^\]]*)\], taskIds=\[(?P<tasks>[^\]]*)\]"
    r"(?:, revokedConnectorIds=\[(?P<rconnectors>[^\]]*)\], revokedTaskIds=\[(?P<rtasks>[^\]]*)\], "
    r"delay=(?P<delay>\d+))?")
SECRET_KEYS = re.compile(r"(password|secret|jaas|token|credential|api[._]key|private[._]key|keystore\.key|"
                         r"access[._]key)", re.I)


def read(path):
    try:
        with open(path, errors="replace") as fh:
            return fh.read()
    except OSError:
        return ""


def parse_properties(text):
    cfg = {}
    for line in text.splitlines():
        line = line.strip()
        if not line or line[0] in "#!":
            continue
        m = re.match(r"^([^=:\s]+)\s*[=:]\s*(.*)$", line)
        if m:
            cfg[m.group(1)] = m.group(2).strip()
    return cfg


def log_ms(line):
    m = LOG_TS.match(line)
    if not m:
        return None
    return calendar.timegm(time.strptime(m.group(1), "%Y-%m-%d %H:%M:%S")) * 1000 + int(m.group(2))


def ago(ms, now):
    if ms is None or not now:
        return "?"
    s = max(0, (now - ms) // 1000)
    if s < 120:
        return f"{s}s ago"
    if s < 7200:
        return f"{s // 60}min ago"
    if s < 172800:
        return f"{s // 3600}h ago"
    return f"{s // 86400}d ago"


def split_ids(text):
    return [x.strip() for x in (text or "").split(",") if x.strip()]


def mask(key, value):
    if SECRET_KEYS.search(key):
        return "********"
    value = str(value)
    value = re.sub(r"((password|pwd)=)[^&;]*", r"\1********", value, flags=re.I)
    value = re.sub(r"(://[^/:@]+:)[^/@]+@", r"\1********@", value)
    return value if len(value) <= 60 else value[:57] + "..."


# ---------------------------------------------------------------------------------------------------- describe

def worker_url(name, props):
    """the URL the worker advertises to the others (leaderUrl of the assignment)"""
    listeners = props.get("listeners", "http://:8083").split(",")[0].strip()
    m = re.match(r"^(\w+)://([^:/]*):?(\d+)?", listeners)
    proto, port = (m.group(1), m.group(3) or "8083") if m else ("http", "8083")
    proto = props.get("rest.advertised.listener", proto)
    host = props.get("rest.advertised.host.name") or name
    port = props.get("rest.advertised.port", port)
    return f"{proto}://{host}:{port}/"


def parse_worker_log(text):
    """latest join, rebalances since the last start, coordinator losses"""
    out = {"joins": [], "rebalances": 0, "last_rebalance": None, "started": None, "coordinator_lost": [],
           "finished": None}
    for line in text.splitlines():
        ts = log_ms(line)
        if "Kafka Connect worker initializ" in line or "Kafka Connect distributed worker initializ" in line:
            # a restart of the worker: count again
            out.update(joins=[], rebalances=0, last_rebalance=None, coordinator_lost=[], started=ts, finished=None)
        elif "Kafka Connect started" in line and out["started"] is None:
            out["started"] = ts
        elif "Rebalance started" in line:
            out["rebalances"] += 1
            out["last_rebalance"] = ts
        elif "Finished starting connectors and tasks" in line:
            out["finished"] = ts
        elif "Broker coordinator was unreachable" in line:
            out["coordinator_lost"].append(ts)
        else:
            m = JOINED.search(line)
            if m:
                out["joins"].append({"ts": ts, "generation": int(m.group("gen")), "protocol": int(m.group("proto")),
                                     "error": int(m.group("error")), "leader": m.group("leader"),
                                     "leader_url": m.group("leader_url"), "offset": int(m.group("offset")),
                                     "connectors": split_ids(m.group("connectors")),
                                     "tasks": split_ids(m.group("tasks")),
                                     "revoked_connectors": split_ids(m.group("rconnectors")),
                                     "revoked_tasks": split_ids(m.group("rtasks")),
                                     "delay": int(m.group("delay") or 0)})
    return out


def parse_topics(text):
    """kafka-topics --describe: {topic: {partitions, rf, configs}}; the topics it says do not exist"""
    topics, missing = {}, []
    for line in text.splitlines():
        m = re.search(r"Topic: (\S+)\s.*PartitionCount: (\d+)\s+ReplicationFactor: (\d+)\s+Configs: ?(.*)$", line)
        if m:
            configs = {}
            for item in m.group(4).split(","):
                if "=" in item:
                    k, v = item.split("=", 1)
                    configs[k.strip()] = v.strip()
            topics[m.group(1)] = {"partitions": int(m.group(2)), "rf": int(m.group(3)), "configs": configs}
        m = re.search(r"Topic '?([^' ]+)'? does not exist|UnknownTopicOrPartitionException.*?topic[s]? ?\[?([\w.\-]+)",
                      line)
        if m:
            missing.append(m.group(1) or m.group(2))
    return topics, missing


def parse_records(text):
    """raw kafka-console-consumer lines -> [{ts, partition, offset, key, value}] (value None for a tombstone)"""
    records = []
    rx = re.compile(r"^(?:CreateTime|LogAppendTime):(-?\d+)\|(?:Partition:(\d+)\|)?(?:Offset:(\d+)\|)?(.*)$")
    for line in text.splitlines():
        m = rx.match(line)
        if not m:
            continue
        rest = m.group(4)
        key, _, raw = rest.partition("|")
        if raw == "null" or raw == "":
            value = None
        else:
            try:
                value = json.loads(raw)
            except ValueError:
                value = raw
        records.append({"ts": int(m.group(1)), "partition": int(m.group(2) or 0),
                        "offset": int(m.group(3)) if m.group(3) is not None else len(records),
                        "key": key, "value": value})
    return records


def describe(args):
    d = args.dir
    now = args.now or int(time.time() * 1000)
    wdir = os.path.join(d, "workers")
    workers = []
    for name in sorted(os.listdir(wdir)) if os.path.isdir(wdir) else []:
        props = parse_properties(read(os.path.join(wdir, name, "properties")))
        log = parse_worker_log(read(os.path.join(wdir, name, "log")))
        last = log["joins"][-1] if log["joins"] else None
        workers.append({"name": name, "url": worker_url(name, props), "props": props, "log": log, "last": last})
    findings = []

    def add(status, check, detail, fix=""):
        findings.append({"status": status, "check": check, "detail": detail, "fix": fix})

    if not workers:
        add("fail", "workers", "no Connect worker found", "start an example with a connect container")

    # same cluster? same group.id and internal topics on every worker
    keys = ("group.id", "config.storage.topic", "offset.storage.topic", "status.storage.topic")
    first = workers[0]["props"] if workers else {}
    for w in workers[1:]:
        diff = [k for k in keys if w["props"].get(k) != first.get(k)]
        if diff:
            values = ", ".join(k + "=" + str(w["props"].get(k)) for k in diff)
            add("fail", "cluster", f"{w['name']} has another {', '.join(diff)} than {workers[0]['name']} ({values})",
                "every worker of a cluster needs the same group.id and the same three storage topics; two clusters "
                "must never share one of them")
    for k in ("key.converter", "value.converter", "connect.protocol", "scheduled.rebalance.max.delay.ms"):
        values = {w["props"].get(k, "(default)") for w in workers}
        if len(values) > 1:
            add("warn" if "converter" in k else "info", "worker configs",
                f"{k} differs between the workers: {', '.join(sorted(values))}",
                "align the worker properties: a task behaves differently depending on the worker it lands on"
                if "converter" in k else "")

    # the group, from the latest join of each worker
    joined = [w for w in workers if w["last"]]
    generations = {w["last"]["generation"] for w in joined}
    leaders = {w["last"]["leader_url"] for w in joined}
    leader_url = next(iter(leaders)) if len(leaders) == 1 else None
    scheduled = []
    for w in workers:
        if w["log"]["coordinator_lost"]:
            add("warn", "coordinator", f"{w['name']} lost the group coordinator {len(w['log']['coordinator_lost'])} "
                f"time(s), last {ago(w['log']['coordinator_lost'][-1], now)}, and revoked its assignment",
                "check the broker hosting the coordinator and the network (session.timeout.ms, heartbeat)")
        if not w["last"]:
            add("fail", "group", f"{w['name']} never joined the group (no 'Joined group' line since it started)",
                "check its log: playground container logs -c " + w["name"] + " --errors")
            continue
        if w["log"]["last_rebalance"] and w["last"]["ts"] and w["log"]["last_rebalance"] > w["last"]["ts"]:
            add("warn", "group", f"{w['name']} started a rebalance {ago(w['log']['last_rebalance'], now)} and has "
                f"not joined since: rebalance in progress or stuck", "wait, then look at its log (a task that "
                "does not stop within task.shutdown.graceful.timeout.ms, the coordinator unreachable...)")
        if w["last"]["error"] != 0:
            add("fail", "group", f"{w['name']}: assignment error {w['last']['error']} (1 = the config offset of the "
                f"leader is ahead of this worker: it could not read the config topic in time)",
                "check that the worker reads the config topic (ACLs, connectivity)")
        if w["last"]["delay"] > 0 and w["last"]["ts"]:
            left = w["last"]["ts"] + w["last"]["delay"] - now
            if left > 0:
                scheduled.append((w["name"], left))
    if scheduled:
        left = max(x[1] for x in scheduled)
        add("info", "scheduled rebalance",
            f"lost assignments held, next rebalance in {left // 1000}s ({', '.join(x[0] for x in scheduled)}): a "
            f"departed worker gets scheduled.rebalance.max.delay.ms to come back before its connectors and tasks "
            f"move")
    if len(generations) > 1:
        per_worker = ", ".join(w["name"] + ": " + str(w["last"]["generation"]) for w in joined)
        add("warn", "group", f"the workers are on different generations ({per_worker}): a rebalance is in "
            "progress, or a worker is stuck", "run it again in a minute")
    if len(leaders) > 1:
        add("fail", "group", f"the workers see different leaders ({', '.join(sorted(leaders))})",
            "a rebalance is in progress, or the workers are not in the same group")
    if leader_url and workers and not any(w["url"] == leader_url for w in workers):
        add("info", "leader", f"the leader {leader_url} is not one of the local workers (or its "
            f"rest.advertised.* differs)")

    # what each worker runs, from the latest assignment, against the REST API
    rest = {}
    try:
        rest = json.loads(read(os.path.join(d, "rest.json")) or "{}")
    except ValueError:
        rest = {}
    assigned_c = {c for w in joined for c in w["last"]["connectors"]}
    assigned_t = {t for w in joined for t in w["last"]["tasks"]}
    unassigned = []
    if isinstance(rest, dict):
        for name, info in rest.items():
            st = (info or {}).get("status", {})
            if joined and name not in assigned_c:
                unassigned.append(name)
            for t in st.get("tasks", []):
                tid = f"{name}-{t.get('id')}"
                if joined and tid not in assigned_t:
                    unassigned.append(tid)
    if unassigned:
        pending = any(w["last"]["delay"] > 0 for w in joined)
        add("info" if pending else "warn", "assignment",
            f"not in the latest assignment of any worker: {', '.join(sorted(unassigned))}"
            + (" (held until the scheduled rebalance)" if pending else ""),
            "" if pending else "a rebalance is pending, or the log of a worker is incomplete")
    # incremental cooperative rebalancing balances the connectors and the tasks separately, within 1
    for what in ("connectors", "tasks"):
        counts = [len(w["last"][what]) for w in joined]
        if len(counts) > 1 and max(counts) - min(counts) > 1 and not any(w["last"]["delay"] for w in joined):
            add("info", "balance", f"{what} per worker: " +
                ", ".join(f"{w['name']} {len(w['last'][what])}" for w in joined) +
                " (eager protocol, or balanced again at the next rebalance)")

    # GET /health of each worker (playground connect health --json)
    health = {}
    try:
        for h in json.loads(read(os.path.join(d, "health.json")) or "[]"):
            health[h.get("worker")] = h
    except (ValueError, AttributeError, TypeError):
        health = {}
    for w in workers:
        h = health.get(w["name"])
        if not h:
            continue
        code = h.get("http_code")
        if code == 500:
            add("fail", "health", f"{w['name']}: GET /health 500 unhealthy: its herder thread is blocked (it still "
                f"answers /connectors from memory, but runs no rebalance and applies no config)",
                f"playground debug thread-dump --container {w['name']} (the herder thread: DistributedHerder)")
        elif code == 503:
            add("warn", "health", f"{w['name']}: GET /health 503 starting: still reading its internal topics or "
                f"joining the group", "wait, then playground container logs -c " + w["name"] + " --errors")
        elif code == 0:
            add("warn", "health", f"{w['name']}: no answer from GET /health (the REST API does not listen)",
                "playground container logs -c " + w["name"] + " --errors")

    # internal topics
    topics, missing = parse_topics(read(os.path.join(d, "topics.txt")))
    brokers = int(read(os.path.join(d, "brokers")).strip() or 0)
    internal = []
    for role, key, default in (("config", "config.storage.topic", "connect-configs"),
                               ("offset", "offset.storage.topic", "connect-offsets"),
                               ("status", "status.storage.topic", "connect-status")):
        name = first.get(key, default)
        t = topics.get(name)
        internal.append({"role": role, "topic": name, **(t or {})})
        if t is None:
            if topics or missing:
                add("fail", "internal topics", f"{role} topic {name} not found", f"check {key}")
            continue
        policy = t["configs"].get("cleanup.policy", "")
        if policy != "compact":
            add("fail", "internal topics", f"{name}: cleanup.policy is '{policy or '(broker default)'}', not "
                f"compact: Connect refuses to start (or loses configs, offsets and status to retention)",
                f"kafka-configs --alter --entity-type topics --entity-name {name} --add-config cleanup.policy=compact")
        if role == "config" and t["partitions"] != 1:
            add("fail", "internal topics", f"{name} has {t['partitions']} partitions: the config topic must have "
                f"exactly 1 (Connect refuses to start)", "recreate it with 1 partition")
        if brokers:
            want = min(3, brokers)
            if t["rf"] < want:
                add("warn", "internal topics", f"{name}: replication factor {t['rf']} with {brokers} brokers: a "
                    f"broker down stops the whole Connect cluster", f"use {want} (kafka-reassign-partitions)")
            elif brokers == 1 and role == "status":
                add("info", "internal topics", "replication factor 1 (single broker)")

    # session key (sessioned protocol): rotated by the leader every inter.worker.key.ttl.ms
    session = None
    records = parse_records(read(os.path.join(d, "config.records")))
    keys_seen = [r for r in records if r["key"] == "session-key" and isinstance(r["value"], dict)]
    if keys_seen:
        v = keys_seen[-1]["value"]
        created = v.get("creation-timestamp") or keys_seen[-1]["ts"]
        ttl = int(first.get("inter.worker.key.ttl.ms", 3600000))
        session = {"algorithm": v.get("algorithm"), "created": created, "ttl_ms": ttl}
        if now - created > ttl + 300000 and any(w["last"] and w["last"]["protocol"] >= 2 for w in workers):
            add("warn", "session key", f"the session key is {ago(created, now)} old, above "
                f"inter.worker.key.ttl.ms={ttl}: the leader did not rotate it (task configs forwarded between "
                f"workers fail with 403 once the workers drop it)", "check the leader: a rebalance rotates it")

    result = {"workers": [{"name": w["name"], "url": w["url"], "version": "",
                           "group_id": w["props"].get("group.id", ""), "last_join": w["last"],
                           "rebalances": w["log"]["rebalances"], "last_rebalance": w["log"]["last_rebalance"],
                           "started": w["log"]["started"]} for w in workers],
              "leader_url": leader_url, "generations": sorted(generations), "internal_topics": internal,
              "brokers": brokers, "session_key": session, "health": health, "findings": findings}
    failed = [f for f in findings if f["status"] == "fail"]
    warned = [f for f in findings if f["status"] == "warn"]
    if args.json:
        result.update(ok=not failed, failures=len(failed), warnings=len(warned))
        print(json.dumps(result, indent=2))
        return 1 if failed else 0

    proto = {w["last"]["protocol"] for w in joined}
    proto_txt = ", ".join(f"{PROTOCOLS.get(p, p)} (v{p})" for p in sorted(proto)) or "?"
    print(f"🏗️  Connect cluster {first.get('group.id', '?')}: {len(workers)} worker(s), protocol {proto_txt}, "
          f"generation {', '.join(str(g) for g in sorted(generations)) or '?'}")
    if leader_url:
        print(f"👑 leader {leader_url}")
    print()
    health_icon = {200: "✅", 503: "⏳", 500: "❌", 404: "-", 0: "💀"}
    rows = [("worker", "health", "advertised url", "gen", "connectors", "tasks", "revoked", "rebalances",
             "last rebalance", "")]
    for w in workers:
        last = w["last"] or {}
        code = (health.get(w["name"]) or {}).get("http_code")
        rows.append((w["name"], health_icon.get(code, "?") if code is not None else "-", w["url"],
                     str(last.get("generation", "-")), str(len(last.get("connectors", []))),
                     str(len(last.get("tasks", []))),
                     str(len(last.get("revoked_connectors", [])) + len(last.get("revoked_tasks", []))),
                     str(w["log"]["rebalances"]), ago(w["log"]["last_rebalance"], now),
                     "👑 leader" if leader_url and w["url"] == leader_url else ""))
    # emoji cells: pad on the display width (2 columns for an emoji)
    def width(c):
        return sum(2 if ord(ch) > 0x2000 and ch not in "\ufe0f" else (0 if ch == "\ufe0f" else 1) for ch in c)
    widths = [max(width(r[i]) for r in rows) for i in range(len(rows[0]))]
    for r in rows:
        print("  " + "  ".join(c + " " * (widths[i] - width(c)) for i, c in enumerate(r)).rstrip())
    for w in joined:
        what = w["last"]["connectors"] + w["last"]["tasks"]
        if what:
            print(f"  {w['name']}: {', '.join(what)}")
    if internal:
        print()
        print("📦 internal topics" + (f" ({brokers} broker(s))" if brokers else ""))
        for t in internal:
            if "partitions" in t:
                print(f"  {t['role']:<7} {t['topic']:<28} partitions {t['partitions']:<3} RF {t['rf']}  "
                      f"cleanup.policy={t['configs'].get('cleanup.policy', '(default)')}")
            else:
                print(f"  {t['role']:<7} {t['topic']:<28} (not described)")
    if session:
        print(f"🔑 session key {session['algorithm'] or ''} rotated {ago(session['created'], now)} "
              f"(inter.worker.key.ttl.ms {session['ttl_ms'] // 60000} min)")
    if findings:
        print()
        for f in findings:
            print(f"  {ICONS.get(f['status'], '•')} {f['check']}: {f['detail']}")
            if f["fix"] and f["status"] in ("fail", "warn"):
                print(f"     👉 {f['fix']}")
    print()
    if failed:
        print(f"❌ {len(failed)} problem(s), {len(warned)} warning(s)")
        return 1
    pending = " (a scheduled rebalance is pending)" if any(f["check"] == "scheduled rebalance" for f in findings) else ""
    print(f"✅ no problem in the worker group{pending}" if not warned else f"⚠️  {len(warned)} warning(s){pending}")
    return 0


# ------------------------------------------------------------------------------------------------ config-topic

def classify(key):
    for kind, rx in (("config", r"^connector-(.+)$"), ("task", r"^task-(.+)-(\d+)$"), ("commit", r"^commit-(.+)$"),
                     ("target-state", r"^target-state-(.+)$"), ("logger", r"^logger-cluster-(.+)$")):
        m = re.match(rx, key)
        if m:
            return kind, m.group(1), (int(m.group(2)) if kind == "task" else None)
    if key == "session-key":
        return "session-key", None, None
    return "other", None, None


def config_topic(args):
    records = parse_records(read(args.records))
    now = args.now or int(time.time() * 1000)
    events, anomalies = [], []
    last_config = {}       # connector -> latest config dict (None when deleted)
    deleted_at = {}        # connector -> offset of its tombstone
    pending_tasks = {}     # connector -> [offsets of task configs written after the last commit]
    for r in records:
        kind, conn, task = classify(r["key"])
        v = r["value"]
        ev = {"offset": r["offset"], "ts": r["ts"], "kind": kind, "connector": conn, "key": r["key"]}
        if kind == "config":
            props = v.get("properties", v) if isinstance(v, dict) else None
            if v is None:
                ev["text"] = "deleted (tombstone)"
                deleted_at[conn] = r["offset"]
                last_config[conn] = None
            elif conn in last_config and last_config[conn] is not None:
                old = last_config[conn]
                changed = sorted(k for k in set(old) | set(props) if old.get(k) != props.get(k))
                parts = []
                for k in changed[:6]:
                    if k not in props:
                        parts.append(f"-{k}")
                    elif k not in old:
                        parts.append(f"+{k}={mask(k, props[k])}")
                    else:
                        parts.append(f"{k} {mask(k, old[k])} → {mask(k, props[k])}")
                more = f" (+{len(changed) - 6} more)" if len(changed) > 6 else ""
                ev["text"] = ("changed: " + ", ".join(parts) + more) if changed else "written again, no change"
                last_config[conn] = props
            else:
                again = conn in deleted_at
                what = f"created again after the delete at offset {deleted_at[conn]}" if again else "created"
                cls = str(props.get("connector.class", "?")).split(".")[-1]
                ev["text"] = f"{what} ({cls}, {len(props)} keys)"
                if again:
                    anomalies.append({"status": "info", "connector": conn,
                                      "detail": f"deleted at offset {deleted_at[conn]}, created again at offset "
                                                f"{r['offset']} ({ago(r['ts'], now)}): a client (a script, a "
                                                f"GitOps tool, CFK) wrote it back"})
                last_config[conn] = props
        elif kind == "task":
            n = len(v.get("properties", {})) if isinstance(v, dict) else 0
            ev["text"] = f"task {task} config ({n} keys)" if v is not None else f"task {task} config deleted"
            pending_tasks.setdefault(conn, []).append(r["offset"])
        elif kind == "commit":
            n = v.get("tasks") if isinstance(v, dict) else None
            ev["text"] = f"{n} task(s) committed" if v is not None else "commit deleted"
            pending_tasks[conn] = []
        elif kind == "target-state":
            if isinstance(v, dict):
                state = v.get("state.v2") or v.get("state")
                ev["text"] = f"target state {state}"
            else:
                ev["text"] = "target state deleted"
        elif kind == "session-key":
            ev["text"] = f"session key rotated ({v.get('algorithm', '?')})" if isinstance(v, dict) else "session key"
        elif kind == "logger":
            ev["text"] = f"{conn} → {v.get('level', '?')}" if isinstance(v, dict) else f"{conn} level removed"
        else:
            ev["text"] = "?"
        events.append(ev)
    for conn, offsets in pending_tasks.items():
        if offsets and last_config.get(conn) is not None:
            anomalies.append({"status": "warn", "connector": conn,
                              "detail": f"{len(offsets)} task config(s) written at offset(s) "
                                        f"{', '.join(map(str, offsets))} without a commit after them: an incomplete "
                                        f"set that Connect does not apply (tasks keep the previous configs)",
                              "fix": "playground connector restart --connector " + conn + " (the leader writes the "
                                     "task configs again, then the commit)"})
    shown = [e for e in events if not args.connector or e["connector"] == args.connector]
    if args.connector:
        anomalies = [a for a in anomalies if a["connector"] == args.connector]
    if args.json:
        print(json.dumps({"records": len(records), "events": shown, "anomalies": anomalies}, indent=2))
        return 0
    if not records:
        print("no record in the config topic")
        return 1
    live = sorted(c for c, p in last_config.items() if p is not None)
    print(f"📜 {len(records)} record(s), offsets {records[0]['offset']}-{records[-1]['offset']}, last write "
          f"{ago(records[-1]['ts'], now)}; connectors: {', '.join(live) or '(none)'}")
    icons = {"config": "⚙️ ", "task": "📋", "commit": "✅", "target-state": "🎯", "session-key": "🔑",
             "logger": "🪵", "other": "❔"}
    limited = shown[-args.limit:] if args.limit else shown
    if len(limited) < len(shown):
        print(f"   (last {len(limited)} of {len(shown)}: --limit 0 for all)")
    print()
    for e in limited:
        icon = "🗑️ " if e["kind"] == "config" and e["text"].startswith("deleted") else icons.get(e["kind"], "•")
        when = time.strftime("%Y-%m-%d %H:%M:%S", time.gmtime(e["ts"] / 1000))
        print(f"  {e['offset']:>6}  {when}  {icon} {e['kind']:<13} {e['connector'] or '-':<28} {e['text']}")
    if anomalies:
        print()
        for a in anomalies:
            print(f"  {ICONS.get(a['status'], '•')} {a['connector']}: {a['detail']}")
            if a.get("fix"):
                print(f"     👉 {a['fix']}")
    return 0


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = ap.add_subparsers(dest="cmd", required=True)
    d = sub.add_parser("describe")
    d.add_argument("--dir", required=True)
    d.add_argument("--now", type=int)
    d.add_argument("--json", action="store_true")
    c = sub.add_parser("config-topic")
    c.add_argument("--records", required=True)
    c.add_argument("--connector")
    c.add_argument("--limit", type=int, default=50)
    c.add_argument("--now", type=int)
    c.add_argument("--json", action="store_true")
    a = ap.parse_args(argv)
    return describe(a) if a.cmd == "describe" else config_topic(a)


if __name__ == "__main__":
    sys.exit(main())
