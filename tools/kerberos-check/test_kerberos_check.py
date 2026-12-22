#!/usr/bin/env python3
"""Tests of tools/kerberos-check/kerberos_check.py: python3 -I tools/kerberos-check/test_kerberos_check.py"""
import io
import json
import os
import sys
import tempfile
import unittest
from contextlib import redirect_stdout

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import kerberos_check as kc  # noqa: E402

CONNECT_PROPS = """bootstrap.servers=broker.kerberos-demo.local:9092
security.protocol=SASL_PLAINTEXT
sasl.mechanism=GSSAPI
sasl.kerberos.service.name=kafka
sasl.jaas.config=com.sun.security.auth.module.Krb5LoginModule required useKeyTab=true storeKey=true keyTab="/var/lib/secret/kafka-connect.key" principal="connect@TEST.CONFLUENT.IO";
producer.sasl.jaas.config=com.sun.security.auth.module.Krb5LoginModule required useKeyTab=true storeKey=true keyTab="/var/lib/secret/kafka-connect.key" principal="connect@TEST.CONFLUENT.IO";
consumer.sasl.jaas.config=com.sun.security.auth.module.Krb5LoginModule required useKeyTab=true storeKey=true keyTab="/var/lib/secret/kafka-connect.key" principal="connect@TEST.CONFLUENT.IO";
"""

BROKER_PROPS = """listeners=SASL_PLAINTEXT://:9092,CONTROLLER://:9093
advertised.listeners=SASL_PLAINTEXT://broker.kerberos-demo.local:9092
sasl.kerberos.service.name=kafka
"""

BROKER2_PROPS = """listener.security.protocol.map=INTERNAL:SASL_PLAINTEXT,HOST:PLAINTEXT
advertised.listeners=INTERNAL://broker2.kerberos-demo.local:9092,HOST://localhost:29092
"""

JAAS = """/*
* The service principal
*/
KafkaServer {
    com.sun.security.auth.module.Krb5LoginModule required
    useKeyTab=true
    storeKey=true
    keyTab="/var/lib/secret/broker.key"
    principal="kafka/broker.kerberos-demo.local@TEST.CONFLUENT.IO";
};

Client {
    com.sun.security.auth.module.Krb5LoginModule required
    useKeyTab=true
    keyTab="/var/lib/secret/zookeeper-client.key"
    principal="zkclient@TEST.CONFLUENT.IO";
};
"""


def make_dir(files):
    d = tempfile.mkdtemp()
    for name, content in files.items():
        path = os.path.join(d, name)
        os.makedirs(os.path.dirname(path), exist_ok=True)
        with open(path, "w") as fh:
            fh.write(content)
    return d


def run_plan(d, *extra):
    out = io.StringIO()
    with redirect_stdout(out):
        kc.main(["plan", "--dir", d, *extra])
    return json.loads(out.getvalue())


class PlanTest(unittest.TestCase):
    def test_connect(self):
        d = make_dir({"properties": CONNECT_PROPS, "env": "PATH=/usr/bin\n", "cmdline": "java -Xmx1g ...\n",
                      "brokers/broker.properties": BROKER_PROPS, "brokers/broker2.properties": BROKER2_PROPS})
        p = run_plan(d)
        self.assertEqual(len(p["entries"]), 1)
        e = p["entries"][0]
        self.assertEqual(e["principal"], "connect@TEST.CONFLUENT.IO")
        self.assertEqual(e["keytab"], "/var/lib/secret/kafka-connect.key")
        self.assertEqual(e["scopes"], ["consumer", "producer", "top level"])
        self.assertEqual(p["service"], "kafka")
        self.assertEqual(p["krb5_conf"], "/etc/krb5.conf")
        # bootstrap.servers, then the SASL advertised hosts of the local brokers (not localhost of the HOST listener)
        self.assertEqual(p["hosts"], ["broker.kerberos-demo.local", "broker2.kerberos-demo.local"])
        self.assertEqual(p["findings"], [])

    def test_broker_jaas_file_and_krb5_flag(self):
        d = make_dir({"properties": BROKER_PROPS, "jaas": JAAS,
                      "env": "KAFKA_OPTS=-Djava.security.auth.login.config=/etc/kafka/broker.sasl.jaas.config "
                             "-Djava.security.krb5.conf=/etc/kafka/krb5.conf\n"})
        p = run_plan(d)
        self.assertEqual(p["krb5_conf"], "/etc/kafka/krb5.conf")
        self.assertEqual([e["scopes"] for e in p["entries"]], [["JAAS file KafkaServer"]])
        self.assertEqual(p["entries"][0]["principal"], "kafka/broker.kerberos-demo.local@TEST.CONFLUENT.IO")
        self.assertEqual(p["hosts"], ["broker.kerberos-demo.local"])

    def test_overrides(self):
        d = make_dir({"properties": CONNECT_PROPS})
        p = run_plan(d, "--principal", "other@TEST.CONFLUENT.IO", "--keytab", "/k", "--bootstrap-server",
                     "b1:9092,b2:9092", "--service-name", "kafka2")
        self.assertEqual(p["entries"][0]["principal"], "other@TEST.CONFLUENT.IO")
        self.assertEqual(p["entries"][0]["keytab"], "/k")
        self.assertEqual(p["hosts"], ["b1", "b2"])
        self.assertEqual(p["service"], "kafka2")

    def test_findings(self):
        d = make_dir({"properties": "sasl.jaas.config=org.apache.kafka.common.security.plain.PlainLoginModule required;\n"})
        p = run_plan(d)
        self.assertEqual(p["findings"][0]["check"], "JAAS")
        self.assertIn("not a Kerberos client", p["findings"][0]["detail"])
        d = make_dir({"properties": CONNECT_PROPS.replace("sasl.kerberos.service.name=kafka\n", "")
                     .replace("useKeyTab=true ", "")})
        p = run_plan(d)
        checks = {(f["check"], f["status"]) for f in p["findings"]}
        self.assertIn(("service name", "fail"), checks)
        self.assertIn(("JAAS", "warn"), checks)
        d = make_dir({})
        p = run_plan(d)
        self.assertIn("no sasl.jaas.config", p["findings"][0]["detail"])


class RenderTest(unittest.TestCase):
    def test_render(self):
        d = make_dir({"properties": CONNECT_PROPS})
        p = run_plan(d)
        plan = os.path.join(d, "plan.json")
        with open(plan, "w") as fh:
            json.dump(p, fh)
        res = os.path.join(d, "results.txt")
        with open(res, "w") as fh:
            fh.write("noise\nRESULT|global|ok|clock|connect is 0s away from the kdc container|\n"
                     "RESULT|0|ok|kinit|got a ticket|\n"
                     "RESULT|0|fail|service ticket broker|kafka/broker@R: Server not found in Kerberos database|create it\n")
        out = io.StringIO()
        with redirect_stdout(out):
            rc = kc.main(["render", "--plan", plan, "--results", res])
        self.assertEqual(rc, 1)
        text = out.getvalue()
        self.assertIn("👤 connect@TEST.CONFLUENT.IO", text)
        self.assertIn("❌ service ticket broker", text)
        self.assertIn("👉 create it", text)
        self.assertIn("first failure: service ticket broker", text)
        out = io.StringIO()
        with redirect_stdout(out):
            rc = kc.main(["render", "--plan", plan, "--results", res, "--json"])
        data = json.loads(out.getvalue())
        self.assertEqual(data["failures"], 1)
        self.assertFalse(data["ok"])


if __name__ == "__main__":
    unittest.main()
