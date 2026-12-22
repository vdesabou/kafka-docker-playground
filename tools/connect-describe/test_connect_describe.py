#!/usr/bin/env python3
"""Tests of connect_describe.py: python3 -I -m unittest discover -s tools/connect-describe"""
import contextlib
import io
import json
import os
import sys
import tempfile
import unittest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import connect_describe  # noqa: E402

NOW = 1_797_948_000_000  # 2026-12-22 15:20:00 UTC


def ts(seconds_before):
    import time
    return time.strftime("[%Y-%m-%d %H:%M:%S,000]", time.gmtime(NOW / 1000 - seconds_before))


def joined(gen, leader_url, connectors="", tasks="", rc="", rt="", delay=0, proto=2, error=0, before=60):
    return (f"{ts(before)} INFO [Worker clientId=connect-1, groupId=connect-cluster] Joined group at generation {gen} "
            f"with protocol version {proto} and got assignment: Assignment{{error={error}, leader='connect-1-abc', "
            f"leaderUrl='{leader_url}', offset=12, connectorIds=[{connectors}], taskIds=[{tasks}], "
            f"revokedConnectorIds=[{rc}], revokedTaskIds=[{rt}], delay={delay}}} with rebalance delay: {delay} "
            f"(org.apache.kafka.connect.runtime.distributed.DistributedHerder:2629)")


PROPS = """group.id=connect-cluster
config.storage.topic=connect-configs
offset.storage.topic=connect-offsets
status.storage.topic=connect-status
rest.advertised.host.name={host}
listeners=http://0.0.0.0:8083
key.converter=org.apache.kafka.connect.storage.StringConverter
value.converter=io.confluent.connect.avro.AvroConverter
"""

TOPICS = """Topic: connect-configs\tTopicId: a\tPartitionCount: 1\tReplicationFactor: 3\tConfigs: cleanup.policy=compact
Topic: connect-offsets\tTopicId: b\tPartitionCount: 25\tReplicationFactor: 3\tConfigs: cleanup.policy=compact
Topic: connect-status\tTopicId: c\tPartitionCount: 5\tReplicationFactor: 3\tConfigs: cleanup.policy=compact
"""


def rec(offset, key, value, seconds_before=0):
    v = "null" if value is None else json.dumps(value)
    return f"CreateTime:{NOW - seconds_before * 1000}|Partition:0|Offset:{offset}|{key}|{v}"


class Base(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.d = self.tmp.name

    def tearDown(self):
        self.tmp.cleanup()

    def worker(self, name, log_lines, props=None):
        os.makedirs(os.path.join(self.d, "workers", name), exist_ok=True)
        with open(os.path.join(self.d, "workers", name, "properties"), "w") as fh:
            fh.write(props if props is not None else PROPS.format(host=name))
        with open(os.path.join(self.d, "workers", name, "log"), "w") as fh:
            fh.write("\n".join(log_lines) + "\n")

    def write(self, name, text):
        with open(os.path.join(self.d, name), "w") as fh:
            fh.write(text)

    def describe(self):
        buf = io.StringIO()
        with contextlib.redirect_stdout(buf):
            ret = connect_describe.main(["describe", "--dir", self.d, "--now", str(NOW), "--json"])
        return ret, json.loads(buf.getvalue())

    def describe_text(self):
        buf = io.StringIO()
        with contextlib.redirect_stdout(buf):
            ret = connect_describe.main(["describe", "--dir", self.d, "--now", str(NOW)])
        return ret, buf.getvalue()

    def checks(self, out, status):
        return [f["check"] for f in out["findings"] if f["status"] == status]

    def stable(self):
        start = f"{ts(600)} INFO Kafka Connect worker initializing ..."
        self.worker("connect", [start, f"{ts(120)} INFO Rebalance started",
                                joined(7, "http://connect:8083/", "sink", "sink-0", before=100)])
        self.worker("connect2", [start, f"{ts(120)} INFO Rebalance started",
                                 joined(7, "http://connect:8083/", "", "sink-1", before=100)])
        self.write("topics.txt", TOPICS)
        self.write("brokers", "3\n")
        self.write("rest.json", json.dumps({"sink": {"status": {"tasks": [{"id": 0}, {"id": 1}]}}}))


class TestDescribe(Base):
    def test_stable_group(self):
        self.stable()
        ret, out = self.describe()
        self.assertEqual(ret, 0)
        self.assertEqual(out["leader_url"], "http://connect:8083/")
        self.assertEqual(out["generations"], [7])
        self.assertEqual([f for f in out["findings"] if f["status"] in ("fail", "warn")], [])
        ret, text = self.describe_text()
        self.assertIn("👑 leader", text)
        self.assertIn("sessioned (v2)", text)

    def test_counts_only_since_last_start(self):
        self.stable()
        lines = [f"{ts(900)} INFO Rebalance started", f"{ts(800)} INFO Rebalance started",
                 f"{ts(600)} INFO Kafka Connect worker initializing ...", f"{ts(120)} INFO Rebalance started",
                 joined(7, "http://connect:8083/", "sink", "sink-0", before=100)]
        self.worker("connect", lines)
        _, out = self.describe()
        self.assertEqual(out["workers"][0]["rebalances"], 1)

    def test_rebalance_in_progress_and_generations(self):
        self.stable()
        self.worker("connect2", [joined(6, "http://connect:8083/", "", "sink-1", before=300),
                                 f"{ts(30)} INFO Rebalance started"])
        _, out = self.describe()
        warns = self.checks(out, "warn")
        self.assertEqual(warns.count("group"), 2)

    def test_scheduled_rebalance_and_unassigned(self):
        self.stable()
        self.worker("connect", [joined(8, "http://connect:8083/", "sink", "sink-0", delay=300000, before=60)])
        os.remove(os.path.join(self.d, "workers", "connect2", "log"))
        import shutil
        shutil.rmtree(os.path.join(self.d, "workers", "connect2"))
        _, out = self.describe()
        infos = [f for f in out["findings"] if f["status"] == "info"]
        sched = [f for f in infos if f["check"] == "scheduled rebalance"]
        self.assertTrue(sched and "240s" in sched[0]["detail"])
        self.assertIn("assignment", [f["check"] for f in infos])

    def test_cluster_mismatch_and_converters(self):
        self.stable()
        self.worker("connect2", [joined(7, "http://connect:8083/", before=100)],
                    props=PROPS.format(host="connect2").replace("group.id=connect-cluster", "group.id=other")
                    .replace("AvroConverter", "JsonConverter"))
        ret, out = self.describe()
        self.assertEqual(ret, 1)
        self.assertIn("cluster", self.checks(out, "fail"))
        self.assertIn("worker configs", self.checks(out, "warn"))

    def test_health(self):
        self.stable()
        self.write("health.json", json.dumps([{"worker": "connect", "http_code": 200, "healthy": True},
                                              {"worker": "connect2", "http_code": 500, "healthy": False}]))
        ret, out = self.describe()
        self.assertEqual(ret, 1)
        self.assertIn("health", self.checks(out, "fail"))
        _, text = self.describe_text()
        self.assertIn("health", text.splitlines()[3])

    def test_internal_topics(self):
        self.stable()
        self.write("topics.txt", TOPICS.replace("PartitionCount: 1\tReplicationFactor: 3\tConfigs: cleanup.policy="
                                                "compact", "PartitionCount: 3\tReplicationFactor: 1\tConfigs: "
                                                           "cleanup.policy=delete"))
        ret, out = self.describe()
        self.assertEqual(ret, 1)
        fails = [f["detail"] for f in out["findings"] if f["status"] == "fail"]
        self.assertTrue(any("not compact" in f for f in fails))
        self.assertTrue(any("3 partitions" in f for f in fails))
        self.assertIn("internal topics", self.checks(out, "warn"))

    def test_never_joined_and_coordinator(self):
        self.stable()
        self.worker("connect2", [f"{ts(50)} INFO Kafka Connect worker initializing ...",
                                 f"{ts(40)} INFO Broker coordinator was unreachable for 3000ms. Revoking previous "
                                 f"assignment"])
        ret, out = self.describe()
        self.assertEqual(ret, 1)
        self.assertIn("group", self.checks(out, "fail"))
        self.assertIn("coordinator", self.checks(out, "warn"))

    def test_eager_assignment_format_and_session_key(self):
        self.stable()
        line = (f"{ts(100)} INFO Joined group at generation 3 with protocol version 0 and got assignment: "
                f"Assignment{{error=0, leader='connect-1-x', leaderUrl='http://connect:8083/', offset=4, "
                f"connectorIds=[sink], taskIds=[sink-0, sink-1]}} with rebalance delay: 0")
        self.worker("connect", [line])
        self.worker("connect2", [line.replace("connectorIds=[sink], taskIds=[sink-0, sink-1]",
                                              "connectorIds=[], taskIds=[]")])
        self.write("config.records", rec(0, "session-key", {"key": "c2VjcmV0", "algorithm": "HmacSHA256",
                                                            "creation-timestamp": NOW - 7200 * 1000}))
        _, out = self.describe()
        self.assertEqual(out["workers"][0]["last_join"]["tasks"], ["sink-0", "sink-1"])
        self.assertEqual(out["session_key"]["algorithm"], "HmacSHA256")
        self.assertNotIn("c2VjcmV0", json.dumps(out))
        # eager protocol: no session key check
        self.assertNotIn("session key", self.checks(out, "warn"))


class TestConfigTopic(Base):
    def run_ct(self, lines, *extra):
        path = os.path.join(self.d, "records")
        with open(path, "w") as fh:
            fh.write("\n".join(lines) + "\n")
        buf = io.StringIO()
        with contextlib.redirect_stdout(buf):
            ret = connect_describe.main(["config-topic", "--records", path, "--now", str(NOW), "--json", *extra])
        return ret, json.loads(buf.getvalue())

    def test_lifecycle_and_masking(self):
        cfg = {"connector.class": "FileStreamSink", "tasks.max": "1", "file": "/tmp/a", "connection.password": "pw"}
        cfg2 = dict(cfg, **{"tasks.max": "2", "connection.password": "pw2"})
        lines = [rec(0, "session-key", {"key": "s", "algorithm": "HmacSHA256", "creation-timestamp": NOW}),
                 rec(1, "connector-sink", {"properties": cfg}, 600),
                 rec(2, "task-sink-0", {"properties": cfg}, 590),
                 rec(3, "commit-sink", {"tasks": 1}, 590),
                 rec(4, "connector-sink", {"properties": cfg2}, 500),
                 rec(5, "target-state-sink", {"state": "PAUSED", "state.v2": "STOPPED"}, 400),
                 rec(6, "connector-sink", None, 300),
                 rec(7, "target-state-sink", None, 300),
                 rec(8, "connector-sink", {"properties": cfg}, 200),
                 rec(9, "logger-cluster-org.apache.kafka.connect", {"level": "DEBUG"}, 100)]
        _, out = self.run_ct(lines)
        texts = [e["text"] for e in out["events"]]
        self.assertIn("changed: connection.password ******** → ********, tasks.max 1 → 2", texts)
        self.assertIn("target state STOPPED", texts)
        self.assertIn("deleted (tombstone)", texts)
        self.assertTrue(any(t.startswith("created again after the delete at offset 6") for t in texts))
        self.assertNotIn("pw2", json.dumps(out))
        self.assertEqual([a["status"] for a in out["anomalies"]], ["info"])
        self.assertIn("org.apache.kafka.connect → DEBUG", texts)

    def test_uncommitted_task_configs(self):
        cfg = {"connector.class": "X"}
        lines = [rec(0, "connector-src", {"properties": cfg}), rec(1, "task-src-0", {"properties": cfg}),
                 rec(2, "commit-src", {"tasks": 1}), rec(3, "task-src-0", {"properties": cfg}),
                 rec(4, "task-src-1", {"properties": cfg})]
        _, out = self.run_ct(lines)
        warn = [a for a in out["anomalies"] if a["status"] == "warn"]
        self.assertEqual(len(warn), 1)
        self.assertIn("3, 4", warn[0]["detail"])

    def test_connector_filter_and_text(self):
        lines = [rec(0, "connector-a", {"properties": {"connector.class": "A"}}),
                 rec(1, "connector-b", {"properties": {"connector.class": "B"}})]
        _, out = self.run_ct(lines, "--connector", "b")
        self.assertEqual([e["connector"] for e in out["events"]], ["b"])
        path = os.path.join(self.d, "records")
        buf = io.StringIO()
        with contextlib.redirect_stdout(buf):
            connect_describe.main(["config-topic", "--records", path, "--now", str(NOW), "--limit", "1"])
        self.assertIn("last 1 of 2", buf.getvalue())


if __name__ == "__main__":
    unittest.main()
