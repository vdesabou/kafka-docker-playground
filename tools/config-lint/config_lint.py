#!/usr/bin/env python3
"""Best-practice warnings for Kafka .properties files (playground analyze config).

Lints a Connect worker (distributed or standalone), a broker / KRaft controller, or a client (producer, consumer,
admin) .properties file: settings that fail at startup, lose records, or are silently ignored. Several worker files of
one Connect cluster are also compared with each other.

    config_lint.py --file <f> [--file <f>...] [--type worker|broker|producer|consumer|client] [--brokers N] [--json]

A file can be given as name=path to choose the name shown. Exits 1 when there is at least one warning (HIGH, MEDIUM or
LOW), 0 when there are only INFO notes or nothing. Standard library only, so it runs with python3 -I.

The rules follow the Apache Kafka 4.1 code: WorkerConfig / DistributedConfig and Worker.java (Connect), KafkaConfig
(broker), ProducerConfig / KafkaProducer and ConsumerConfig (clients).
"""
import argparse
import json
import os
import re
import sys

SEVERITIES = ("HIGH", "MEDIUM", "LOW", "INFO")
ICONS = {"HIGH": "🔴", "MEDIUM": "🟠", "LOW": "🟡", "INFO": "🔵"}
SR_CONVERTERS = ("AvroConverter", "ProtobufConverter", "JsonSchemaConverter")
DEFAULT_PROTOCOL_MAP = {"PLAINTEXT": "PLAINTEXT", "SSL": "SSL", "SASL_PLAINTEXT": "SASL_PLAINTEXT", "SASL_SSL": "SASL_SSL"}
LOGIN_MODULE_MECHANISMS = {
    "PlainLoginModule": ("PLAIN",),
    "ScramLoginModule": ("SCRAM-SHA-256", "SCRAM-SHA-512"),
    "OAuthBearerLoginModule": ("OAUTHBEARER",),
    "Krb5LoginModule": ("GSSAPI",),
}
PROVIDER_REF = re.compile(r"\$\{([A-Za-z0-9_\-]+):")
CLEAR_JAAS_PASSWORD = re.compile(r"password\s*=\s*\"(?!\$\{)[^\"]+\"")

TYPE_LABEL = {
    "worker": "Connect worker, distributed", "worker-standalone": "Connect worker, standalone",
    "broker": "broker", "controller": "KRaft controller", "broker-controller": "KRaft broker and controller",
    "broker-zk": "broker, ZooKeeper mode", "producer": "producer", "consumer": "consumer", "client": "client",
    "connector": "connector config",
}


def parse_properties(text):
    """Java .properties parsing: comments, key=value / key:value / key value, line continuations. Returns the config
    (last value wins, like java.util.Properties) and the keys defined more than once with their line numbers."""
    cfg, lines_of = {}, {}
    logical, start = "", 0
    raw_lines = text.splitlines()
    for n, raw in enumerate(raw_lines, 1):
        line = raw.lstrip() if not logical else raw.lstrip()
        if not logical:
            if not line or line.startswith("#") or line.startswith("!"):
                continue
            start = n
        # an odd number of trailing backslashes continues the line
        stripped = line.rstrip("\r\n")
        trailing = len(stripped) - len(stripped.rstrip("\\"))
        if trailing % 2 == 1:
            logical += stripped[:-1]
            continue
        logical += stripped
        m = re.match(r"^((?:\\.|[^=:\s\\])+)\s*[=:\s]\s*(.*)$", logical)
        if m:
            key = m.group(1).replace("\\:", ":").replace("\\=", "=")
            value = m.group(2).strip()
        else:
            key, value = logical.strip(), ""
        cfg[key] = value
        lines_of.setdefault(key, []).append(start)
        logical = ""
    if logical:
        m = re.match(r"^((?:\\.|[^=:\s\\])+)\s*[=:\s]\s*(.*)$", logical)
        if m:
            cfg[m.group(1)] = m.group(2).strip()
            lines_of.setdefault(m.group(1), []).append(start)
    duplicates = {k: v for k, v in lines_of.items() if len(v) > 1}
    return cfg, duplicates


def detect_type(cfg, name=""):
    if "connector.class" in cfg:
        return "connector"
    base = os.path.basename(name).lower()
    # a client file often holds keys of both kinds (Replicator, MirrorMaker): its name tells which one it is
    if not any(k in cfg for k in ("config.storage.topic", "process.roles", "zookeeper.connect", "log.dirs")):
        if "producer" in base:
            return "producer"
        if "consumer" in base:
            return "consumer"
    if "offset.storage.file.filename" in cfg and "group.id" not in cfg:
        return "worker-standalone"
    if any(k in cfg for k in ("config.storage.topic", "offset.storage.topic", "status.storage.topic", "plugin.path",
                              "key.converter", "value.converter", "rest.advertised.host.name")):
        return "worker"
    roles = cfg.get("process.roles", "").replace(" ", "")
    if roles:
        r = set(roles.split(","))
        if r == {"controller"}:
            return "controller"
        if r == {"broker"}:
            return "broker"
        return "broker-controller"
    if any(k in cfg for k in ("zookeeper.connect", "broker.id", "log.dirs", "log.dir", "inter.broker.listener.name",
                              "advertised.listeners", "num.partitions")):
        return "broker-zk" if "zookeeper.connect" in cfg else "broker"
    if any(k in cfg for k in ("key.serializer", "value.serializer", "acks", "linger.ms", "batch.size",
                              "enable.idempotence", "transactional.id", "delivery.timeout.ms", "compression.type",
                              "max.in.flight.requests.per.connection")):
        return "producer"
    if any(k in cfg for k in ("key.deserializer", "value.deserializer", "group.id", "auto.offset.reset",
                              "enable.auto.commit", "max.poll.records", "max.poll.interval.ms", "isolation.level",
                              "group.protocol", "session.timeout.ms")):
        return "consumer"
    return "client"


def to_int(value, default=None):
    try:
        return int(str(value).strip())
    except (TypeError, ValueError):
        return default


def listeners_of(value):
    """'NAME://host:port,...' -> list of (name, host, port)"""
    out = []
    for item in [x.strip() for x in (value or "").split(",") if x.strip()]:
        m = re.match(r"^([A-Za-z0-9_\-]+)://(\[[^\]]*\]|[^:]*):(\d+)$", item)
        if m:
            out.append((m.group(1).upper(), m.group(2), m.group(3)))
    return out


def protocol_map(cfg):
    raw = cfg.get("listener.security.protocol.map")
    if not raw:
        return None
    out = {}
    for item in raw.split(","):
        if ":" in item:
            k, v = item.split(":", 1)
            out[k.strip().upper()] = v.strip().upper()
    return out


def is_ccloud(cfg, prefix=""):
    return "confluent.cloud" in cfg.get(prefix + "bootstrap.servers", cfg.get("bootstrap.servers", ""))


def lint(cfg, kind, ctx=None, duplicates=None):
    ctx = ctx or {}
    brokers = to_int(ctx.get("brokers"))
    findings = []

    def add(severity, key, value, message, fix):
        findings.append({"severity": severity, "key": key, "value": "" if value is None else str(value),
                         "message": message, "fix": fix})

    # --- common ---------------------------------------------------------------------------------------------------
    for key, lines in sorted((duplicates or {}).items()):
        add("MEDIUM", key, cfg.get(key),
            f"defined {len(lines)} times (lines {', '.join(map(str, lines))}): only the last one is used",
            "keep one line, with the value you want")

    providers = {p.strip() for p in cfg.get("config.providers", "").split(",") if p.strip()}
    for key, value in sorted(cfg.items()):
        for ref in PROVIDER_REF.findall(value):
            if ref not in providers and kind != "connector":
                add("HIGH", key, value,
                    f"refers to the config provider '{ref}' but config.providers does not define it: the value is "
                    f"used as the literal string",
                    f"add {ref} to config.providers and set config.providers.{ref}.class "
                    f"(org.apache.kafka.common.config.provider.FileConfigProvider for file, "
                    f"...EnvVarConfigProvider for env, ...DirectoryConfigProvider for directory)")

    # --- security, per client scope -------------------------------------------------------------------------------
    if kind in ("worker", "worker-standalone"):
        # Worker.java: producer / consumer = producer.* / consumer.* only; admin = top level, then admin.*
        scopes = [("", "the worker (group membership, internal topics)"),
                  ("producer.", "the producers of the source tasks"),
                  ("consumer.", "the consumers of the sink tasks"),
                  ("admin.", "the admin clients of the tasks")]
    elif kind in ("producer", "consumer", "client"):
        scopes = [("", "the client")]
    else:
        scopes = []

    def eff(scope, key, default=None):
        if scope == "admin.":
            return cfg.get("admin." + key, cfg.get(key, default))
        return cfg.get(scope + key, default)

    for scope, who in scopes:
        protocol = (eff(scope, "security.protocol", "PLAINTEXT") or "PLAINTEXT").upper()
        mechanism = (eff(scope, "sasl.mechanism", "GSSAPI") or "GSSAPI").upper()
        jaas = eff(scope, "sasl.jaas.config")
        if protocol.startswith("SASL_"):
            if not jaas:
                if mechanism == "GSSAPI":
                    add("INFO", scope + "sasl.jaas.config", None,
                        f"{who} use SASL GSSAPI (Kerberos) without sasl.jaas.config: the JAAS file of "
                        f"-Djava.security.auth.login.config must define a KafkaClient section",
                        f"or set {scope}sasl.jaas.config with com.sun.security.auth.module.Krb5LoginModule")
                else:
                    add("HIGH", scope + "sasl.jaas.config", None,
                        f"{who} use {protocol} with sasl.mechanism={mechanism} but have no sasl.jaas.config: the "
                        f"login fails",
                        f"set {scope}sasl.jaas.config")
            else:
                for module, mechs in LOGIN_MODULE_MECHANISMS.items():
                    if module in jaas and mechanism not in mechs:
                        add("HIGH", scope + "sasl.mechanism", eff(scope, "sasl.mechanism", "GSSAPI (default)"),
                            f"{who}: sasl.jaas.config uses {module} but sasl.mechanism is {mechanism}",
                            f"set {scope}sasl.mechanism={mechs[0]}")
        if jaas and CLEAR_JAAS_PASSWORD.search(jaas) and scope + "sasl.jaas.config" in cfg:
            add("INFO", scope + "sasl.jaas.config", "password=\"...\"",
                "password in clear text in the file",
                "use a config provider: password=\"${file:/path/secrets.properties:password}\"")
        algo_key = scope + "ssl.endpoint.identification.algorithm"
        if algo_key in cfg and cfg[algo_key].strip() == "" and protocol in ("SSL", "SASL_SSL"):
            add("LOW", algo_key, "(empty)",
                f"{who}: the hostname of the brokers is not checked against their certificate",
                "remove the line (default https) and give the brokers certificates with the right SAN")
        if is_ccloud(cfg, scope) and (scope == "" or scope + "bootstrap.servers" in cfg or kind.startswith("worker")):
            if protocol != "SASL_SSL":
                add("HIGH", scope + "security.protocol", protocol,
                    f"{who} connect to Confluent Cloud, which requires SASL_SSL",
                    f"set {scope}security.protocol=SASL_SSL")
            elif mechanism not in ("PLAIN", "OAUTHBEARER"):
                add("HIGH", scope + "sasl.mechanism", mechanism,
                    f"{who} connect to Confluent Cloud, which accepts PLAIN (API key) or OAUTHBEARER",
                    f"set {scope}sasl.mechanism=PLAIN")

    if kind in ("worker", "worker-standalone"):
        lint_worker(cfg, kind, brokers, add)
    elif kind in ("broker", "controller", "broker-controller", "broker-zk"):
        lint_broker(cfg, kind, brokers, add)
    elif kind == "producer":
        lint_producer(cfg, add)
    elif kind == "consumer":
        lint_consumer(cfg, add)
    elif kind == "connector":
        add("INFO", "connector.class", cfg.get("connector.class"),
            "this is a connector config, not a worker / broker / client file",
            "use playground connector lint < file")

    findings.sort(key=lambda f: SEVERITIES.index(f["severity"]))
    warnings = sum(1 for f in findings if f["severity"] != "INFO")
    return {"type": kind, "findings": findings, "warning_count": warnings, "info_count": len(findings) - warnings}


SECURITY_KEY = re.compile(r"^(security\.protocol|sasl\.[a-z.]+|ssl\.[a-z.]+)$")


def lint_worker(cfg, kind, brokers, add):
    distributed = kind == "worker"
    required = ["key.converter", "value.converter"]
    if distributed:
        required = ["group.id", "config.storage.topic", "offset.storage.topic", "status.storage.topic"] + required
    for key in required:
        if not cfg.get(key):
            add("HIGH", key, None, "required by the worker, which does not start without it", f"set {key}")
    if "bootstrap.servers" not in cfg:
        add("MEDIUM", "bootstrap.servers", None, "not set: the worker connects to localhost:9092",
            "set bootstrap.servers")

    if distributed:
        topics = {k: cfg.get(k) for k in ("config.storage.topic", "offset.storage.topic", "status.storage.topic") if cfg.get(k)}
        seen = {}
        for k, t in topics.items():
            if t in seen:
                add("HIGH", k, t, f"same topic as {seen[t]}: each internal topic must be distinct (the worker fails "
                                  f"to read records of another kind)", "give the three topics different names")
            seen.setdefault(t, k)
        for k in ("config.storage.replication.factor", "offset.storage.replication.factor",
                  "status.storage.replication.factor"):
            rf = to_int(cfg.get(k, "3"))
            if rf is None or rf == -1:
                continue
            if brokers and rf > brokers:
                add("HIGH", k, cfg.get(k, "3 (default)"),
                    f"above the {brokers} broker(s) of the cluster: the worker cannot create the topic and does not "
                    f"start", f"set {k}={min(brokers, 3)} (or -1 for the broker default)")
            elif rf == 1:
                add("INFO" if brokers == 1 else "LOW", k, rf,
                    "one replica: losing that broker loses the internal topic (configs, offsets, statuses)"
                    + (" (the cluster has a single broker)" if brokers == 1 else ""),
                    f"set {k}=3 (or -1 for the broker default)")
            if is_ccloud(cfg) and rf not in (3,):
                add("HIGH", k, rf, "Confluent Cloud requires a replication factor of 3", f"set {k}=3")

    # top-level security that the producers / consumers of the tasks do not inherit (Worker.java)
    top_protocol = cfg.get("security.protocol", "PLAINTEXT").upper()
    top_security = sorted(k for k in cfg if SECURITY_KEY.match(k))
    for prefix, who in (("producer.", "source task producers"), ("consumer.", "sink task consumers")):
        missing = [k for k in top_security if prefix + k not in cfg]
        if not missing:
            continue
        if top_protocol != "PLAINTEXT" and prefix + "security.protocol" not in cfg:
            add("HIGH", prefix + "security.protocol", None,
                f"the worker sets security.protocol={top_protocol} at the top level, but the {who} only read "
                f"{prefix}*: they connect in PLAINTEXT (the admin clients inherit the top level, so topic creation "
                f"works and the tasks fail)",
                f"copy the security settings with the {prefix} prefix: " + ", ".join(prefix + k for k in missing))
        elif top_protocol != "PLAINTEXT":
            add("MEDIUM", prefix + missing[0], None,
                f"set at the top level but not with the {prefix} prefix, so the {who} don't use it: "
                + ", ".join(missing),
                "add " + ", ".join(prefix + k for k in missing))
    for prefix, who in (("producer.", "producers"), ("consumer.", "consumers")):
        p = cfg.get(prefix + "security.protocol", "").upper()
        if p and p != "PLAINTEXT" and top_protocol == "PLAINTEXT" and "security.protocol" not in cfg:
            add("HIGH", "security.protocol", None,
                f"{prefix}security.protocol={p} but no top-level security.protocol: the worker itself (group "
                f"membership, config / offset / status topics) connects in PLAINTEXT",
                f"set the security settings at the top level too")

    for key in sorted(cfg):
        m = re.match(r"^(producer|consumer|admin)\.override\.(.+)$", key)
        if m:
            add("MEDIUM", key, cfg[key],
                f"{m.group(1)}.override.* is a connector setting: the worker ignores it",
                f"in the worker, use {m.group(1)}.{m.group(2)}; in a connector config, keep "
                f"{m.group(1)}.override.{m.group(2)}")

    for conv_key in ("key.converter", "value.converter"):
        conv = cfg.get(conv_key, "")
        if any(c in conv for c in SR_CONVERTERS) and not cfg.get(conv_key + ".schema.registry.url"):
            add("HIGH", conv_key + ".schema.registry.url", None,
                f"{conv_key}={conv.split('.')[-1]} needs a Schema Registry: tasks fail on the first record",
                f"set {conv_key}.schema.registry.url (and its basic.auth.* / ssl.* settings)")

    if cfg.get("connect.protocol", "").lower() == "eager":
        add("LOW", "connect.protocol", "eager",
            "every rebalance stops all the connectors and tasks of the cluster",
            "remove it (default sessioned: incremental cooperative rebalancing, KIP-415)")
    if cfg.get("connector.client.config.override.policy", "") == "None":
        add("INFO", "connector.client.config.override.policy", "None",
            "connectors cannot set producer.override.* / consumer.override.* / admin.override.* (creation fails)",
            "All (default since Kafka 3.0) or Principal if connectors need their own client settings")
    if distributed:
        rest = cfg.get("listeners", "")
        if "0.0.0.0" in rest and not cfg.get("rest.advertised.host.name"):
            add("INFO", "rest.advertised.host.name", None,
                "the REST server listens on 0.0.0.0: the other workers reach this one with the host name of the "
                "machine (requests forwarded to the leader)",
                "set rest.advertised.host.name to a name every worker can resolve, if the host name is not")
    if not cfg.get("plugin.path"):
        add("INFO", "plugin.path", None, "not set: connector plugins are only found on the classpath",
            "set plugin.path to the folder(s) holding the plugins")


def lint_broker(cfg, kind, brokers, add):
    roles = set(cfg.get("process.roles", "").replace(" ", "").split(",")) - {""}
    is_broker = "broker" in roles or kind in ("broker", "broker-zk")
    is_controller = "controller" in roles
    listeners = listeners_of(cfg.get("listeners", ""))
    names = [n for n, _, _ in listeners]
    pmap = protocol_map(cfg)
    ctrl_names = [x.strip().upper() for x in cfg.get("controller.listener.names", "").split(",") if x.strip()]

    if kind == "broker-zk":
        add("INFO", "zookeeper.connect", cfg.get("zookeeper.connect"),
            "ZooKeeper mode: removed in Apache Kafka 4.0 / Confluent Platform 8.0",
            "migrate to KRaft (process.roles, node.id, controller.quorum.bootstrap.servers)")
    if roles:
        if not cfg.get("node.id"):
            add("HIGH", "node.id", None, "required with process.roles (KRaft)", "set node.id")
        if not cfg.get("controller.quorum.voters") and not cfg.get("controller.quorum.bootstrap.servers"):
            add("HIGH", "controller.quorum.bootstrap.servers", None,
                "no controller.quorum.bootstrap.servers nor controller.quorum.voters: the node cannot find the "
                "controllers", "set controller.quorum.bootstrap.servers=<controller host:port,...>")
        if not ctrl_names:
            add("HIGH", "controller.listener.names", None, "required with process.roles (KRaft)",
                "set controller.listener.names=CONTROLLER")
        if roles == {"broker", "controller"}:
            add("INFO", "process.roles", "broker,controller",
                "combined mode: not recommended in production (a broker load spike also slows the controller)",
                "run dedicated controllers")
    for c in ctrl_names:
        if is_controller and c not in names:
            add("HIGH", "controller.listener.names", c,
                f"{c} is not in listeners: the controller does not listen for the quorum",
                f"add {c}://<host>:<port> to listeners")
        if not is_controller and roles and c in names:
            add("HIGH", "listeners", cfg.get("listeners"),
                f"a broker-only node must not have the controller listener {c} in listeners (rejected at startup)",
                f"remove {c}://... from listeners, keep it in controller.listener.names and the protocol map")
        if pmap is not None and c not in pmap:
            add("HIGH", "listener.security.protocol.map", cfg.get("listener.security.protocol.map"),
                f"no security protocol for the controller listener {c}", f"add {c}:PLAINTEXT (or SSL...)")

    if pmap is not None:
        for n in names:
            if n not in pmap:
                add("HIGH", "listener.security.protocol.map", cfg.get("listener.security.protocol.map"),
                    f"the listener {n} has no security protocol in the map: the node does not start",
                    f"add {n}:<PLAINTEXT|SSL|SASL_PLAINTEXT|SASL_SSL>")
    else:
        for n in names:
            if n not in DEFAULT_PROTOCOL_MAP and n not in ctrl_names:
                add("HIGH", "listener.security.protocol.map", None,
                    f"the listener name {n} is not a security protocol name and listener.security.protocol.map is "
                    f"not set", f"set listener.security.protocol.map with {n}:<protocol>")

    if is_broker:
        adv = listeners_of(cfg.get("advertised.listeners", "")) or [l for l in listeners if l[0] not in ctrl_names]
        for n, host, port in adv:
            if "advertised.listeners" in cfg and n not in names:
                add("HIGH", "advertised.listeners", cfg.get("advertised.listeners"),
                    f"advertises the listener {n}, which is not in listeners", f"add {n} to listeners")
            if host in ("0.0.0.0", "[::]"):
                add("HIGH", "advertised.listeners", cfg.get("advertised.listeners", cfg.get("listeners")),
                    f"{n} advertises {host}, a non-routable address: rejected at startup (and clients cannot use it)",
                    "advertise the host name the clients use to reach this broker")
            elif host in ("localhost", "127.0.0.1", "") and any(h in ("0.0.0.0", "", "[::]") for _, h, _ in listeners):
                add("MEDIUM", "advertised.listeners", cfg.get("advertised.listeners", cfg.get("listeners")),
                    f"{n} advertises {host or 'the local host name'} while the broker listens on every interface: "
                    f"clients on other machines are sent to their own localhost after bootstrap",
                    "advertise the host name the clients use to reach this broker")
        ibl = cfg.get("inter.broker.listener.name", "").upper()
        if ibl and cfg.get("security.inter.broker.protocol"):
            add("HIGH", "security.inter.broker.protocol", cfg.get("security.inter.broker.protocol"),
                "inter.broker.listener.name and security.inter.broker.protocol cannot both be set (startup fails)",
                "keep inter.broker.listener.name")
        if ibl and names and ibl not in names:
            add("HIGH", "inter.broker.listener.name", ibl, f"{ibl} is not in listeners", f"add {ibl} to listeners")

        rf = to_int(cfg.get("default.replication.factor", "1"), 1)
        min_isr = to_int(cfg.get("min.insync.replicas", "1"), 1)
        if min_isr > rf:
            add("HIGH", "min.insync.replicas", min_isr,
                f"above default.replication.factor={rf}: every acks=all write to a topic created with the default "
                f"fails (NotEnoughReplicas)", f"set min.insync.replicas={max(1, rf - 1)}")
        elif min_isr == rf and rf > 1:
            add("MEDIUM", "min.insync.replicas", min_isr,
                f"equal to default.replication.factor: one broker down and acks=all writes fail",
                f"use replication factor {rf + 1} or min.insync.replicas={rf - 1}")
        for k, default in (("offsets.topic.replication.factor", 3), ("transaction.state.log.replication.factor", 3)):
            v = to_int(cfg.get(k, str(default)), default)
            if brokers and v > brokers:
                add("HIGH", k, cfg.get(k, f"{default} (default)"),
                    f"above the {brokers} broker(s): the internal topic is never created (consumer groups or "
                    f"transactions hang: coordinator not available)", f"set {k}={min(brokers, 3)}")
            elif v == 1:
                add("INFO" if brokers == 1 else "LOW", k, v,
                    "one replica: losing that broker loses committed offsets / transaction state"
                    + (" (the cluster has a single broker)" if brokers == 1 else ""), f"set {k}=3")
        t_rf = to_int(cfg.get("transaction.state.log.replication.factor", "3"), 3)
        t_isr = to_int(cfg.get("transaction.state.log.min.isr", "2"), 2)
        if t_isr > t_rf:
            add("HIGH", "transaction.state.log.min.isr", t_isr,
                f"above transaction.state.log.replication.factor={t_rf}: transactions and idempotent producers "
                f"using them fail", f"set transaction.state.log.min.isr={max(1, t_rf - 1)}")
        if cfg.get("unclean.leader.election.enable", "false").lower() == "true":
            add("LOW", "unclean.leader.election.enable", "true",
                "an out-of-sync replica can become leader: committed records are lost", "remove it (default false)")
        if not cfg.get("log.dirs") and not cfg.get("log.dir"):
            add("MEDIUM", "log.dirs", None, "not set: data goes to /tmp/kafka-logs (cleaned at reboot on many systems)",
                "set log.dirs")

    if cfg.get("authorizer.class.name"):
        if cfg.get("allow.everyone.if.no.acl.found", "false").lower() == "true":
            add("LOW", "allow.everyone.if.no.acl.found", "true",
                "a resource without ACL is open to everyone", "remove it and create the ACLs")
        if not cfg.get("super.users"):
            add("MEDIUM", "super.users", None,
                "an authorizer without super.users: the brokers (and controllers) need ACLs for their own principal",
                "set super.users=User:<broker principal>;User:<admin>")


def lint_producer(cfg, add):
    idem_set = "enable.idempotence" in cfg
    idem = cfg.get("enable.idempotence", "true").lower() == "true"
    acks = cfg.get("acks", "all").strip().lower()
    acks_all = acks in ("all", "-1")
    retries = to_int(cfg.get("retries"), None)
    inflight = to_int(cfg.get("max.in.flight.requests.per.connection", "5"), 5)
    if idem and idem_set and not acks_all:
        add("HIGH", "acks", acks, "enable.idempotence=true requires acks=all: the producer does not start "
                                  "(ConfigException)", "set acks=all")
    if idem and idem_set and retries == 0:
        add("HIGH", "retries", 0, "enable.idempotence=true requires retries > 0: the producer does not start",
            "remove retries (default: retry until delivery.timeout.ms)")
    if idem and inflight > 5:
        add("HIGH", "max.in.flight.requests.per.connection", inflight,
            "above 5 while idempotence is enabled (the default): the producer does not start (ConfigException), "
            "even when acks or retries would disable idempotence", "set it to 5 or less")
    effective_idem = idem and acks_all and retries != 0
    if cfg.get("transactional.id") and not effective_idem:
        add("HIGH", "transactional.id", cfg.get("transactional.id"),
            "a transactional producer needs idempotence (acks=all, retries > 0, enable.idempotence not false): it "
            "does not start", "set acks=all and remove enable.idempotence=false / retries=0")
    if acks in ("0", "1") and not (idem and idem_set):
        add("MEDIUM", "acks", acks,
            "a record acknowledged by the leader only is lost if the leader fails before the followers copy it; "
            "idempotence is also turned off", "set acks=all (default since Kafka 3.0)")
    if "delivery.timeout.ms" in cfg:
        d = to_int(cfg.get("delivery.timeout.ms"), 120000)
        linger = to_int(cfg.get("linger.ms", "5"), 5)
        req = to_int(cfg.get("request.timeout.ms", "30000"), 30000)
        if d < linger + req:
            add("HIGH", "delivery.timeout.ms", d,
                f"below linger.ms + request.timeout.ms = {linger + req}: the producer does not start (ConfigException)",
                f"set delivery.timeout.ms to at least {linger + req}")


def lint_consumer(cfg, add):
    protocol = cfg.get("group.protocol", "classic").lower()
    if protocol == "consumer":
        bad = [k for k in ("partition.assignment.strategy", "heartbeat.interval.ms", "session.timeout.ms")
               if cfg.get(k, "").strip()]
        if bad:
            add("HIGH", bad[0], cfg.get(bad[0]),
                f"{', '.join(bad)} cannot be set when group.protocol=consumer: the consumer does not start "
                f"(ConfigException)", "remove them (the broker settings group.consumer.* apply), or "
                                      "group.remote.assignor for the assignor")
    else:
        hb = to_int(cfg.get("heartbeat.interval.ms", "3000"), 3000)
        st = to_int(cfg.get("session.timeout.ms", "45000"), 45000)
        if hb >= st:
            add("MEDIUM", "heartbeat.interval.ms", hb,
                f"not below session.timeout.ms={st}: the member is evicted between two heartbeats",
                f"set heartbeat.interval.ms to a third of session.timeout.ms ({st // 3})")
        elif hb > st // 3 and ("heartbeat.interval.ms" in cfg or "session.timeout.ms" in cfg):
            add("LOW", "heartbeat.interval.ms", hb,
                f"above a third of session.timeout.ms={st}: one lost heartbeat can evict the member",
                f"set heartbeat.interval.ms={st // 3}")
    mpi = to_int(cfg.get("max.poll.interval.ms"), None)
    if mpi is not None and mpi < 60000:
        add("LOW", "max.poll.interval.ms", mpi,
            "below 60 s: a slow batch makes the consumer leave the group and rebalance",
            "keep the default 300000, lower max.poll.records instead")


def cross_check(files):
    """Compare the worker files of one Connect cluster with each other."""
    findings = []
    workers = [(name, cfg) for name, cfg, kind in files if kind == "worker"]
    by_group = {}
    for name, cfg in workers:
        by_group.setdefault(cfg.get("group.id", ""), []).append((name, cfg))
    for group, members in sorted(by_group.items()):
        if len(members) < 2:
            continue
        for key, severity, why in (
                ("config.storage.topic", "HIGH", "workers of one group must share the same internal topics"),
                ("offset.storage.topic", "HIGH", "workers of one group must share the same internal topics"),
                ("status.storage.topic", "HIGH", "workers of one group must share the same internal topics"),
                ("key.converter", "MEDIUM", "a connector without its own key.converter behaves differently "
                                           "depending on the worker its tasks run on"),
                ("value.converter", "MEDIUM", "a connector without its own value.converter behaves differently "
                                             "depending on the worker its tasks run on"),
                ("connector.client.config.override.policy", "MEDIUM", "a connector with overrides may be accepted by "
                                                                      "one worker and rejected by another"),
                ("plugin.path", "LOW", "a plugin missing on one worker fails the tasks scheduled there"),
                ("config.providers", "MEDIUM", "a ${...} reference resolves on some workers only")):
            values = {name: cfg.get(key, "(not set)") for name, cfg in members}
            if len(set(values.values())) > 1:
                findings.append({"severity": severity, "key": key, "group": group, "values": values,
                                 "message": f"group.id={group}: {key} differs between the workers ({why})",
                                 "fix": f"use the same {key} on every worker of the group"})
    topics_owner = {}
    for name, cfg in workers:
        t = cfg.get("config.storage.topic")
        if t:
            topics_owner.setdefault(t, set()).add(cfg.get("group.id", ""))
    for t, groups in sorted(topics_owner.items()):
        if len(groups) > 1:
            findings.append({"severity": "HIGH", "key": "config.storage.topic", "group": ", ".join(sorted(groups)),
                             "values": {}, "message": f"the groups {', '.join(sorted(groups))} share the config "
                                                      f"topic {t}: the two clusters overwrite each other's "
                                                      f"connectors", "fix": "give each group its own internal topics"})
    findings.sort(key=lambda f: SEVERITIES.index(f["severity"]))
    return findings


def print_text(results, cross):
    for r in results:
        print(f"🧪 {r['name']} ({TYPE_LABEL.get(r['type'], r['type'])}, {r['keys']} keys)")
        if not r["findings"]:
            print("✅ no warning")
        else:
            width = max(len(f["key"]) for f in r["findings"])
            for f in r["findings"]:
                value = f" = {f['value']}" if f["value"] != "" else ""
                print(f"{ICONS[f['severity']]} {f['severity']:<6} {f['key']:<{width}}{value}")
                print(f"   {'':<6} why: {f['message']}")
                print(f"   {'':<6} fix: {f['fix']}")
            if r["warning_count"]:
                print(f"❌ {r['warning_count']} warning(s), {r['info_count']} note(s)")
            else:
                print(f"✅ no warning, {r['info_count']} note(s)")
        print()
    if cross:
        print("🔀 Across the worker files")
        for f in cross:
            print(f"{ICONS[f['severity']]} {f['severity']:<6} {f['message']}")
            for name, value in sorted(f["values"].items()):
                print(f"   {'':<6} {name}: {value}")
            print(f"   {'':<6} fix: {f['fix']}")


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--file", action="append", required=True)
    ap.add_argument("--type", choices=["auto", "worker", "broker", "producer", "consumer", "client"], default="auto")
    ap.add_argument("--brokers", type=int)
    ap.add_argument("--json", action="store_true")
    ap.add_argument("--skip-unknown", action="store_true",
                    help="skip the files that are not a Kafka worker / broker / client config (files found in a folder)")
    a = ap.parse_args(argv)
    ctx = {"brokers": a.brokers} if a.brokers else {}
    results, parsed, skipped = [], [], []
    for spec in a.file:
        name, path = (spec.split("=", 1) if "=" in spec and not os.path.exists(spec) else (os.path.basename(spec), spec))
        try:
            with open(path, errors="replace") as fh:
                text = fh.read()
        except OSError as e:
            print(f"❌ cannot read {path}: {e}", file=sys.stderr)
            return 2
        cfg, dups = parse_properties(text)
        kind = detect_type(cfg, name) if a.type == "auto" else a.type
        if a.type == "worker" and "offset.storage.file.filename" in cfg and "group.id" not in cfg:
            kind = "worker-standalone"
        if a.type == "broker":
            kind = detect_type(cfg)
            if kind not in ("broker", "controller", "broker-controller", "broker-zk"):
                kind = "broker"
        if a.skip_unknown and a.type == "auto" and (kind == "connector" or (kind == "client" and "bootstrap.servers" not in cfg)):
            skipped.append(name)
            continue
        r = lint(cfg, kind, ctx, dups)
        r.update({"name": name, "path": path, "keys": len(cfg)})
        results.append(r)
        parsed.append((name, cfg, kind))
    if not results:
        print("❌ no worker, broker or client config found" + (f" (skipped: {', '.join(skipped)})" if skipped else ""),
              file=sys.stderr)
        return 2
    cross = cross_check(parsed)
    warnings = sum(r["warning_count"] for r in results) + sum(1 for f in cross if f["severity"] != "INFO")
    if a.json:
        print(json.dumps({"files": results, "across_workers": cross, "skipped": skipped, "warning_count": warnings,
                          "ok": warnings == 0}, indent=2))
    else:
        print_text(results, cross)
        if skipped:
            print(f"⏭️  skipped (not a Kafka worker / broker / client config): {', '.join(skipped)}")
    return 1 if warnings else 0


if __name__ == "__main__":
    sys.exit(main())
