#!/usr/bin/env python3
"""Tests of tools/config-lint/config_lint.py: python3 -I tools/config-lint/test_config_lint.py"""
import json
import os
import subprocess
import sys
import tempfile
import unittest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import config_lint as cl  # noqa: E402

HERE = os.path.dirname(os.path.abspath(__file__))

WORKER_OK = """
bootstrap.servers=broker:9092
group.id=connect-cluster
config.storage.topic=connect-configs
offset.storage.topic=connect-offsets
status.storage.topic=connect-status
config.storage.replication.factor=3
offset.storage.replication.factor=3
status.storage.replication.factor=3
key.converter=org.apache.kafka.connect.storage.StringConverter
value.converter=io.confluent.connect.avro.AvroConverter
value.converter.schema.registry.url=http://schema-registry:8081
plugin.path=/usr/share/confluent-hub-components
"""

SASL = """security.protocol=SASL_SSL
sasl.mechanism=PLAIN
sasl.jaas.config=org.apache.kafka.common.security.plain.PlainLoginModule required \\
    username="connect" \\
    password="${file:/secrets/connect.properties:password}";
config.providers=file
config.providers.file.class=org.apache.kafka.common.config.provider.FileConfigProvider
"""

BROKER_OK = """
process.roles=broker
node.id=1
controller.quorum.bootstrap.servers=controller:9093
controller.listener.names=CONTROLLER
listeners=PLAINTEXT://0.0.0.0:9092
advertised.listeners=PLAINTEXT://broker1.example.com:9092
listener.security.protocol.map=PLAINTEXT:PLAINTEXT,CONTROLLER:PLAINTEXT
inter.broker.listener.name=PLAINTEXT
log.dirs=/var/lib/kafka/data
default.replication.factor=3
min.insync.replicas=2
"""


def run(text, kind=None, ctx=None, name="x.properties"):
    cfg, dups = cl.parse_properties(text)
    return cl.lint(cfg, kind or cl.detect_type(cfg, name), ctx or {}, dups)


def keys(result, severity=None):
    return [f["key"] for f in result["findings"] if severity is None or f["severity"] == severity]


class ParseTest(unittest.TestCase):
    def test_continuation_comments_duplicates(self):
        cfg, dups = cl.parse_properties("# c\n! c\na=1\nb : 2\nc 3\nd=x \\\n  y\na=4\n")
        self.assertEqual(cfg, {"a": "4", "b": "2", "c": "3", "d": "x y"})
        self.assertEqual(dups, {"a": [3, 8]})

    def test_detect(self):
        self.assertEqual(cl.detect_type(cl.parse_properties(WORKER_OK)[0]), "worker")
        self.assertEqual(cl.detect_type({"offset.storage.file.filename": "/tmp/o", "key.converter": "x"}), "worker-standalone")
        self.assertEqual(cl.detect_type(cl.parse_properties(BROKER_OK)[0]), "broker")
        self.assertEqual(cl.detect_type({"process.roles": "controller"}), "controller")
        self.assertEqual(cl.detect_type({"zookeeper.connect": "zk:2181", "broker.id": "1"}), "broker-zk")
        self.assertEqual(cl.detect_type({"bootstrap.servers": "b:9092", "acks": "all"}), "producer")
        self.assertEqual(cl.detect_type({"bootstrap.servers": "b:9092", "group.id": "g"}), "consumer")
        self.assertEqual(cl.detect_type({"bootstrap.servers": "b:9092", "group.id": "g"}, "producer-us.properties"), "producer")
        self.assertEqual(cl.detect_type({"connector.class": "X"}), "connector")


class WorkerTest(unittest.TestCase):
    def test_clean(self):
        r = run(WORKER_OK)
        self.assertEqual(r["warning_count"], 0, r["findings"])

    def test_top_level_security_not_inherited(self):
        r = run(WORKER_OK + SASL)
        self.assertIn("producer.security.protocol", keys(r, "HIGH"))
        self.assertIn("consumer.security.protocol", keys(r, "HIGH"))
        fix = [f["fix"] for f in r["findings"] if f["key"] == "consumer.security.protocol"][0]
        self.assertIn("consumer.sasl.jaas.config", fix)

    def test_prefixed_security_ok(self):
        prefixed = "".join(p + line + "\n" for p in ("producer.", "consumer.")
                           for line in ("security.protocol=SASL_SSL", "sasl.mechanism=PLAIN",
                                        "sasl.jaas.config=org.apache.kafka.common.security.plain.PlainLoginModule required username=\"c\" password=\"${file:/s:p}\";"))
        r = run(WORKER_OK + SASL + prefixed)
        self.assertEqual(r["warning_count"], 0, r["findings"])

    def test_prefixed_only_worker_plaintext(self):
        r = run(WORKER_OK + "producer.security.protocol=SASL_SSL\nproducer.sasl.mechanism=PLAIN\n"
                "producer.sasl.jaas.config=org.apache.kafka.common.security.plain.PlainLoginModule required;\n")
        self.assertIn("security.protocol", keys(r, "HIGH"))

    def test_required_and_same_topics(self):
        r = run("group.id=g\nconfig.storage.topic=t\noffset.storage.topic=t\nstatus.storage.topic=s\n"
                "key.converter=x\nplugin.path=/p\n", kind="worker")
        self.assertIn("value.converter", keys(r, "HIGH"))
        self.assertIn("offset.storage.topic", keys(r, "HIGH"))
        self.assertIn("bootstrap.servers", keys(r, "MEDIUM"))

    def test_replication_factor_brokers(self):
        r = run(WORKER_OK, ctx={"brokers": 1})
        self.assertEqual(keys(r, "HIGH").count("config.storage.replication.factor"), 1)
        r = run(WORKER_OK.replace("config.storage.replication.factor=3", "config.storage.replication.factor=1"))
        self.assertIn("config.storage.replication.factor", keys(r, "LOW"))
        r = run(WORKER_OK.replace("config.storage.replication.factor=3", "config.storage.replication.factor=1"),
                ctx={"brokers": 1})
        self.assertIn("config.storage.replication.factor", keys(r, "INFO"))

    def test_override_keys_and_sr(self):
        r = run(WORKER_OK.replace("value.converter.schema.registry.url=http://schema-registry:8081\n", "")
                + "consumer.override.max.poll.records=10\n")
        self.assertIn("consumer.override.max.poll.records", keys(r, "MEDIUM"))
        self.assertIn("value.converter.schema.registry.url", keys(r, "HIGH"))

    def test_provider_missing_and_eager(self):
        r = run(WORKER_OK + "connect.protocol=eager\nsasl.jaas.config=x password=\"${file:/s:p}\";\n")
        self.assertIn("sasl.jaas.config", keys(r, "HIGH"))
        self.assertIn("connect.protocol", keys(r, "LOW"))

    def test_ccloud(self):
        r = run(WORKER_OK.replace("broker:9092", "pkc-xxxxx.us-west-2.aws.confluent.cloud:9092"))
        self.assertIn("security.protocol", keys(r, "HIGH"))

    def test_cross_check(self):
        a = cl.parse_properties(WORKER_OK)[0]
        b = dict(a, **{"value.converter": "org.apache.kafka.connect.json.JsonConverter", "status.storage.topic": "other"})
        c = dict(a, **{"group.id": "another"})
        cross = cl.cross_check([("a", a, "worker"), ("b", b, "worker"), ("c", c, "worker")])
        self.assertIn(("status.storage.topic", "HIGH"), [(f["key"], f["severity"]) for f in cross])
        self.assertIn(("value.converter", "MEDIUM"), [(f["key"], f["severity"]) for f in cross])
        self.assertTrue(any("share the config topic" in f["message"] for f in cross))


class BrokerTest(unittest.TestCase):
    def test_clean(self):
        r = run(BROKER_OK)
        self.assertEqual(r["warning_count"], 0, r["findings"])

    def test_listeners(self):
        r = run(BROKER_OK.replace("PLAINTEXT://broker1.example.com:9092", "PLAINTEXT://0.0.0.0:9092,EXTERNAL://h:9094"))
        self.assertEqual(keys(r, "HIGH").count("advertised.listeners"), 2)
        r = run(BROKER_OK.replace("PLAINTEXT://broker1.example.com:9092", "PLAINTEXT://localhost:9092"))
        self.assertIn("advertised.listeners", keys(r, "MEDIUM"))
        r = run(BROKER_OK.replace("listeners=PLAINTEXT://0.0.0.0:9092", "listeners=PLAINTEXT://0.0.0.0:9092,CONTROLLER://0.0.0.0:9093"))
        self.assertIn("listeners", keys(r, "HIGH"))
        r = run(BROKER_OK.replace("listener.security.protocol.map=PLAINTEXT:PLAINTEXT,CONTROLLER:PLAINTEXT",
                                  "listener.security.protocol.map=PLAINTEXT:PLAINTEXT"))
        self.assertIn("listener.security.protocol.map", keys(r, "HIGH"))

    def test_kraft_required(self):
        r = run("process.roles=broker\nlisteners=PLAINTEXT://:9092\nlog.dirs=/d\n")
        for k in ("node.id", "controller.quorum.bootstrap.servers", "controller.listener.names"):
            self.assertIn(k, keys(r, "HIGH"))

    def test_isr_and_internal_topics(self):
        r = run(BROKER_OK.replace("min.insync.replicas=2", "min.insync.replicas=3"))
        self.assertIn("min.insync.replicas", keys(r, "MEDIUM"))
        r = run(BROKER_OK.replace("min.insync.replicas=2", "min.insync.replicas=4"))
        self.assertIn("min.insync.replicas", keys(r, "HIGH"))
        r = run(BROKER_OK, ctx={"brokers": 1})
        self.assertIn("offsets.topic.replication.factor", keys(r, "HIGH"))
        r = run(BROKER_OK + "transaction.state.log.replication.factor=1\n")
        self.assertIn("transaction.state.log.min.isr", keys(r, "HIGH"))

    def test_misc(self):
        r = run(BROKER_OK.replace("log.dirs=/var/lib/kafka/data\n", "") + "unclean.leader.election.enable=true\n"
                "authorizer.class.name=org.apache.kafka.metadata.authorizer.StandardAuthorizer\n"
                "security.inter.broker.protocol=PLAINTEXT\n")
        self.assertIn("log.dirs", keys(r, "MEDIUM"))
        self.assertIn("unclean.leader.election.enable", keys(r, "LOW"))
        self.assertIn("super.users", keys(r, "MEDIUM"))
        self.assertIn("security.inter.broker.protocol", keys(r, "HIGH"))
        r = run("zookeeper.connect=zk:2181\nbroker.id=1\nlog.dirs=/d\nlisteners=PLAINTEXT://:9092\n")
        self.assertIn("zookeeper.connect", keys(r, "INFO"))


class ClientTest(unittest.TestCase):
    def test_producer(self):
        r = run("bootstrap.servers=b:9092\nenable.idempotence=true\nacks=1\n")
        self.assertIn("acks", keys(r, "HIGH"))
        r = run("bootstrap.servers=b:9092\nacks=1\nmax.in.flight.requests.per.connection=10\n")
        self.assertIn("max.in.flight.requests.per.connection", keys(r, "HIGH"))
        self.assertIn("acks", keys(r, "MEDIUM"))
        r = run("bootstrap.servers=b:9092\nacks=all\nmax.in.flight.requests.per.connection=10\nenable.idempotence=false\n")
        self.assertNotIn("max.in.flight.requests.per.connection", keys(r))
        r = run("bootstrap.servers=b:9092\ntransactional.id=t\nacks=1\n")
        self.assertIn("transactional.id", keys(r, "HIGH"))
        r = run("bootstrap.servers=b:9092\nacks=all\ndelivery.timeout.ms=10000\n")
        self.assertIn("delivery.timeout.ms", keys(r, "HIGH"))
        r = run("bootstrap.servers=b:9092\nacks=all\nlinger.ms=10\n")
        self.assertEqual(r["warning_count"], 0)

    def test_consumer(self):
        r = run("bootstrap.servers=b:9092\ngroup.id=g\ngroup.protocol=consumer\nsession.timeout.ms=10000\n")
        self.assertIn("session.timeout.ms", keys(r, "HIGH"))
        r = run("bootstrap.servers=b:9092\ngroup.id=g\nsession.timeout.ms=10000\nheartbeat.interval.ms=10000\n")
        self.assertIn("heartbeat.interval.ms", keys(r, "MEDIUM"))
        r = run("bootstrap.servers=b:9092\ngroup.id=g\nmax.poll.interval.ms=30000\n")
        self.assertIn("max.poll.interval.ms", keys(r, "LOW"))

    def test_sasl(self):
        r = run("bootstrap.servers=b:9092\nsecurity.protocol=SASL_SSL\nsasl.mechanism=SCRAM-SHA-512\n")
        self.assertIn("sasl.jaas.config", keys(r, "HIGH"))
        r = run("bootstrap.servers=b:9092\nsecurity.protocol=SASL_SSL\n"
                "sasl.jaas.config=org.apache.kafka.common.security.plain.PlainLoginModule required username=\"u\" password=\"p\";\n")
        self.assertIn("sasl.mechanism", keys(r, "HIGH"))  # default GSSAPI
        self.assertIn("sasl.jaas.config", keys(r, "INFO"))  # clear password
        r = run("bootstrap.servers=b:9092\nsecurity.protocol=SSL\nssl.endpoint.identification.algorithm=\n")
        self.assertIn("ssl.endpoint.identification.algorithm", keys(r, "LOW"))

    def test_cli(self):
        d = tempfile.mkdtemp()
        p = os.path.join(d, "connect-distributed.properties")
        with open(p, "w") as fh:
            fh.write(WORKER_OK + SASL)
        script = os.path.join(HERE, "config_lint.py")
        out = subprocess.run([sys.executable, "-I", script, "--file", p, "--json"], capture_output=True, text=True)
        self.assertEqual(out.returncode, 1)
        data = json.loads(out.stdout)
        self.assertFalse(data["ok"])
        self.assertEqual(data["files"][0]["type"], "worker")
        ok = os.path.join(d, "ok.properties")
        with open(ok, "w") as fh:
            fh.write(WORKER_OK)
        out = subprocess.run([sys.executable, "-I", script, "--file", ok], capture_output=True, text=True)
        self.assertEqual(out.returncode, 0, out.stdout)


if __name__ == "__main__":
    unittest.main()
