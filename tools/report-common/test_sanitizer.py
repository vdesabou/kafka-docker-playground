"""
Regression tests of sanitizer.py (and of the speed of the known causes on long lines), plain asserts, no dependency:

    python3 -I tools/report-common/test_sanitizer.py

- LEAKS: a secret (the second value) must not be in the output of the line (the first one)
- KEPT: the text must come out unchanged (no over-redaction that would hide the evidence)
- speed: adversarial lines of 50,000 characters must be sanitized / matched in well under a second each
"""
import os
import sys
import time

# no __pycache__ next to the tools of the repository
sys.dont_write_bytecode = True
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

import fixed_bugs  # noqa: E402
import support_dates  # noqa: E402
import known_causes  # noqa: E402
from sanitizer import DataSanitizer, sanitize_stream  # noqa: E402

LEAKS = [
    # the value a config provider resolved, logged by an in-house vault provider
    ("INFO key:vault-path-orders-db,resolvedPropValue:Zx9Qa7Lm3Kp2Wd8R (com.example.vault.CustomConfigProvider:42)", "Zx9Qa7Lm3Kp2Wd8R"),
    ("resolved_property_value=Bq4Tn8Yc2Hs6Pj1V", "Bq4Tn8Yc2Hs6Pj1V"),
    ('sasl.jaas.config=org.apache.kafka.common.security.plain.PlainLoginModule required username="u" password="s3cr3tP4ss";', "s3cr3tP4ss"),
    ("basic.auth.user.info=ABCDEFGHIJKLMNOP:veryS3cretValue123", "veryS3cretValue123"),
    ("aws.secret.access.key=wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY", "wJalrXUtnFEMI"),
    ("key AKIAIOSFODNN7EXAMPLE used", "AKIAIOSFODNN7EXAMPLE"),
    ("DefaultEndpointsProtocol=https;AccountName=acct;AccountKey=Zm9vYmFyYmF6cXV4Zm9vYmFyYmF6cXV4==;EndpointSuffix=core.windows.net", "Zm9vYmFyYmF6cXV4"),
    ("GET https://acct.blob.core.windows.net/c/blob?sv=2022-11-02&ss=b&srt=co&sp=r&sig=AbCdEfGh%2BIjKl%3D 403", "AbCdEfGh"),
    ("connection.url=jdbc:oracle:thin:scott/tiger@//oracle.acme.corp:1521/ORCLPDB1", "tiger"),
    ("jdbc:oracle:thin:scott/tiger@oracle.acme.corp:1521:ORCL", "tiger"),
    ("java.net.UnknownHostException: oracle.acme.ch: Name or service not known", "oracle.acme.ch"),
    ("connection.uri=mongodb://user:p@ss@mongo.acme.corp:27017/db", "p@ss"),
    ("connection.url=jdbc:postgresql://db.acme.corp:5432/db?user=app&password=Pg5ecret", "Pg5ecret"),
    ("Authorization: Bearer eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiIxMjM0NTY3ODkwIn0.dozjgNryP4J3jVmNHl0w5N_XgL0n3I9PlFUP0THsR8U", "eyJzdWIiOiIxMjM0NTY3ODkwIn0"),
    ("ssl.keystore.password = changeit123", "changeit123"),
    ("java.net.UnknownHostException: db.acme.corp: Name or service not known", "db.acme.corp"),
    ("connecting to [2001:db8::1]:9092 and fe80::1ff:fe23:4567:890a%eth0", "2001:db8::1"),
    ("connecting to [2001:db8::1]:9092 and fe80::1ff:fe23:4567:890a%eth0", "fe80::1ff"),
    ("broker at 10.42.0.12:9092", "10.42.0.12"),
    ("connection.password=abc,def;ghi", "def;ghi"),
    ("<settings><password>XmlS3cret</password></settings>", "XmlS3cret"),
    ("connection.password\tTsvS3cret", "TsvS3cret"),
    ("salesforce.consumer.key=3MVG9SalesforceKey", "3MVG9SalesforceKey"),
    ("salesforce.consumer.secret=SfSecret123", "SfSecret123"),
    ("> Cookie: JSESSIONID=abc123def456; session=xyz", "abc123def456"),
    ("curl -s -u alice:alicepass http://connect:8083/connectors", "alicepass"),
    ("token xoxb-123456789012-abcdefghijkl leaked", "xoxb-123456789012"),
    ("key sk_live_51HabcdefghijKLMNOPQR", "sk_live_51Habc"),
    ("GITHUB_TOKEN=ghp_abcdefghijklmnopqrstuvwxyz0123456789", "ghp_abcdefghijklmnop"),
]

KEPT = [
    # a key that only starts like the resolved value of a config provider
    "INFO resolvedValueCount=3 entries",
    # an Oracle driver package named alone as a logger (nt is a TLD)
    "curl -s -X PUT http://connect:8083/admin/loggers/oracle.net.nt -d '{\"level\": \"DEBUG\"}'; log4j.logger.oracle.net.nt=DEBUG",
    "2026-11-06 10:00:00,123 ERROR [my-sink|task-0] WorkerSinkTask{id=my-sink-0} Task threw an uncaught exception",
    "org.apache.kafka.connect.errors.ConnectException: kafka.server.KafkaServer failed",
    "retry.backoff.ms = 100",
    "Kafka version: 7.6.1-ce, kafka-clients-3.6.1.1.jar",
    "jdk 11.0.20.1 and CP 7.6.0.1",
    "credentials.provider=BASIC",
    "password=[hidden]",
    "std::string and rdkafka::error::KafkaError and Vec::new",
    "at 10:00:00 the task restarted",
    "assignment.strategy = signature design",
    "<configuration><name>tasks.max</name><value>1</value></configuration>",
    "connection.password\tPASSWORD\tHIGH",
]


def check(name, ok, detail=""):
    if not ok:
        raise AssertionError(f"{name}: {detail}")


def test_leaks():
    for text, secret in LEAKS:
        out = DataSanitizer().sanitize_text(text)
        check("leak", secret not in out, f"{secret!r} kept in {out!r}")


def test_kept():
    for text in KEPT:
        out = DataSanitizer().sanitize_text(text)
        check("kept", out == text, f"{text!r} became {out!r}")


def test_value_stops_at_the_next_key():
    for text, want in [("password=x1, retries=3 then", "password=<REDACTED>, retries=3 then"),
                       ("ssl.key.password=k1,ssl.truststore.location=/etc/ts.jks", "ssl.key.password=<REDACTED>,ssl.truststore.location=/etc/ts.jks"),
                       ("connection.password=abc,def;ghi end", "connection.password=<REDACTED> end")]:
        out = DataSanitizer().sanitize_text(text)
        check("value end", out == want, f"{text!r} became {out!r}")


def test_same_placeholder_any_case_and_after_colon():
    s = DataSanitizer()
    first = s.sanitize_text("connecting to db.acme.corp:5432")
    second = s.sanitize_text("DB.ACME.CORP: timeout, db.acme.corp. Retrying")
    placeholder = first.split()[-1].split(":")[0]
    check("placeholder", placeholder.startswith("<HOST-"), first)
    check("placeholder", second.count(placeholder) == 2 and "acme" not in second.lower(), second)


def test_pem_in_context_lines():
    records = "\n".join([
        "@@PGREC@@\tERROR\tconnect.log\t1",
        "@@PGCTX@@\t    10 ▶ ssl.key=-----BEGIN PRIVATE KEY-----",
        "@@PGCTX@@\t    11   MIIEvQIBADANBgkqhkiG9w0BAQEFAASCBKcwggSjAgEAAoIBAQC7",
        # the last line of a key body is short: the 40+ characters base64 rule does not catch it on its own
        "@@PGCTX@@\t    12   xQ5mA9kLr2Tw==",
        "@@PGCTX@@\t    13   -----END PRIVATE KEY----- loaded",
        "@@PGCTX@@\t    14   next line",
    ])
    out = sanitize_stream(DataSanitizer(), records)
    check("pem", "MIIEvQIBADANBgkqhkiG9w0BAQEFAASCBKcwggSjAgEAAoIBAQC7" not in out and "xQ5mA9kLr2Tw" not in out, out)
    lines = out.split("\n")
    check("pem", len(lines) == 6 and all(l.startswith("@@PG") for l in lines), out)
    check("pem", "    11 " in lines[2] and "    12 " in lines[3] and "loaded" in lines[4] and "next line" in lines[5], out)


ADVERSARIAL = ["x " + "a" * 50000, "x " + "1" * 50000, "x " + "a." * 25000, "x " + "Zm9v" * 12500,
               "x " + "1" * 50000 + " brokers are down", "x " + "ab " * 16000]


def test_sanitizer_speed():
    # a quadratic regex takes seconds to minutes on these, a linear one milliseconds
    for line in ADVERSARIAL:
        start = time.time()
        DataSanitizer().sanitize_text(line)
        took = time.time() - start
        check("sanitizer speed", took < 1, f"{took:.1f} s on {line[:12]!r}… ({len(line)} chars)")


def test_known_causes_speed():
    import re
    patterns = [h[0] for h in known_causes.hints()] + [c["pattern"] for c in known_causes.error_patterns().values()]
    for pattern in patterns:
        regex = re.compile(pattern if pattern.startswith("(?i)") else "(?i)" + pattern)
        for line in ADVERSARIAL:
            start = time.time()
            regex.search(line)
            took = time.time() - start
            check("known cause speed", took < 0.5, f"{took:.1f} s for {pattern[:60]!r} on {line[:12]!r}…")


def test_known_causes_internal_links():
    """The private runbooks file: links by known cause title, https only, nothing without the file"""
    import json
    import tempfile
    saved = os.environ.get("PLAYGROUND_LOG_RUNBOOKS_FILE")
    try:
        with tempfile.NamedTemporaryFile("w", suffix=".json", delete=False) as f:
            json.dump({"links": {"🔐 TLS handshake failure": [{"title": "PKIX runbook", "url": "https://example.com/pkix"},
                                                             {"title": "bad", "url": "javascript:alert(1)"}]}}, f)
        os.environ["PLAYGROUND_LOG_RUNBOOKS_FILE"] = f.name
        known_causes._internal = None
        check("internal links", known_causes.internal_links("🔐 TLS handshake failure")
              == [{"title": "PKIX runbook", "url": "https://example.com/pkix"}], "the https link only")
        check("internal links", known_causes.internal_links("🔑 Authentication failure") == [], "none for another cause")
        os.environ["PLAYGROUND_LOG_RUNBOOKS_FILE"] = f.name + ".missing"
        known_causes._internal = None
        check("internal links", known_causes.internal_links("🔐 TLS handshake failure") == [], "none without the file")
        os.unlink(f.name)
    finally:
        known_causes._internal = None
        if saved is None:
            os.environ.pop("PLAYGROUND_LOG_RUNBOOKS_FILE", None)
        else:
            os.environ["PLAYGROUND_LOG_RUNBOOKS_FILE"] = saved


def test_fixed_bugs_verdict():
    """🩹 the first fixed version of the minor line decides; a line older than every fixed line is affected (upgrade to
    the first fixed version above it), a newer one has the fix"""
    fixed = ["2.13.11", "2.14.12", "2.15.1"]
    for version, expected in [("2.14.3", ("affected", "2.14.12")), ("2.14.12", ("fixed", None)), ("2.14.20", ("fixed", None)),
                              ("2.12.9", ("affected", "2.13.11")), ("2.16.0", ("fixed", None)), ("3.0.0", ("fixed", None)),
                              ("2.15.0", ("affected", "2.15.1")), ("2.15.1-SNAPSHOT", ("fixed", None)), ("latest", ("unknown", None))]:
        got = fixed_bugs.verdict(version, fixed)
        check("verdict", got == expected, f"{version}: {got} instead of {expected}")


def test_fixed_bugs_regression_verdict():
    """🩹 a regression (introduced_in): a version before the first affected version of its line, or a line older than
    every affected line, is not affected; the introduced_in of the entry is found from its fixed_in list"""
    fixed, intro = ["2.7.10", "2.8.6", "2.9.4"], ["2.7.8", "2.8.4", "2.9.2"]
    for version, expected in [("2.7.5", ("fixed", None)), ("2.7.8", ("affected", "2.7.10")), ("2.7.10", ("fixed", None)),
                              ("2.8.3", ("fixed", None)), ("2.8.5", ("affected", "2.8.6")), ("2.6.4", ("fixed", None)),
                              ("2.15.2", ("fixed", None)), ("x", ("unknown", None))]:
        got = fixed_bugs.verdict(version, fixed, intro)
        check("regression verdict", got == expected, f"{version}: {got} instead of {expected}")
    bug = next(b for b in fixed_bugs.FIXED_BUGS if b["ref"] == "CC-23454")
    check("introduced_in of the entry", fixed_bugs.verdict("2.7.5", bug["fixed_in"]) == ("fixed", None)
          and fixed_bugs.verdict("2.9.3", bug["fixed_in"]) == ("affected", "2.9.4"))
    check("not a regression: unchanged", fixed_bugs.verdict("2.7.5", list(bug["fixed_in"])) == ("affected", "2.7.10"))


def test_fixed_bugs_patterns_and_speed():
    import re
    for b in fixed_bugs.FIXED_BUGS:
        # a bug of the Connect runtime ("runtime": "cp") has no connector classes: its verdict is from the CP version
        need = {"title", "plugin", "pattern", "fixed_in", "ref", "advice"} | ({"runtime"} if b.get("runtime") else {"classes"})
        check("fields", need <= set(b) and b.get("runtime") in (None, "cp"), b.get("title"))
        check("fixed_in parse", all(fixed_bugs.parse_version(v) for v in b["fixed_in"]), b["title"])
        # one first fixed version per minor line (the verdict picks the one of the line), and the same for a regression
        for key in ("fixed_in", "introduced_in"):
            lines = [fixed_bugs.parse_version(v)[:2] for v in b.get(key) or []]
            check(f"{key} one version per line", len(lines) == len(set(lines)), b["title"])
        check("introduced_in parse", all(fixed_bugs.parse_version(v) for v in b.get("introduced_in") or []), b["title"])
        check("title, ref, advice", b["title"].startswith("🩹 ") and b["ref"].strip() and len(b["advice"]) > 20, b["title"])
        check("plugin owner/name", b.get("runtime") or re.match(r"^[\w.-]+/[\w.-]+$", b["plugin"]), b["title"])
        if b.get("classes"):
            re.compile(b["classes"])
        if b.get("runtime"):
            # cp-changelog --grep <PR> of the ⛔ line
            check("cp ref has its pull request", re.search(r"\(PR-\d+\)$", b["ref"]), b["ref"])
        regex = re.compile(b["pattern"])
        for line in ADVERSARIAL + ["java.lang.NullPointerException\n" * 3000]:
            start = time.time()
            regex.search(line)
            took = time.time() - start
            check("fixed bug speed", took < 0.5, f"{took:.1f} s for {b['title']!r} on {line[:12]!r}…")


def test_support_dates():
    """🏷️ end of support of CP (Enterprise Standard, then Platinum) and CFK, from the tables of the docs"""
    from datetime import date
    today = date(2026, 11, 7)
    cases = [(support_dates.cp_status("8.1.0", today), "supported"), (support_dates.cp_status("7.6.3", today), "standard_ended"),
             (support_dates.cp_status("7.4.1", today), "ended"), (support_dates.cp_status("7.8.0", today), "ending"),
             (support_dates.cp_status("9.0.0", today), "unknown"), (support_dates.cp_status("", today), "unknown"),
             (support_dates.cfk_status("3.1.0", today), "supported"), (support_dates.cfk_status("2.10.2", today), "ending"),
             (support_dates.cfk_status("2.9.0", today), "ended"), (support_dates.cp_status("7.6.0", date(2027, 3, 1)), "ended")]
    for st, want in cases:
        check("support state", st["state"] == want, f"{st} instead of {want}")
    check("text", "Platinum until 2027-02-09" in support_dates.cp_status("7.6.3", today)["text"])
    check("rows", all(len(v) == 4 for v in support_dates.CP_SUPPORT.values()) and all(len(v) == 2 for v in support_dates.CFK_SUPPORT.values()))


def test_support_clients_community_connectors():
    """📡 Java client and librdkafka support, 🏷️ Confluent Community (-ccs) end of support, 🛟 minimum connector versions"""
    from datetime import date
    today = date(2026, 11, 7)
    cases = [(support_dates.java_client_status("3.5.1", today), "ended"), (support_dates.java_client_status("3.8.0", today), "standard_ended"),
             (support_dates.java_client_status("4.1.0", today), "supported"), (support_dates.librdkafka_status("2.4.0", today), "standard_ended"),
             (support_dates.librdkafka_status("2.16.0", today), "supported"), (support_dates.librdkafka_status("2.2.0", today), "ended"),
             # Community: its own end of support (8.0: 2026-06-11), Enterprise 8.0 still supported
             (support_dates.cp_community_status("8.0.1", today), "ended"), (support_dates.cp_status("8.0.1", today), "supported")]
    for st, want in cases:
        check("support state", st["state"] == want, f"{st} instead of {want}")
    jdbc = "io.confluent.connect.jdbc.JdbcSinkConnector"
    check("connector below the minimum", support_dates.connector_status(jdbc, "10.7.4", "8.4.0")["state"] == "unsupported")
    check("connector at the minimum", support_dates.connector_status(jdbc, "10.9.9", "8.4.2")["state"] == "supported")
    check("Debezium 3.2.6.Final vs 3.2.6-3", support_dates.connector_status("io.debezium.connector.mysql.MySqlConnector", "3.2.6.Final", "8.4.0")["state"] == "supported")
    check("no table for the release", support_dates.connector_status(jdbc, "10.0.0", "7.4.0")["state"] == "unknown")
    check("class not in the tables", support_dates.connector_status("com.acme.MyConnector", "1.0.0", "8.4.0")["state"] == "unknown")
    check("every row of the class map in every table from 8.1",
          all(row in support_dates.CONNECTOR_MIN[cp] for row in set(support_dates.CONNECTOR_ROWS.values()) for cp in ("8.1", "8.2", "8.3", "8.4")))


def test_escaped_json_jaas_users_xml_and_key_names():
    """secrets that leaked: JSON inside a JSON log line, the users of a broker JAAS config, Hadoop / Hive XML properties,
    *.master.key / encryption.key, a query string (and what must stay: user_id, primary.key, the next key)"""
    for text, leaked, kept in [
            ('{"log":"config: {\\"connection.password\\":\\"Sup3rS3cret\\"}"}', "Sup3rS3cret", '\\"connection.password\\":'),
            ('{"log":"jaas: password=\\"my secret pass\\" done"}', "secret pass", "done"),
            ('PlainLoginModule required username="admin" password="admin-pw" user_admin="admin-pw" user_alice="alice-pw";',
             "-pw", 'username="admin"'),
            ('PlainLoginModule required username=\\"admin\\" password=\\"x1\\" user_bob=\\"bob-pw\\";', "bob-pw", "user_bob="),
            ("<name>fs.s3a.secret.key</name><value>s3-secret</value>", "s3-secret", "fs.s3a.secret.key"),
            ("<name>javax.jdo.option.ConnectionPassword</name>\n  <value>hive-pw</value>", "hive-pw", "ConnectionPassword"),
            ('<property name="password" value="prop-pw"/> next', "prop-pw", "/> next"),
            ('<entry key="password">entry-pw</entry>', "entry-pw", "</entry>"),
            ("cosmos.master.key=cosmos-k1 encryption.key=enc-k1 primary.key=id", "-k1", "primary.key=id"),
            ("client_secret=cs-1&scope=read&grant_type=client_credentials", "cs-1", "scope=read&grant_type=client_credentials"),
            ("redis://:redis-pw@cache:6379", "redis-pw", "redis://"),
            ("user_id=42 user_name=bob", "<REDACTED>", "user_id=42 user_name=bob")]:
        out = DataSanitizer().sanitize_text(text)
        check("leak", leaked not in out and kept in out, f"{text!r} became {out!r}")


def test_key_at_end_of_line_keeps_the_next_line():
    out = DataSanitizer().sanitize_text("ERROR Failed to refresh token:\n[2026-01-01 10:00:01,000] INFO next line")
    check("next line", out.endswith("\n[2026-01-01 10:00:01,000] INFO next line"), repr(out))


def test_paths_names_and_java_versions_are_kept():
    for text in ["/usr/share/java/confluentinc/kafkaconnectjdbc/lib/postgresql42",
                 "io/confluent/connect/jdbc/dialect/PostgreSqlDatabaseDialect2",
                 "connector MyVeryLongConnectorNameForOrdersTopicV2Production failed",
                 "OpenJDK 64-Bit Server VM (21.0.12.1+1-LTS mixed mode, sharing)"]:
        out = DataSanitizer().sanitize_text(text)
        check("over-redaction", out == text, f"{text!r} became {out!r}")
    for text in ["dGhpcyBpcyBhIHNlY3JldCB2YWx1ZSB0aGF0IHNob3VsZCBiZSByZWRhY3RlZA==",
                 "aB3dE5fG7hI9jK1lM3nO5pQ7rS9tU1vW3xY5zA7bC9dE", "abcdefghijklmnopqrstuvwxyz0123456789abcdefghij",
                 "3f786850e387550fdab836ed7e6dc881de23001b3f786850e387550fdab836ed"]:
        out = DataSanitizer().sanitize_text(f"value {text}")
        check("base64", out == "value <BASE64-REDACTED>", f"{text!r} became {out!r}")


def test_kerberos_principals():
    """service/host@REALM: the host with its placeholder of everywhere else, the realm with its own, not an email"""
    s = DataSanitizer()
    out = s.sanitize_text("Authenticated kafka/broker1.acme.corp@ACME.CORP to broker1.acme.corp:9092 as user@acme.com; "
                          "HTTP/mds.acme.corp@ACME.CORP, zookeeper/localhost@EXAMPLE.COM")
    check("principal", out.startswith("Authenticated kafka/<HOST-1>@<REALM-1> to <HOST-1>:9092 as <EMAIL-1>"), out)
    check("same realm", "HTTP/<HOST-2>@<REALM-1>" in out, out)
    check("host without a dot kept", "zookeeper/localhost@<REALM-2>" in out, out)


def test_workflow_secrets_and_identifiers():
    """--workflow-secrets: the secrets and the vars that identify an account or a resource, not the other vars"""
    import tempfile
    from sanitizer import workflow_secrets
    workflow = ("        env:\n"
                "          CLUSTER_CREDS: ${{ secrets.CLUSTER_CREDS}}\n"
                "          ENVIRONMENT: ${{ vars.ENVIRONMENT}}\n"
                "          GCP_CLUSTER_NAME: ${{ vars.GCP_CLUSTER_NAME}}\n"
                "          AZ_TENANT_ID: ${{ vars.AZ_TENANT_ID }}\n"
                "          AWS_STS_ROLE_ARN: ${{ vars.AWS_STS_ROLE_ARN}}\n"
                "          GCP_CLUSTER_REGION: ${{ vars.GCP_CLUSTER_REGION}}\n")
    env = {"CLUSTER_CREDS": "ABCDEFGH12345678:s3cr3tValue", "ENVIRONMENT": "env-abc123",
           "GCP_CLUSTER_NAME": "pg-someone-gcp", "AZ_TENANT_ID": "0f1e2d3c-aaaa-bbbb-cccc-123456789abc",
           "AWS_STS_ROLE_ARN": "arn:aws:iam::123456789012:role/some-role", "GCP_CLUSTER_REGION": "europe-west2"}
    saved = {k: os.environ.get(k) for k in env}
    os.environ.update(env)
    try:
        with tempfile.NamedTemporaryFile("w", suffix=".yml", delete=False) as f:
            f.write(workflow)
        secrets = workflow_secrets(f.name)
    finally:
        os.unlink(f.name)
        for k, v in saved.items():
            if v is None:
                os.environ.pop(k, None)
            else:
                os.environ[k] = v
    out = DataSanitizer(keep=("ips", "ldap-dns", "hashes"), known_secrets=secrets).sanitize_text(
        "🌐 ENVIRONMENT is set with env-abc123, forcing the cluster pg-someone-gcp to be used ! tenant "
        "0f1e2d3c-aaaa-bbbb-cccc-123456789abc role arn:aws:iam::123456789012:role/some-role region europe-west2")
    for name, value in env.items():
        if name == "GCP_CLUSTER_REGION":
            check("region kept", value in out, out)
        else:
            check(f"{name} redacted", value not in out, out)


if __name__ == "__main__":
    tests = [v for k, v in sorted(globals().items()) if k.startswith("test_") and callable(v)]
    failed = 0
    for t in tests:
        try:
            t()
            print(f"✅ {t.__name__}")
        except AssertionError as ex:
            failed += 1
            print(f"❌ {t.__name__}: {ex}")
    sys.exit(1 if failed else 0)
