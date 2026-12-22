#!/usr/bin/env python3
"""Tests of tools/effective-config/effective_config.py: python3 -I tools/effective-config/test_effective_config.py"""
import json
import os
import subprocess
import sys
import tempfile
import unittest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import effective_config as ec  # noqa: E402

HERE = os.path.dirname(os.path.abspath(__file__))


def block(ts, ctx, typ, values):
    head = f"[{ts}] INFO {('[' + ctx + '] ') if ctx else ''}{typ} values: \n"
    body = "".join(f"\t{k} = {v}\n" for k, v in values.items())
    return head + body + " (org.apache.kafka.common.config.AbstractConfig:396)\n"


WORKER = {"bootstrap.servers": "[broker:9092]", "group.id": "connect-cluster", "security.protocol": "SASL_PLAINTEXT",
          "sasl.mechanism": "PLAIN", "request.timeout.ms": "40000"}


def consumer(client_id, **extra):
    v = {"auto.offset.reset": "earliest", "bootstrap.servers": "[broker:9092]", "client.id": client_id,
         "enable.auto.commit": "false", "group.id": "connect-jdbc-sink", "max.poll.records": "500",
         "security.protocol": "PLAINTEXT", "sasl.mechanism": "GSSAPI", "request.timeout.ms": "30000",
         "key.deserializer": "class org.apache.kafka.common.serialization.ByteArrayDeserializer",
         "value.deserializer": "class org.apache.kafka.common.serialization.ByteArrayDeserializer"}
    v.update(extra)
    return v


def producer(client_id, **extra):
    v = {"acks": "-1", "bootstrap.servers": "[broker:9092]", "client.id": client_id, "enable.idempotence": "false",
         "max.in.flight.requests.per.connection": "1", "security.protocol": "PLAINTEXT", "linger.ms": "5"}
    v.update(extra)
    return v


def admin(client_id, **extra):
    v = {"bootstrap.servers": "[broker:9092]", "client.id": client_id, "security.protocol": "SASL_PLAINTEXT",
         "sasl.mechanism": "PLAIN"}
    v.update(extra)
    return v


LOG = (
    "[2026-12-22 10:00:00,000] INFO Kafka Connect worker initializing (org.apache.kafka.connect.cli.AbstractConnectCli:114)\n"
    + block("2026-12-22 10:00:01,000", None, "DistributedConfig", WORKER)
    + block("2026-12-22 10:01:00,000", "jdbc-sink|task-0", "ConsumerConfig", consumer("connector-consumer-jdbc-sink-0", **{"max.poll.records": "100"}))
    + block("2026-12-22 10:01:00,100", "jdbc-sink|task-1", "ConsumerConfig", consumer("connector-consumer-jdbc-sink-1"))
    + block("2026-12-22 10:01:00,200", "jdbc-sink|task-0", "ProducerConfig", producer("connector-dlq-producer-jdbc-sink-0"))
    + block("2026-12-22 10:01:00,300", "jdbc-sink|task-0", "AdminClientConfig", admin("connector-dlq-adminclient-jdbc-sink-0"))
    + block("2026-12-22 10:01:01,000", "jdbc-sink|task-0", "ProducerConfig", producer("license-manager"))
    # task 0 restarted with a new value
    + block("2026-12-22 10:05:00,000", "jdbc-sink|task-0", "ConsumerConfig", consumer("connector-consumer-jdbc-sink-0", **{"max.poll.records": "200"}))
    # a source whose name ends with digits, no log context
    + block("2026-12-22 10:06:00,000", None, "ProducerConfig", producer("connector-producer-pg-source-2-0"))
)


class EffectiveConfigTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.dir = tempfile.mkdtemp()
        cls.log = os.path.join(cls.dir, "connect.log")
        with open(cls.log, "w") as fh:
            fh.write(LOG)
        cls.blocks = ec.parse_blocks(cls.log, "connect")

    def test_parse(self):
        types = [b["type"] for b in self.blocks]
        self.assertEqual(types[0], "DistributedConfig")
        self.assertEqual(len(self.blocks), 8)
        self.assertEqual(self.blocks[1]["context"], ("jdbc-sink", "task-0"))
        self.assertEqual(self.blocks[1]["config"]["max.poll.records"], "100")
        self.assertEqual(self.blocks[1]["ts"], "2026-12-22 10:01:00,000")

    def test_identify(self):
        r = ec.analyze(self.blocks)
        ids = {(c["connector"], c["task"], c["client"]) for c in r["clients"]}
        self.assertIn(("jdbc-sink", "0", "consumer"), ids)
        self.assertIn(("jdbc-sink", "1", "consumer"), ids)
        self.assertIn(("jdbc-sink", "0", "dlq-producer"), ids)
        self.assertIn(("jdbc-sink", "0", "dlq-admin"), ids)
        self.assertIn(("jdbc-sink", "0", "other-producer"), ids)
        self.assertIn(("pg-source-2", "0", "producer"), ids)

    def test_latest_block_and_changes(self):
        r = ec.analyze(self.blocks, connector="jdbc-sink", client="consumer", task="0", key_patterns=["max.poll.records"])
        (c,) = r["clients"]
        self.assertEqual(c["blocks"], 2)
        self.assertEqual(c["rows"][0]["value"], "200")
        self.assertEqual(c["changes"], [{"key": "max.poll.records", "before": "100", "after": "200"}])

    def test_top_level_security_not_inherited(self):
        r = ec.analyze(self.blocks, connector="jdbc-sink")
        high = [f for f in r["findings"] if f["severity"] == "HIGH"]
        keys = {(f["client"], f["key"]) for f in high}
        self.assertIn(("consumer", "security.protocol"), keys)
        self.assertIn(("consumer", "sasl.mechanism"), keys)
        self.assertIn(("dlq-producer", "security.protocol"), keys)
        # the admin clients inherit the top-level settings
        self.assertFalse(any(f["client"] == "dlq-admin" for f in high))
        # a non security key read from a DistributedConfig block is not reported (defaults are logged too)
        self.assertFalse(any(f["key"] == "request.timeout.ms" for f in r["findings"]))

    def test_prefixed_worker_setting_silences_top_level(self):
        worker = dict(WORKER, **{"consumer.security.protocol": "PLAINTEXT", "consumer.sasl.mechanism": "GSSAPI",
                                 "producer.security.protocol": "PLAINTEXT"})
        worker = {k: v.strip("[]") for k, v in worker.items()}
        r = ec.analyze(self.blocks, connector="jdbc-sink", worker=worker)
        self.assertFalse(any(f["key"] == "security.protocol" and f["severity"] == "HIGH" for f in r["findings"]))
        rows = {x["key"]: x for c in r["clients"] if c["client"] == "consumer" and c["task"] == "1" for x in c["rows"]}
        self.assertEqual(rows["security.protocol"]["origin"], "worker consumer.security.protocol")
        self.assertNotIn("group.id", rows)  # what Connect always sets is shown with --all only
        r_all = ec.analyze(self.blocks, connector="jdbc-sink", worker=worker, show_all=True)
        rows_all = {x["key"]: x for c in r_all["clients"] if c["client"] == "consumer" and c["task"] == "1" for x in c["rows"]}
        self.assertEqual(rows_all["group.id"]["origin"], "set by Connect")
        # from a worker file, a non security top-level key is reported as INFO
        self.assertTrue(any(f["key"] == "request.timeout.ms" and f["severity"] == "INFO" for f in r["findings"]))

    def test_override_origin_and_stale(self):
        ccfg = {"jdbc-sink": {"consumer.override.max.poll.records": "200"}}
        r = ec.analyze(self.blocks, connector="jdbc-sink", client="consumer", connector_configs=ccfg)
        rows = {(c["task"], x["key"]): x for c in r["clients"] for x in c["rows"]}
        self.assertEqual(rows[("0", "max.poll.records")]["origin"], "connector consumer.override.max.poll.records")
        self.assertFalse(rows[("0", "max.poll.records")]["stale"])
        # task 1 never restarted: it still runs with 500
        self.assertTrue(rows[("1", "max.poll.records")]["stale"])
        self.assertTrue(any(f["severity"] == "MEDIUM" and f["task"] == "1" for f in r["findings"]))

    def test_connect_value_replaced(self):
        # Connect sets linger.ms? no: it sets acks=all; a worker producer.acks=1 replaces it (no worker file given)
        log = os.path.join(self.dir, "acks.log")
        with open(log, "w") as fh:
            fh.write(block("2026-12-22 11:00:00,000", "src|task-0", "ProducerConfig", producer("connector-producer-src-0", acks="1")))
        r = ec.analyze(ec.parse_blocks(log, "connect"))
        rows = {x["key"]: x for x in r["clients"][0]["rows"]}
        self.assertIn("replaced by the worker or a connector override", rows["acks"]["origin"])
        self.assertNotIn("enable.idempotence", rows)

    def test_findings_grouped_across_tasks(self):
        r = ec.analyze(self.blocks, connector="jdbc-sink", client="consumer")
        sp = [f for f in r["findings"] if f["key"] == "security.protocol"]
        self.assertEqual(len(sp), 1)
        self.assertEqual(sp[0]["tasks"], ["0", "1"])
        self.assertIn("tasks 0, 1", sp[0]["message"])

    def test_tasks_disagree(self):
        r = ec.analyze(self.blocks, connector="jdbc-sink", client="consumer")
        low = [f for f in r["findings"] if f["severity"] == "LOW"]
        self.assertEqual([f["key"] for f in low], ["max.poll.records"])

    def test_acks_all_equals_minus_one(self):
        worker = {"producer.acks": "all"}
        r = ec.analyze(self.blocks, connector="pg-source-2", worker=worker)
        self.assertFalse(any(f["key"] == "acks" for f in r["findings"]))

    def test_cli_json_and_not_found(self):
        script = os.path.join(HERE, "effective_config.py")
        out = subprocess.run([sys.executable, "-I", script, "--log", self.log, "--connector", "jdbc-sink", "--json"],
                             capture_output=True, text=True)
        self.assertEqual(out.returncode, 0, out.stderr)
        data = json.loads(out.stdout)
        self.assertTrue(data["clients"])
        out = subprocess.run([sys.executable, "-I", script, "--log", self.log, "--connector", "nope"],
                             capture_output=True, text=True)
        self.assertEqual(out.returncode, 1)
        self.assertIn("no client config block found", out.stderr)


if __name__ == "__main__":
    unittest.main()
