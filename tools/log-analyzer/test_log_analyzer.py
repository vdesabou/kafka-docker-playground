"""
Regression tests of the helpers of playground analyze logs (exports of log events, overview, progress), plain asserts,
no dependency:

    python3 -I tools/log-analyzer/test_log_analyzer.py
"""
import base64
import csv
import io
import json
import os
import re
import sys
import tempfile

sys.dont_write_bytecode = True
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

import bundle_triage  # noqa: E402
import rest_dumps  # noqa: E402
import json_log_export as jle  # noqa: E402
import log_overview  # noqa: E402
import log_report  # noqa: E402
import ocr  # noqa: E402
import progress  # noqa: E402

# 📚 the knowledge-base articles are private (reproduction-models): the tests never read them. Synthetic curated links
# with the same rules (variant patterns, fallback, Confluent Cloud flags) as the real ones the tests rely on, and an
# empty error-text index (a test installs its own)
SYNTHETIC_KB_LINKS = {
    "🔑 Authentication failure": [
        {"kb": "https://kb.example/sasl-librdkafka", "kb_title": "synthetic: SASL authentication error", "pattern": r"SASL authentication error"},
        {"kb": "https://kb.example/ora-01017", "kb_title": "synthetic: ORA-01017", "pattern": r"ORA-01017"},
        {"kb": "https://kb.example/sr-api-key", "kb_title": "synthetic: Schema Registry API key",
         "pattern": r"^(?![\s\S]*security\.auth\.client\.rest)[\s\S]*Unauthorized; error code:? ?401"},
        {"kb": "https://kb.example/ccloud-auth", "kb_title": "synthetic: Confluent Cloud connector authentication", "fallback": True, "ccloud": "records"}],
    "🚫 Authorization failure": [
        {"kb": "https://kb.example/ccloud-topic-acl", "kb_title": "synthetic: topic authorization on Confluent Cloud",
         "pattern": r"TopicAuthorizationException|TOPIC_AUTHORIZATION_FAILED|Not authorized to access topics"},
        {"kb": "https://kb.example/ccloud-connect-acls", "kb_title": "synthetic: ACLs of a Connect cluster on Confluent Cloud", "fallback": True, "ccloud": True}],
    "🌐 Host name not resolved (DNS)": [
        {"kb": "https://kb.example/dns-bootstrap", "kb_title": "synthetic: No resolvable bootstrap urls", "pattern": r"No resolvable bootstrap urls"}],
    "📜 License error": [{"kb": "https://kb.example/license", "kb_title": "synthetic: Invalid License"}],
}
log_report.known_causes._kb_links = SYNTHETIC_KB_LINKS
log_report.known_causes._kb_index = []


def check(name, ok, detail=""):
    if not ok:
        raise AssertionError(f"{name}: {detail}")


def lines(event):
    return "\n".join(jle.to_lines(event)[1])


def test_numeric_levels():
    out = lines({"time": 1793896102923, "level": 50, "msg": "db exploded"})
    check("pino 50", " ERROR db exploded" in out, out)
    out = lines({"timestamp": "2026-11-06T10:00:00Z", "level": 3, "short_message": "x", "message": "gelf error"})
    check("syslog 3", " ERROR gelf error" in out, out)
    check("pino 30", " INFO " in lines({"time": 1, "level": "30", "msg": "m"}))



def test_gcp_json_lines_with_bom():
    """GCP structured logging ({"severity", "textPayload", "sourceLocation"}) of a Connect worker saved on Windows (UTF-8
    BOM): converted to log lines, the connector context and the logger kept, no JSON tail in the connector names"""
    event = ('{"severity":"INFO","timestamp":"2026-11-23T06:21:42.000Z","textPayload":"[my-sink|task-0] Kafka version: 8.2.0-ce\\n",'
             '"sourceLocation":{"file":"AppInfoParser.java","line":"145","function":"org.apache.kafka.common.utils.AppInfoParser"},'
             '"thread":"task-thread-my-sink-0"}')
    with tempfile.TemporaryDirectory() as d:
        src, dst = os.path.join(d, "connect-worker.log"), os.path.join(d, "out.log")
        with open(src, "wb") as fh:
            fh.write(b"\xef\xbb\xbf" + event.encode() + b"\n" + event.encode() + b"\n")
        sys.argv = ["x", src, dst]
        with open(os.devnull, "w") as null:
            old, sys.stdout = sys.stdout, null
            try:
                rc = jle.main()
            finally:
                sys.stdout = old
        text = open(dst).read()
    expected = "[2026-11-23T06:21:42.000Z] INFO [my-sink|task-0] Kafka version: 8.2.0-ce (org.apache.kafka.common.utils.AppInfoParser)"
    check("gcp + BOM", rc == 0 and text.splitlines() == [expected, expected], text)

def test_level_word_in_message_keeps_level_and_stack():
    out = lines({"@timestamp": "2026-11-06T10:00:00.000Z", "level": "ERROR", "logger_name": "c.e.Task",
                 "message": "Task failed: WARN threshold reached", "stack_trace": "java.lang.IllegalStateException: x\n\tat a.b(C.java:1)"})
    check("level kept", "ERROR Task failed: WARN threshold reached (c.e.Task)" in out, out)
    check("stack kept", "java.lang.IllegalStateException: x" in out, out)


def test_stack_without_level():
    out = lines({"timestamp": "2026-11-06T10:00:00Z", "message": "boom", "stack_trace": "java.lang.X: y\n\tat a.b(C.java:1)"})
    check("stack without level", "java.lang.X: y" in out, out)


def test_epoch_float_string():
    out = lines({"@timestamp": "1697310809.5", "message": "m"})
    check("epoch float", out.startswith("[2023-10-14T19:13:29.500Z]"), out)


def test_root_cause_ignores_offsets_and_table_lists():
    # Oracle CDC: one table list per task and the offsets in the message, still one root cause (526 before, one per task)
    def rec(line, msg, ts):
        return {"message": f"[{ts},707] WARN [cdc-A|task-{line}] {msg} (io.confluent.connect.oracle.cdc.OracleCdcSourceTask:683)",
                "root_cause": "", "root_cause_message": "", "level": "WARN", "count": 1, "connector": "cdc-A",
                "timestamps": [ts.replace(" ", "T")], "first_ts": ts.replace(" ", "T"), "first_line": line, "index": line}
    tables = "|".join(f"F_TABLE_NUMBER_{n}_WITH_A_LONG_NAME" for n in range(8))
    files = [{"label": "connect.log", "records": [
        rec(1, f"Failed to commit consumer offset {{}} for tables 0=DB1.T24({tables}). Attempt 1 of 50", "2026-10-13 22:47:39"),
        rec(2, "Failed to commit consumer offset {0=36227957} for tables 0=DB2.T24(FLXP_SEC_TRADE|FLYU_EFG). Attempt 2 of 50",
            "2026-10-13 22:48:58"),
        rec(3, "Task threw an uncaught and unrecoverable exception", "2026-10-13 22:49:00")]}]
    produce = ("Got error produce response with correlation id {} on topic-partition _confluent-monitoring-{}, retrying "
               "(2147483646 attempts left). Error: NETWORK_EXCEPTION. Error Message: Disconnected from node 2")
    files[0]["records"] += [rec(4, produce.format(4755, 3), "2026-10-13 22:50:00"), rec(5, produce.format(102568, 10), "2026-10-13 22:51:00")]
    causes = log_report.root_causes(files)
    check("one cause for the commit warnings, one for the produce errors", len(causes) == 3, [c["label"] for c in causes])
    check("occurrences merged", causes[0]["occurrences"] == 2 and causes[0]["label"].startswith("Failed to commit consumer offset {}"),
          causes[0])


def test_splunk_time_reversed():
    with tempfile.TemporaryDirectory() as d:
        src, dst = os.path.join(d, "splunk.csv"), os.path.join(d, "out.log")
        with open(src, "w", newline="") as fh:
            w = csv.writer(fh)
            w.writerow(["_time", "_raw"])
            w.writerow(["2026-11-06T10:00:02.000Z", "second"])
            w.writerow(["2026-11-06T10:00:01.000Z", "first"])
        sys.argv = ["x", src, dst]
        with open(os.devnull, "w") as null:
            old, sys.stdout = sys.stdout, null
            try:
                rc = jle.main()
            finally:
                sys.stdout = old
        text = open(dst).read()
        check("splunk", rc == 0 and text.index("first") < text.index("second"), text)


def test_splunk_json_export_of_a_json_layout():
    """a Splunk JSON export (Export > JSON): one {"preview": false, "result": {...}} per line, newest first, the _raw a
    log4j2 JsonLayout line with a day first timestamp and the MDC context of Connect in its own "connector" field"""
    def event(ts, splunk_time, msg, extracted=True, last=False):
        raw = {"connector": "[sink-a|task-0] ", "level": "ERROR", "loggerName": "org.apache.kafka.connect.runtime.WorkerTask",
               "message": msg, "thread": "task-thread-sink-a-0", "timestamp": ts}
        result = {"_raw": json.dumps(raw), "_time": splunk_time, "host": "worker-1", "sourcetype": "connect"}
        if extracted:
            result.update(raw)
        out = {"preview": False, "result": result}
        if last:
            out["lastrow"] = True
        return json.dumps(out)
    cause = ("WorkerSinkTask{id=sink-a-0} Task threw an uncaught and unrecoverable exception. Task is being killed and will "
             "not recover until manually restarted:\norg.apache.kafka.connect.errors.ConnectException: Tolerance exceeded in error "
             "handler\n\tat org.apache.kafka.connect.runtime.errors.RetryWithToleranceOperator.execute(RetryWithToleranceOperator.java:189)"
             "\nCaused by: org.apache.kafka.connect.errors.DataException: Invalid value: null used for required field: \"field1\", "
             "schema type: STRING\n\tat org.apache.kafka.connect.data.Struct.put(Struct.java:216)\n")
    with tempfile.TemporaryDirectory() as d:
        src, dst = os.path.join(d, "splunk.json"), os.path.join(d, "out.log")
        with open(src, "w") as fh:
            fh.write(event("19-11-2026T09:25:56.517Z", "2026-11-19T06:25:56.517-0300", cause) + "\n")
            # the last row: the fields not extracted by Splunk, read from the JSON of _raw
            fh.write(event("19-11-2026T09:05:34.269Z", "2026-11-19T06:05:34.269-0300", "first failure", extracted=False, last=True) + "\n")
        sys.argv = ["x", src, dst]
        with open(os.devnull, "w") as null:
            old, sys.stdout = sys.stdout, null
            try:
                rc = jle.main()
            finally:
                sys.stdout = old
        text = open(dst).read() if rc == 0 else ""
    check("converted", rc == 0, rc)
    check("ISO time, level and MDC context", text.startswith("[2026-11-19T09:05:34.269Z] ERROR [sink-a|task-0] first failure"), text[:200])
    check("oldest first", text.index("first failure") < text.index("Tolerance exceeded"), text)
    check("cause chain kept", "\nCaused by: org.apache.kafka.connect.errors.DataException: Invalid value: null used for required field" in text, text)
    check("no JSON left", '"preview"' not in text and '"_raw"' not in text, text)


def test_splunk_csv_long_row_single_quotes():
    # a Splunk export with sourcetype / source columns whose first row is longer than the sniffer sample and full of
    # single quotes (Schema Registry "Authorizing actions" lines): the sniffer guesses ' as the quote character
    action = ("Action(scope='Scope(path='[]', clusters='{kafka-cluster=abc, schema-registry-cluster=sr-1}')', "
              "resourcePattern='Subject:LITERAL:orders-value', operation='ReadCompatibility', "
              "resourceReferenceCount='1', logIfAllowed='true', logIfDenied='true')")
    with tempfile.TemporaryDirectory() as d:
        src = os.path.join(d, "sr.csv")
        with open(src, "w", newline="") as fh:
            w = csv.writer(fh, quoting=csv.QUOTE_ALL)  # Splunk quotes every field of the rows, not the header
            fh.write('"_time",host,sourcetype,source,"_raw"\r\n')
            w.writerow(["2026-11-06T10:00:02.000+0000", "sr-1", "sr_logs", "/var/log/schema-registry.log",
                        "[2026-11-06 10:00:02,000] INFO Authorizing actions [" + ", ".join([action] * 600)
                        + "] (io.confluent.kafka.schemaregistry.security.authorizer.rbac.RbacAuthorizer)"])
            w.writerow(["2026-11-06T10:00:01.000+0000", "sr-1", "sr_logs", "/var/log/schema-registry.log",
                        '[2026-11-06 10:00:01,000] INFO 10.0.0.1 - user-1 [06/Nov/2026:10:00:01 +0000] '
                        '"POST /subjects/orders-value/versions HTTP/1.1" 200 8 "-" "Java/17" 12 (io.confluent.rest-utils.requests)'])
        events = jle.load_csv(src)
        check("splunk csv with a long first row", events is not None and len(events) == 2
              and any("POST /subjects/orders-value/versions" in e.get("_raw", "") for e in events),
              events and [list(e) for e in events])


def test_export_without_level_marks_stack_traces_as_errors():
    """an export whose events have no level field (a Discover CSV of @timestamp + message, the usual way a Connect log
    is exported): a record carrying a Java stack trace becomes an ERROR, so the digest keeps it; a record without one
    stays level-less, and the word "Error" alone never makes a level"""
    out = lines({"@timestamp": "2026-12-15T09:54:48.032Z",
                 "message": "[conn-1|task-0] Error encountered in task conn-1-0. Executing stage 'VALUE_CONVERTER'\n"
                            "org.apache.kafka.connect.errors.DataException: Failed to serialize Avro data\n"
                            "\tat org.apache.kafka.connect.runtime.AbstractWorkerSourceTask.send(AbstractWorkerSourceTask.java:508)"})
    check("stack trace: ERROR", out.startswith("[2026-12-15T09:54:48.032Z] ERROR [conn-1|task-0] Error encountered"), out)
    out = lines({"@timestamp": "2026-12-15T09:54:48.032Z",
                 "message": "Begin using SQL query: SELECT * FROM T (io.confluent.connect.jdbc.source.TableQuerier:182)"})
    check("no stack trace: no level invented", " ERROR " not in out and out.startswith("[2026-12-15T09:54:48.032Z] Begin using"), out)
    out = lines({"@timestamp": "2026-12-15T09:54:48.032Z", "message": "Error handler triggered a retry, nothing failed"})
    check("the word Error is not a level", " ERROR " not in out, out)
    out = lines({"@timestamp": "2026-12-15T09:54:48.032Z",
                 "message": "task stopped\nCaused by: java.io.IOException: Incompatible schema of type 'AVRO'"})
    check("Caused by: ERROR", out.startswith("[2026-12-15T09:54:48.032Z] ERROR task stopped"), out)
    # an export that does carry a level keeps it, including for a record with a stack trace
    out = lines({"@timestamp": "2026-12-15T09:54:48.032Z", "level": "WARN",
                 "message": "retrying\n\tat a.b.C(C.java:1)"})
    check("level of the export wins", " WARN retrying" in out and " ERROR " not in out, out)


def test_latest_compatibility_strict_known_cause():
    """🧷 the client-side check of the serializer (use.latest.version + latest.compatibility.strict), not a schema
    refused by Schema Registry: matched on the head of the record, since the advice of the message comes after the
    whole schema and is usually truncated"""
    res = analyzed("@@PGFILE@@|connect.log|100|1|0|2026-12-15T09:54:00|2026-12-15T09:55:00\n"
                   "@@PGREC@@|ERROR|1|10|14|2026-12-15T09:54:48|2026-12-15T09:54:48\n"
                   "[2026-12-15 09:54:48,032] ERROR [conn-1|task-0] Error encountered in task conn-1-0. Executing stage 'VALUE_CONVERTER' with class 'io.confluent.connect.avro.AvroConverter'\n"
                   "org.apache.kafka.connect.errors.DataException: Failed to serialize Avro data from topic events\n"
                   "Caused by: java.io.IOException: Incompatible schema '{\"type\":\"record\",\"name\":\"Event\"}' with refs '[]' of type 'AVRO' for schema '{\"type\":\"record\",\"name\":\"Event\"}'. Set latest.compatibility.strict=false to disable this check.\n"
                   "\tat io.confluent.kafka.serializers.AbstractKafkaSchemaSerDe.lookupLatestVersion(AbstractKafkaSchemaSerDe.java:632)\n"
                   "@@PGTS@@|2026-12-15T09:54:48\n")
    h = res["known_causes"][0]
    check("the serializer check comes first, HIGH", h["title"] == "🧷 Latest registered schema cannot read the schema of the record"
          and h["severity"] == "HIGH", [c["title"] for c in res["known_causes"]])
    check("advice names the keys and says Schema Registry is not the one refusing",
          "use.latest.version" in h["advice"] and "latest.compatibility.strict" in h["advice"]
          and "not by Schema Registry" in h["advice"], h["advice"])
    # the same cause when only the type mismatch of the message survives the truncation
    res = analyzed("@@PGFILE@@|connect.log|100|1|0|2026-12-15T09:54:00|2026-12-15T09:55:00\n"
                   "@@PGREC@@|ERROR|1|10|11|2026-12-15T09:54:48|2026-12-15T09:54:48\n"
                   "[2026-12-15 09:54:48,032] ERROR [conn-1|task-0] additionalInfo:'reader type: STRING not compatible with writer type: NULL'\n"
                   "@@PGTS@@|2026-12-15T09:54:48\n")
    check("matched on the type mismatch too",
          res["known_causes"][0]["title"] == "🧷 Latest registered schema cannot read the schema of the record",
          [c["title"] for c in res["known_causes"]])
    # a schema refused by Schema Registry stays the other cause
    res = analyzed("@@PGFILE@@|connect.log|100|1|0|2026-12-15T09:54:00|2026-12-15T09:55:00\n"
                   "@@PGREC@@|ERROR|1|10|11|2026-12-15T09:54:48|2026-12-15T09:54:48\n"
                   "[2026-12-15 09:54:48,032] ERROR [conn-1|task-0] Schema being registered is incompatible with an earlier schema for subject \"events-value\"; error code: 409\n"
                   "@@PGTS@@|2026-12-15T09:54:48\n")
    check("409 is still the registration cause",
          any(c["title"] == "🛡️ Incompatible schema refused" for c in res["known_causes"]),
          [c["title"] for c in res["known_causes"]])


SOURCE_RECORD_TITLE = "📤 Source connector failed on a record (no dead letter queue)"


def test_source_task_record_error_known_cause():
    """📤 a source task that fails on a record: it has no dead letter queue, and an exception out of
    SourceTask.poll() is not skipped by errors.tolerance at all. The advice of 🔀 'Serialization or conversion
    error' (errors.tolerance=all + a dead letter queue keeps the task running) is the opposite, so it must not be
    given here. Matched on the record header, since a record is condensed to its chain plus the frames of the
    deepest cause: the AbstractWorkerSourceTask.poll frame of the outer exception does not survive"""
    res = analyzed("@@PGFILE@@|connect.log|100|1|0|2026-12-15T09:54:00|2026-12-15T09:55:00\n"
                   "@@PGREC@@|ERROR|1|10|9|2026-12-15T09:54:48|2026-12-15T09:54:48\n"
                   "[2026-12-15 09:54:48,032] ERROR WorkerSourceTask{id=my-source-connector-0} Task threw an uncaught and unrecoverable exception. Task is being killed and will not recover until manually restarted (org.apache.kafka.connect.runtime.WorkerTask)\n"
                   "org.apache.kafka.connect.errors.ConnectException: Error while polling for records\n"
                   "Caused by: org.apache.kafka.connect.errors.DataException: Cannot convert value in the driver from type:-5 to type:long, value=1234567890123456789012.\n"
                   "\tat com.example.db.ResultSetImpl.getLong(ResultSetImpl.java:175)\n"
                   "\tat io.confluent.connect.jdbc.dialect.GenericDatabaseDialect.lambda$columnConverterFor$9(GenericDatabaseDialect.java:1351)\n"
                   "@@PGTS@@|2026-12-15T09:54:48\n")
    titles = [c["title"] for c in res["known_causes"]]
    check("the source record cause is reported", SOURCE_RECORD_TITLE in titles, titles)
    check("the serialization cause, whose advice is the opposite, is not",
          "🔀 Serialization or conversion error" not in titles, titles)
    h = next(c for c in res["known_causes"] if c["title"] == SOURCE_RECORD_TITLE)
    check("advice says there is no DLQ and that poll() is not covered",
          "no dead letter queue" in h["advice"] and "SourceTask.poll()" in h["advice"]
          and "RetriableException" in h["advice"] and h["severity"] == "HIGH", h["advice"])
    # a sink converter failure keeps the 🔀 cause and its dead letter queue advice
    res = analyzed("@@PGFILE@@|connect.log|100|1|0|2026-12-15T09:54:00|2026-12-15T09:55:00\n"
                   "@@PGREC@@|ERROR|1|10|11|2026-12-15T09:54:48|2026-12-15T09:54:48\n"
                   "[2026-12-15 09:54:48,032] ERROR WorkerSinkTask{id=my-sink-connector-0} Task threw an uncaught and unrecoverable exception\n"
                   "org.apache.kafka.connect.errors.DataException: Converting byte[] to Kafka Connect data failed due to serialization error\n"
                   "@@PGTS@@|2026-12-15T09:54:48\n")
    titles = [c["title"] for c in res["known_causes"]]
    check("a sink converter failure is still the serialization cause",
          "🔀 Serialization or conversion error" in titles and SOURCE_RECORD_TITLE not in titles, titles)


def test_csv_json_value_cell_kept():
    with tempfile.TemporaryDirectory() as d:
        src = os.path.join(d, "k.csv")
        with open(src, "w", newline="") as fh:
            w = csv.writer(fh)
            w.writerow(["@timestamp", "message"])
            w.writerow(["2026-11-06T10:00:01.000Z", '{"id":1,"name":"x"}'])
        events = jle.load_csv(src)
        check("csv json cell", events and events[0].get("message") == '{"id":1,"name":"x"}', events)


def test_mixed_offsets_not_reversed():
    first, last = jle.sortable("2026-11-06T21:00:00+02:00"), jle.sortable("2026-11-06T19:30:00Z")
    check("offsets", first < last, (first, last))


def test_loki_and_fields():
    loki = {"status": "success", "data": {"resultType": "streams", "result": [
        {"stream": {"level": "error", "container": "connect"}, "values": [["1793896102000000000", "boom 2"], ["1793896101000000000", "boom 1"]]}]}}
    ev = jle.events_of(loki)
    check("loki", ev and ev[0]["message"] == "boom 1" and ev[0]["level"] == "error", ev)
    hits = [{"_id": "1", "fields": {"@timestamp": ["2026-11-06T10:00:00Z"], "message": ["m"]}}]
    ev = jle.events_of(hits)
    check("fields", ev and ev[0]["message"] == "m", ev)


def test_overview_levels():
    check("klog", log_overview.parse_line("E1014 10:00:05.123   1 controller.go:12] failed")[0] == "ERROR")
    check("logfmt", log_overview.parse_line('ts=2026-11-06T10:00:00Z level=error msg="x"')[0] == "ERROR")
    check("json", log_overview.parse_line('{"level":"warn","msg":"x"}')[0] == "WARN")
    check("zap", log_overview.parse_line("2026-11-06T10:00:00.000Z\terror\tcontroller\tfailed")[0] == "ERROR")
    check("dotnet", log_overview.parse_line("fail: Confluent.Kafka[0]")[0] == "ERROR")
    check("mask 0x", log_overview.mask("addr 0xdeadbeef") == "addr <hex>", log_overview.mask("addr 0xdeadbeef"))
    # journalctl export: the host + unit prefix pushes the log4j level past 80 characters
    prefix = "Dec 03 12:44:17 connect-host-01.example.internal connect-distributed[3963961]: "
    parsed = log_overview.parse_line(prefix + "[2026-12-03 12:44:17,279] DEBUG [my-source|task-0] poll() - returning 0 "
                                     "record(s). (io.example.MySourceTask:157)")
    check("journalctl level", parsed[0] == "DEBUG" and parsed[1] == "io.example.MySourceTask", parsed)
    check("journalctl stack frame", log_overview.parse_line(prefix + "\tat io.example.MySourceTask.poll(MySourceTask.java:1)") is None)


def test_overview_unleveled_after_leveled():
    with tempfile.TemporaryDirectory() as d:
        log = os.path.join(d, "a.log")
        with open(log, "w") as fh:
            fh.write("2026-11-06 10:00:00,000 INFO started\n")
            fh.write("2026-11-06 10:00:01 plain line without level\n")
            fh.write("2026-11-06 10:00:02 another one\n")
            fh.write("    continuation of it\n")
        records, sources = os.path.join(d, "records"), os.path.join(d, "sources")
        open(records, "w").write(f"@@PGFILE@@\ta.log\t4\t0\t0\t2026-11-06T10:00:00\t2026-11-06T10:00:02\n")
        open(sources, "w").write(f"a.log\t{log}\t1\n")
        ov = log_overview.overview(records, sources, None, 5)
        levels = ov["files"][0]["levels"]
        check("unleveled", levels.get("INFO") == 1 and levels.get("no level") == 2, dict(levels))


def test_human():
    check("human KB", progress.human(1023.6 * 1024) == "1.0 MB", progress.human(1023.6 * 1024))
    check("human B", progress.human(1023.6) == "1 KB", progress.human(1023.6))
    check("human MB", progress.human(5 * 1024 * 1024) == "5.0 MB", progress.human(5 * 1024 * 1024))


def test_expanded_size():
    # a 5 MB .zip of a 250 MB support bundle is a large input: the progress page opens for it (20 MB threshold)
    import gzip
    import zipfile
    with tempfile.TemporaryDirectory() as d:
        data = b"2026-11-06 10:00:00 INFO the same line\n" * 50000
        z, g, t = os.path.join(d, "b.zip"), os.path.join(d, "b.log.gz"), os.path.join(d, "b.tar")
        with zipfile.ZipFile(z, "w", zipfile.ZIP_DEFLATED) as zf:
            zf.writestr("a.log", data)
            zf.writestr("b.log", data)
        with gzip.open(g, "wb") as fh:
            fh.write(data)
        open(t, "wb").write(data)
        zs, gs, ts = os.path.getsize(z), os.path.getsize(g), os.path.getsize(t)
        check("zip content", progress.expanded_size(z, zs) == 2 * len(data), (zs, progress.expanded_size(z, zs)))
        check("gzip content", progress.expanded_size(g, gs) == len(data), (gs, progress.expanded_size(g, gs)))
        check("tar as is", progress.expanded_size(t, ts) == ts, progress.expanded_size(t, ts))
        bad = os.path.join(d, "bad.zip")
        open(bad, "wb").write(b"not a zip")
        check("bad zip", progress.expanded_size(bad, 9) == 9 * progress.COMPRESSION_RATIO, progress.expanded_size(bad, 9))


def test_no_syntax_warning():
    # an invalid escape in a Python string (the JavaScript of a report: "\/" instead of "\\/") is a SyntaxWarning
    # today and an error in a future Python, and it can change what the browser gets
    import ast
    import warnings
    here = os.path.dirname(os.path.abspath(__file__))
    for folder in (here, os.path.join(os.path.dirname(here), "report-common")):
        for name in sorted(os.listdir(folder)):
            if name.endswith(".py"):
                with open(os.path.join(folder, name), encoding="utf-8") as fh:
                    source = fh.read()
                with warnings.catch_warnings():
                    warnings.simplefilter("error", SyntaxWarning)
                    try:
                        ast.parse(source, name)
                    except SyntaxError as ex:
                        raise AssertionError(f"{name}: {ex}")


def test_bundle_triage():
    """🧰 the files for another analyzer: recognized by content or name, kept out of the tmp dir, one command per folder
    for the GC logs, nothing for a plain log that names a GC or a thread"""
    import gzip
    with tempfile.TemporaryDirectory() as tmp:
        src = os.path.join(tmp, "x")
        keep = os.path.join(tmp, "keep")
        os.makedirs(os.path.join(src, "b"))
        files = {
            "b/kafkaServer-gc.log": b"[2026-11-07T10:00:00.000+0000][info][gc] GC(1) Pause Young (Normal) 10M->5M(20M) 3.1ms\n",
            "b/stdout.log": b"x\n" * 1000 + b"Full thread dump OpenJDK 64-Bit Server VM\n\"main\" #1\n   java.lang.Thread.State: RUNNABLE\n",
            "b/cap.pcap": b"\xd4\xc3\xb2\xa1rest",
            "b/heap.bin": b"JAVA PROFILE 1.0.2\0rest",
            "b/rec.jfr": b"FLR\0rest",
            "b/orclcdc_diag_x.html": b"<html>orclcdc_diag</html>",
            "b/other.html": b"<html>hello</html>",
            "b/connect.log": b"2026-11-07 10:00:00 INFO GC overhead is fine, thread pool started (Worker)\n",
        }
        walked = os.path.join(tmp, "walked")
        with open(walked, "w") as w:
            for name, data in files.items():
                path = os.path.join(src, name)
                with open(path, "wb") as fh:
                    fh.write(data)
                w.write(f"case.zip:{name}\t{path}\n")
            gz = os.path.join(src, "b", "kafkaServer-gc.log.1.gz")
            with gzip.open(gz, "wb") as fh:
                fh.write(files["b/kafkaServer-gc.log"])
            w.write(f"case.zip:b/kafkaServer-gc.log.1.gz\t{gz}\n")
        res = bundle_triage.triage(walked, keep, src, {os.path.join(src, "b/stdout.log")})
        kinds = {f["label"].split("/")[-1]: f["kind"] for f in res["files"]}
        check("kinds", kinds == {"kafkaServer-gc.log": "gc_log", "kafkaServer-gc.log.1.gz": "gc_log", "stdout.log": "thread_dump",
                                 "cap.pcap": "network_capture", "heap.bin": "heap_dump", "rec.jfr": "flight_recording",
                                 "orclcdc_diag_x.html": "xstream_report"}, kinds)
        gc = [c for c in res["commands"] if c["kind"] == "gc_log"]
        check("one gc command", len(gc) == 1 and gc[0]["command"].count(" -f ") == 2, gc)
        check("kept", all(f["kept"] and f["path"].startswith(keep + "/case.zip/b/") and os.path.exists(f["path"]) for f in res["files"]), res["files"])
        # the file the report links to stays where it is (copied), a binary one is moved
        check("linked copied", os.path.exists(os.path.join(src, "b/stdout.log")))
        check("binary moved", not os.path.exists(os.path.join(src, "b/cap.pcap")))
        res = bundle_triage.triage(walked, None, src, set())
        check("no keep dir: extract first", all("<extract case.zip first>" in c["command"] for c in res["commands"]), res["commands"])


def records_file(tmp, text):
    path = os.path.join(tmp, "records")
    # | separates the fields of the @@…@@ lines (the payload of @@PGCTX@@ is a raw log line, kept as it is)
    out = []
    for line in text.split("\n"):
        if line.startswith("@@PGCTX@@"):
            line = line.replace("|", "\t", 1)
        elif line.startswith("@@"):
            # not the | of a [connector|task-0] context
            line = re.sub(r"\|(?![^\[]*\])", "\t", line)
        out.append(line)
    with open(path, "w") as fh:
        fh.write("\n".join(out))
    return path


def test_authorizer_stuck_startup():
    """🚧 a broker whose startup waits for its RBAC authorizer and is killed each time (SIGTERM, then a start that recovers
    the logs after the unclean stop), the last wait still going at the end of its log: the first known cause, the 👉 of the
    verdict before the authorization failures of a healthy broker of the same bundle, its details (the listeners closed, the
    metadata service reader never loaded, the unclean restarts), and a 🔁 restart loop that no "started" line shows. The
    healthy broker, stopped once and started again after its wait ended, is neither stuck nor in a loop. Synthetic lines"""
    def ev(kind, line, t, detail=""):
        return f"@@PGEVT@@|{kind}|{line}|2026-11-07T{t}||{detail}\n"
    stuck = ev("process_starting", 1, "09:40:00", "Kafka broker starting") + ev("authorizer_wait", 50, "09:45:00")
    line = 100
    for stop, start, wait in (("10:00:00", "10:00:10", "10:05:00"), ("10:20:00", "10:20:10", "10:30:00"), ("10:45:00", "10:45:10", "10:55:00")):
        stuck += (ev("process_stop", line, stop, "Kafka broker stopping on SIGTERM") + ev("process_starting", line + 1, start, "Kafka broker starting")
                  + ev("unclean_recovery", line + 2, start[:6] + "20", "4321") + ev("authorizer_wait", line + 3, wait))
        line += 100
    authz = "".join(ev("authorizer_endpoint_open", 10 + i, f"{t}:10", "REPLICATION:9091") + ev("authorizer_endpoint_wait", 11 + i, f"{t}:10", "CLIENT:9092")
                    + ev("authorizer_endpoint_wait", 12 + i, f"{t}:10", "EXTERNAL:9093") for i, t in enumerate(("09:40", "10:00", "10:20", "10:45")))
    mds = "".join(ev("auth_reader_start", 5 + i, f"{t}:05") for i, t in enumerate(("09:40", "10:00", "10:20", "10:45")))
    denied = ("@@PGREC@@|ERROR|50|7|900|2026-11-07T09:30:00|2026-11-07T11:00:00\n"
              "[2026-11-07 09:30:00,000] ERROR [KafkaApi-1] Unexpected error handling request (kafka.server.KafkaApis)\n"
              "org.apache.kafka.common.errors.ClusterAuthorizationException: Request DESCRIBE_ACLS needs DESCRIBE permission.\n"
              "@@PGTS@@|2026-11-07T09:30:00\n")
    healthy = (ev("process_stop", 400, "10:10:00", "Kafka broker stopping on SIGTERM") + ev("process_starting", 410, "10:10:10", "Kafka broker starting")
               + ev("authorizer_wait", 420, "10:10:20") + ev("authorizer_ready", 421, "10:10:30") + ev("process_start", 430, "10:10:40", "Kafka broker started"))
    text = ("@@PGFILE@@|bundle/broker-4/server.log|1000|0|0|2026-11-07T09:40:00|2026-11-07T11:20:00\n" + stuck
            + "@@PGEVTN@@|process_stop|broker|3\n@@PGEVTN@@|process_starting|broker|4\n"
            + "@@PGFILE@@|bundle/broker-4/kafka-authorizer.log|500|0|0|2026-11-07T09:40:00|2026-11-07T11:20:00\n" + authz
            + "@@PGFILE@@|bundle/broker-4/metadata-service.log|500|0|0|2026-11-07T09:40:00|2026-11-07T11:20:00\n" + mds
            + "@@PGFILE@@|bundle/broker-1/server.log|1000|1|50|2026-11-07T09:30:00|2026-11-07T11:20:00\n" + denied + healthy
            + "@@PGEVTN@@|process_stop|broker|1\n@@PGEVTN@@|process_starting|broker|1\n@@PGEVTN@@|process_start|broker|1\n")
    with tempfile.TemporaryDirectory() as tmp:
        res = log_report.analyze(log_report.parse_records(records_file(tmp, text)))
    titles = [h["title"] for h in res["known_causes"]]
    check("stuck first", titles[0] == log_report.AUTHORIZER_STUCK_TITLE and "🚫 Authorization failure" in titles, titles)
    h = res["known_causes"][0]
    check("4 waits that never ended, first one", h["severity"] == "HIGH" and h["occurrences"] == 4
          and h["first"] == {"file": "broker-4/server.log", "line": 50, "timestamp": "2026-11-07T09:45:00"}, h)
    details = "\n".join(h["details"])
    check("stopped while waiting", "broker-4/server.log:50 2026-11-07 09:45:00 waiting for the authorizer futures, still waiting 15 min "
          "later when it was stopped (Kafka broker stopping on SIGTERM, line 100)" in details, details)
    check("still waiting at the end", "server.log:303 2026-11-07 10:55:00 waiting for the authorizer futures, still waiting at the end of the log, 25 min later" in details, details)
    check("unclean restarts", "3 start(s) after a stop during the authorizer wait found no clean shutdown file and recovered 4321 logs first" in details, details)
    check("one broker: no broker names", "brokers" not in res["summary"] and not details.startswith("broker "), details)
    check("listeners", "listeners waiting for the authorizer (closed until it is ready): CLIENT:9092, EXTERNAL:9093 · opened at once (inter-broker): REPLICATION:9091" in details, details)
    check("auth reader", "the metadata service reader of _confluent-metadata-auth started 4 time(s) without logging Kafka Auth reader initialized on all partitions" in details, details)
    check("RBAC advice", "_confluent-metadata-auth" in h["advice"] and "confluent.authorizer.init.timeout.ms" in h["advice"], h["advice"])
    verdict = log_report.logs_verdict(res, "ERROR")[1]
    check("verdict starts with the stuck broker", f"start with {log_report.AUTHORIZER_STUCK_TITLE}." in verdict, verdict)
    loops = {lp["worker"]: lp for lp in res["lifecycle"]["loops"]}
    check("only the stuck broker loops", set(loops) == {"broker-4/server.log"}, loops)
    lp = loops["broker-4/server.log"]
    check("restarts", lp["stops"] == 3 and lp["restarts"] == 3 and lp["never_started"] and lp["known_cause"] == log_report.AUTHORIZER_STUCK_TITLE, lp)
    check("loop text", log_report.restart_loop_text(lp) == "the broker (broker-4/server.log) was stopped and started again 3 times without "
          "finishing its startup, 2026-11-07 10:00:00 → 10:45:00, a new attempt every ~25 min", log_report.restart_loop_text(lp))
    check("in the verdict", "🔁 Restart loop: the broker (broker-4/server.log) was stopped and started again 3 times" in verdict, verdict)
    # without the stuck broker: the healthy one alone is no known cause, and the verdict goes back to the errors
    with tempfile.TemporaryDirectory() as tmp:
        alone = log_report.analyze(log_report.parse_records(records_file(tmp, text[text.index("@@PGFILE@@|bundle/broker-1/"):])))
    check("healthy broker alone", log_report.AUTHORIZER_STUCK_TITLE not in [x["title"] for x in alone["known_causes"]]
          and not alone["lifecycle"]["loops"], alone["known_causes"])
    # a wait that is still going 1 minute before the end of the log is a startup in progress, not stuck
    with tempfile.TemporaryDirectory() as tmp:
        short = log_report.analyze(log_report.parse_records(records_file(tmp,
            "@@PGFILE@@|b/server.log|10|0|0|2026-11-07T10:00:00|2026-11-07T10:06:00\n" + ev("authorizer_wait", 5, "10:05:00"))))
    check("a recent wait", not short["known_causes"], short["known_causes"])


def test_authorizer_stuck_multi_broker():
    """🏷️ a bundle of two brokers (a folder each, the same file names): broker 4 (node.id of its KafkaConfig dump) stuck on
    its authorizer, broker 1 (its "[BrokerServer id=1] Waiting for all of the authorizer futures") healthy, the MDS writer.
    The verdict, the 🚧 details, the restart loop, the process rows of 🔄 and the timeline name the broker; the writer
    INITIALIZED after each stuck start is healthy (the reader side of the stuck broker), resigning and failing LDAP
    searches without INITIALIZED after them is failing (fix the writer). A stop during the log recovery of a start is not
    counted as a stop during the wait. Synthetic lines"""
    def ev(kind, line, t, detail=""):
        return f"@@PGEVT@@|{kind}|{line}|2026-11-07T{t}||{detail}\n"
    config = ("@@PGCFG@@|KafkaConfig||20|2026-11-07T09:40:01|\n@@PGCFGL@@|\tnode.id = 4\n"
              "@@PGCFGL@@|\tprocess.roles = broker\n@@PGCFGL@@|\tbroker.id = 4\n")
    # broker 4: stuck at 09:45, stopped at 10:00, a start stopped again during its log recovery (10:02), a start stuck at
    # 10:10, stopped at 10:30, the last start stuck at 10:40 until the end of the log
    stuck = (ev("process_starting", 1, "09:40:00", "Kafka broker starting") + ev("authorizer_wait", 50, "09:45:00")
             + ev("process_stop", 100, "10:00:00", "Kafka broker stopping on SIGTERM") + ev("process_starting", 101, "10:00:10", "Kafka broker starting")
             + ev("unclean_recovery", 102, "10:00:20", "4321")
             + ev("process_stop", 200, "10:02:00", "Kafka broker stopping on SIGTERM") + ev("process_starting", 201, "10:02:10", "Kafka broker starting")
             + ev("unclean_recovery", 202, "10:02:20", "4321") + ev("authorizer_wait", 203, "10:10:00")
             + ev("process_stop", 300, "10:30:00", "Kafka broker stopping on SIGTERM") + ev("process_starting", 301, "10:30:10", "Kafka broker starting")
             + ev("unclean_recovery", 302, "10:30:20", "4321") + ev("authorizer_wait", 303, "10:40:00"))
    reader = "".join(ev("auth_reader_start", 5 + i, f"{t}:30") + ev("mds_writer_elsewhere", 6 + i, f"{t}:40", "http://broker-1.example.com:8091")
                     for i, t in enumerate(("09:40", "10:00", "10:02", "10:30")))
    denied = ("@@PGREC@@|ERROR|50|7|900|2026-11-07T09:30:00|2026-11-07T11:00:00\n"
              "[2026-11-07 09:30:00,000] ERROR [KafkaApi-1] Unexpected error handling request (kafka.server.KafkaApis)\n"
              "org.apache.kafka.common.errors.ClusterAuthorizationException: Request DESCRIBE_ACLS needs DESCRIBE permission.\n"
              "@@PGTS@@|2026-11-07T09:30:00\n")
    healthy = (ev("process_stop", 400, "09:20:00", "Kafka broker stopping on SIGTERM") + ev("process_starting", 410, "09:20:10", "Kafka broker starting")
               + ev("authorizer_wait", 420, "09:20:20", "broker 1") + ev("authorizer_ready", 421, "09:20:30") + ev("process_start", 430, "09:20:40", "Kafka broker started"))
    gens = [("09:41", 170), ("10:00", 171), ("10:02", 172), ("10:30", 173)]
    writer_ok = "".join(ev("mds_writer_start", 10 + i, f"{t}:50", f"generation {g}") + ev("mds_writer_ready", 11 + i, f"{t}:59", f"generation {g}")
                        for i, (t, g) in enumerate(gens))
    writer_ko = (writer_ok.split(ev("mds_writer_start", 13, "10:30:50", "generation 173"))[0] + ev("mds_writer_start", 13, "10:30:50", "generation 173")
                 + ev("mds_writer_resign", 14, "10:31:00", "_confluent-metadata-auth-4") + ev("mds_ldap_failed", 15, "10:31:05")
                 + ev("mds_ldap_failed", 16, "10:45:00"))

    def bundle(writer):
        return ("@@PGFILE@@|bundle/broker-4/server.log|1000|0|0|2026-11-07T09:40:00|2026-11-07T11:00:00\n" + config + stuck
                + "@@PGEVTN@@|process_stop|broker|3\n@@PGEVTN@@|process_starting|broker|4\n"
                + "@@PGFILE@@|bundle/broker-4/metadata-service.log|500|0|0|2026-11-07T09:40:00|2026-11-07T11:00:00\n" + reader
                + "@@PGFILE@@|bundle/broker-1/server.log|1000|1|50|2026-11-07T09:20:00|2026-11-07T11:00:00\n" + denied + healthy
                + "@@PGEVTN@@|process_stop|broker|1\n@@PGEVTN@@|process_starting|broker|1\n@@PGEVTN@@|process_start|broker|1\n"
                + "@@PGFILE@@|bundle/broker-1/metadata-service.log|500|0|0|2026-11-07T09:20:00|2026-11-07T11:00:00\n" + writer)
    with tempfile.TemporaryDirectory() as tmp:
        res = log_report.analyze(log_report.parse_records(records_file(tmp, bundle(writer_ok))))
    check("brokers", res["summary"].get("brokers") == [{"broker": "broker 4", "place": "broker-4"}, {"broker": "broker 1", "place": "broker-1"}],
          res["summary"].get("brokers"))
    h = res["known_causes"][0]
    check("stuck on broker 4", h["title"] == log_report.AUTHORIZER_STUCK_TITLE and h["occurrences"] == 3
          and h["where"].startswith("on broker 4 in broker-4/server.log") and h.get("brokers") == ["broker 4 (broker-4)"], h)
    details = "\n".join(h["details"])
    check("waits named", "broker 4 · broker-4/server.log:50 2026-11-07 09:45:00 waiting for the authorizer futures" in details, details)
    check("unclean starts by stop", "broker 4 · 3 start(s) since the first stop during the authorizer wait found no clean shutdown file and "
          "recovered 4321 logs first (the last at broker-4/server.log:302 2026-11-07 10:30:20): 2 after a stop during the authorizer wait, "
          "1 after a stop during the log recovery of the previous start" in details, details)
    check("writer healthy", "MDS writer broker 1 (broker-1) (the new writer of the Not starting writer lines of the stuck broker, "
          "broker-4/metadata-service.log:9): logged Updating external auth store status to INITIALIZED for generation 173 at "
          "broker-1/metadata-service.log:14 2026-11-07 10:30:59, after the last start of the stuck broker at 2026-11-07 10:30:10, "
          "and during each of its 3 waits that never ended: the writer is healthy" in details, details)
    check("no host name", "example.com" not in details, details)
    check("advice healthy", "MDS writer healthy, broker 1 (broker-1): the problem is on the reader side of the stuck broker" in h["advice"]
          and h.get("mds_writer") == "healthy", h["advice"])
    authz = next(x for x in res["known_causes"] if x["title"] == "🚫 Authorization failure")
    check("authorization on broker 1", authz.get("brokers") == ["broker 1 (broker-1)"] and authz["where"].startswith("on broker 1 in "), authz)
    verdict = log_report.logs_verdict(res, "ERROR")[1]
    check("verdict names the stuck broker", f"start with {log_report.AUTHORIZER_STUCK_TITLE} on broker 4 (broker-4)." in verdict
          and "🔁 Restart loop: broker 4 (broker-4/server.log) was stopped and started again 3 times" in verdict, verdict)
    rows = {(r["kind"], r["who"]): r for r in res["lifecycle"]["rows"]}
    check("process rows per broker", rows[("process_stop", "broker 4 (broker-4)")]["count"] == 3 and rows[("process_stop", "broker 4 (broker-4)")]["loop"]
          and rows[("process_stop", "broker 1 (broker-1)")]["count"] == 1 and not rows[("process_stop", "broker 1 (broker-1)")]["loop"]
          and ("process_stop", "broker") not in rows, list(rows))
    tl = log_report.timeline_text(res["timeline"])
    check("timeline names the broker", "2 brokers: each event names its broker" in tl[0]
          and any("Authorization failure" in x and "(broker 1 · server.log:7)" in x for x in tl)
          and any("🚧" in x and "(broker 4 · server.log:50)" in x for x in tl), tl)
    # the writer resigning and failing its LDAP searches after the last stuck start, without INITIALIZED after them
    with tempfile.TemporaryDirectory() as tmp:
        ko = log_report.analyze(log_report.parse_records(records_file(tmp, bundle(writer_ko))))
    h = ko["known_causes"][0]
    details = "\n".join(h["details"])
    check("writer failing", "after the last start of the stuck broker (2026-11-07 10:30:10) it logged 1 writer resigning and 2 LDAP search "
          "failed (the last at broker-1/metadata-service.log:16 2026-11-07 10:45:00), and no Updating external auth store status to "
          "INITIALIZED after them: the writer is failing" in details, details)
    check("advice failing", "MDS writer failing, broker 1 (broker-1): fix the writer first (LDAP, the leaders of _confluent-metadata-auth)"
          in h["advice"] and h.get("mds_writer") == "failing", h["advice"])
    # the writer not in the input: where the stuck broker names it, without its host name
    with tempfile.TemporaryDirectory() as tmp:
        alone = log_report.analyze(log_report.parse_records(records_file(tmp, bundle("")[:bundle("").index("@@PGFILE@@|bundle/broker-1/")])))
    details = "\n".join(alone["known_causes"][0]["details"])
    check("one broker left: no names", "brokers" not in alone["summary"] and "broker 4 ·" not in details, details)
    check("writer elsewhere", "MDS writer: another broker, named by the stuck broker in Not starting writer from node … since new writer is … "
          "(metadata-service.log:9), whose metadata-service.log is not in the input" in details and "example.com" not in details, details)


def test_infra_events_and_bursts():
    """♻️ GC pauses, 🛑 stops and 👑 controller changes in the timeline; 💥 a burst of errors right after one, only when
    well above the usual rate"""
    burst = " ".join(f"2026-11-07T10:10:{s:02d}" for s in range(2, 40))
    usual = " ".join(f"2026-11-07T10:{m:02d}:30" for m in range(0, 30, 5))
    text = ("@@PGFILE@@|connect.log|100|2|44|2026-11-07T10:00:00|2026-11-07T10:30:00\n"
            "@@PGREC@@|WARN|38|4|60|2026-11-07T10:10:02|2026-11-07T10:10:39\n"
            "[2026-11-07 10:10:02,000] WARN [Producer clientId=p] Got error produce response. Error: NOT_LEADER_OR_FOLLOWER (x)\n"
            f"@@PGTS@@|{burst}\n"
            "@@PGREC@@|WARN|6|2|90|2026-11-07T10:00:30|2026-11-07T10:25:30\n"
            "[2026-11-07 10:00:30,000] WARN Offset commit failed (x)\n"
            f"@@PGTS@@|{usual}\n"
            "@@PGFILE@@|broker/server.log|50|0|0|2026-11-07T10:00:00|2026-11-07T10:30:00\n"
            "@@PGEVT@@|process_stop|32|2026-11-07T10:10:00||Kafka broker shutting down\n"
            "@@PGEVT@@|controller_change|34|2026-11-07T10:20:00||node 3 became the active controller (epoch 7)\n"
            "@@PGEVT@@|gc_pause|2|2026-11-07T10:25:00||2512 Pause Full\n"
            "@@PGEVTN@@|process_stop|broker|1\n@@PGEVTN@@|controller_change|controller|1\n@@PGEVTN@@|gc_pause|jvm|1\n")
    with tempfile.TemporaryDirectory() as tmp:
        res = log_report.analyze(log_report.parse_records(records_file(tmp, text)))
    infra = {ev["text"]: ev for ev in res["timeline"] if ev["kind"] == "infra"}
    check("infra events", set(infra) == {"🛑 Kafka broker shutting down", "👑 node 3 became the active controller (epoch 7)",
                                         "♻️ GC pause of 2.5 s (Pause Full)"}, list(infra))
    fx = infra["🛑 Kafka broker shutting down"].get("effects")
    check("burst after the stop", fx and fx["occurrences"] == 39 and fx["top"][0]["count"] == 38, fx)
    check("no burst after the GC pause", "effects" not in infra["♻️ GC pause of 2.5 s (Pause Full)"])
    kinds = {r["kind"] for r in res["lifecycle"]["rows"]}
    check("lifecycle rows", {"process_stop", "controller_change", "gc_pause"} <= kinds, kinds)
    out = log_report.text_summary(res, [])
    check("summary", "💥 39 ERROR/WARN occurrence(s) in the next 60 s" in out, out)


def test_fixed_bugs_found():
    """🩹 a verdict per connector from its plugin version; the context lines before a record (the end of the previous
    stack trace) do not make it match"""
    text = ("@@PGFILE@@|connect.log|20|2|2|2026-11-07T10:00:00|2026-11-07T10:10:00\n"
            "@@PGREC@@|ERROR|1|3|8|2026-11-07T10:05:00|2026-11-07T10:05:00\n"
            "[2026-11-07 10:05:00,000] ERROR [jdbc-sink|task-0] Task threw an uncaught and unrecoverable exception (x)\n"
            "    java.lang.NullPointerException: fields must be non-null\n"
            "@@PGTS@@|2026-11-07T10:05:00\n"
            "@@PGCTX@@|before\n@@PGCTX@@|before\n"
            "@@PGCTX@@|[2026-11-07 10:05:00,000] ERROR [jdbc-sink|task-0] Task threw an uncaught and unrecoverable exception (x)\n"
            "@@PGCTX@@|java.lang.NullPointerException: fields must be non-null\n"
            "@@PGCTX@@|\tat io.confluent.connect.jdbc.sink.JdbcDbWriter.getSchemaSafe(JdbcDbWriter.java:149)\n"
            "@@PGREC@@|ERROR|1|9|11|2026-11-07T10:06:00|2026-11-07T10:06:00\n"
            "[2026-11-07 10:06:00,000] ERROR [s3-sink|task-0] Task threw an uncaught and unrecoverable exception (x)\n"
            "    java.lang.NullPointerException\n"
            "@@PGTS@@|2026-11-07T10:06:00\n"
            "@@PGCTX@@|\tat io.confluent.connect.jdbc.sink.JdbcDbWriter.getSchemaSafe(JdbcDbWriter.java:149)\n"
            "@@PGCTX@@|\tat io.confluent.connect.jdbc.sink.JdbcDbWriter.write(JdbcDbWriter.java:69)\n"
            "@@PGCTX@@|[2026-11-07 10:06:00,000] ERROR [s3-sink|task-0] Task threw an uncaught and unrecoverable exception (x)\n"
            "@@PGCTX@@|java.lang.NullPointerException\n"
            "@@PGEVT@@|plugin_version|1|2026-11-07T10:00:00|jdbc-sink|10.8.5 io.confluent.connect.jdbc.JdbcSinkConnector\n")
    with tempfile.TemporaryDirectory() as tmp:
        res = log_report.analyze(log_report.parse_records(records_file(tmp, text)))
    bugs = {b["ref"]: b for b in res["fixed_bugs"]}
    check("only the JDBC bug", list(bugs) == ["CC-46266 (PR-1707)"], list(bugs))
    b = bugs["CC-46266 (PR-1707)"]
    check("verdict", b["connectors"] == [{"connector": "jdbc-sink", "version": "10.8.5", "verdict": "affected", "upgrade_to": "10.8.13"}], b["connectors"])
    card = next(c for c in res["connectors"] if c["connector"] == "jdbc-sink")
    check("on the card", card.get("fixed_bugs") and card["fixed_bugs"][0]["verdict"] == "affected", card.get("fixed_bugs"))


def test_info_start_failure_keytab_and_hdfs3_npe():
    """an HDFS 3 sink task that fails to log in with its keytab: the KerberosAuthException logged at INFO (a WARN record
    of the digest) is 🎫 Keytab gives no key, not the generic ticket cause; the NullPointerException that follows is the
    🩹 CC-32544 of the plugin (fixed in 1.2.8), with a verdict from the plugin version"""
    def text(version):
        return ("@@PGFILE@@|connect.log|40|2|3|2026-11-07T16:00:00|2026-11-07T16:00:10\n"
                "@@PGREC@@|WARN|1|3|9|2026-11-07T16:00:00|2026-11-07T16:00:00\n"
                "[2026-11-07 16:00:00,100] INFO [orders-hdfs|task-0] Couldn't start Hdfs3SinkConnector: (io.confluent.connect.hdfs3.Hdfs3SinkTask:86)\n"
                "    org.apache.kafka.connect.errors.ConnectException: org.apache.hadoop.security.KerberosAuthException: failure to login: "
                "for principal: svc-connect@EXAMPLE.COM from keytab /home/svc/connect.keytab javax.security.auth.login.LoginException: "
                "Unable to obtain password from user\n"
                "    Caused by: javax.security.auth.login.LoginException: Unable to obtain password from user\n"
                "@@PGTS@@|2026-11-07T16:00:00\n"
                "@@PGREC@@|ERROR|2|20|21|2026-11-07T16:00:10|2026-11-07T16:00:10\n"
                "[2026-11-07 16:00:10,000] ERROR [orders-hdfs|task-0] WorkerSinkTask{id=orders-hdfs-0} Task threw an uncaught and "
                "unrecoverable exception. Task is being killed and will not recover until manually restarted: (org.apache.kafka.connect.runtime.WorkerTask:1)\n"
                "    java.lang.NullPointerException: Cannot invoke \"io.confluent.connect.hdfs3.DataWriter.open(java.util.Collection)\" "
                "because \"this.hdfsWriter\" is null\n"
                "        at io.confluent.connect.hdfs3.Hdfs3SinkTask.open(Hdfs3SinkTask.java:137)\n"
                "@@PGTS@@|2026-11-07T16:00:10\n"
                f"@@PGEVT@@|plugin_version|1|2026-11-07T15:59:00|orders-hdfs|{version} io.confluent.connect.hdfs3.Hdfs3SinkConnector\n")
    with tempfile.TemporaryDirectory() as tmp:
        res = log_report.analyze(log_report.parse_records(records_file(tmp, text("1.2.0"))))
    titles = [h["title"] for h in res["known_causes"]]
    check("🎫 keytab gives no key", "🎫 Keytab gives no key for the principal" in titles, titles)
    check("not the generic ticket cause", "🎫 Kerberos ticket not found or not valid" not in titles, titles)
    keytab = next(h for h in res["known_causes"] if h["title"] == "🎫 Keytab gives no key for the principal")
    check("advice: as the user of the process", "sudo -u <user> klist -kte <keytab>" in keytab["advice"], keytab["advice"])
    bug = next((b for b in res["fixed_bugs"] if b["ref"].startswith("CC-32544")), None)
    check("🩹 CC-32544 affected on 1.2.0", bug and bug["connectors"][0]["verdict"] == "affected"
          and bug["connectors"][0]["upgrade_to"] == "1.2.8", res["fixed_bugs"])
    with tempfile.TemporaryDirectory() as tmp:
        res = log_report.analyze(log_report.parse_records(records_file(tmp, text("3.0.25"))))
    bug = next((b for b in res["fixed_bugs"] if b["ref"].startswith("CC-32544")), None)
    check("🩹 CC-32544 fixed in 3.0.25", bug and bug["connectors"][0]["verdict"] == "fixed", res["fixed_bugs"])


def test_secrets_in_clear():
    """🔓 the secret_in_clear events of the digest (key · logger, never the value) are one HIGH known cause without record,
    a detail line per key · logger with its count, summed over the files"""
    text = ("@@PGFILE@@|worker-1/connect.log|100|0|0|2026-11-07T10:00:00|2026-11-07T10:50:00\n"
            "@@PGEVT@@|secret_in_clear|12|2026-11-07T10:42:00||resolvedPropValue · com.example.vault.CustomConfigProvider\n"
            "@@PGEVT@@|secret_in_clear|15|2026-11-07T10:42:01||password · com.example.app.DbClient\n"
            "@@PGEVTN@@|secret_in_clear|resolvedPropValue · com.example.vault.CustomConfigProvider|3|0\n"
            "@@PGEVTN@@|secret_in_clear|password · com.example.app.DbClient|1|0\n"
            "@@PGFILE@@|worker-2/connect.log|100|0|0|2026-11-07T10:00:00|2026-11-07T10:50:00\n"
            "@@PGEVT@@|secret_in_clear|7|2026-11-07T10:43:00||resolvedPropValue · com.example.vault.CustomConfigProvider\n"
            "@@PGEVTN@@|secret_in_clear|resolvedPropValue · com.example.vault.CustomConfigProvider|2|0\n")
    with tempfile.TemporaryDirectory() as tmp:
        res = log_report.analyze(log_report.parse_records(records_file(tmp, text)))
    h = next((x for x in res["known_causes"] if x["title"] == log_report.SECRETS_IN_CLEAR_TITLE), None)
    check("known cause", h is not None, [x["title"] for x in res["known_causes"]])
    check("high, 6 lines in 2 files", h["severity"] == "HIGH" and h["occurrences"] == 6 and len(h["files"]) == 2, h)
    details = "\n".join(h["details"])
    check("per key and logger", "resolvedPropValue · com.example.vault.CustomConfigProvider: 5 line(s), first at worker-1/connect.log:12" in details
          and "password · com.example.app.DbClient: 1 line(s), first at worker-1/connect.log:15" in details, details)
    check("no secret: none in", log_report.secrets_in_clear([]) == [], "")


def test_secret_registry_duplicate_urls_and_failed_start():
    """🪞 the secret registry group refusing two members with the same URL, 🚫 the worker exiting at startup, and 🧷 a
    ${provider:path:key} placeholder that reached a connector: known causes; a WARN quoting a placeholder is not one"""
    text = ("@@PGFILE@@|connect.log|40|5|5|2026-11-07T10:00:00|2026-11-07T10:10:00\n"
            "@@PGREC@@|ERROR|2|3|4|2026-11-07T10:01:00|2026-11-07T10:06:00\n"
            "[2026-11-07 10:01:00,000] ERROR Found duplicate URLs for secret registry group members. This indicates a "
            "misconfiguration and is common when executing in containers. (io.confluent.kafka.secretregistry.masterelector."
            "kafka.SecretRegistryCoordinator:191)\n"
            "@@PGTS@@|2026-11-07T10:01:00\n"
            "@@PGREC@@|ERROR|2|5|9|2026-11-07T10:01:00|2026-11-07T10:06:00\n"
            "[2026-11-07 10:01:00,010] ERROR Unexpected exception in secret registry group processing thread (io.confluent."
            "kafka.secretregistry.masterelector.kafka.KafkaGroupMasterElector:214)\n"
            "    java.lang.IllegalStateException: The secret registry group contained multiple members advertising the same "
            "URL. Verify that each instance has a unique, routable listener by setting the 'listeners' configuration.\n"
            "@@PGTS@@|2026-11-07T10:01:00\n"
            "@@PGREC@@|ERROR|2|10|14|2026-11-07T10:02:00|2026-11-07T10:07:00\n"
            "[2026-11-07 10:02:00,000] ERROR Failed to start Connect (org.apache.kafka.connect.cli.AbstractConnectCli:178)\n"
            "    org.apache.kafka.connect.errors.ConnectException: Error initializing the secret registry\n"
            "    Caused by: io.confluent.kafka.secretregistry.exceptions.SecretRegistryTimeoutException: Timed out waiting "
            "for join group to complete\n"
            "@@PGTS@@|2026-11-07T10:02:00\n"
            "@@PGREC@@|ERROR|1|20|22|2026-11-07T10:08:00|2026-11-07T10:08:00\n"
            "[2026-11-07 10:08:00,000] ERROR [http-sink|task-0] Task threw an uncaught and unrecoverable exception (x)\n"
            "    org.jose4j.jwt.consumer.InvalidJwtException: JWT processing failed. Additional details: [[17] Unable to "
            "process JOSE object (cause: org.jose4j.lang.JoseException: Invalid JOSE Compact Serialization. Expecting "
            "either 3 or 5 parts for JWS or JWE respectively but was 1.): ${secret:http-sink:token}]\n"
            "@@PGTS@@|2026-11-07T10:08:00\n"
            "@@PGREC@@|WARN|1|30|30|2026-11-07T10:09:00|2026-11-07T10:09:00\n"
            "[2026-11-07 10:09:00,000] WARN The value ${file:/opt/props.properties:user} of key user is kept as it is (x)\n"
            "@@PGTS@@|2026-11-07T10:09:00\n")
    with tempfile.TemporaryDirectory() as tmp:
        res = log_report.analyze(log_report.parse_records(records_file(tmp, text)))
    hints = {h["title"]: h for h in res["known_causes"]}
    dup = hints.get("🪞 Secret registry: duplicate URLs, Connect does not start")
    check("duplicate URLs: both records, critical", dup and dup["occurrences"] == 4 and dup["severity"] == "CRITICAL", dup)
    check("advice names admin.listeners", "admin.listeners" in dup["advice"], dup["advice"])
    start = hints.get("🚫 Connect worker failed to start")
    check("failed to start", start and start["occurrences"] == 2, start)
    ph = hints.get("🧷 Config provider placeholder not resolved")
    check("placeholder: the task error only, not the WARN", ph and ph["occurrences"] == 1, ph)
    check("secret registry cause before the generic ones", list(hints).index(dup["title"]) < list(hints).index(start["title"]),
          list(hints))


def test_cp_version_not_control_center():
    """the images of Control Center next-gen, Prometheus and Alertmanager (2.3.0) are not a Confluent Platform version"""
    comps = {"kafka": {"image": "acr.io/confluentinc/cp-server:8.1.4"},
             "controlcenter": {"image": "acr.io/confluentinc/cp-enterprise-control-center-next-gen:2.3.0"},
             "prometheus": {"image": "acr.io/confluentinc/cp-enterprise-prometheus:2.3.0"},
             "alertmanager": {"image": "acr.io/confluentinc/cp-enterprise-alertmanager:2.3.0"}}
    got = log_report.cp_versions({"kafka_versions": ["8.1.4-ce"]}, [{"environment": {"components": comps}}])
    check("CP 8.1.4 only", got == ["8.1.4"], got)


def test_short_message_level_first():
    """[LEVEL] timestamp [thread] logger method - message (log4j2): the message; the usual layouts unchanged"""
    got = log_report.short_message("[ERROR] 2026-10-09 03:01:46,058 [MultiLicenseBrokerHandler RUNNING] "
                                   "io.confluent.telemetry.events.exporter.http.HttpExporter emit - app=kafka failed")
    check("level first", got == "app=kafka failed", got)
    got = log_report.short_message("[2026-11-02 20:18:21,286] ERROR [etb|task-0] Connection to node 2 failed (org.apache.kafka.clients.NetworkClient:941)")
    check("usual layout", got == "Connection to node 2 failed", got)
    check("plural", (log_report.plural(1, "error"), log_report.plural(1234, "error")) == ("1 error", "1,234 errors"))


def test_task_workers():
    """🖥️ the task runs per worker (rotated files are one worker, shown by their folder), and 🎯 a connector whose errors
    all come from one worker while its tasks also ran elsewhere"""
    def start(t, task):
        return f"@@PGEVT@@|task_start|1|2026-11-07T{t}|{task.rsplit('-', 1)[0]}|{task}\n"
    text = ("@@PGFILE@@|w1/connect.log|10|0|0|2026-11-07T10:00:00|2026-11-07T10:20:00\n" + start("10:00:00", "jdbc-0") + start("10:00:00", "x-0")
            + "@@PGFILE@@|w1/connect.log.1|10|0|0|2026-11-07T09:00:00|2026-11-07T09:20:00\n" + start("09:00:00", "jdbc-1")
            + "@@PGFILE@@|w2/connect.log|10|1|5|2026-11-07T10:00:00|2026-11-07T10:20:00\n"
            "@@PGREC@@|ERROR|5|3|8|2026-11-07T10:11:00|2026-11-07T10:15:00\n"
            "[2026-11-07 10:11:00,000] ERROR [jdbc|task-0] UnknownHostException: db.internal (x)\n"
            "@@PGTS@@|2026-11-07T10:11:00\n" + start("10:10:00", "jdbc-0") + start("10:00:00", "Starting-task with")
            + "@@PGFILE@@|w2/server.log|10|0|0|2026-11-07T10:00:00|2026-11-07T10:20:00\n")
    with tempfile.TemporaryDirectory() as tmp:
        res = log_report.analyze(log_report.parse_records(records_file(tmp, text)))
    tw = res["task_workers"]
    check("workers", tw["workers"] == ["w1", "w2"], tw["workers"])
    runs = {t["task"]: [(r["worker"], r["to"]) for r in t["runs"]] for t in tw["tasks"]}
    check("runs", runs == {"jdbc-1": [("w1", None)], "jdbc-0": [("w1", "2026-11-07T10:10:00"), ("w2", None)], "x-0": [("w1", None)]}, runs)
    jdbc = next(c for c in tw["connectors"] if c["connector"] == "jdbc")
    check("only on w2", jdbc["only_on"] == "w2", jdbc)
    check("card", next(c for c in res["connectors"] if c["connector"] == "jdbc").get("only_on") == "w2")
    check("period", (tw["start"], tw["end"]) == ("2026-11-07T09:00:00", "2026-11-07T10:20:00"), (tw["start"], tw["end"]))
    html = log_report.task_workers_html(tw)
    check("html: a lane per task, a 🎯 block", html.count("class='tw-lane'") == 3 and "class='tw-group'" in html and "tw-tile tw-suspect" in html, html[-600:])
    # an incident that ended before the task moved (and logs of the other worker that start later): no 🎯
    def ev(t, task):
        return {"kind": "task_start", "time": t, "detail": task, "connector": task.rsplit("-", 1)[0]}
    def rec(conn, n, a, b):
        return {"connector": conn, "level": "ERROR", "count": n, "first_ts": a, "last_ts": b}
    files = [{"label": "w1/connect.log", "log_first_ts": "2026-11-02T20:00:00", "log_last_ts": "2026-11-03T16:00:00",
              "records": [rec("etb", 15000, "2026-11-02T20:18:21", "2026-11-02T21:07:19"), rec("both", 50, "2026-11-03T10:00:00", "2026-11-03T11:00:00")],
              "events": [ev("2026-11-02T21:15:07", "etb-0"), ev("2026-11-02T21:15:07", "both-0")]},
             {"label": "w2/connect.log", "log_first_ts": "2026-11-02T21:00:00", "log_last_ts": "2026-11-03T16:00:00", "records": [],
              "events": [ev("2026-11-03T12:19:32", "etb-0"), ev("2026-11-02T21:15:08", "both-1")]}]
    tw2 = log_report.task_workers({"connectors": []}, files)
    only = {c["connector"]: c["only_on"] for c in tw2["connectors"]}
    check("no 🎯 when the task ran elsewhere only after the errors", only == {"etb": None, "both": "w1"}, only)
    both = next(c for c in tw2["connectors"] if c["connector"] == "both")
    check("the overlap is named", "at the same time" in log_report.only_on_text(both) and "both-1 on w2" in log_report.only_on_text(both), log_report.only_on_text(both))
    one = log_report.task_workers({"connectors": []}, [{"label": "a.log", "records": [], "events": [{"kind": "task_start", "time": "2026-11-07T10:00:00", "detail": "a-0", "connector": "a"}]}])
    check("one worker: nothing", one["tasks"] == [] and one["connectors"] == [], one)


def test_data_to_request():
    """📥 the startup logs of a worker without one, the DEBUG logger of the plugin for an error no known cause explains
    (the package of its first frame, not the Connect runtime), nothing about the broker for a database login failure"""
    text = ("@@PGFILE@@|w1/connect.log|900|2|2|2026-11-07T10:00:00|2026-11-07T11:00:00\n"
            "@@PGREC@@|ERROR|1|3|8|2026-11-07T10:05:00|2026-11-07T10:05:00\n"
            "[2026-11-07 10:05:00,000] ERROR [jdbc|task-0] Failed to write the batch (org.apache.kafka.connect.runtime.WorkerSinkTask:1)\n"
            "    org.apache.kafka.connect.errors.ConnectException: weird state\n"
            "@@PGTS@@|2026-11-07T10:05:00\n"
            "@@PGCTX@@|[2026-11-07 10:05:00,000] ERROR [jdbc|task-0] Failed to write the batch (org.apache.kafka.connect.runtime.WorkerSinkTask:1)\n"
            "@@PGCTX@@|\tat org.apache.kafka.connect.runtime.WorkerSinkTask.put(WorkerSinkTask.java:1)\n"
            "@@PGCTX@@|\tat io.confluent.connect.jdbc.sink.JdbcDbWriter.write(JdbcDbWriter.java:69)\n"
            "@@PGREC@@|ERROR|1|9|9|2026-11-07T10:06:00|2026-11-07T10:06:00\n"
            "[2026-11-07 10:06:00,000] ERROR [jdbc|task-0] java.sql.SQLException: ORA-01017: invalid username/password; logon denied (x:1)\n"
            "@@PGTS@@|2026-11-07T10:06:00\n")
    with tempfile.TemporaryDirectory() as tmp:
        files = log_report.parse_records(records_file(tmp, text))
        res = log_report.analyze(files)
        asks = log_report.data_to_request(res, files)
    whats = [x["what"] for x in asks]
    check("startup logs", any(w.startswith("the logs since the last (re)start of connect.log") for w in whats), whats)
    check("never logs at DEBUG", not any("DEBUG" in w for w in whats), whats)
    check("no broker logs for ORA-01017", not any("broker" in w for w in whats), whats)
    check("in the ticket", "### Data to request" in log_report.ticket_markdown(dict(res, data_to_request=asks), "t", "ERROR/FATAL/WARN"))


def test_cluster_events_in_timeline():
    """☸️ the changes of a CFK bundle in the incident timeline: a CR edit links the first ERROR that follows (🔗), a pod
    restart followed by a burst of errors gets 💥"""
    burst = " ".join(f"2026-11-07T10:20:{s:02d}" for s in range(1, 30))
    text = ("@@PGFILE@@|bundle:confluent/connect/logs/connect-0.log|100|2|30|2026-11-07T10:00:00|2026-11-07T11:00:00\n"
            "@@PGREC@@|ERROR|1|5|5|2026-11-07T10:03:00|2026-11-07T10:03:00\n"
            "[2026-11-07 10:03:00,000] ERROR [s3|task-0] boom (x)\n"
            "@@PGTS@@|2026-11-07T10:03:00\n"
            "@@PGREC@@|ERROR|29|9|60|2026-11-07T10:20:01|2026-11-07T10:20:29\n"
            "[2026-11-07 10:20:01,000] ERROR [s3|task-0] Disconnected from node 1 (x)\n"
            f"@@PGTS@@|{burst}\n")
    with tempfile.TemporaryDirectory() as tmp:
        files = log_report.parse_records(records_file(tmp, text))
        files.cluster_events = [
            {"time": "2026-11-07T10:01:00Z", "kind": "Connect", "name": "connect", "what": "Update by kubectl-edit: spec.image", "component": "connect"},
            {"time": "2026-11-07T10:20:00Z", "kind": "Pod", "name": "kafka-1", "what": "container kafka terminated: OOMKilled", "component": "kafka"},
            {"time": "bad", "kind": "Pod", "name": "x"}]
        res = log_report.analyze(files)
    cl = [ev for ev in res["timeline"] if ev.get("cluster")]
    check("two cluster events", [ev["kind"] for ev in cl] == ["config_change", "infra"], cl)
    first = next(ev for ev in res["timeline"] if ev["kind"] == "first_error" and "boom" in ev["text"])
    check("🔗 after the CR edit", (first.get("after") or {}).get("text", "").startswith("☸️ Connect/connect"), first)
    check("💥 after the pod restart", (cl[1].get("effects") or {}).get("occurrences") == 29, cl[1])


def test_cfk_bundle_in_ticket_and_data_to_request():
    """☸️ the section of a CFK bundle in the summary for a ticket (public links only, never the 🔒 internal ones) and its
    data to request in the one 📥 list"""
    bundle = {"label": "/x/case.tgz:bundle", "summary": {"total_issues": 3, "critical": 1, "high": 1, "medium": 1, "low": 0},
              "environment": {"kubernetes_version": "v1.33.4", "cfk_version": "3.1.0"},
              "runbooks": [{"title": "Expired certificate", "occurrences": 2, "advice": "renew it",
                            "links": [{"title": "Manage TLS", "url": "https://docs.confluent.io/x"}],
                            "internal_links": [{"title": "GTS runbook", "url": "https://confluentinc.atlassian.net/wiki/x"}]}],
              "issues": [{"severity": "critical", "category": "Pod Failures", "message": "CrashLoopBackOff", "component": "kafka", "count": 4},
                         {"severity": "medium", "category": "Other", "message": "meh"}],
              "data_to_request": [{"what": "the nodes and the volumes", "why": "a pod cannot be scheduled", "command": "kubectl describe nodes"}],
              "timeline": []}
    text = "@@PGFILE@@|bundle:confluent/kafka/logs/kafka-0.log|10|0|0|2026-11-07T10:00:00|2026-11-07T10:10:00\n"
    with tempfile.TemporaryDirectory() as tmp:
        files = log_report.parse_records(records_file(tmp, text))
        files.cfk_bundles = [bundle]
        res = log_report.analyze(files)
        res["data_to_request"] = log_report.data_to_request(res, files)
        res["_cfk_bundles"] = files.cfk_bundles
    md = log_report.ticket_markdown(res, "t", "ERROR/FATAL/WARN")
    for x in ("### ☸️ CFK support bundle: case.tgz:bundle", "Kubernetes v1.33.4, CFK 3.1.0", "critical 1", "Expired certificate",
              "https://docs.confluent.io/x", "`critical` Pod Failures: CrashLoopBackOff (kafka) ×4", "☸️ the nodes and the volumes",
              "kubectl describe nodes"):
        check(x, x in md, md)
    check("no internal link", "atlassian" not in md and "meh" not in md, md)


def test_cfk_configuration_and_drift():
    """⚙️ the properties rendered by CFK, the configOverrides and the Connector CRs in the configuration of the logs; 🔀 a key
    of the CR whose value differs from the config the worker logged (formats normalized, [hidden] and ${…} skipped)"""
    bundle = {"configuration": {
        "components": {"connect": {"connect": {"source": "confluent/connect/cm/configmaps.yaml",
                                               "files": {"connect.properties": "group.id=connect\nkey.converter=x"},
                                               "overrides": {"server": "consumer.max.poll.records=2000"}}}},
        "connectors": {"orders-sink": {"cr": {"file": "confluent/connect/connector-orders-sink.yaml",
                                              "text": "tasks.max=4\ntopics=orders, refunds\nconnection.password=s3cr3t\n"
                                                      "connection.user=${file:/s/x:user}\nkey.converter=io.confluent.connect.avro.AvroConverter"}}}}}
    text = ("@@PGFILE@@|bundle:confluent/connect/logs/connect-0.log|10|0|0|2026-11-07T10:00:00|2026-11-07T10:10:00\n"
            "@@PGCFG@@|SinkConnectorConfig|[orders-sink|worker]|10|2026-11-07T10:01:10|orders-sink\n"
            "@@PGCFGL@@|tasks.max=2\n@@PGCFGL@@|topics=[orders, refunds]\n@@PGCFGL@@|key.converter=class io.confluent.connect.avro.AvroConverter\n"
            "@@PGCFG@@|JdbcSinkConfig|[orders-sink|task-0]|11|2026-11-07T10:01:11|\n"
            "@@PGCFGL@@|connection.password=[hidden]\n@@PGCFGL@@|connection.user=connect\n")
    with tempfile.TemporaryDirectory() as tmp:
        files = log_report.parse_records(records_file(tmp, text))
        files.cfk_bundles = [bundle]
        res = log_report.analyze(files)
    cfk = [c["title"] for c in res["configuration"] if c["source"] == "cfk"]
    check("cfk configs", cfk == ["connect.properties (rendered by CFK, ConfigMap connect-shared-config)",
                                 "configOverrides.server of the connect CR connect", "Connector CR"], cfk)
    check("drift", [(x["key"], x["cr"], x["logged"]) for x in res["config_drift"]] == [("tasks.max", "4", "2")], res["config_drift"])
    card = next(c for c in res["connectors"] if c["connector"] == "orders-sink") if res["connectors"] else None
    check("text", "🔀 Connector CR and config logged differ (1 key(s)" in log_report.text_summary(res, []))
    check("show-config", "Connector CR" in log_report.show_config(res, "orders-sink"))


def test_cfk_sections_and_verdict():
    """☸️ the sections of a CFK bundle drawn by the log report (one report): KPI tiles, known CFK issues, the issues by
    category with their file page link, the environment; no log coverage (🕰️ of the logs); one verdict for both"""
    bundle = {"label": "/x/case.tgz:bundle", "summary": {"total_issues": 2, "critical": 1, "high": 1, "medium": 0, "low": 0},
              "environment": {"kubernetes_version": "v1.33.4", "cfk_version": "3.1.0", "components": {"kafka": {"image": "cp-server:8.1.0"}}},
              "runbooks": [{"name": "cert", "title": "Expired certificate", "severity": "high", "occurrences": 2, "advice": "renew it", "links": []}],
              "issues": [{"severity": "critical", "category": "Pod Failures", "message": "CrashLoopBackOff", "component": "kafka",
                          "file": "pods.yaml", "viewer": "bundle-cfk-files/001-pods.yaml.html#L3", "line_number": 3,
                          "recommendation": {"summary": "Pod is crashing", "steps": ["kubectl describe pod"]}},
                         {"severity": "high", "category": "Certificate/TLS Issues", "message": "PKIX", "runbooks": ["cert"]}],
              "coverage": {"log_windows": [{"file": "x.log", "pod": "kafka-0"}]},
              "timeline": [{"time": "2026-11-07T10:00:00Z", "kind": "Kafka", "name": "kafka", "what": "Update by kubectl-edit: spec.image"}]}
    text = "@@PGFILE@@|bundle:confluent/kafka/logs/kafka-0.log|10|0|0|2026-11-07T10:00:00|2026-11-07T10:10:00\n"
    with tempfile.TemporaryDirectory() as tmp:
        files = log_report.parse_records(records_file(tmp, text))
        res = log_report.analyze(files)
    res["_cfk_bundles"] = [bundle]
    html = log_report.cfk_sections_html([bundle])
    for x in ("☸️ CFK support bundle: case.tgz:bundle", "Expired certificate", "cp-server:8.1.0",
              "Update by kubectl-edit: spec.image"):
        check(x, x in html, x)
    check("no tiles in the card", '<div class="kpi-card' not in html)
    tiles = "".join(log_report.cfk_kpi_tiles([bundle]))
    check("cfk tiles", "<a class='cfk-kpi' href='#findings' data-bundle='*' data-sev=''>" in tiles and "1 critical, 1 high" in tiles
          and "v1.33.4" in tiles and "3.1.0" in tiles and "🔴 Critical" not in tiles, tiles)
    sev = "".join(log_report.findings_severity_tiles(log_report.cfk_findings([bundle])))
    check("severity tiles", "<a class='sev-kpi' href='#findings' data-sev='CRITICAL'>" in sev and "1 ☸️ CFK" in sev
          and "data-sev='MEDIUM'>" not in sev, sev)
    check("CP tile", "🏷️ CP" in log_report.version_tile({"kafka_versions": []}, [bundle]) and "8.1.0" in log_report.version_tile({}, [bundle]))
    check("CP from -ce", ">8.3.2<" in log_report.version_tile({"kafka_versions": ["8.3.2-ce"]}, []))
    check("Kafka", "🏷️ Kafka" in log_report.version_tile({"kafka_versions": ["4.1.0"]}, []))
    check("no issue list, no log coverage", "Pod Failures" not in html and "kafka-0" not in html and "Log coverage" not in html)
    cards = log_report.cfk_findings([bundle])
    check("cards", [c["severity"] for c in cards] == ["CRITICAL", "HIGH"], cards)
    pod = cards[0]["_view"]
    check("card content", "☸️ Pod Failures" in pod["html"] and "Pod is crashing" in pod["html"]
          and "data-level='0' data-component='kafka'" in pod["html"]
          and "href='bundle-cfk-files/001-pods.yaml.html#L3'" in pod["details"][0], pod)
    check("runbook in card", "📕 <strong>Expired certificate</strong>" in cards[1]["_view"]["details"][0], cards[1])
    check("in findings", any(f.get("_view", {}).get("kind") == "cfk" for f in log_report.analyze(
        (lambda fs: (setattr(fs, "cfk_bundles", [bundle]), fs)[1])(log_report.parse_records(records_file(tempfile.mkdtemp(), text))))["findings"]))
    cls, text = log_report.verdict(res, "ERROR/FATAL/WARN")
    # no record in the logs but issues in the bundle: not a ✅ (#4)
    check("one verdict", cls == "danger" and text.startswith("🔎 No ERROR/FATAL/WARN record in the 1 file(s) of the log digest")
          and "but the CFK bundle has 2 issue(s)" in text
          and "☸️ CFK bundle: 1 critical, 1 high issue(s) of 2, start with Pod Failures" in text, (cls, text))


def test_kb_articles_of_variants():
    kc = log_report.known_causes
    saved = kc._kb_links.get("🔑 Authentication failure")
    kc._kb_links["🔑 Authentication failure"] = [
        {"kb": "https://kb/general", "kb_title": "general"},
        {"kb": "https://kb/ora", "kb_title": "ORA-01017", "pattern": r"ORA-01017"},
        {"kb": "https://kb/mysql", "kb_title": "MySQL", "pattern": r"Access denied for user"},
        {"kb": "https://kb/cloud", "kb_title": "cloud", "fallback": True}]
    try:
        got = kc.links("🔑 Authentication failure", ["java.sql.SQLException: ORA-01017: invalid username/password"])
        check("variant first, then general, no fallback", [a["url"] for a in got["kb_articles"]] == ["https://kb/ora", "https://kb/general"], got)
        check("kb is the first article", got["kb"] == "https://kb/ora" and got["kb_title"] == "ORA-01017", got)
        got = kc.links("🔑 Authentication failure", ["SaslAuthenticationException: Authentication failed"])
        check("no variant: general and fallback", [a["url"] for a in got["kb_articles"]] == ["https://kb/general", "https://kb/cloud"], got)
        check("reading links", log_report.reading_links(got) == [("KB: general", "https://kb/general"), ("KB: cloud", "https://kb/cloud")], got)
    finally:
        if saved is None:
            kc._kb_links.pop("🔑 Authentication failure", None)
        else:
            kc._kb_links["🔑 Authentication failure"] = saved
    check("a single article", kc.links("📜 License error").get("kb") == "https://kb.example/license")
    check("unknown cause", kc.links("no such cause") == {})


def test_log_search_index():
    """🔎 the shards of Search every log line: every line, the time index (a stack trace takes the time of the line
    before, also across a shard), a .gz read decompressed, the budget leaves a file out"""
    import base64
    import gzip
    import log_search
    with tempfile.TemporaryDirectory() as d:
        plain = os.path.join(d, "connect.log")
        with open(plain, "w") as fh:
            fh.write("[2026-10-14 09:00:00,001] INFO start (x)\n"
                     "[2026-10-14 09:00:05,002] ERROR boom (x)\n"
                     "java.lang.IllegalStateException: boom\n"
                     "\tat a.b.C(C.java:1)\n"
                     "[2026-10-14 09:01:00,003] WARN later (x)\n")
        zipped = os.path.join(d, "server.log.gz")
        with gzip.open(zipped, "wt") as fh:
            fh.write("2026-10-14T08:59:00.000Z INFO broker up\n")
        big = os.path.join(d, "big.log")
        with open(big, "w") as fh:
            fh.write("x" * 5000 + "\n")
        report = os.path.join(d, "r-log-report.html")
        entries = [{"label": "connect.log", "path": plain, "comp": "connect", "href": "", "occurrences": 1},
                   {"label": "server.log.gz", "path": zipped, "comp": "kafka", "href": "", "occurrences": 0},
                   {"label": "big.log", "path": big, "comp": "other", "href": "", "occurrences": 0}]
        saved = log_search.SHARD_BYTES
        log_search.SHARD_BYTES = 100  # a shard per ~2 lines: the stack trace is cut
        try:
            ix = log_search.write_index(report, entries, False, budget=1000)
        finally:
            log_search.SHARD_BYTES = saved
        check("two files searched", [f["label"] for f in ix["files"]] == ["connect.log", "server.log.gz"], ix["files"])
        check("the big one left out", [s["label"] for s in ix["skipped"]] == ["big.log"], ix["skipped"])
        check("lines", ix["lines"] == 6, ix["lines"])
        check("period", ix["t0"] == 1791968340 and ix["t1"] == 1791968460, (ix["t0"], ix["t1"]))
        folder = os.path.join(d, "r-log-report-files", "search")

        def shard(name):
            js = open(os.path.join(folder, name)).read()
            o = json.loads(gzip.decompress(base64.b64decode(js.split('","', 1)[1].rsplit('"', 1)[0])))
            pairs, l, t = [], 0, 0
            for i in range(0, len(o["t"]), 2):
                l += o["t"][i]
                t += o["t"][i + 1]
                pairs.append((l, t))
            return o["x"].split("\n"), pairs
        texts, times = [], []
        for name, first, n, _, _ in ix["files"][0]["shards"]:
            x, pairs = shard(name)
            check("lines of the shard", len(x) == n, (name, x))
            texts += x
            times.append((first, pairs))
        check("every line, in order", texts[2] == "java.lang.IllegalStateException: boom" and len(texts) == 5, texts)

        def time_of(line):
            for first, pairs in times:
                local = line - first
                if 0 <= local and (first, pairs) == max((f, p) for f, p in times if f <= line):
                    return max((t for l, t in pairs if l <= local), default=None)
        check("stack trace takes the time before", time_of(2) == 1791968405 and time_of(3) == 1791968405, [time_of(i) for i in range(5)])
        check("next record", time_of(4) == 1791968460, time_of(4))


def make_xlsx(path, rows, date_col=None, images=0):
    """a minimal .xlsx as Excel writes it: shared strings, a date format (numFmtId 22) on date_col, the sheet through
    workbook.xml.rels; rows of str / float (a float in date_col: an Excel date)"""
    import zipfile
    from xml.sax.saxutils import escape
    shared, cells_xml = [], []
    for r, row in enumerate(rows, start=1):
        cells = []
        for c, v in enumerate(row):
            ref = chr(65 + c) + str(r)
            if isinstance(v, float):
                style = ' s="1"' if c == date_col else ""
                cells.append(f'<c r="{ref}"{style}><v>{v}</v></c>')
            else:
                shared.append(v)
                cells.append(f'<c r="{ref}" t="s"><v>{len(shared) - 1}</v></c>')
        cells_xml.append(f'<row r="{r}">{"".join(cells)}</row>')
    ns = 'xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"'
    with zipfile.ZipFile(path, "w") as z:
        z.writestr("[Content_Types].xml", "<Types/>")
        z.writestr("xl/workbook.xml", f'<workbook {ns} xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships">'
                   '<sheets><sheet name="export" sheetId="1" r:id="rId1"/></sheets></workbook>')
        z.writestr("xl/_rels/workbook.xml.rels", '<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">'
                   '<Relationship Id="rId1" Target="worksheets/sheet1.xml" Type="x"/></Relationships>')
        z.writestr("xl/sharedStrings.xml", f'<sst {ns}>' + "".join(f"<si><t>{escape(s)}</t></si>" for s in shared) + "</sst>")
        z.writestr("xl/styles.xml", f'<styleSheet {ns}><cellXfs><xf numFmtId="0"/><xf numFmtId="22"/></cellXfs></styleSheet>')
        z.writestr("xl/worksheets/sheet1.xml", f'<worksheet {ns}><sheetData>{"".join(cells_xml)}</sheetData></worksheet>')
        for i in range(images):
            z.writestr(f"xl/media/image{i + 1}.png", b"\x89PNG")


def test_office_export():
    """📄 logs in a Word document (a paragraph a line, a line break, a tab, the non-breaking spaces) and in an Excel
    export (newest first, Excel dates, level column) back to log lines; a sheet that is not an export gives its rows"""
    import zipfile
    import office_export
    with tempfile.TemporaryDirectory() as d:
        docx = os.path.join(d, "pasted.docx")
        ns = 'xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"'
        body = ("<w:p><w:r><w:t>[2026-10-14 09:00:00,001] ERROR boom (x)</w:t></w:r></w:p>"
                "<w:p><w:r><w:t>java.lang.IllegalStateException: boom</w:t><w:br/><w:tab/><w:t>at a.b.C(C.java:1)</w:t></w:r></w:p>"
                "<w:p/><w:p><w:r><w:t xml:space=\"preserve\">[2026-10-14 09:00:01,000] WARN later</w:t></w:r></w:p><w:p/>")
        with zipfile.ZipFile(docx, "w") as z:
            z.writestr("word/document.xml", f"<w:document {ns}><w:body>{body}</w:body></w:document>")
            z.writestr("word/media/image1.png", b"\x89PNG")
        out = os.path.join(d, "a.log")
        fmt, nb, pictures = office_export.convert(docx, out)
        lines = open(out).read().split("\n")
        check("word", (fmt, nb, pictures) == ("Word", 4, 1), (fmt, nb, pictures))
        check("word lines", lines[:5] == ["[2026-10-14 09:00:00,001] ERROR boom (x)", "java.lang.IllegalStateException: boom",
                                          "\tat a.b.C(C.java:1)", "", "[2026-10-14 09:00:01,000] WARN later"], lines)
        # an export of Kibana, newest first; 45944.375 = 2025-10-14 09:00:00 (days since 1899-12-30)
        xlsx = os.path.join(d, "export.xlsx")
        make_xlsx(xlsx, [["@timestamp", "log.level", "message"],
                         [45944.375 + 1 / 86400, "WARN", "later"],
                         [45944.375, "ERROR", "Task threw an uncaught and unrecoverable exception"]], date_col=0, images=2)
        fmt, nb, pictures = office_export.convert(xlsx, out)
        lines = open(out).read().splitlines()
        check("excel export", (fmt, nb, pictures) == ("Excel export", 2, 2), (fmt, nb, pictures))
        check("excel oldest first, dates", lines == ["[2025-10-14T09:00:00.000] ERROR Task threw an uncaught and unrecoverable exception",
                                                     "[2025-10-14T09:00:01.000] WARN later"], lines)
        plain = os.path.join(d, "lines.xlsx")
        make_xlsx(plain, [["[2026-10-14 09:00:00,001] ERROR boom (x)"], ["[2026-10-14 09:00:02,000] INFO ok"]])
        fmt, nb, _ = office_export.convert(plain, out)
        check("a sheet of log lines", (fmt, nb) == ("Excel", 2) and open(out).read().startswith("[2026-10-14 09:00:00,001] ERROR boom"),
              (fmt, nb, open(out).read()))


def test_share_formats():
    """📤 the summary for a ticket as text to paste in Slack (a table row as a bullet, links "text (url)", nothing escaped: the message box shows &lt; as is) and as HTML
    with inline styles (real tables, a cell with an escaped |, the text escaped)"""
    import share_formats as sf
    md = ("## 🔥 Log analysis: t\n\n**Verdict:** 3 ERROR in `a<b>`\n\n### What to look at first\n\n"
          "| Severity | Known cause | Occurrences | What to do |\n| --- | --- | --- | --- |\n"
          "| HIGH | 🔑 Auth \\| SASL | 3 | check [the KB](https://kb.example/a?x=1&y=2) |\n\n"
          "### Data to request\n\n- **logs**: why\n  - sub item\n\n_Generated by x._\n")
    slack = sf.md_to_slack(md)
    check("slack heading", slack.startswith("*🔥 Log analysis: t*\n"), slack)
    check("slack bold", "*Verdict:* 3 ERROR in `a<b>`" in slack, slack)
    check("slack row", "• HIGH · 🔑 Auth | SASL · Occurrences: 3 · What to do: check the KB (https://kb.example/a?x=1&y=2)" in slack, slack)
    check("slack bullets", "• *logs*: why\n    ◦ sub item" in slack, slack)
    check("slack no table syntax", "| --- |" not in slack and "**" not in slack, slack)
    page = sf.md_to_html(md)
    check("html table", page.count("<th ") == 4 and page.count("<td ") == 4, page)
    check("html cell", ">🔑 Auth | SASL</td>" in page, page)
    check("html escaped code", "a&lt;b&gt;</code>" in page, page)
    check("html link", '<a href="https://kb.example/a?x=1&amp;y=2">the KB</a>' in page, page)
    check("html lists", "<li><b>logs</b>: why</li><ul" in page and "<li>sub item</li></ul>" in page, page)
    check("html italic", "<i>Generated by x.</i>" in page, page)


def test_consumer_leaving_not_a_storm():
    """🔄 a group whose rejoins are a consumer closed on purpose (the short-lived consumers of Oracle CDC, every 30 s) is
    not a storm, also when none of its events is among the 300 noted per kind and file: the digest counts those leaves
    over the whole file (4th column of @@PGEVTN@@); a group with as many real rejoins still is one, and comes first"""
    text = ("@@PGFILE@@|connect.log|1000|1|1|2026-10-22T14:16:00|2026-10-22T15:40:00\n"
            "@@PGREC@@|ERROR|1|5|5|2026-10-22T14:20:00|2026-10-22T14:20:00\n"
            "[2026-10-22 14:20:00,000] ERROR boom (x)\n"
            "@@PGTS@@|2026-10-22T14:20:00\n"
            "@@PGEVT@@|consumer_rejoin|9|2026-10-22T14:30:00|sink|connect-sink · rebalance failed due to 'The coordinator is not aware of this member.'\n"
            "@@PGEVTN@@|consumer_rejoin|cdc-orcl-39-T24-FUSP|140|140\n"
            "@@PGEVTN@@|consumer_rejoin|connect-sink|140|0\n"
            "@@PGEVTN@@|consumer_rejoin|old-digest-group|20\n")
    with tempfile.TemporaryDirectory() as tmp:
        res = log_report.analyze(log_report.parse_records(records_file(tmp, text)))
    rows = {r["who"]: r for r in res["lifecycle"]["rows"]}
    cdc = rows["cdc-orcl-39-T24-FUSP"]
    check("leaving: not a storm", not cdc["storm"] and cdc["leaving"], cdc)
    check("leaving: its reason from the counts", cdc["reason"] == "consumer pro-actively leaving the group (140 of 140)", cdc["reason"])
    check("real rejoins: a storm", rows["connect-sink"]["storm"], rows["connect-sink"])
    check("a digest without the 4th column: a storm as before", rows["old-digest-group"]["storm"], rows["old-digest-group"])
    order = [r["who"] for r in res["lifecycle"]["rows"]]
    check("the leaving group last", order[-1] == "cdc-orcl-39-T24-FUSP", order)


def test_restart_loop():
    """🔁 a worker that failed to start again and again (ERROR Failed to start Connect, its rotated files merged), a process
    stopped every few minutes: a restart loop, first in the 🔄 table, in its text and in the verdict; two stops or two failed
    starts are not one"""
    def failed(f, n, t0):
        return "".join(f"@@PGEVT@@|process_start_failed|{10 + i}|2026-11-07T{t0 + i // 6:02d}:{i % 6 * 10 + 5:02d}:00||Kafka Connect failed to start\n"
                       f"@@PGEVT@@|process_stop|{11 + i}|2026-11-07T{t0 + i // 6:02d}:{i % 6 * 10 + 5:02d}:01||Kafka Connect worker stopping\n"
                       for i in range(n)) + f"@@PGEVTN@@|process_start_failed|connect|{n}\n@@PGEVTN@@|process_stop|connect|{n}\n"
    err = ("@@PGREC@@|ERROR|1|5|5|2026-11-07T10:00:00|2026-11-07T10:00:00\n"
           "[2026-11-07 10:00:00,000] ERROR Failed to start Connect (org.apache.kafka.connect.cli.AbstractConnectCli:178)\n"
           "@@PGTS@@|2026-11-07T10:00:00\n")
    text = ("@@PGFILE@@|w1/connect.log.1|1000|1|0|2026-11-07T10:00:00|2026-11-07T10:20:00\n" + err + failed("", 2, 10)
            + "@@PGFILE@@|w1/connect.log|1000|1|0|2026-11-07T11:00:00|2026-11-07T11:20:00\n" + err + failed("", 2, 11)
            # another worker: two failed starts only
            + "@@PGFILE@@|w2/connect.log|1000|1|0|2026-11-07T10:00:00|2026-11-07T10:20:00\n" + err + failed("", 2, 10)
            # a broker stopped every 10 min, four times: a loop; another one stopped twice is not
            + "@@PGFILE@@|b1/server.log|1000|1|0|2026-11-07T10:00:00|2026-11-07T11:00:00\n" + err
            + "".join(f"@@PGEVT@@|process_stop|{i}|2026-11-07T10:{i * 10:02d}:00||Kafka broker shutting down\n" for i in range(4))
            + "@@PGEVTN@@|process_stop|broker|4\n"
            + "@@PGFILE@@|b2/server.log|1000|1|0|2026-11-07T10:00:00|2026-11-07T11:00:00\n" + err
            + "".join(f"@@PGEVT@@|process_stop|{i}|2026-11-07T10:{i * 10:02d}:00||Kafka broker shutting down\n" for i in range(2))
            + "@@PGEVTN@@|process_stop|broker|2\n")
    with tempfile.TemporaryDirectory() as tmp:
        res = log_report.analyze(log_report.parse_records(records_file(tmp, text)))
    loops = {(lp["worker"], lp["who"]): lp for lp in res["lifecycle"]["loops"]}
    check("the loops", set(loops) == {("w1/connect.log", "connect"), ("b1/server.log", "broker")}, loops)
    w1 = loops[("w1/connect.log", "connect")]
    check("rotated files merged", w1["failed"] == 4 and w1["first"] == "2026-11-07 10:05:00" and w1["last"] == "2026-11-07 11:15:00", w1)
    b1 = loops[("b1/server.log", "broker")]
    check("broker stopped every 10 min", b1["failed"] == 0 and b1["stops"] == 4 and b1["every_seconds"] == 600, b1)
    check("loop text", log_report.restart_loop_text(w1).startswith("Kafka Connect (w1/connect.log) failed to start 4 times, 2026-11-07 10:05:00 → 11:15:00"),
          log_report.restart_loop_text(w1))
    first = res["lifecycle"]["rows"][0]
    check("failed starts first, with the loop badge", first["kind"] == "process_start_failed" and first["loop"], first)
    text_out = "\n".join(log_report.lifecycle_text(res["lifecycle"]))
    check("in the text", "🔁 RESTART LOOP Kafka Connect (w1/connect.log) failed to start 4 times" in text_out, text_out)
    check("in the verdict", "🔁 Restart loop: Kafka Connect (w1/connect.log) failed to start 4 times" in log_report.logs_verdict(res, "ERROR")[1],
          log_report.logs_verdict(res, "ERROR"))
    check("in the HTML", "🔁 Restart loop: Kafka Connect (w1/connect.log)" in log_report.lifecycle_html(res["lifecycle"]), "")
    tl = [ev["text"] for ev in res["timeline"] if ev["text"].startswith("💥 Kafka Connect failed")]
    check("failed starts in the timeline", len(tl) >= 1, tl)


def test_verdict_box_and_bare_exception():
    """🚨 the verdict of the HTML report: the headline, then a line per finding (👉 start with, 🔁 restart loop), each a link;
    the text verdict stays one sentence. 📍 an exception without a message (WakeupException): its card says where it was
    thrown and the message of the log line that reported it"""
    stack = ("org.apache.kafka.common.errors.WakeupException\n"
             "\tat org.apache.kafka.clients.consumer.internals.ConsumerNetworkClient.maybeTriggerWakeup(ConsumerNetworkClient.java:531)\n"
             "\tat org.apache.kafka.clients.consumer.internals.ConsumerNetworkClient.poll(ConsumerNetworkClient.java:295)\n"
             "\tat com.example.registry.GroupCoordinator.poll(GroupCoordinator.java:124)\n"
             "\tat java.base/java.lang.Thread.run(Thread.java:840)")
    check("thrown at", log_report.thrown_at(stack) == "ConsumerNetworkClient.maybeTriggerWakeup(ConsumerNetworkClient.java:531)"
          " ← GroupCoordinator.poll(GroupCoordinator.java:124)", log_report.thrown_at(stack))
    check("no stack", log_report.thrown_at("boom") == "")
    # the record keeps 3 frames (indented by the digest), its context (numbered) the whole stack
    head_line = "[2026-11-07 10:00:00,000] ERROR Unexpected exception in group processing thread (com.example.registry.Elector:214)"
    rec_lines = [head_line, "    " + stack.splitlines()[0]] + ["        " + l.strip() for l in stack.splitlines()[1:3]]
    ctx_lines = [f"@@PGCTX@@|{i + 1:6d} {'▶' if i == 0 else ' '} {l}" for i, l in enumerate([head_line] + stack.splitlines())]
    text = ("@@PGFILE@@|connect.log|1000|1|0|2026-11-07T10:00:00|2026-11-07T11:00:00\n"
            "@@PGREC@@|ERROR|4|5|10|2026-11-07T10:00:00|2026-11-07T10:30:00\n"
            + "\n".join(rec_lines) + "\n@@PGTS@@|2026-11-07T10:00:00 2026-11-07T10:30:00\n" + "\n".join(ctx_lines) + "\n"
            + "".join(f"@@PGEVT@@|process_start_failed|{i}|2026-11-07T10:{i * 10:02d}:00||Kafka Connect failed to start\n" for i in range(3))
            + "@@PGEVTN@@|process_start_failed|connect|3\n")
    with tempfile.TemporaryDirectory() as tmp:
        res = log_report.analyze(log_report.parse_records(records_file(tmp, text)))
    cls, head, lines = log_report.verdict_parts(res, "ERROR")
    check("verdict lines", [l["icon"] for l in lines] == ["👉", "🔁"], lines)
    box = log_report.verdict_box_html(cls, head, lines)
    check("box: headline and links", "<span class='vd-head'>🚨 4 ERROR/FATAL occurrence(s)" in box and "href='#lc-section'" in box, box)
    check("text: one sentence", log_report.verdict(res, "ERROR")[1].startswith("🚨 4 ERROR/FATAL occurrence(s), 1 distinct record(s) in 1 file(s): start with "),
          log_report.verdict(res, "ERROR")[1])
    rows = log_report.chain_rows(log_report.killed_task_chains([(0, res["files"][0], r) for r in res["files"][0]["records"]]), 3, "high", {})
    check("bare exception: thrown at and logged as", "📍 thrown at" in rows[0] and "GroupCoordinator.poll(GroupCoordinator.java:124)" in rows[0] and "Unexpected exception in group processing thread" in rows[0], rows)


def test_overlapping_copy_and_worker_names():
    """✂️ an overlapping copy of another input (analyze logs --same-source) is the worker of that one: no second worker in
    🖥️ Tasks by worker, no task "moving" between the two; 🖥️ the worker names shown are the part that differs"""
    with tempfile.TemporaryDirectory() as tmp:
        same = os.path.join(tmp, "same-source")
        with open(same, "w") as fh:
            fh.write("/data/s3-sink-log (1).txt\t/data/s3-sink-log.txt\t4936\t65\n")
        try:
            log_report.read_same_source(same)
            check("alias", log_report.worker_of("/data/s3-sink-log (1).txt") == log_report.worker_of("/data/s3-sink-log.txt"))
            files = [{"label": "/data/s3-sink-log.txt"}, {"label": "/data/s3-sink-log (1).txt"}]
            log_report.shorten_labels(files)
            check("alias after the labels are shortened", log_report.SAME_SOURCE == {"s3-sink-log (1).txt": "s3-sink-log.txt"}
                  and log_report.OVERLAPS[0]["kept_lines"] == 65, log_report.SAME_SOURCE)
            check("overlaps note", "only its 65 other lines were read" in log_report.overlaps_html(), log_report.overlaps_html())
        finally:
            log_report.SAME_SOURCE.clear()
            log_report.OVERLAPS.clear()
    names = log_report.worker_short_names
    check("short: rotated pods", list(names(["b/pods/connect-0/connect.log", "b/pods/connect-1/connect.log"]).values())
          == ["…connect-0", "…connect-1"], names(["b/pods/connect-0/connect.log", "b/pods/connect-1/connect.log"]))
    check("short: long file names", list(names(["acme.s3-sink.v2-PROD-log (1) 1.txt", "acme.s3-sink.v2-PROD-log.txt"]).values())
          == ["…PROD-log (1) 1.txt", "…PROD-log.txt"], names(["acme.s3-sink.v2-PROD-log (1) 1.txt", "acme.s3-sink.v2-PROD-log.txt"]))
    check("short: already short", names(["w1", "w2"]) == {"w1": "w1", "w2": "w2"})
    check("short: one worker", names(["connect.log"]) == {"connect.log": "connect.log"})


def test_member_eviction():
    """🚪 the members of a consumer group removed by the group coordinator (broker log): a 🔄 row per group with the
    timeout as its reason, tied to the sink connector of a connect-<name> group, and in the timeline, not a 💥 trigger"""
    text = ("@@PGFILE@@|broker.log|1000|1|1|2026-11-07T10:00:00|2026-11-07T11:00:00\n"
            "@@PGREC@@|ERROR|1|1|1|2026-11-07T10:40:00|2026-11-07T10:40:00\n"
            "[2026-11-07 10:40:00,000] ERROR boom (x)\n"
            "@@PGTS@@|2026-11-07T10:40:00\n"
            "@@PGEVT@@|member_eviction|5|2026-11-07T10:30:05|s3-sink|connect-s3-sink · rebalance timeout (did not rejoin)\n"
            "@@PGEVT@@|member_eviction|6|2026-11-07T10:31:05|s3-sink|connect-s3-sink · rebalance timeout (did not rejoin)\n"
            "@@PGEVT@@|member_eviction|7|2026-11-07T10:32:00||payments · session timeout (no heartbeat)\n"
            "@@PGEVTN@@|member_eviction|connect-s3-sink|2\n"
            "@@PGEVTN@@|member_eviction|payments|1\n")
    with tempfile.TemporaryDirectory() as tmp:
        res = log_report.analyze(log_report.parse_records(records_file(tmp, text)))
    rows = {r["who"]: r for r in res["lifecycle"]["rows"] if r["kind"] == "member_eviction"}
    check("a row per group", set(rows) == {"connect-s3-sink", "payments"}, rows)
    s3 = rows["connect-s3-sink"]
    check("count and reason", s3["count"] == 2 and s3["reason"] == "rebalance timeout (did not rejoin)", s3)
    check("tied to its connector", log_report.lifecycle_connector(s3) == "s3-sink", s3)
    check("not a storm", not s3["storm"], s3)
    tl = [ev for ev in res["timeline"] if ev["text"].startswith("🚪")]
    check("in the timeline", len(tl) == 3 and all(ev["kind"] == "lifecycle" for ev in tl), tl)
    check("timeline text", any(ev["text"] == "🚪 members of group payments removed by the coordinator: session timeout (no heartbeat)"
                               for ev in tl), [ev["text"] for ev in tl])
    check("text summary", any("group members removed by the coordinator" in x for x in log_report.lifecycle_text(res["lifecycle"])),
          log_report.lifecycle_text(res["lifecycle"]))


def test_broker_signals():
    """🐢 the signals of a broker under pressure (INFO / WARN lines): a row per kind and broker with the partitions they
    happen to most, a storm when they repeat, the bursts on the timeline (💥 after-effects), their own text block and table"""
    evs = "".join(f"@@PGEVT@@|isr_shrink|{10 + i}|2026-11-07T10:{i:02d}:00||broker 1 · orders-{i % 2} (1,2,3 -> 1,3)\n" for i in range(12))
    text = ("@@PGFILE@@|broker-1/server.log|1000|1|1|2026-11-07T10:00:00|2026-11-07T11:00:00\n"
            "@@PGREC@@|ERROR|1|1|1|2026-11-07T10:40:00|2026-11-07T10:40:00\n"
            "[2026-11-07 10:40:00,000] ERROR boom (x)\n"
            "@@PGTS@@|2026-11-07T10:40:00\n" + evs +
            "@@PGEVT@@|log_cleaner|50|2026-11-07T10:30:00||log cleaner · thread died\n"
            "@@PGEVT@@|response_dropped|51|2026-11-07T10:31:00||broker · client gone before the response\n"
            "@@PGEVTN@@|isr_shrink|broker 1|12\n@@PGEVTN@@|log_cleaner|log cleaner|1\n@@PGEVTN@@|response_dropped|broker|1\n")
    with tempfile.TemporaryDirectory() as tmp:
        res = log_report.analyze(log_report.parse_records(records_file(tmp, text)))
    rows = {(r["kind"], r["who"]): r for r in res["lifecycle"]["rows"]}
    isr = rows.get(("isr_shrink", "broker 1"))
    check("an ISR row for broker 1", isr and isr["count"] == 12, rows.keys())
    check("its partitions as reason", isr and isr["reason"] == "orders-0 ×6, orders-1 ×6", isr)
    check("12 in an hour: a storm", isr and isr["storm"], isr)
    check("a broker without id: its file", any(k == "response_dropped" and w.startswith("broker (") and w.endswith("server.log)")
                                              for k, w in rows), rows.keys())
    # the log cleaner lines name no broker: its file (two brokers, two rows)
    cleaner = [r for (k, w), r in rows.items() if k == "log_cleaner" and w.startswith("log cleaner (") and w.endswith("server.log)")]
    check("the log cleaner, not a storm", cleaner and not cleaner[0]["storm"], rows.keys())
    tl = [ev["text"] for ev in res["timeline"]]
    check("ISR shrinks on the timeline, one burst", sum(t.startswith("📉") for t in tl) == 1
          and any(t.startswith("📉 12 ISR shrinks on broker 1 in 11 min (orders-0, orders-1)") for t in tl), tl)
    check("log cleaner on the timeline", any(t.startswith("🧽 1 log cleaner failure on log cleaner (") for t in tl), tl)
    check("a single response dropped is not on the timeline", not any(t.startswith("📭") for t in tl), tl)
    bt = log_report.broker_signals_text(res["lifecycle"])
    check("broker text block", bt and bt[0].startswith("🐢") and any("🌀 STORM broker 1: 12 ISR shrinks" in x for x in bt), bt)
    check("not in the restarts block", not any("ISR" in x for x in log_report.lifecycle_text(res["lifecycle"])),
          log_report.lifecycle_text(res["lifecycle"]))
    md = log_report.ticket_markdown(res, "t", "ERROR")
    check("broker table in the ticket", "### Broker signals" in md and "orders-0 ×6" in md, md[-800:])


def test_tier_upload_retries():
    """☁️ Tiered Storage uploads retried by a broker (INFO lines only, the cause added by the digest from the exception
    lines): a broker signal row with the partition and the cause, the precise known cause (S3 server-side encryption
    refused by a store without KMS) over the generic one, and the generic one for any other cause"""
    kms = "AmazonS3Exception: Server side encryption specified but KMS is not configured (KMS not configured for a server side encrypted objects)"
    evs = "".join(f"@@PGEVT@@|tier_upload_retry|{10 + i}|2026-11-30T12:{i:02d}:00||broker · tiered-0 ({kms})\n" for i in range(12))
    text = ("@@PGFILE@@|broker/server.log|1000|1|1|2026-11-30T12:00:00|2026-11-30T13:00:00\n"
            "@@PGREC@@|ERROR|1|1|1|2026-11-30T12:40:00|2026-11-30T12:40:00\n"
            "[2026-11-30 12:40:00,000] ERROR boom (x)\n"
            "@@PGTS@@|2026-11-30T12:40:00\n" + evs +
            "@@PGEVTN@@|tier_upload_retry|broker|240\n")
    with tempfile.TemporaryDirectory() as tmp:
        res = log_report.analyze(log_report.parse_records(records_file(tmp, text)))
    rows = [r for r in res["lifecycle"]["rows"] if r["kind"] == "tier_upload_retry"]
    check("one Tiered Storage row", len(rows) == 1 and rows[0]["count"] == 240, rows)
    r = rows[0] if rows else {}
    check("its partition and cause as reason", r.get("reason") == "tiered-0 ×12 · " + kms, r.get("reason"))
    check("the precise known cause", r.get("known_cause") == "☁️ Tiered Storage: server-side encryption refused by the object store",
          r.get("known_cause"))
    check("a storm (240 in an hour)", r.get("storm"), r)
    bt = log_report.broker_signals_text(res["lifecycle"])
    check("broker text block, first, with the advice", len(bt) > 2 and "Tiered Storage uploads retried" in bt[1]
          and "confluent.tier.s3.sse.algorithm=none" in bt[2], bt)
    check("not in the restarts block", not any("Tiered" in x for x in log_report.lifecycle_text(res["lifecycle"])),
          log_report.lifecycle_text(res["lifecycle"]))
    # another cause: the generic known cause
    check("generic known cause", log_report.signal_known_cause("TierObjectStoreRetriableException: Failed to upload segment · "
                                                               "AmazonS3Exception: The specified bucket does not exist")
          == "☁️ Tiered Storage uploads failing")
    # the healthy lines of the archiver are not INFO anomalies covered by the signal, the retries are
    covered = [k for rx, k in log_report.INFO_COVERED if rx.search(
        "retrying ArchiveTask(UDs00NkfRJWUEjVpIwJlTw:tiered-0, state=kafka.tier.tasks.archive.Upload, epoch=0, cancelled=false) after 3000ms")]
    check("INFO template covered", covered == ["tier_upload_retry"], covered)
    check("healthy archiver lines not covered", not any(rx.search("Sum of TierArchiver lag of all partitions: 0") or
                                                       rx.search("established leadership for x:_confluent-telemetry-metrics-10")
                                                       for rx, _ in log_report.INFO_COVERED))


def test_cluster_layout():
    """🗺️ kafka-topics --describe and 💽 kafka-log-dirs outputs (the broker_pressure sample): found by the triage, leaders
    and disk per broker, the findings (offline log dir, under-replicated, non-preferred leaders, disk skew)"""
    import bundle_triage
    import cluster_layout
    here = os.path.join(os.path.dirname(os.path.abspath(__file__)), "samples", "broker-pressure")
    topics, dirs = os.path.join(here, "kafka-topics-describe.txt"), os.path.join(here, "kafka-log-dirs.txt")
    check("triage: topics describe", bundle_triage.kind_of("topics.txt", topics) == "topic_describe")
    check("triage: log dirs", bundle_triage.kind_of("dirs.txt", dirs) == "log_dirs")
    check("triage: a broker log is neither", bundle_triage.kind_of("server.log", os.path.join(here, "broker-1", "server.log")) is None)
    res = cluster_layout.analyze([("topics.txt", topics), ("dirs.txt", dirs)])
    b = {x["id"]: x for x in res["brokers"]}
    check("31 partitions of 4 topics", res["partitions"] == 31 and res["topics"] == 4, res)
    check("leaders per broker", (b[1]["leaders"], b[2]["leaders"], b[3]["leaders"]) == (11, 4, 16), b)
    check("non-preferred leaders of broker 2", b[2]["not_preferred"] == 6, b[2])
    texts = [f["severity"] + " " + f["text"] for f in res["findings"]]
    check("offline log dir first", texts[0].startswith("HIGH broker 3: log dir /var/lib/kafka/data2 has an error"), texts)
    check("under-replicated", any(t.startswith("MEDIUM 3 under-replicated partition(s) of 31") for t in texts), texts)
    check("disk skew", any("Disk usage skew: broker 1 uses 18.4 GB" in t for t in texts), texts)
    check("rf 1", res["rf1_topics"] == ["audit"], res["rf1_topics"])
    # an offline partition and a partition under min.insync.replicas
    with tempfile.TemporaryDirectory() as tmp:
        p = os.path.join(tmp, "t.txt")
        with open(p, "w") as fh:
            fh.write("Topic: t\tTopicId: x\tPartitionCount: 2\tReplicationFactor: 3\tConfigs: min.insync.replicas=2\n"
                     "\tTopic: t\tPartition: 0\tLeader: none\tReplicas: 1,2,3\tIsr: \n"
                     "\tTopic: t\tPartition: 1\tLeader: 1\tReplicas: 1,2,3\tIsr: 1\n")
        r2 = cluster_layout.analyze([("t.txt", p)])
    check("offline: critical", r2["findings"][0]["severity"] == "CRITICAL" and r2["offline"] == ["t-0"], r2["findings"])
    check("under min ISR", r2["under_min_isr"] == ["t-0", "t-1"], r2)


def test_jvm_dumps():
    """🧵 the thread dumps of the triage analyzed in the log report (the read_path of the run when no copy is kept, the
    full thread report written), each dump on the timeline; 🔬 the heap dumps listed with their command"""
    import jvm_dumps
    samples = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "thread-analyzer", "samples")
    files = [os.path.join(samples, f"jdk21-scenario-{i}.txt") for i in (1, 2, 3)]
    of = {"files": [{"label": f"b/td-{i}.txt", "path": None, "read_path": p, "kind": "thread_dump"} for i, p in enumerate(files, 1)]
                   + [{"label": "b/heap.hprof", "path": "/x/heap.hprof", "kind": "heap_dump", "bytes": 2048}],
          "commands": [{"kind": "thread_dump", "folder": "b", "files": ["b/td-1.txt", "b/td-2.txt", "b/td-3.txt"], "command": "playground analyze thread-dump -f …"},
                       {"kind": "heap_dump", "folder": "b", "files": ["b/heap.hprof"], "command": "playground analyze heap-dump -f /x/heap.hprof"}]}
    with tempfile.TemporaryDirectory() as tmp:
        groups = jvm_dumps.thread_dumps(of, tmp, "case")
        check("one group, 3 dumps of the same JVM", len(groups) == 1 and len(groups[0]["dumps"]) == 3 and groups[0]["same_jvm"] == 3, groups)
        check("deadlock first", groups[0]["findings"][0]["severity"] == "CRITICAL" and "Deadlock" in groups[0]["findings"][0]["text"], groups[0]["findings"])
        check("thread report written", os.path.isfile(os.path.join(tmp, "case-thread-dumps.html")), os.listdir(tmp))
        check("labels of the dumps", groups[0]["dumps"][0]["file"] == "b/td-1.txt", groups[0]["dumps"][0])
    tl = jvm_dumps.timeline_events(groups)
    check("a timeline event per dump", len(tl) == 3 and tl[0]["text"].startswith("🧵 thread dump #1 (47 threads): CRITICAL Deadlock"), tl)
    heaps = jvm_dumps.heap_dumps(of)
    check("heap dump listed", heaps == [{"file": "b/heap.hprof", "bytes": 2048, "command": "playground analyze heap-dump -f /x/heap.hprof"}], heaps)
    res = {"summary": {}, "thread_dumps": groups, "heap_dumps": heaps}
    cls, text = log_report.dumps_verdict(res, "ok", "✅ fine.")
    check("verdict", cls == "danger" and "🧵 thread dumps:" in text and "🔬 1 heap dump(s)" in text, (cls, text))
    gone = jvm_dumps.thread_dumps({"files": [{"label": "x", "path": None, "read_path": "/nope"}],
                                   "commands": [{"kind": "thread_dump", "files": ["x"], "command": "c"}]})
    check("files gone: an error, not an exception", gone[0].get("error") == "the files are no longer on disk", gone)


def test_connect_without_mdc():
    """⚠️ a Connect log whose task lines have no [connector|task-0] context is reported, not one that has it (also
    with a scope, [c|task-0|redoLog]), nor a broker log, nor a Connect log with too few task lines to tell"""
    with tempfile.TemporaryDirectory() as d:
        task_lines = ("[2026-10-14 09:00:00,001] INFO {ctx}Instantiated task orders-sink-0 with version 1 (org.apache.kafka.connect.runtime.Worker:1)\n"
                      "[2026-10-14 09:00:00,002] INFO {ctx}Creating task orders-sink-0 (org.apache.kafka.connect.runtime.Worker:1)\n"
                      "[2026-10-14 09:00:01,003] INFO {ctx}WorkerSinkTask{{id=orders-sink-0}} Sink task finished initialization and its start (x:1)\n")
        paths = {}
        for name, ctx in (("without/connect.log", ""), ("with/connect.log", "[orders-sink|task-0] "),
                          ("scoped/connect.log", "[orders-sink|task-0|redoLog] ")):
            paths[name] = os.path.join(d, name.replace("/", "-"))
            with open(paths[name], "w") as fh:
                fh.write(task_lines.format(ctx=ctx))
        paths["few/connect.log"] = os.path.join(d, "few.log")
        with open(paths["few/connect.log"], "w") as fh:
            fh.write(task_lines.format(ctx="").splitlines(True)[0])
        paths["broker/server.log"] = os.path.join(d, "server.log")
        with open(paths["broker/server.log"], "w") as fh:
            fh.write(task_lines.format(ctx=""))
        sources = os.path.join(d, "sources")
        with open(sources, "w") as fh:
            fh.writelines(f"{label}\t{path}\t1\n" for label, path in paths.items())
        out = log_report.connect_without_mdc(sources, [])
        check("only the Connect log without context", [i["file"] for i in out] == ["without/connect.log"], out)
        check("its task lines", out[0]["task_lines"] == 3, out)
        res = {"summary": {"connect_without_mdc": out}}
        check("warning text", "No connector context (MDC)" in log_report.mdc_text(out) and "connect.log" in log_report.mdc_text(out))
        check("fix", "%X{connector.context}" in log_report.MDC_HOW and res)


def test_connector_class_from_loggers():
    """🔎 no "Instantiated connector" line nor config: the class of a connector from the loggers of the lines of its tasks
    (the longest prefix wins, a shared package decides nothing), marked inferred, no support badge; the class of an
    "Instantiated connector" line wins; an unknown plugin: its package"""
    def rec(conn, t):
        return (f"@@PGREC@@|ERROR|1|3|3|2026-11-07T10:0{t}:00|2026-11-07T10:0{t}:00\n"
                f"[2026-11-07 10:0{t}:00,000] ERROR [{conn}|task-0] boom (x)\n@@PGTS@@|2026-11-07T10:0{t}:00\n")

    def lg(conn, logger):
        return f"@@PGEVT@@|plugin_logger|1|2026-11-07T10:00:00|{conn}|{logger}\n"
    text = ("@@PGFILE@@|connect.log|20|4|4|2026-11-07T10:00:00|2026-11-07T10:10:00\n"
            + rec("hdfs", 1) + rec("cdc", 2) + rec("jdbc", 3) + rec("acme", 4) + rec("versioned", 5)
            + lg("hdfs", "org.apache.hadoop.ipc.Client") + lg("hdfs", "io.confluent.connect.hdfs3.TopicPartitionWriter")
            + lg("cdc", "io.debezium.util.Threads") + lg("cdc", "io.debezium.connector.postgresql.connection.PostgresConnection")
            + lg("jdbc", "io.confluent.connect.jdbc.util.CachedConnectionProvider") + lg("jdbc", "io.confluent.connect.jdbc.sink.JdbcSinkTask")
            + lg("acme", "io.confluent.license.LicenseManager") + lg("acme", "com.acme.kafka.connect.foo.FooTask")
            + lg("versioned", "io.confluent.connect.jdbc.sink.JdbcSinkTask")
            + "@@PGEVT@@|plugin_version|1|2026-11-07T10:00:00|versioned|10.8.4 io.confluent.connect.s3.S3SinkConnector\n")
    with tempfile.TemporaryDirectory() as tmp:
        res = log_report.analyze(log_report.parse_records(records_file(tmp, text)))
    cards = {c["connector"]: c for c in res["connectors"]}
    check("hdfs3", cards["hdfs"].get("class") == "io.confluent.connect.hdfs3.Hdfs3SinkConnector", cards["hdfs"])
    check("hdfs3 evidence", cards["hdfs"].get("class_inferred_from") == "io.confluent.connect.hdfs3", cards["hdfs"])
    check("debezium postgres", cards["cdc"].get("class") == "io.debezium.connector.postgresql.PostgresConnector", cards["cdc"])
    check("jdbc sink", cards["jdbc"].get("class") == "io.confluent.connect.jdbc.JdbcSinkConnector", cards["jdbc"])
    check("no support badge", not cards["jdbc"].get("support") and not cards["jdbc"].get("versions"), cards["jdbc"])
    check("unknown plugin: its package", not cards["acme"].get("class") and cards["acme"].get("plugin_package") == "com.acme.kafka.connect.foo", cards["acme"])
    check("Instantiated wins", cards["versioned"]["class"] == "io.confluent.connect.s3.S3SinkConnector"
          and not cards["versioned"].get("class_inferred_from"), cards["versioned"])
    html = log_report.connectors_health_html(res["connectors"])
    check("card says inferred", "inferred from its log lines" in html and "Hdfs3SinkConnector" in html, "")
    check("card shows the package", "com.acme.kafka.connect.foo" in html, "")
    check("text", any("🔎 JdbcSinkConnector (inferred" in x for x in log_report.connectors_text(res["connectors"], top=10)),
          log_report.connectors_text(res["connectors"], top=10))


def test_jdbc_database_without_url():
    """🗄️ the database of a JDBC connector without connection.url: its SQL dialect (sink and source wording), else the
    exception of its driver; not for a connector of another plugin; the icon follows"""
    def rec(conn, t, msg):
        return (f"@@PGREC@@|ERROR|1|3|3|2026-11-07T10:0{t}:00|2026-11-07T10:0{t}:00\n"
                f"[2026-11-07 10:0{t}:00,000] ERROR [{conn}|task-0] {msg} (x)\n@@PGTS@@|2026-11-07T10:0{t}:00\n")
    text = ("@@PGFILE@@|connect.log|20|4|4|2026-11-07T10:00:00|2026-11-07T10:10:00\n"
            + rec("sink", 1, "boom") + rec("source", 2, "boom") + rec("pg", 3, "org.postgresql.util.PSQLException: ERROR: deadlock")
            + rec("s3", 4, "com.microsoft.sqlserver.jdbc.SQLServerException: x")
            + "@@PGEVT@@|plugin_logger|1|2026-11-07T10:00:00|sink|io.confluent.connect.jdbc.sink.JdbcSinkTask\n"
            + "@@PGEVT@@|connector_hint|1|2026-11-07T10:00:00|sink|dialect SqlServerDatabaseDialect\n"
            + "@@PGEVT@@|connector_hint|1|2026-11-07T10:00:00|source|dialect PostgreSql\n"
            + "@@PGEVT@@|plugin_logger|1|2026-11-07T10:00:00|pg|io.confluent.connect.jdbc.sink.JdbcDbWriter\n"
            + "@@PGEVT@@|plugin_version|1|2026-11-07T10:00:00|s3|10.5.13 io.confluent.connect.s3.S3SinkConnector\n")
    with tempfile.TemporaryDirectory() as tmp:
        res = log_report.analyze(log_report.parse_records(records_file(tmp, text)))
    cards = {c["connector"]: c for c in res["connectors"]}
    check("sink dialect", (cards["sink"].get("jdbc"), cards["sink"].get("jdbc_from")) == ("sqlserver", "SqlServerDatabaseDialect"), cards["sink"])
    check("source dialect", cards["source"].get("jdbc") == "postgresql", cards["source"])
    check("driver exception", (cards["pg"].get("jdbc"), cards["pg"].get("jdbc_from")) == ("postgresql", "org.postgresql.util.PSQLException"), cards["pg"])
    check("not another plugin", not cards["s3"].get("jdbc"), cards["s3"])
    html = log_report.connectors_health_html(res["connectors"])
    check("icon", "sql_server.png" in html and "postgresql.png" in html, "")
    check("card", "🗄️ SQL Server" in html, "")


def test_connector_sink_or_source():
    """🔎 a sink or a source when nothing names the plugin: the record of an error reported by the runtime, the task class
    of the runtime, the clients it owns; nothing when the class is known"""
    def rec(conn, t):
        return (f"@@PGREC@@|ERROR|1|3|3|2026-11-07T10:0{t}:00|2026-11-07T10:0{t}:00\n"
                f"[2026-11-07 10:0{t}:00,000] ERROR [{conn}|task-0] boom (x)\n@@PGTS@@|2026-11-07T10:0{t}:00\n")
    text = ("@@PGFILE@@|connect.log|20|4|4|2026-11-07T10:00:00|2026-11-07T10:10:00\n"
            + rec("logreporter", 1) + rec("runtime", 2) + rec("known", 3)
            + "@@PGEVT@@|connector_hint|1|2026-11-07T10:00:00|logreporter|direction sink\n"
            + "@@PGEVT@@|plugin_logger|1|2026-11-07T10:00:00|runtime|org.apache.kafka.connect.runtime.AbstractWorkerSourceTask\n"
            + "@@PGEVT@@|plugin_logger|1|2026-11-07T10:00:00|known|io.confluent.connect.jdbc.sink.JdbcSinkTask\n")
    with tempfile.TemporaryDirectory() as tmp:
        res = log_report.analyze(log_report.parse_records(records_file(tmp, text)))
    cards = {c["connector"]: c for c in res["connectors"]}
    check("LogReporter: sink", cards["logreporter"].get("direction") == "sink", cards["logreporter"])
    check("runtime task: source", cards["runtime"].get("direction") == "source", cards["runtime"])
    html = log_report.connectors_health_html(res["connectors"])
    check("card", "a sink connector, plugin unknown" in html and "a source connector, plugin unknown (from AbstractWorkerSourceTask)" in html, "")
    check("class known: no direction line", "JdbcSinkConnector" in html and html.count("plugin unknown") == 2, "")


def test_connector_name_hints():
    """💡 a card without class: the words of its name, the class of the connectors with the same name prefix (only when
    they agree); never a class nor an icon"""
    def rec(conn, t):
        return (f"@@PGREC@@|ERROR|1|3|3|2026-11-07T10:0{t}:00|2026-11-07T10:0{t}:00\n"
                f"[2026-11-07 10:0{t}:00,000] ERROR [{conn}|task-0] boom (x)\n@@PGTS@@|2026-11-07T10:0{t}:00\n")
    text = ("@@PGFILE@@|connect.log|20|5|5|2026-11-07T10:00:00|2026-11-07T10:10:00\n"
            + rec("mdm_sink_tidb_syncme", 1) + rec("mdm_sink_tidb_maintainparty", 2) + rec("dea_hdfs3_sink_metro", 3)
            + rec("brimo_stretch-elasticsearch-sink-v2", 4) + rec("cars3_list", 5)
            + "@@PGEVT@@|plugin_logger|1|2026-11-07T10:00:00|mdm_sink_tidb_syncme|io.confluent.connect.jdbc.sink.JdbcSinkTask\n")
    with tempfile.TemporaryDirectory() as tmp:
        res = log_report.analyze(log_report.parse_records(records_file(tmp, text)))
    cards = {c["connector"]: c for c in res["connectors"]}
    check("family", cards["mdm_sink_tidb_maintainparty"].get("family_hint") == {"connectors": ["mdm_sink_tidb_syncme"],
          "class": "io.confluent.connect.jdbc.JdbcSinkConnector"}, cards["mdm_sink_tidb_maintainparty"])
    check("not a class", not cards["mdm_sink_tidb_maintainparty"].get("class"), cards["mdm_sink_tidb_maintainparty"])
    check("hdfs3", cards["dea_hdfs3_sink_metro"].get("name_hint") == ["HDFS"], cards["dea_hdfs3_sink_metro"])
    check("elasticsearch", cards["brimo_stretch-elasticsearch-sink-v2"].get("name_hint") == ["Elasticsearch"], cards["brimo_stretch-elasticsearch-sink-v2"])
    check("s3 is a word", not cards["cars3_list"].get("name_hint"), cards["cars3_list"])
    check("not on a card with a class", not cards["mdm_sink_tidb_syncme"].get("name_hint"), cards["mdm_sink_tidb_syncme"])
    html = log_report.connectors_health_html(res["connectors"])
    check("card", "💡 same name prefix as mdm_sink_tidb_syncme (JdbcSinkConnector)" in html and "💡 its name suggests HDFS" in html, "")


def test_connector_plugins_and_data_to_request():
    """📥 a connector without known class or version: ask for /connectors?expand=info and /connector-plugins; a
    /connector-plugins of the input gives the version of a class (inferred too), the support check follows"""
    text = ("@@PGFILE@@|connect.log|20|2|2|2026-11-07T10:00:00|2026-11-07T10:10:00\n"
            "@@PGREC@@|ERROR|1|3|3|2026-11-07T10:01:00|2026-11-07T10:01:00\n"
            "[2026-11-07 10:01:00,000] ERROR [jdbc|task-0] boom (x)\n@@PGTS@@|2026-11-07T10:01:00\n"
            "@@PGREC@@|ERROR|1|4|4|2026-11-07T10:02:00|2026-11-07T10:02:00\n"
            "[2026-11-07 10:02:00,000] ERROR [mystery|task-0] boom (x)\n@@PGTS@@|2026-11-07T10:02:00\n"
            "@@PGEVT@@|kafka_version|1|2026-11-07T10:00:00||7.9.1-ce\n"
            "@@PGEVT@@|plugin_logger|1|2026-11-07T10:00:00|jdbc|io.confluent.connect.jdbc.sink.JdbcSinkTask\n")
    with tempfile.TemporaryDirectory() as tmp:
        res = log_report.analyze(log_report.parse_records(records_file(tmp, text)))
    asks = [x["what"] for x in log_report.data_to_request(res, res["files"])]
    check("ask the configs", any(a.startswith("the configuration of the connectors (2 whose class is inferred or unknown") for a in asks), asks)
    check("ask the versions", any(a.startswith("the version of the connector plugin of") for a in asks), asks)
    how = next(x["how"] for x in log_report.data_to_request(res, res["files"]) if x["what"].startswith("the configuration"))
    check("expand=info", "connectors?expand=info&expand=status" in how, how)
    plugins = ("@@PGCFG@@|connector plugins|file|||connector-plugins.json\n"
               "@@PGCFGL@@|io.confluent.connect.jdbc.JdbcSinkConnector=10.7.4\n"
               "@@PGCFGL@@|io.confluent.connect.s3.S3SinkConnector=10.5.13\n")
    with tempfile.TemporaryDirectory() as tmp:
        res = log_report.analyze(log_report.parse_records(records_file(tmp, text + plugins)))
    card = next(c for c in res["connectors"] if c["connector"] == "jdbc")
    check("version installed", card.get("versions") == ["10.7.4"] and card.get("version_from") == "GET /connector-plugins", card)
    check("support", (card.get("support") or {}).get("state") == "unsupported", card.get("support"))
    html = log_report.connectors_health_html(res["connectors"])
    check("card", "version from GET /connector-plugins" in html and "class inferred from its log lines" in html, "")
    asks = [x["what"] for x in log_report.data_to_request(res, res["files"])]
    check("version of mystery still asked", any("mystery" in a for a in asks if a.startswith("the version")), asks)
    check("not jdbc", not any("jdbc" in a for a in asks if a.startswith("the version")), asks)


def test_max_poll_not_on_config_check():
    """🐢 max.poll.interval.ms exceeded: the real messages, not a config check that names the key"""
    rx = next(re.compile(p) for p, _, t, _ in log_report.HINTS if t.startswith("🐢"))
    check("config check", not rx.search("WARN Configuration 'connections.max.idle.ms' with value '540000' is lower than "
                                        "configuration 'max.poll.interval.ms' with value '21600000'. This may cause…"))
    check("CommitFailedException", rx.search("CommitFailedException: … the time between subsequent calls to poll() was longer "
                                             "than the configured max.poll.interval.ms, which typically implies…"))
    check("librdkafka", rx.search("%4|1|MAXPOLL|rdkafka#consumer-1| Application maximum poll interval (300000ms) exceeded"))


def test_startup_connection_retries():
    """🌅 the connection failures of a component that starts before the broker: LOW, apart from the HIGH 🔌 ones that
    come back after the startup"""
    retry = "WARN [AdminClient clientId=adminclient-1] Connection to node -1 (broker/172.27.0.5:9092) could not be established. Node may not be available. (org.apache.kafka.clients.NetworkClient:992)"
    later = "WARN [Producer clientId=p] Connection to node 2 (broker2/10.0.0.2:9092) could not be established. Node may not be available. (org.apache.kafka.clients.NetworkClient:992)"
    text = ("@@PGFILE@@|connect.log|100|2|9|2026-11-09T13:00:51|2026-11-09T14:00:00\n"
            "@@PGREC@@|WARN|7|10|40|2026-11-09T13:00:51|2026-11-09T13:00:54\n"
            f"[2026-11-09 13:00:51,509] {retry}\n"
            "@@PGTS@@|2026-11-09T13:00:51 2026-11-09T13:00:54\n"
            "@@PGREC@@|WARN|2|80|90|2026-11-09T13:30:00|2026-11-09T13:31:00\n"
            f"[2026-11-09 13:30:00,000] {later}\n"
            "@@PGTS@@|2026-11-09T13:30:00 2026-11-09T13:31:00\n"
            "@@PGCFG@@|DistributedConfig||50|2026-11-09T13:01:05|\n"
            "@@PGCFGL@@|group.id = connect-cluster\n"
            "@@PGEVT@@|process_start|60|2026-11-09T13:01:06||Kafka Connect worker started\n")
    with tempfile.TemporaryDirectory() as tmp:
        res = log_report.analyze(log_report.parse_records(records_file(tmp, text)))
    causes = {h["title"]: (h["severity"], h["occurrences"]) for h in res["known_causes"]}
    check("startup retries", causes.get(log_report.STARTUP_CONNECTION_TITLE) == ("LOW", 7), causes)
    check("later failure stays HIGH", causes.get(log_report.CONNECTION_TITLE) == ("HIGH", 2), causes)
    # no start in the file (a rotated customer log): the HIGH one, as before
    with tempfile.TemporaryDirectory() as tmp:
        res = log_report.analyze(log_report.parse_records(records_file(tmp, text.split("@@PGCFG@@")[0])))
    causes = {h["title"]: (h["severity"], h["occurrences"]) for h in res["known_causes"]}
    check("no start: HIGH", causes.get(log_report.CONNECTION_TITLE) == ("HIGH", 9) and log_report.STARTUP_CONNECTION_TITLE not in causes, causes)


def test_license_key_decoded_and_cp_version(tmp_path=None):
    """📜 a license key a component refuses to verify (ticket 373584, synthetic keys): the key quoted in the record is
    decoded (type, SKU, issued, expires, subject), a key without a 'sub' claim is the new Confluent Enterprise key
    (Customer-Managed Confluent Platform for Confluent Cloud), and the Confluent Platform version of the input says
    whether it can verify it — unknown version (a custom image, no "Kafka version" line): asked for in 📥"""
    def key(claims):
        """a synthetic license key: header.payload.signature, only the payload is ever read"""
        b64 = lambda d: base64.urlsafe_b64encode(json.dumps(d).encode()).decode().rstrip("=")  # noqa: E731
        return f"{b64({'typ': 'JWT', 'alg': 'RS256'})}.{b64(claims)}.c2lnbmF0dXJl"
    # the new key: no "sub", an "addon" with the SKU of the subscription (2026-10-20 → 2027-11-19)
    new_key = key({"uat": 1792479601, "monitoring": True, "licenseType": "Enterprise", "iss": "Confluent",
                   "iat": 1792479600, "exp": 1826607600, "aud": "006UQ00000uD3LgYAK",
                   "addon": {"cc_service": [{"SKU": "CP-GOL-PACK-L", "iat": 1792479600, "exp": 1823929200}]}})
    old_key = key({"licenseType": "Enterprise", "iss": "Confluent", "sub": "Acme Corp",
                   "iat": 1792479600, "exp": 1826607600, "aud": "006UQ00000uD3LgYAK"})

    def analyze_license(value, cp="", count=4):
        text = ("@@PGFILE@@|connect.log|100|1|3|2026-11-30T14:00:00|2026-11-30T14:10:00\n"
                f"@@PGREC@@|ERROR|{count}|10|20|2026-11-30T14:05:14|2026-11-30T14:05:16\n"
                "[2026-11-30 14:05:14,511] ERROR [mqtt-src|worker] WorkerConnector{id=mqtt-src} Error while starting connector "
                "(org.apache.kafka.connect.runtime.WorkerConnector:201)\n"
                "org.apache.kafka.common.config.ConfigException: Invalid value io.confluent.connect.utils.licensing."
                f"LicenseValidator$Failure: Could not verify '{value}' for configuration confluent.license\n"
                "@@PGTS@@|2026-11-30T14:05:14 2026-11-30T14:05:16\n"
                + (f"@@PGEVT@@|kafka_version|1|2026-11-30T14:00:00||{cp}\n" if cp else ""))
        res = analyzed(text)
        causes = {h["title"]: h for h in res["known_causes"]}
        return causes, res

    causes, res = analyze_license(new_key, cp="7.5.3-ce")
    lic = causes.get(log_report.LICENSE_NOT_VERIFIED_TITLE)
    check("📜 License cannot be verified, CRITICAL, not 📜 License error", lic and lic["severity"] == "CRITICAL"
          and log_report.LICENSE_TITLE not in causes, list(causes))
    d = lic["license"]
    check("key decoded", d["keys"] and (d["keys"][0]["license_type"], d["keys"][0]["issued"], d["keys"][0]["expires"],
                                        d["keys"][0]["has_subject"], d["keys"][0]["skus"], d["keys"][0]["expired"])
          == ("Enterprise", "2026-10-20", "2027-11-19", False, ["CP-GOL-PACK-L"], False), d["keys"])
    check("new format", d["new_format"] and d["cp_versions"] == [{"version": "7.5.3", "minimum": "7.6.8", "ok": False,
                                                                  "line_unsupported": True}], d["cp_versions"])
    details = "\n".join(lic["details"])
    check("🔑 decoded, 🆕 the new key, ⛔ the version", "🔑 the key quoted in the record, decoded: Enterprise, issued 2026-10-20" in details
          and "expires 2027-11-19, not expired" in details and "SKU CP-GOL-PACK-L" in details
          and "no 'sub' (subject) claim" in details and details.count("🆕") == 1
          and "⛔ Confluent Platform 7.5.3: no patch of this release line verifies the new key, upgrade to 7.6.8" in details, details)
    # the record keeps the line as it was logged (the sanitizer replaces the key when the report is shared), but the
    # summary and the details only hold the claims
    check("only the claims, never the key", new_key[:40] not in json.dumps(d) + details, d)

    causes, _ = analyze_license(new_key, cp="7.9.4-ce")
    details = "\n".join(causes[log_report.LICENSE_NOT_VERIFIED_TITLE]["details"])
    check("✅ a version that verifies it", "✅ Confluent Platform 7.9.4 verifies the new key" in details, details)
    causes, _ = analyze_license(new_key, cp="7.9.3-ce")
    details = "\n".join(causes[log_report.LICENSE_NOT_VERIFIED_TITLE]["details"])
    check("⛔ below the minimum patch of its line", "⛔ Confluent Platform 7.9.3: too old, 7.9.4 is the minimum patch" in details, details)

    # no "Kafka version" line (the log level hides INFO) and no CFK image: the version is asked for, not guessed
    causes, res = analyze_license(new_key)
    lic = causes[log_report.LICENSE_NOT_VERIFIED_TITLE]
    check("❔ version unknown", any(x.startswith("❔ the Confluent Platform version is not in the input") for x in lic["details"])
          and lic["license"]["cp_versions"] == [], lic["details"])
    check("📥 the CP version is asked for", any(x["what"].startswith("the Confluent Platform version of")
                                               and "7.6.8" in x["why"] for x in res["data_to_request"]), res["data_to_request"])

    causes, _ = analyze_license(old_key, cp="7.5.3-ce")
    lic = causes[log_report.LICENSE_NOT_VERIFIED_TITLE]
    details = "\n".join(lic["details"])
    check("a key with a subject is not the new format", not lic["license"]["new_format"] and "🆕" not in details
          and "subject Acme Corp" in details, details)

    causes, _ = analyze_license("${secret:mqtt-src:confluent.license}")
    lic = causes[log_report.LICENSE_NOT_VERIFIED_TITLE]
    check("🧷 a placeholder that did not resolve, no key", lic["license"]["keys"] == []
          and any(x.startswith("🧷 the value of confluent.license is a config provider placeholder") for x in lic["details"]),
          lic["details"])
    causes, _ = analyze_license("XXXXXXXXXXXXXXXX", count=7)
    lic = causes[log_report.LICENSE_NOT_VERIFIED_TITLE]
    check("🙈 a redacted key: ask for one unredacted line", lic["license"]["redacted_records"] == 7
          and any(x.startswith("🙈 ×7 record(s)") for x in lic["details"]), lic["details"])

    # an expiry is the other known cause, with its own advice
    text = ("@@PGFILE@@|connect.log|100|1|3|2026-11-30T14:00:00|2026-11-30T14:10:00\n"
            "@@PGREC@@|ERROR|2|10|20|2026-11-30T14:05:14|2026-11-30T14:05:16\n"
            "[2026-11-30 14:05:14,511] ERROR [s3-sink|task-0] WorkerSinkTask{id=s3-sink-0} Task threw an uncaught and unrecoverable exception "
            "(org.apache.kafka.connect.runtime.WorkerTask:227)\n"
            "org.apache.kafka.common.config.ConfigException: Invalid value io.confluent.connect.utils.licensing."
            "LicenseValidator$Failure: Expired as of 2026-01-18 for configuration confluent.license\n"
            "@@PGTS@@|2026-11-30T14:05:14 2026-11-30T14:05:16\n")
    causes = {h["title"]: h for h in analyzed(text)["known_causes"]}
    check("an expired key stays 📜 License error", log_report.LICENSE_TITLE in causes
          and log_report.LICENSE_NOT_VERIFIED_TITLE not in causes, list(causes))
    check("📅 expired as of", any(x.startswith("📅 the validator reports the key expired as of 2026-01-18")
                                 for x in causes[log_report.LICENSE_TITLE]["details"]),
          causes[log_report.LICENSE_TITLE]["details"])


def test_dns_outage():
    """🌐 host names not resolved: their own known cause (not 🔌), the window, the hosts, the Java lookups that failed in the
    resolver vs the failures served from the negative cache of the JVM, the clients not created; the ones of a component
    starting go to the one 🌅 LOW cause with the connection retries; 🧹 the clients aborted by a task stop are LOW"""
    def rec(level, count, line, first, last, body):
        return (f"@@PGREC@@|{level}|{count}|{line}|{line + 5}|{first}|{last}\n{body}\n@@PGTS@@|{first} {last}\n")
    text = ("@@PGFILE@@|connect.log|1000|6|0|2026-10-24T17:00:00|2026-10-24T18:00:00\n"
            + rec("WARN", 4, 10, "2026-10-24T17:00:01", "2026-10-24T17:00:05",
                  "[2026-10-24 17:00:01,000] WARN Couldn't resolve server broker:9092 from bootstrap.servers as DNS resolution failed for broker (org.apache.kafka.clients.ClientUtils:106)")
            + rec("WARN", 3, 12, "2026-10-24T17:00:02", "2026-10-24T17:00:06",
                  "[2026-10-24 17:00:02,000] WARN [AdminClient clientId=a] Connection to node -1 (broker/172.27.0.5:9092) could not be established. Node may not be available. (org.apache.kafka.clients.NetworkClient:992)")
            + rec("WARN", 2, 100, "2026-10-24T17:22:59", "2026-10-24T17:23:55",
                  "[2026-10-24 17:22:59,302] WARN [cdc|task-16] [Consumer clientId=c] Error connecting to node broker-6.acme.corp:9091 (id: -3 rack: null) (org.apache.kafka.clients.NetworkClient:1207)\n"
                  "java.net.UnknownHostException: broker-6.acme.corp: Name or service not known")
            + rec("WARN", 30, 110, "2026-10-24T17:22:59", "2026-10-24T17:27:04",
                  "[2026-10-24 17:22:59,301] WARN [cdc|task-26] [AdminClient clientId=a] Error connecting to node broker-4.acme.corp:9092 (id: 0 rack: null) (org.apache.kafka.clients.NetworkClient:1207)\n"
                  "java.net.UnknownHostException: broker-4.acme.corp")
            + rec("ERROR", 3, 200, "2026-10-24T17:23:27", "2026-10-24T17:23:27",
                  "[2026-10-24 17:23:27,434] ERROR [cdc|task-42] WorkerSourceTask{id=cdc-42} Task threw an uncaught and unrecoverable exception. Task is being killed and will not recover until manually restarted (org.apache.kafka.connect.runtime.WorkerTask:234)\n"
                  "org.apache.kafka.connect.errors.ConnectException: Failed to commit consumer offset\n"
                  "Caused by: org.apache.kafka.common.KafkaException: Failed to construct kafka consumer\n"
                  "Caused by: org.apache.kafka.common.config.ConfigException: No resolvable bootstrap urls given in bootstrap.servers")
            + rec("ERROR", 5, 300, "2026-10-24T17:23:28", "2026-10-24T17:23:29",
                  "[2026-10-24 17:23:28,000] ERROR [cdc|task-42|changeEvent] [Consumer clientId=c] Failed to close fetcher with a timeout(ms)=30000 (org.apache.kafka.clients.consumer.internals.ClassicKafkaConsumer:1240)\n"
                  "org.apache.kafka.common.errors.InterruptException: java.lang.InterruptedException")
            + "@@PGCFG@@|DistributedConfig||50|2026-10-24T17:01:05|\n"
            "@@PGCFGL@@|group.id = connect-cluster\n")
    with tempfile.TemporaryDirectory() as tmp:
        res = log_report.analyze(log_report.parse_records(records_file(tmp, text)))
    causes = {h["title"]: h for h in res["known_causes"]}
    dns = causes.get(log_report.DNS_TITLE)
    check("DNS: HIGH, the outage only (the startup records apart)", dns and (dns["severity"], dns["occurrences"]) == ("HIGH", 35),
          {t: (h["severity"], h["occurrences"]) for t, h in causes.items()})
    check("not a 🔌 connection failure", log_report.CONNECTION_TITLE not in causes, list(causes))
    startup = causes.get(log_report.STARTUP_CONNECTION_TITLE)
    check("🌅 one LOW cause for the DNS and connection retries of the startup",
          startup and (startup["severity"], startup["occurrences"]) == ("LOW", 7), startup)
    d = dns["dns"]
    check("window", (d["first"], d["last"], d["ended"]) == ("2026-10-24T17:22:59", "2026-10-24T17:27:04", True), d)
    check("hosts", d["hosts"] == ["broker-4.acme.corp", "broker-6.acme.corp"], d["hosts"])
    check("resolver vs JVM cache", (d["java_resolver_failures"], d["java_cached_failures"]) == (2, 30), d)
    check("clients not created", d["clients_not_created"] == 3, d)
    check("details", any(x.startswith("🧊 JVM DNS cache: 2 lookup(s)") for x in dns["details"])
          and any(x.startswith("🧱 ×3 Java client(s)") for x in dns["details"]), dns["details"])
    check("KB of No resolvable bootstrap urls", dns.get("kb") == "https://kb.example/dns-bootstrap", dns.get("kb"))
    aborted = causes.get("🧹 Clients aborted while a task stopped")
    check("🧹 LOW", aborted and (aborted["severity"], aborted["occurrences"]) == ("LOW", 5), aborted)


def test_harmless_left_out():
    """🙈 the known harmless records: left out of the findings and the counts, listed with their reason"""
    text = ("@@PGFILE@@|broker.log|100|2|4|2026-11-09T13:00:51|2026-11-09T13:02:00\n"
            "@@PGREC@@|ERROR|3|10|12|2026-11-09T13:00:54|2026-11-09T13:00:55\n"
            "[2026-11-09 13:00:54,795] ERROR Unable to submit events without credentials (io.confluent.telemetry.events.exporter.http.HttpExporter)\n"
            "@@PGTS@@|2026-11-09T13:00:54\n"
            "@@PGREC@@|ERROR|1|20|20|2026-11-09T13:01:00|2026-11-09T13:01:00\n"
            "[2026-11-09 13:01:00,000] ERROR Disk error while writing (kafka.log.LogManager)\n"
            "@@PGTS@@|2026-11-09T13:01:00\n")
    with tempfile.TemporaryDirectory() as tmp:
        files = log_report.parse_records(records_file(tmp, text))
        left = log_report.drop_harmless(files)
        res = log_report.analyze(files)
    check("left out", [(h["occurrences"], h["files"]) for h in left] == [(3, ["broker.log"])], left)
    check("counts", (res["summary"]["distinct"], res["summary"]["occurrences"]) == (1, 1), res["summary"])
    check("text", "🙈 3 occurrence(s)" in log_report.harmless_text(left)[0], log_report.harmless_text(left))
    check("html", "id='harmless'" in log_report.harmless_html(left))


def test_healthy_connector_card_and_jvm():
    """✅ a connector without an error or a warning has its card (its start, plugin version, config); ☕ the JDK of the
    logs and of --jvm-versions"""
    text = ("@@PGFILE@@|connect.log|100|0|0|2026-11-09T13:00:51|2026-11-09T13:02:00\n"
            "@@PGEVT@@|connector_start|10|2026-11-09T13:01:16|http-sink|http-sink\n"
            "@@PGEVT@@|plugin_version|11|2026-11-09T13:01:16|http-sink|1.7.14 io.confluent.connect.http.HttpSinkConnector\n"
            "@@PGEVT@@|connector_start|12|2026-11-09T13:01:16|other|other\n"
            "@@PGEVT@@|jvm_version|5|2026-11-09T13:01:05||25.0.4.1+1-LTS Eclipse Adoptium\n")
    with tempfile.TemporaryDirectory() as tmp:
        res = log_report.analyze(log_report.parse_records(records_file(tmp, text)))
        jvm = os.path.join(tmp, "jvm")
        with open(jvm, "w") as fh:
            fh.write("connect.log\t25.0.4.1+1-LTS\tEclipse Adoptium\nbroker.log\t21.0.9+10-LTS\tAzul Systems, Inc.\n")
        jvms = log_report.add_jvm_versions(res["summary"]["jvm_versions"], jvm)
        files = log_report.parse_records(records_file(tmp, text))
        log_report.filter_connectors(files, ["http-sink"])
        filtered = log_report.analyze(files)
    card = next((c for c in res["connectors"] if c["connector"] == "http-sink"), None)
    check("healthy card", card and card["records"] == 0 and card.get("versions") == ["1.7.14"], card)
    check("text", any("http-sink: ✅ no error or warning" in l for l in log_report.connectors_text(res["connectors"])),
          log_report.connectors_text(res["connectors"]))
    check("--connector keeps its card only", [c["connector"] for c in filtered["connectors"]] == ["http-sink"], filtered["connectors"])
    check("jvm merged", [(j["version"], j["files"]) for j in jvms] == [("25.0.4.1+1-LTS", ["connect.log"]), ("21.0.9+10-LTS", ["broker.log"])], jvms)
    res["summary"]["jvm_versions"] = jvms
    check("tile", "☕ JDK" in log_report.jvm_tile(res["summary"]) and "25 / 21" in log_report.jvm_tile(res["summary"]), log_report.jvm_tile(res["summary"]))


def test_confluent_connect_logs():
    """the logs of a fully managed connector (confluent connect logs): --output-file keys of any case, the stacktrace of
    an exception object (-o json), and the [connector|task-0] context with PG_LOG_CONNECTOR_NAME"""
    out_file = {"Timestamp": "2026-11-09T10:00:05.456Z", "Level": "ERROR", "TaskId": "task-0", "Message": "Task is being killed",
                "Exception": "org.x.ConnectException: boom\n\tat a.b(C.java:1)\nCaused by: java.sql.SQLException: ORA-00942"}
    api = {"timestamp": "2026-11-09T10:00:06Z", "level": "WARN", "task_id": "", "message": "Retrying",
           "exception": {"stacktrace": "java.lang.IllegalStateException: x\n\tat a.b(C.java:1)"}}
    os.environ.pop("PG_LOG_CONNECTOR_NAME", None)
    text = lines(out_file)
    check("any case", text.startswith("[2026-11-09T10:00:05.456Z] ERROR Task is being killed") and "Caused by: java.sql.SQLException: ORA-00942" in text, text)
    check("stacktrace of -o json", "java.lang.IllegalStateException: x" in lines(api), lines(api))
    os.environ["PG_LOG_CONNECTOR_NAME"] = "OracleSink"
    try:
        check("task context", "ERROR [OracleSink|task-0] Task is being killed" in lines(out_file), lines(out_file))
        check("worker context", "WARN [OracleSink|worker] Retrying" in lines(api), lines(api))
        already = dict(out_file, Message="[other|task-3] Task is being killed")
        check("context kept", "ERROR [other|task-3] Task is being killed" in lines(already), lines(already))
    finally:
        os.environ.pop("PG_LOG_CONNECTOR_NAME", None)


def test_ocr_rebuild():
    """📷 the lines of a screenshot (ocr.py): the brackets of a timestamp, the {} of a task id, the tab of a frame, the
    spaces tesseract adds inside a Java name, the usual g/q j/i misreadings of a package; a line wrapped by the terminal
    joined to its record; never a digit (task-@ stays: a regex would invent the value)"""
    raw = ["|2026-11-09 10:00:05,4561 ERROR [jdbc-sink|task-0] WorkerSinkTaskiid=jdbc-sink-0; Task threw an uncaught and",
           "unrecoverable exception. (orq.apache.kafka.connect.runtime.WorkerTask: 234)",
           "org.apache. kafka.connect.errors.ConnectException: Exiting WorkerSinkTask due to unrecoverable exception.",
           "at org.apache. kafka. connect. runtime.WorkerSinkTask.deliverMessages (WorkerSinkTask. java: 632)",
           "Caused by: java.sql.SQLException: ORA-01017: invalid username/password; logon denied",
           "[2026-11-09 10:00:06,000] WARN [s|task-@] (orq.apache.kafka.connect.ison.JsonConverterConfiq:375)"]
    out = ocr.rebuild([ocr.fix_line(l) for l in raw])
    check("record", out[0] == "[2026-11-09 10:00:05,456] ERROR [jdbc-sink|task-0] WorkerSinkTask{id=jdbc-sink-0} Task threw an "
          "uncaught and unrecoverable exception. (org.apache.kafka.connect.runtime.WorkerTask:234)", out[0])
    check("exception", out[1] == "org.apache.kafka.connect.errors.ConnectException: Exiting WorkerSinkTask due to unrecoverable exception.", out[1])
    check("frame", out[2] == "\tat org.apache.kafka.connect.runtime.WorkerSinkTask.deliverMessages(WorkerSinkTask.java:632)", out[2])
    check("caused by", out[3].startswith("Caused by: java.sql.SQLException: ORA-01017"), out[3])
    check("package names, not digits", out[4] == "[2026-11-09 10:00:06,000] WARN [s|task-@] (org.apache.kafka.connect.json.JsonConverterConfig:375)", out[4])
    check("prose kept", ocr.fix_line("Node may not be available. Retrying.") == "Node may not be available. Retrying.")


def test_other_files_copy_button():
    """🧰 a 📋 copy button per command, with the command alone (not the note after it), none for a step"""
    of = {"files": [], "commands": [
        {"icon": "🧵", "what": "thread dumps", "files": ["a.txt"], "command": "playground analyze thread-dump -f /x/a.txt"},
        {"icon": "🖼️", "what": "screenshot", "files": ["s.png"], "command": "playground analyze logs --ocr -f /x/s.png (or: open /x/s.png)"},
        {"icon": "📄", "what": "document", "files": ["d.pdf"], "command": "pdftotext -layout /x/d.pdf /tmp/pdf.log && playground analyze logs -f /tmp/pdf.log (pdftotext: brew install poppler)"},
        {"icon": "📄", "what": "document", "files": ["d.xls"], "command": "save /x/d.xls again as .docx / .xlsx"}]}
    html = log_report.other_files_html(of)
    cmds = re.findall(r"data-cmd='([^']*)'", html)
    check("commands copied alone", cmds == ["playground analyze thread-dump -f /x/a.txt", "playground analyze logs --ocr -f /x/s.png",
                                            "pdftotext -layout /x/d.pdf /tmp/pdf.log &amp;&amp; playground analyze logs -f /tmp/pdf.log"], cmds)


def test_host_path_map():
    """the ✏️ links inside the kdp-analyze-logs image (tools/analyze-logs-image): /data is the folder of the host"""
    sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "report-common"))
    import log_viewer
    saved = os.environ.pop("PLAYGROUND_HOST_PATH_MAP", None)
    try:
        check("no map: unchanged", log_viewer.editor_url("/Users/me/a:b.log", 3) == "vscode://file/Users/me/a%3Ab.log:3",
              log_viewer.editor_url("/Users/me/a:b.log", 3))
        os.environ["PLAYGROUND_HOST_PATH_MAP"] = "/data=/home/me/case/"
        check("under /data", log_viewer.editor_url("/data/out/x.log", 7) == "vscode://file/home/me/case/out/x.log:7",
              log_viewer.editor_url("/data/out/x.log", 7))
        check("/data itself", log_viewer.host_path("/data") == "/home/me/case", log_viewer.host_path("/data"))
        check("not /database", log_viewer.editor_url("/database/x.log", 1) == "", log_viewer.editor_url("/database/x.log", 1))
        check("elsewhere in the container", log_viewer.editor_url("/tmp/pg-x/a.log", 1) == "")
        os.environ["PLAYGROUND_HOST_PATH_MAP"] = "/data=C:\\Users\\me\\case"
        check("Windows folder", log_viewer.editor_url("/data/a b.log", 2) == "vscode://file/C:/Users/me/case/a%20b.log:2",
              log_viewer.editor_url("/data/a b.log", 2))
        os.environ["PLAYGROUND_HOST_PATH_MAP"] = "/data=."
        check("host folder not known: no link", log_viewer.editor_url("/data/a.log", 2) == "")
    finally:
        os.environ.pop("PLAYGROUND_HOST_PATH_MAP", None)
        if saved is not None:
            os.environ["PLAYGROUND_HOST_PATH_MAP"] = saved


def test_cluster_layout_observers_and_broker_down():
    """observers of a Multi-Region Cluster are not replicas missing from the ISR; a broker in Replicas but missing from
    kafka-log-dirs (down) does not break the HTML report"""
    import cluster_layout
    with tempfile.TemporaryDirectory() as tmp:
        describe = os.path.join(tmp, "topics.txt")
        with open(describe, "w") as fh:
            fh.write("Topic: orders\tTopicId: abc\tPartitionCount: 2\tReplicationFactor: 5\tConfigs: min.insync.replicas=2\n"
                     "\tTopic: orders\tPartition: 0\tLeader: 1\tReplicas: 1,2,3,4,5\tIsr: 1,2,3\tOffline: \tObservers: 4,5\n"
                     "\tTopic: orders\tPartition: 1\tLeader: 2\tReplicas: 2,3,1,5,4\tIsr: 2,3,1\tOffline: \tObservers: 5,4\n")
        res = cluster_layout.analyze([("topics.txt", describe)])
        check("observers: no under-replicated", res["under_replicated_count"] == 0, res["findings"])
        check("observers: no broker in no ISR", not any("in no ISR" in f["text"] for f in res["findings"]), res["findings"])
        check("observers counted", {b["id"]: b["observers"] for b in res["brokers"]} == {1: 0, 2: 0, 3: 0, 4: 2, 5: 2}, res["brokers"])
        # a sync replica out of the ISR is still under-replicated, an observer promoted into it changes nothing
        with open(describe, "w") as fh:
            fh.write("\tTopic: orders\tPartition: 0\tLeader: 1\tReplicas: 1,2,3,4\tIsr: 1,3,4\tOffline: 2\tObservers: 4\n")
        res = cluster_layout.analyze([("topics.txt", describe)])
        check("sync replica out of the ISR", res["under_replicated_count"] == 1, res)
        check("parsed without Observers", cluster_layout.parse_describe(
            "Topic: t\tPartition: 0\tLeader: 1\tReplicas: 1,2\tIsr: 1")[1][("t", 0)]["observers"] == [])
        # broker 3 is in Replicas but not in kafka-log-dirs (down)
        with open(describe, "w") as fh:
            fh.write("\tTopic: orders\tPartition: 0\tLeader: 1\tReplicas: 1,2,3\tIsr: 1,2\n")
        log_dirs = os.path.join(tmp, "log-dirs.txt")
        with open(log_dirs, "w") as fh:
            fh.write("Querying brokers for log directories information\nReceived log directory information from brokers 1,2\n"
                     + json.dumps({"version": 1, "brokers": [
                         {"broker": b, "logDirs": [{"logDir": "/var/lib/kafka", "error": None,
                                                    "partitions": [{"partition": "orders-0", "size": 1000, "offsetLag": 0, "isFuture": False}]}]}
                         for b in (1, 2)]}) + "\n")
        cl = cluster_layout.analyze([("topics.txt", describe), ("log-dirs.txt", log_dirs)])
        page = log_report.cluster_layout_html(cl)
        check("broker down: a row", "broker 3" in page and "not in kafka-log-dirs" in page, page[:300])
        check("broker down: text", "broker 3" in "\n".join(log_report.cluster_layout_text(cl)))
        # a truncated .gz is skipped, not an exception
        broken = os.path.join(tmp, "topics.txt.gz")
        with open(broken, "wb") as fh:
            fh.write(b"\x1f\x8b\x08\x00garbage")
        check("truncated gz", cluster_layout.analyze([("topics.txt.gz", broken)]) is None)


def test_broker_signal_bursts_are_not_causes():
    """🔗 a burst of request timeouts of the worker itself (a symptom) is not the cause of the next error: the stop
    30 s before it stays the cause; an ISR shrink burst can be one"""
    timeouts = "".join(f"@@PGEVT@@|request_timeout|{20 + i}|2026-11-07T10:00:{30 + i:02d}||broker 2 · Producer\n" for i in range(5))
    def first_error_after(signals):
        text = ("@@PGFILE@@|connect.log|100|1|0|2026-11-07T09:59:00|2026-11-07T10:01:00\n"
                "@@PGREC@@|ERROR|1|1|60|2026-11-07T10:00:40|2026-11-07T10:00:40\n"
                "[2026-11-07 10:00:40,000] ERROR [s3-sink|task-0] Task threw an uncaught exception (org.apache.kafka.connect.runtime.WorkerTask)\n"
                "@@PGTS@@|2026-11-07T10:00:40\n"
                "@@PGEVT@@|process_stop|10|2026-11-07T10:00:00||Kafka Connect worker stopping\n"
                + signals)
        with tempfile.TemporaryDirectory() as tmp:
            res = log_report.analyze(log_report.parse_records(records_file(tmp, text)))
        first = [ev for ev in res["timeline"] if ev["kind"] == "first_error"]
        check("one first error", len(first) == 1, res["timeline"])
        return (first[0].get("after") or {}).get("text", ""), res
    after, res = first_error_after(timeouts)
    check("the burst is on the timeline", any((ev.get("text") or "").startswith("⏱️") for ev in res["timeline"]), res["timeline"])
    check("request timeouts: not the cause", after.startswith("🛑"), after)
    shrinks = "".join(f"@@PGEVT@@|isr_shrink|{20 + i}|2026-11-07T10:00:{30 + i:02d}||broker 1 · orders-{i} (1,2,3 -> 1)\n" for i in range(5))
    after, _ = first_error_after(shrinks)
    check("ISR shrinks: the cause", after.startswith("📉"), after)


def test_describe_then_thread_dump_and_log_dirs_merge():
    """a commands output with a kafka-topics --describe then a jstack is a thread dump whose describe is still read; a
    truncated kafka-log-dirs output is parsed in linear time; two log-dirs snapshots are not added up"""
    import time
    import cluster_layout
    with tempfile.TemporaryDirectory() as tmp:
        both = os.path.join(tmp, "commands-output.txt")
        with open(both, "w") as fh:
            fh.write("$ kafka-topics --describe\n\tTopic: orders\tPartition: 0\tLeader: 1\tReplicas: 1,2\tIsr: 1,2\n"
                     "$ jstack 1\nFull thread dump OpenJDK 64-Bit Server VM (21.0.1+12-LTS mixed mode):\n\n"
                     '"main" #1 prio=5 os_prio=0 tid=0x1 nid=0x2 runnable\n   java.lang.Thread.State: RUNNABLE\n')
        check("thread dump first", bundle_triage.kind_of("commands-output.txt", both) == "thread_dump")
        check("its describe", bundle_triage.layout_kinds(both) == ["topic_describe"], bundle_triage.layout_kinds(both))
        walked = os.path.join(tmp, "walked")
        with open(walked, "w") as fh:
            fh.write(f"commands-output.txt\t{both}\n")
        of = bundle_triage.triage(walked, None, None, set())
        check("also in the triage", of["files"][0].get("also") == ["topic_describe"], of)
        # truncated: a { at each partition, no end
        cut = os.path.join(tmp, "log-dirs-cut.txt")
        with open(cut, "w") as fh:
            fh.write('{"version":1,"brokers":[{"broker":1,"logDirs":[{"logDir":"/d","error":null,"partitions":['
                     + ",".join('{"partition":"t-%d","size":1,"offsetLag":0,"isFuture":false}' % i for i in range(100000)))
        started = time.time()
        check("truncated log-dirs", cluster_layout.parse_log_dirs(open(cut).read()) is None)
        check("in linear time", time.time() - started < 2, f"{time.time() - started:.1f} s")
        snaps = []
        for n, size in enumerate((1000, 3000)):
            path = os.path.join(tmp, f"log-dirs-{n}.txt")
            with open(path, "w") as fh:
                fh.write(json.dumps({"version": 1, "brokers": [{"broker": 1, "logDirs": [{"logDir": "/d", "error": None,
                         "partitions": [{"partition": "t-0", "size": size, "offsetLag": 0, "isFuture": False}]}]}]}))
            snaps.append((f"log-dirs-{n}.txt", path))
        res = cluster_layout.analyze(snaps)
        b1 = [b for b in res["brokers"] if b["id"] == 1][0]
        check("the last snapshot, not the sum", b1["disk_bytes"] == 3000 and len(b1["log_dirs"]) == 1, b1)
        check("merge said", any("merged" in f["text"] for f in res["findings"]), res["findings"])


def test_thread_dump_labels_after_a_missing_file():
    """a dump file gone from the disk does not shift the labels of the next ones"""
    import jvm_dumps
    with tempfile.TemporaryDirectory() as tmp:
        kept = os.path.join(tmp, "b.txt")
        open(kept, "w").close()
        of = {"files": [{"label": "a.txt", "path": os.path.join(tmp, "gone.txt")}, {"label": "b.txt", "path": kept}]}
        check("label kept with its path", jvm_dumps._paths(of, ["a.txt", "b.txt"]) == [("b.txt", kept)])



def test_not_enough_replicas_single_replica_isr():
    """🧬 NotEnoughReplicas: the partitions refused with their window, most refused first, and the single in-sync replica
    diagnosis (RF=1 with min.insync.replicas=2 exposed by replicas being added); 🐢 ISR expands without any shrink are
    replicas being added, not a broker that falls behind"""
    def rec(count, line, first, last, isr, part):
        body = (f"[{first.replace('T', ' ')},000] ERROR [ReplicaManager broker=1] Error processing append operation on partition {part} (kafka.server.ReplicaManager)\n"
                f"org.apache.kafka.common.errors.NotEnoughReplicasException: The size of the current ISR Set({isr}) is insufficient to satisfy the min.isr requirement of 2 for partition {part}")
        return f"@@PGREC@@|ERROR|{count}|{line}|{line + 1}|{first}|{last}\n{body}\n@@PGTS@@|{first} {last}\n"
    text = ("@@PGFILE@@|server.log|1000|3|0|2026-10-31T22:00:00|2026-11-01T04:00:00\n"
            + rec(40, 10, "2026-10-31T22:10:50", "2026-10-31T22:12:16", "3", "orders-changelog-1")
            + rec(800, 20, "2026-11-01T00:42:39", "2026-11-01T03:59:06", "2", "events-repartition-0")
            + rec(5, 30, "2026-11-01T01:00:00", "2026-11-01T01:00:10", "2, 3", "payments-2"))
    with tempfile.TemporaryDirectory() as tmp:
        res = log_report.analyze(log_report.parse_records(records_file(tmp, text)))
    ner = next((h for h in res["known_causes"] if h["title"] == log_report.NOT_ENOUGH_REPLICAS_TITLE), None)
    check("🧬 known cause", ner and ner["occurrences"] == 845, [h["title"] for h in res["known_causes"]])
    d = ner["not_enough_replicas"]
    check("most refused partition first, with its window",
          [(p["partition"], p["occurrences"], p["first"], p["last"]) for p in d["partitions"]][:2]
          == [("events-repartition-0", 800, "2026-11-01T00:42:39", "2026-11-01T03:59:06"),
              ("orders-changelog-1", 40, "2026-10-31T22:10:50", "2026-10-31T22:12:16")], d["partitions"])
    check("duration", d["partitions"][0]["duration_seconds"] == 3 * 3600 + 16 * 60 + 27, d["partitions"][0])
    check("single in-sync replica: 2 partitions (not the one with ISR 2,3)", (d["single_replica_isr"], d["min_isr"]) == (2, 2), d)
    check("diagnosis names RF=1 / min.insync.replicas and KAFKA-15583",
          "KAFKA-15583" in ner["details"][0] and "min.insync.replicas=1" in ner["details"][0], ner["details"])
    check("partition line", ner["details"][1].startswith("🎯 events-repartition-0: ×800, 2026-11-01 00:42:39 → 03:59:06 (3 h 16 min)")
          and ner["details"][1].endswith("ISR [2] for min.isr 2"), ner["details"])
    md = log_report.ticket_markdown(res, "server.log", "ERROR")
    check("ticket section", f"### {log_report.NOT_ENOUGH_REPLICAS_TITLE}" in md, md[-800:])
    row = lambda kind, n: {"kind": kind, "who": "broker 1", "count": n, "per_hour": 70.0, "storm": True, "first": None,
                           "last": None, "reason": ""}
    expands = "\n".join(log_report.broker_signals_text({"rows": [row("isr_expand", 450)]}))
    check("expands only: replicas being added", "replicas being added" in expands and "falls behind:" not in expands, expands)
    both = "\n".join(log_report.broker_signals_text({"rows": [row("isr_expand", 450), row("isr_shrink", 400)]}))
    check("shrinks and expands: a broker that falls behind", "falls behind:" in both and "replicas being added" not in both, both)


def test_live_config_changes_in_timeline():
    """⚙️ a broker config changed live (DynamicConfigPublisher): the KafkaConfig dump logged right after is not a start,
    its changes are one timeline row per minute for all brokers (🔧 in the config section), and ♻️ the topics given
    throttled replicas are one row per burst"""
    def dump(name, line, t, changes):
        out = f"@@PGCFG@@|KafkaConfig||{line}|{t}|\n@@PGCFGL@@|leader.replication.throttled.rate = 10485760\n"
        for k, a, b in changes:
            out += f"@@PGCFGCHG@@|{line}|{t}|{k}={a}|{k}={b}\n"
        return out
    files = ""
    for b in (1, 2):
        files += (f"@@PGFILE@@|broker-{b}.log|1000|1|0|2026-11-07T10:00:00|2026-11-07T12:00:00\n"
                  "@@PGREC@@|ERROR|1|5|5|2026-11-07T11:00:00|2026-11-07T11:00:00\n"
                  "[2026-11-07 11:00:00,000] ERROR boom (x)\n@@PGTS@@|2026-11-07T11:00:00\n"
                  + dump("KafkaConfig", 10, "2026-11-07T10:00:00", [])
                  + f"@@PGEVT@@|dynamic_config|99|2026-11-07T10:42:37||broker {b} · node: leader.replication.throttled.rate -> 10485760\n"
                  + dump("KafkaConfig", 100, "2026-11-07T10:42:37", [("leader.replication.throttled.rate", "9223372036854775807", "10485760")])
                  + f"@@PGEVT@@|replica_move|200|2026-11-07T10:42:39||broker {b} · orders: 0:1,0:4\n"
                  + f"@@PGEVT@@|replica_move|201|2026-11-07T10:43:10||broker {b} · payments: 1:2,1:3\n"
                  + f"@@PGEVT@@|replica_move|300|2026-11-07T11:30:00||broker {b} · events: 2:1,2:2\n")
    with tempfile.TemporaryDirectory() as tmp:
        res = log_report.analyze(log_report.parse_records(records_file(tmp, files)))
    tl = res["timeline"]
    starts = [ev["time"] for ev in tl if ev["kind"] == "start"]
    check("the dump of the live change is not a start", starts == ["2026-11-07T10:00:00", "2026-11-07T10:00:00"], starts)
    live = [ev for ev in tl if ev["text"].startswith("⚙️ broker config changed live")]
    check("one row for both brokers, with the previous value and what it means",
          len(live) == 1 and "on 2 files: leader.replication.throttled.rate 9223372036854775807 → 10485760" in live[0]["text"]
          and "🐢 replication throttle" in live[0]["text"], [ev["text"] for ev in tl])
    moves = [ev for ev in tl if ev["text"].startswith("♻️")]
    check("two bursts of moves", [(ev["time"], ev["text"].split(":")[0]) for ev in moves]
          == [("2026-11-07T10:42:39", "♻️ replicas moved under a throttle on 2 topic(s) in 31 s"),
              ("2026-11-07T11:30:00", "♻️ replicas moved under a throttle on 1 topic(s) in 0 s")], [ev["text"] for ev in moves])
    check("🔧 in the config section", any("🔧 changed live, no restart" in x for x in log_report.config_changes_lines(res["configuration"])),
          log_report.config_changes_lines(res["configuration"]))
    text = "\n".join(log_report.timeline_text(tl, top=2))
    check("terminal: the changes further down listed", "⚙️ changes later in the timeline" in text and "♻️" in text, text)

def test_known_causes_from_past_cases():
    """causes that real support bundles got wrong (synthetic lines of the same shape): the MDS client is not Schema
    Registry, a wrong SASL mechanism is not a wrong password, an SMT that throws is not a converter, HTTP 5xx and the
    records of errors.log.enable have their cause, the more precise cause of a record comes first"""
    def causes_of(body, level="ERROR"):
        text = ("@@PGFILE@@|connect.log|100|1|0|2026-10-24T17:00:00|2026-10-24T18:00:00\n"
                f"@@PGREC@@|{level}|3|10|20|2026-10-24T17:00:01|2026-10-24T17:00:09\n{body}\n@@PGTS@@|2026-10-24T17:00:01 2026-10-24T17:00:09\n")
        with tempfile.TemporaryDirectory() as tmp:
            res = log_report.analyze(log_report.parse_records(records_file(tmp, text)))
        return [h["title"] for h in res["known_causes"]], res
    # the token login of a client to MDS (metadataServerUrls): 🪪, not 📐 Schema Registry, not the SR API key article
    got, res = causes_of("[2026-10-24 17:00:01,000] ERROR [worker] Failed to authenticate (org.apache.kafka.common.security.oauthbearer.OAuthBearerLoginModule)\n"
                         "    io.confluent.security.auth.client.rest.exceptions.RestClientException: Unauthorized; error code: 401")
    check("MDS client: 🪪", "🪪 MDS / RBAC token error" in got and "📐 Schema Registry error" not in got, got)
    kb = next(h for h in res["known_causes"] if h["title"] == "🔑 Authentication failure").get("kb_articles", [])
    check("MDS 401: not the Schema Registry API key article", not any("Schema Registry" in a.get("title", "") for a in kb), kb)
    got, _ = causes_of("[2026-10-24 17:00:01,000] WARN Error while refreshing active metadata server urls (io.confluent.security.auth.client.provider.HttpBasicCredentialProvider)", "WARN")
    check("MDS urls refresh: 🪪", got == ["🪪 MDS / RBAC token error"], got)
    got, _ = causes_of("[2026-10-24 17:00:01,000] ERROR Unexpected exception sending HTTP Request. (io.confluent.security.auth.client.rest.RestClient:449)\n"
                       "    java.net.SocketTimeoutException: Read timed out")
    check("MDS RestClient logger: 🪪", "🪪 MDS / RBAC token error" in got and "📐 Schema Registry error" not in got, got)
    # the Schema Registry client keeps its cause and its article
    got, res = causes_of("[2026-10-24 17:00:01,000] ERROR [sink|task-0] failed\n"
                         "    io.confluent.kafka.schemaregistry.client.rest.exceptions.RestClientException: Unauthorized; error code: 401")
    check("SR client: 📐", "📐 Schema Registry error" in got, got)
    kb = next(h for h in res["known_causes"] if h["title"] == "🔑 Authentication failure").get("kb_articles", [])
    check("SR 401: the Schema Registry API key article", any("Schema Registry" in a.get("title", "") for a in kb), kb)
    # a SASL mechanism the listener does not enable: 🛂, not 🔑
    got, _ = causes_of("[2026-10-24 17:00:01,000] INFO [SocketServer listenerType=BROKER, nodeId=1] Failed authentication with /10.0.0.1 "
                       "(channelId=10.0.0.2:9092-10.0.0.1:50000-0) (errorMessage=Client SASL mechanism 'OAUTHBEARER' not enabled in the server, "
                       "enabled mechanisms are [PLAIN]) (org.apache.kafka.common.network.Selector)")
    check("wrong SASL mechanism: 🛂 not 🔑", "🛂 Wrong security.protocol or SASL mechanism" in got and "🔑 Authentication failure" not in got, got)
    got, _ = causes_of("[2026-10-24 17:00:01,000] INFO [SocketServer listenerType=BROKER, nodeId=1] Failed authentication with /10.0.0.1 "
                       "(channelId=x) (errorMessage=Authentication failed: Invalid username or password) (org.apache.kafka.common.network.Selector)")
    check("a wrong password stays 🔑", "🔑 Authentication failure" in got, got)
    # an SMT that throws: 🪄, not 🔀 (with the Flatten advice); a converter error stays 🔀
    got, res = causes_of("[2026-10-24 17:00:01,000] ERROR [src|task-0] Error encountered in task src-0. Executing stage 'TRANSFORMATION' with class "
                         "'org.apache.kafka.connect.transforms.Flatten$Value', where source record is = SourceRecord{...}. (org.apache.kafka.connect.runtime.errors.LogReporter)\n"
                         "    org.apache.kafka.connect.errors.DataException: Flatten transformation does not support ARRAY for record with schemas (for field a.b).")
    check("SMT: 🪄 not 🔀", "🪄 Transformation (SMT) failed" in got and "🔀 Serialization or conversion error" not in got, got)
    check("SMT: ⏭️ errors.log.enable", "⏭️ Records failed in a stage (errors.log.enable)" in got, got)
    smt = next(h for h in res["known_causes"] if h["title"] == "🪄 Transformation (SMT) failed")
    check("Flatten advice", "connect-transforms jar" in smt["advice"], smt["advice"])
    got, _ = causes_of("[2026-10-24 17:00:01,000] ERROR [sink|task-0] Error encountered in task sink-0. Executing stage 'VALUE_CONVERTER' with class "
                       "'io.confluent.connect.avro.AvroConverter'. (org.apache.kafka.connect.runtime.errors.LogReporter)\n"
                       "    org.apache.kafka.connect.errors.DataException: Converting byte[] to Kafka Connect data failed due to serialization error")
    check("converter: 🔀 not 🪄", "🔀 Serialization or conversion error" in got and "🪄 Transformation (SMT) failed" not in got, got)
    # an HTTP 504 of the endpoint
    got, _ = causes_of("[2026-10-24 17:00:01,000] ERROR [http-sink|task-0] Error while processing HTTP request with Url : https://api.example.com/x, "
                       "Status code : 504, Reason Phrase : Gateway Timeout, Response Content : , (io.confluent.connect.http.writer.HttpWriterImpl)")
    check("HTTP 5xx: 🌩️", "🌩️ HTTP 5xx from the external system" in got, got)
    # the more precise cause first: 🗝️ before 🔐 for the same records, 🧬 before 🚫
    got, _ = causes_of("[2026-10-24 17:00:01,000] ERROR [s3|task-0] task failed\n"
                       "    javax.net.ssl.SSLException: java.lang.RuntimeException: Unexpected error: java.security.InvalidAlgorithmParameterException: the trustAnchors parameter must be non-empty")
    check("🗝️ before 🔐", got.index("🗝️ Empty or unreadable truststore") < got.index("🔐 TLS handshake failure"), got)
    order = [t for _, _, t, _ in log_report.HINTS]
    check("🧬 before 🚫 and 🔑", order.index("🧬 Not enough replicas") < order.index("🔑 Authentication failure") < order.index("🚫 Authorization failure"), order[:15])
    # the host of a Netty "UnknownHostException: Failed to resolve 'db.example.com.'" is the name, not "Failed"
    m = log_report.DNS_HOST_RX.search("java.net.UnknownHostException: Failed to resolve 'db.example.com' [A(1)]")
    check("DNS host", m and next(g for g in m.groups() if g) == "db.example.com", m and m.groups())
    # broker logs named server_<date>_<host>.log
    check("server_<date>_<host>.log is a broker log", log_report.file_component("logs/server_20261101_bk01.log") == "kafka",
          log_report.file_component("logs/server_20261101_bk01.log"))


def test_kerberos_ticket_expiry_causes():
    """the lines of a Kafka GSSAPI client whose Kerberos ticket expires, as other/kerberos-ticket-expiry reproduces them
    (synthetic principals and hosts): a ticket cache past its renew-until, a keytab out of date after a key change on
    the KDC, a failing re-login, a client started without a ticket, and the reconnect that ends in "terminated during
    authentication", which is not a TLS problem on a GSSAPI client"""
    def causes_of(body, level="WARN"):
        text = ("@@PGFILE@@|connect.log|100|1|0|2026-10-24T17:00:00|2026-10-24T18:00:00\n"
                f"@@PGREC@@|{level}|3|10|20|2026-10-24T17:00:01|2026-10-24T17:00:09\n{body}\n@@PGTS@@|2026-10-24T17:00:01 2026-10-24T17:00:09\n")
        with tempfile.TemporaryDirectory() as tmp:
            res = log_report.analyze(log_report.parse_records(records_file(tmp, text)))
        return [h["title"] for h in res["known_causes"]]
    got = causes_of("[2026-10-24 17:00:01,000] WARN [Principal=null]: Could not renew TGT due to problem running shell command: '/usr/bin/kinit -R'. "
                    "Exiting refresh thread. (org.apache.kafka.common.security.kerberos.KerberosLogin)\n"
                    "    org.apache.kafka.common.utils.internals.Shell$ExitCodeException: kinit: Ticket expired while renewing credentials")
    check("ticket cache past renew-until: 🎫 cache first", got and got[0] == "🎫 Kerberos ticket cache past its renewable lifetime", got)
    got = causes_of("[2026-10-24 17:00:01,000] ERROR [Principal=null]: NextRefresh: 2026-10-24T17:00:01.208+0000 is in the past: exiting refresh thread. "
                    "Check clock sync between this host and KDC - (KDC's clock is likely ahead of this host). Manual intervention will be required for "
                    "this client to successfully authenticate. Exiting refresh thread. (org.apache.kafka.common.security.kerberos.KerberosLogin)", "ERROR")
    check("last ticket under 60 s: 🎫 cache, not a clock skew", got and got[0] == "🎫 Kerberos ticket cache past its renewable lifetime", got)
    got = causes_of("[2026-10-24 17:00:01,000] WARN [Principal=app@EXAMPLE.COM]: Error when trying to re-Login, but will retry  "
                    "(org.apache.kafka.common.security.kerberos.KerberosLogin)\n"
                    "    javax.security.auth.login.LoginException: Checksum failed")
    check("re-login with an old keytab: 🎫 keytab first, then 🎫 re-login",
          got[:2] == ["🎫 Kerberos keytab out of date (key changed on the KDC)", "🎫 Kerberos re-login failing"], got)
    got = causes_of("[2026-10-24 17:00:01,000] WARN [Principal=app@EXAMPLE.COM]: No TGT found: will try again at 2026-10-24T17:01:01.000+0000 "
                    "(org.apache.kafka.common.security.kerberos.KerberosLogin)")
    check("No TGT found: 🎫 re-login", got == ["🎫 Kerberos re-login failing"], got)
    got = causes_of("[2026-10-24 17:00:01,000] WARN [Producer clientId=app-producer] Error connecting to node broker.example.com:9092 (id: 1 rack: null "
                    "isFenced: false) (org.apache.kafka.clients.NetworkClient)\n"
                    "    java.io.IOException: Channel could not be created for socket java.nio.channels.SocketChannel[closed]\n"
                    "    Caused by: org.apache.kafka.common.errors.SaslAuthenticationException: Failed to configure SaslClientAuthenticator\n"
                    "    Caused by: org.apache.kafka.common.KafkaException: Principal could not be determined from Subject, this may be a transient "
                    "failure due to Kerberos re-login")
    check("no principal after a failed re-login: 🎫 re-login", "🎫 Kerberos re-login failing" in got, got)
    got = causes_of("[2026-10-24 17:00:01,000] ERROR [worker] Failed to create producer (org.apache.kafka.connect.runtime.Worker)\n"
                    "    org.apache.kafka.common.KafkaException: javax.security.auth.login.LoginException: Could not login: the client is being asked "
                    "for a password, but the Kafka client code does not currently support obtaining a password from the user. not available to "
                    "garner  authentication information from the user", "ERROR")
    check("started without a ticket: 🎫 not found", "🎫 Kerberos ticket not found or not valid" in got, got)
    got = causes_of("[2026-10-24 17:00:01,000] WARN [Producer clientId=app-producer] Connection to node -1 (broker.example.com/10.0.0.1:9092) terminated "
                    "during authentication. This may happen due to any of the following reasons: (1) Firewall blocking Kafka TLS traffic (eg it may "
                    "only allow HTTPS traffic), (2) Transient network issue. (org.apache.kafka.clients.NetworkClient)")
    check("terminated during authentication: 🪓, not 🔐 TLS", got == ["🪓 Connection terminated during authentication"], got)
    # a CRC error of a record batch is not a Kerberos keytab
    got = causes_of("[2026-10-24 17:00:01,000] ERROR [sink|task-0] failed (org.apache.kafka.connect.runtime.WorkerSinkTask)\n"
                    "    org.apache.kafka.common.errors.CorruptRecordException: Record batch checksum failed", "ERROR")
    check("record checksum: not 🎫", not any(t.startswith("🎫") for t in got), got)


def test_verdict_prefers_causes_with_errors():
    """a HIGH cause seen once in a WARN of another connector is not the 👉 start with ahead of thousands of ERROR records
    of a MEDIUM cause; within a severity, the causes with ERROR records come first; only WARN records: catalogue order"""
    def rec(level, count, line, first, body):
        return f"@@PGREC@@|{level}|{count}|{line}|{line + 5}|{first}|{first}\n{body}\n@@PGTS@@|{first}\n"
    text = ("@@PGFILE@@|connect.log|1000|3|0|2026-10-24T17:00:00|2026-10-24T18:00:00\n"
            + rec("WARN", 1, 5, "2026-10-24T17:00:01",
                  "[2026-10-24 17:00:01,000] WARN [jdbc-src|task-0] Error while committing read transaction (io.confluent.connect.jdbc.source.JdbcSourceTask)\n"
                  "    com.mysql.cj.jdbc.exceptions.CommunicationsException: Communications link failure")
            + rec("ERROR", 5000, 20, "2026-10-24T17:05:00",
                  "[2026-10-24 17:05:00,000] ERROR [src|task-0] Error encountered in task src-0. Executing stage 'TRANSFORMATION' with class "
                  "'org.apache.kafka.connect.transforms.Flatten$Value'. (org.apache.kafka.connect.runtime.errors.LogReporter)\n"
                  "    org.apache.kafka.connect.errors.DataException: Flatten transformation does not support ARRAY for record with schemas (for field a.b)."))
    with tempfile.TemporaryDirectory() as tmp:
        res = log_report.analyze(log_report.parse_records(records_file(tmp, text)))
    by = {h["title"]: h for h in res["known_causes"]}
    check("🔌 still listed, HIGH", by.get("🔌 Connection failure", {}).get("severity") == "HIGH", list(by))
    cls, verdict = log_report.verdict(res, "ERROR/FATAL/WARN")
    check("start with a cause that has the ERROR records", "start with 🪄 Transformation (SMT) failed" in verdict, verdict)
    mediums = [bool(h["_errors"]) for h in res["known_causes"] if h["severity"] == "MEDIUM"]
    check("ERROR causes first within a severity", mediums == sorted(mediums, reverse=True), [h["title"] for h in res["known_causes"]])
    # only WARN records: the catalogue order, 🔌 first
    with tempfile.TemporaryDirectory() as tmp:
        res = log_report.analyze(log_report.parse_records(records_file(tmp, text.split("@@PGREC@@|ERROR")[0])))
    check("WARN only: 🔌 first", res["known_causes"][0]["title"] == "🔌 Connection failure", [h["title"] for h in res["known_causes"]])


def test_sslexception_socket_error_is_not_tls():
    """an SSLException that only wraps a socket error (an LDAPS connection, already open, that times out or is reset) is
    not 🔐 TLS handshake failure, and must not become the 👉 start with of the verdict ahead of the connect timeouts; a
    real handshake failure stays 🔐"""
    def rec(level, count, line, first, last, body):
        return (f"@@PGREC@@|{level}|{count}|{line}|{line + 5}|{first}|{last}\n{body}\n@@PGTS@@|{first} {last}\n")
    ldap = "(io.confluent.security.auth.provider.ldap.LdapAuthenticateCallbackHandler)"
    text = ("@@PGFILE@@|metadata-service.log|1000|3|0|2026-10-24T17:00:00|2026-10-24T18:00:00\n"
            + rec("WARN", 6, 10, "2026-10-24T17:15:00", "2026-10-24T17:16:00",
                  f"[2026-10-24 17:15:00,000] WARN Caught exception searching for LDAP User. javax.naming.ldap.InitialLdapContext@1a2b3c4d  {ldap}\n"
                  "    javax.naming.CommunicationException: Connection timed out (Read failed) [Root exception is javax.net.ssl.SSLException: Connection timed out (Read failed)]; remaining name 'OU=Users,DC=example,DC=com'\n"
                  "    Caused by: javax.net.ssl.SSLException: Connection timed out (Read failed)\n"
                  "    Caused by: java.net.SocketException: Connection timed out (Read failed)")
            + rec("WARN", 2, 20, "2026-10-24T17:15:01", "2026-10-24T17:15:02",
                  f"[2026-10-24 17:15:01,000] WARN Caught exception searching for LDAP Group. javax.naming.ldap.InitialLdapContext@1a2b3c4d  {ldap}\n"
                  "    javax.naming.CommunicationException: Connection reset [Root exception is javax.net.ssl.SSLException: Connection reset]; remaining name 'CN=group,DC=example,DC=com'\n"
                  "    Caused by: javax.net.ssl.SSLException: Connection reset")
            + rec("ERROR", 40, 30, "2026-10-24T17:20:00", "2026-10-24T17:59:00",
                  f"[2026-10-24 17:20:00,000] ERROR Failed to obtain user DN for user1. javax.naming.ldap.InitialLdapContext@1a2b3c4d  {ldap}\n"
                  "    io.confluent.security.auth.provider.ldap.LdapException: LDAP context could not be created with provided configs\n"
                  "    Caused by: javax.naming.CommunicationException: 10.0.0.1:636 [Root exception is java.net.SocketTimeoutException: connect timed out]\n"
                  "    Caused by: java.net.SocketTimeoutException: connect timed out"))
    with tempfile.TemporaryDirectory() as tmp:
        res = log_report.analyze(log_report.parse_records(records_file(tmp, text)))
    causes = {h["title"]: h["occurrences"] for h in res["known_causes"]}
    check("no 🔐 for socket errors under an SSLException", "🔐 TLS handshake failure" not in causes, causes)
    check("the read timeout is a ⏱️", causes.get("⏱️ Timeouts", 0) >= 6, causes)
    cls, verdict = log_report.verdict(res, "ERROR/FATAL/WARN")
    check("start with 🔌", "start with 🔌 Connection failure" in verdict, verdict)
    # a real TLS failure still matches the 🔐 pattern, the socket errors under an SSLException do not
    tls = next(c for c in log_report.known_causes.KNOWN_CAUSES if c["name"] == "tls_handshake")["pattern"]
    for line, want in (("javax.net.ssl.SSLException: Unrecognized SSL message, plaintext connection?", True),
                       ("javax.net.ssl.SSLException: Received fatal alert: certificate_expired", True),
                       ("javax.net.ssl.SSLException: Tag mismatch", True),
                       ("javax.net.ssl.SSLHandshakeException: Remote host terminated the handshake", True),
                       ("Caused by: javax.net.ssl.SSLException: Connection reset", False),
                       ("Caused by: javax.net.ssl.SSLException: Read timed out", False),
                       ("Caused by: javax.net.ssl.SSLException: Broken pipe (Write failed)", False),
                       ("Caused by: javax.net.ssl.SSLException: Socket closed", False)):
        check(f"🔐 {want}: {line}", bool(re.search(tls, line, re.I)) == want, line)



# 🧵 synthetic thread dumps (jstack -l shape) for the per-JVM analysis, the lock stalls and the threads stuck in socket I/O
def _td_thread(name, num, nid, state, frames, cpu=100.0, elapsed=1000.0, locks=(), owned=None):
    """one thread of a jstack dump: frames are 'pkg.Class.method' strings, locks [(index after frame, line)]"""
    head = {"RUNNABLE": "runnable", "BLOCKED": "waiting for monitor entry"}.get(state, "waiting on condition")
    detail = {"WAITING": " (parking)", "TIMED_WAITING": " (sleeping)", "BLOCKED": " (on object monitor)"}.get(state, "")
    out = [f'"{name}" #{num} prio=5 os_prio=0 cpu={cpu:.2f}ms elapsed={elapsed:.2f}s tid=0x00007f00000{num:05x} '
           f'nid={nid} {head}  [0x00007f0000000000]', f"   java.lang.Thread.State: {state}{detail}"]
    lk = dict(locks)
    for i, f in enumerate(frames):
        out.append(f"\tat {f}(Unknown Source)")
        if i in lk:
            out.append(f"\t- {lk[i]}")
    if owned is not None:
        out += ["", "   Locked ownable synchronizers:"] + ([f"\t- {o}" for o in owned] or ["\t- None"])
    return "\n".join(out) + "\n"


_TD_LOCK = "<0x00000000aaaa0001> (a java.util.concurrent.locks.ReentrantLock$NonfairSync)"
_TD_PARK = ["jdk.internal.misc.Unsafe.park", "java.util.concurrent.locks.LockSupport.park",
            "java.util.concurrent.locks.AbstractQueuedSynchronizer.acquire", "java.util.concurrent.locks.ReentrantLock$Sync.lock",
            "java.util.concurrent.locks.ReentrantLock.lock", "sun.security.ssl.SSLSocketImpl.closeNotify",
            "sun.security.ssl.SSLSocketImpl.shutdownOutput", "com.example.binlog.PacketChannel.close",
            "com.example.binlog.BinlogClient$5.run", "java.lang.Thread.run"]
_TD_WRITE = ["sun.nio.ch.FileDispatcherImpl.write0", "sun.nio.ch.SocketDispatcher.write", "sun.nio.ch.NioSocketImpl.tryWrite",
             "sun.nio.ch.NioSocketImpl.implWrite", "java.net.Socket$SocketOutputStream.write",
             "sun.security.ssl.SSLSocketOutputRecord.flush", "sun.security.ssl.KeyUpdate$KeyUpdateProducer.produce",
             "sun.security.ssl.SSLSocketImpl.readApplicationRecord", "com.example.binlog.ByteArrayInputStream.read",
             "com.example.binlog.BinlogClient.listen", "java.lang.Thread.run"]


def _td_dump(ts, threads):
    return f"{ts}\nFull thread dump OpenJDK 64-Bit Server VM (17.0.15+6-LTS mixed mode, sharing):\n\n" + "\n".join(threads) + "\n"


def _td_common(base_num, nid0, elapsed, n=12):
    """idle threads shared by the dumps of one JVM: a pool parked on a condition, a network thread in epollWait"""
    cond = ["jdk.internal.misc.Unsafe.park", "java.util.concurrent.locks.LockSupport.park",
            "java.util.concurrent.locks.AbstractQueuedSynchronizer$ConditionObject.await",
            "java.util.concurrent.LinkedBlockingQueue.take", "java.util.concurrent.ThreadPoolExecutor.getTask", "java.lang.Thread.run"]
    out = [_td_thread(f"pool-1-thread-{i}", base_num + i, hex(nid0 + i), "WAITING", cond, elapsed=elapsed,
                      locks=[(0, "parking to wait for  <0x00000000bbbb0001> (a java.util.concurrent.locks.AbstractQueuedSynchronizer$ConditionObject)")],
                      owned=[]) for i in range(n)]
    out.append(_td_thread("kafka-producer-network-thread | producer-1", base_num + 50, hex(nid0 + 50), "RUNNABLE",
                          ["sun.nio.ch.EPoll.wait", "sun.nio.ch.EPollSelectorImpl.doSelect", "org.apache.kafka.common.network.Selector.select",
                           "org.apache.kafka.clients.producer.internals.Sender.run", "java.lang.Thread.run"], elapsed=elapsed, owned=[]))
    return out


def _td_stall_jvm(times, with_owners=True, writer_cpu=(5000.0, 5000.0), extra=()):
    """the dumps of a JVM where 'blc-keepalive-db.example.com:3306' waits for the TLS lock held by 'blc-db.example.com:3306',
    blocked in a socket write in every dump"""
    dumps = []
    for i, ts in enumerate(times):
        el = 5000.0 + 60 * i
        th = _td_common(10, 0x1000, el)
        th.append(_td_thread("blc-keepalive-db.example.com:3306", 350, "0x2001", "WAITING", _TD_PARK, cpu=11.0, elapsed=el,
                             locks=[(0, "parking to wait for  " + _TD_LOCK)], owned=[] if with_owners else None))
        th.append(_td_thread("blc-db.example.com:3306", 371, "0x2002", "RUNNABLE", _TD_WRITE, cpu=writer_cpu[min(i, 1)],
                             elapsed=el, owned=[_TD_LOCK] if with_owners else None))
        th += [x(i, el) for x in extra]
        dumps.append(_td_dump(ts, th))
    return dumps


def _td_files(tmp, dumps_by_file):
    paths = []
    for name, text in dumps_by_file:
        p = os.path.join(tmp, name)
        with open(p, "w") as fh:
            fh.write(text)
        paths.append(p)
    return paths


def test_thread_dumps_of_two_jvms_analyzed_apart():
    """🧵 the dumps of 2 JVMs given together: one analysis per JVM (before, a single chain from the first dump: the 2 dumps
    of the second JVM were never compared, its lock stall never seen), the stall named, on the first dump of its JVM in the
    timeline; the dumps of 2 containers sharing OS thread ids (other thread numbers) are 2 JVMs"""
    import jvm_dumps
    tda = jvm_dumps._import_analyzer()
    healthy = [_td_dump(ts, _td_common(10, 0x5000, 100.0 + 60 * i)) for i, ts in
               enumerate(("2026-11-03 10:00:00", "2026-11-03 10:01:00", "2026-11-03 10:05:00"))]
    stalled = _td_stall_jvm(("2026-11-03 10:08:00", "2026-11-03 10:09:00"))
    with tempfile.TemporaryDirectory() as tmp:
        files = [(f"worker-8087-dump-{i}.txt", d) for i, d in enumerate(healthy, 1)] + \
                [(f"worker-8086-dump-{i}.txt", d) for i, d in enumerate(stalled, 1)]
        paths = _td_files(tmp, files)
        dumps = [d for p in paths for d in tda.parse_file(p)]
        dumps.sort(key=lambda d: d.timestamp)
        for i, d in enumerate(dumps, 1):
            d.index = i
        check("2 JVMs: 3 + 2 dumps", [len(g) for g in tda.split_jvms(dumps)] == [3, 2], [len(g) for g in tda.split_jvms(dumps)])
        labels = [f"b/{n}" for n, _ in files]
        of = {"files": [{"label": x, "path": p, "kind": "thread_dump"} for x, p in zip(labels, paths)],
              "commands": [{"kind": "thread_dump", "folder": "b", "files": labels, "command": "playground analyze thread-dump -f …"}]}
        groups = jvm_dumps.thread_dumps(of, tmp, "case")
        check("one group per JVM", len(groups) == 2 and [g["same_jvm"] for g in groups] == [3, 2], [(g.get("same_jvm"), g.get("error")) for g in groups])
        check("files of each JVM", groups[1]["files"] == labels[3:] and groups[0]["files"] == labels[:3], [g["files"] for g in groups])
        check("JVM named", "JVM 2 of 2: worker-8086-dump-1.txt, worker-8086-dump-2.txt" in (groups[1]["jvm"] or ""), groups[1]["jvm"])
        check("command of the JVM", groups[1]["command"].count(" -f ") == 2 and "worker-8086-dump-2.txt" in groups[1]["command"], groups[1]["command"])
        check("a thread report per JVM", all(os.path.isfile(os.path.join(tmp, f"case-thread-dumps-{n}.html")) for n in (1, 2)), os.listdir(tmp))
        stall = [f for f in groups[1]["findings"] if f["text"].startswith("Lock stall")]
        check("the stall of the second JVM, HIGH, waiter and holder named", stall and stall[0]["severity"] == "HIGH"
              and '"blc-keepalive-db.example.com:3306" (WAITING) waits for the j.u.c lock <0x00000000aaaa0001>' in stall[0]["text"]
              and 'held by "blc-db.example.com:3306" (RUNNABLE, blocked in a socket write over TLS (a TLS 1.3 KeyUpdate): '
                  'sun.nio.ch.FileDispatcherImpl.write0' in stall[0]["text"] and "the holder using no CPU" in stall[0]["text"]
              and "most likely" not in stall[0]["text"], groups[1]["findings"])
        check("nothing on the healthy JVM", [f["severity"] for f in groups[0]["findings"]] == ["OK"], groups[0]["findings"])
        tl = jvm_dumps.timeline_events(groups)
        check("the stall on dump #4, the first of its JVM", [x["text"].split(":")[0] for x in tl if "HIGH" in x["text"]] == ["🧵 thread dump #4 (15 threads)"], tl)
        res = {"summary": {}, "thread_dumps": groups, "heap_dumps": []}
        cls, text = log_report.dumps_verdict(res, "ok", "✅ fine.")
        check("verdict: the stall, not 'no deadlock nor stuck thread'", "1 critical / high finding(s), Lock stall, the same in all 2 dumps" in text, text)
    # 2 containers: the same thread names and OS thread ids, other thread numbers
    a = tda.Dump(threads=[tda.ThreadInfo(name=f"t-{i}", num=10 + i, nid=hex(i), state="WAITING") for i in range(10)])
    b = tda.Dump(threads=[tda.ThreadInfo(name=f"t-{i}", num=40 + i, nid=hex(i), state="WAITING") for i in range(10)])
    c = tda.Dump(threads=[tda.ThreadInfo(name=f"t-{i}", num=10 + i, nid=hex(i), state="WAITING") for i in range(10)])
    check("same names and nids, other thread numbers: 2 JVMs", not tda.same_jvm(a, b) and tda.same_jvm(a, c))


def test_thread_dump_single_waiter_stall_and_stuck_io():
    """🧵 a single thread waiting for a lock whose holder does not move in any dump is a stall (before: dropped, a lock
    with fewer than 2 waiters was never reported); without lock owners in the dump (jstack without -l) the holder is the
    thread stuck in socket I/O in the class that called lock(); a socket write stuck in every dump is reported, not a
    socket read of an idle connection, not a holder that uses CPU, not a single dump"""
    import jvm_dumps
    tda = jvm_dumps._import_analyzer()

    def run(texts):
        with tempfile.TemporaryDirectory() as tmp:
            paths = _td_files(tmp, [(f"d{i}.txt", t) for i, t in enumerate(texts)])
            dumps = [d for p in paths for d in tda.parse_file(p)]
        for i, d in enumerate(dumps, 1):
            d.index = i
        return tda.analyze(dumps, 10)

    times = ("2026-11-03 10:08:00", "2026-11-03 10:09:00", "2026-11-03 10:10:00")
    r = run(_td_stall_jvm(times))
    check("single waiter: a stall", len(r["stalls"]) == 1 and r["stalls"][0]["holder"] == "blc-db.example.com:3306"
          and not r["stalls"][0]["inferred"], r["stalls"])
    r = run(_td_stall_jvm(times, with_owners=False))
    st = [f["text"] for f in r["findings"] if f["text"].startswith("Lock stall")]
    check("no lock owners: the holder inferred", st and 'most likely held by "blc-db.example.com:3306"' in st[0]
          and "taken without -l" in st[0], r["findings"])
    r = run(_td_stall_jvm(times, with_owners=False, writer_cpu=(5000.0, 95000.0)))
    check("a holder that uses CPU is not inferred stuck", not any(f["text"].startswith("Lock stall") for f in r["findings"]), r["findings"])
    r = run(_td_stall_jvm(times[:1]))
    check("a single dump: no stall", not r["stalls"] and not any("stall" in f["text"] for f in r["findings"]), r["findings"])

    def writer(i, el):
        return _td_thread("jdbc-writer", 400, "0x3001", "RUNNABLE",
                          ["java.net.SocketOutputStream.socketWrite0", "java.net.SocketOutputStream.socketWrite",
                           "java.net.SocketOutputStream.write", "org.example.db.Protocol.send", "org.example.db.Statement.execute",
                           "java.lang.Thread.run"], cpu=700.0, elapsed=el, owned=[])

    def reader(i, el):
        return _td_thread("db-idle-reader", 401, "0x3002", "RUNNABLE",
                          ["java.net.SocketInputStream.socketRead0", "java.net.SocketInputStream.socketRead",
                           "java.net.SocketInputStream.read", "org.example.db.Protocol.readPacket", "java.lang.Thread.run"],
                          cpu=10.0, elapsed=el, owned=[])
    healthy = [_td_dump(ts, _td_common(10, 0x1000, 5000.0 + 60 * i) + [writer(i, 5000.0 + 60 * i), reader(i, 5000.0 + 60 * i)])
               for i, ts in enumerate(times)]
    r = run(healthy)
    io = [f for f in r["findings"] if f["text"].startswith("Stuck in a socket write")]
    check("a stuck socket write: MEDIUM", len(io) == 1 and io[0]["severity"] == "MEDIUM" and '"jdbc-writer"' in io[0]["text"]
          and "java.net.SocketOutputStream.socketWrite0, in org.example.db.Protocol.send" in io[0]["text"], r["findings"])
    check("not the idle reader, not the epollWait thread", not any("db-idle-reader" in f["text"] or "producer-network" in f["text"]
                                                                  for f in r["findings"]), r["findings"])
    check("JSON: stuck_io", [x["name"] for x in r["stuck_io"]] == ["jdbc-writer"], r["stuck_io"])


STATUS_CAPTURE = """[user@host ~]$ curl -s http://connect.example.com:8083/connectors/orders-sink/status | python3 -m json.tool
  % Total    % Received % Xferd  Average Speed   Time    Time     Time  Current
{
    "name": "orders-sink",
    "connector": {"state": "RUNNING", "worker_id": "10.0.0.1:8083"},
    "tasks": [
        {"id": 0, "state": "FAILED", "worker_id": "10.0.0.2:8083",
         "trace": "org.apache.kafka.connect.errors.ConnectException: Tolerance exceeded in error handler\\n\\tat org.apache.kafka.connect.runtime.WorkerSinkTask.convertAndTransformRecord(WorkerSinkTask.java:518)\\nCaused by: org.apache.kafka.common.errors.SerializationException: Unknown magic byte!\\n\\tat io.confluent.kafka.serializers.AbstractKafkaSchemaSerDe.getByteBuffer(AbstractKafkaSchemaSerDe.java:600)\\n"},
        {"id": 1, "state": "RUNNING", "worker_id": "10.0.0.1:8083"}
    ],
    "type": "sink"
}
[user@host ~]$ curl -s "http://connect.example.com:8083/connectors?expand=status"
{"payments-source": {"status": {"name": "payments-source", "connector": {"state": "FAILED", "worker_id": "10.0.0.3:8083", "trace": "java.lang.IllegalStateException: boom\\n\\tat a.b.C.start(C.java:1)"}, "tasks": [], "type": "source"}}}
"""


def test_rest_status_dump_traces():
    """#3b: a REST status dump saved as .txt (prompt, curl progress, pretty-printed JSON, a map of ?expand=status): each
    FAILED connector / task is an ERROR record with its [connector|task-N] context, the worker and the trace"""
    with tempfile.TemporaryDirectory() as tmp:
        src = os.path.join(tmp, "connector_status.txt")
        with open(src, "w") as fh:
            fh.write(STATUS_CAPTURE)
        out = os.path.join(tmp, "out")
        old, sys.stdout = sys.stdout, io.StringIO()
        try:
            rc = rest_dumps.main(["rest_dumps.py", src, out])
            printed = sys.stdout.getvalue()
        finally:
            sys.stdout = old
        check("recognized", rc == 0 and printed.split("\t")[:3] == ["2", "2", "0"], (rc, printed))
        log = open(os.path.join(out, "rest-status.log")).read()
        check("task record", "ERROR [orders-sink|task-0] REST status: task orders-sink-0 is FAILED on worker 10.0.0.2:8083 (sink connector)" in log, log)
        check("trace lines", "\tat org.apache.kafka.connect.runtime.WorkerSinkTask" in log
              and "Caused by: org.apache.kafka.common.errors.SerializationException: Unknown magic byte!" in log, log)
        check("connector record", "ERROR [payments-source] REST status: connector payments-source is FAILED on worker 10.0.0.3:8083" in log, log)
        check("RUNNING task left out", "task-1" not in log, log)
        # a log that only mentions "tasks": not a REST output
        plain = os.path.join(tmp, "connect.log")
        with open(plain, "w") as fh:
            fh.write('[2026-11-06 06:16:24,209] INFO {"tasks": 2, "state": "x"} (a.b.C)\n')
        check("not a REST output", rest_dumps.main(["rest_dumps.py", plain, os.path.join(tmp, "out2")]) == 1)


def test_connector_plugins_without_version_and_shadowed():
    """#3c: GET /connector-plugins?connectorsOnly=false saved as .txt: entries without a version are kept, and a class
    listed twice (one without a version: an old jar) is a HIGH finding of config lint and of 🔎 Findings"""
    plugins = [{"class": "io.confluent.connect.jdbc.JdbcSinkConnector", "type": "sink", "version": "10.7.4"},
               {"class": "org.apache.kafka.connect.transforms.Flatten$Value", "type": "transformation"},
               {"class": "org.apache.kafka.connect.transforms.Flatten$Value", "type": "transformation", "version": "7.9.1-ce"}]
    with tempfile.TemporaryDirectory() as tmp:
        src = os.path.join(tmp, "plugins.txt")
        with open(src, "w") as fh:
            fh.write('$ curl -s "http://connect.example.com:8083/connector-plugins?connectorsOnly=false"\n' + json.dumps(plugins) + "\n")
        old, sys.stdout = sys.stdout, io.StringIO()
        try:
            rc = rest_dumps.main(["rest_dumps.py", src, os.path.join(tmp, "out")])
        finally:
            sys.stdout = old
        check("plugin list recognized", rc == 0 and json.load(open(os.path.join(tmp, "out", "blocks", "1.json"))) == plugins)
        text = ("@@PGFILE@@|plugins.txt|2|0|0||\n@@PGCFG@@|connector plugins|file||||plugins.txt\n"
                "@@PGCFGL@@|io.confluent.connect.jdbc.JdbcSinkConnector=10.7.4\n"
                "@@PGCFGL@@|org.apache.kafka.connect.transforms.Flatten$Value=\n"
                "@@PGCFGL@@|org.apache.kafka.connect.transforms.Flatten$Value=7.9.1-ce\n")
        res = log_report.analyze(log_report.parse_records(records_file(tmp, text)))
    lint = [x for x in res["config_lint"] if x["connector"] == "connector plugins"]
    check("shadowed class", len(lint) == 1 and lint[0]["severity"] == "HIGH" and lint[0]["key"] == "org.apache.kafka.connect.transforms.Flatten$Value"
          and "loaded from two places" in lint[0]["message"] and "org/apache/kafka/connect/transforms/Flatten.class" in lint[0]["message"], lint)
    check("in findings", any(f["text"].startswith("🧩 org.apache.kafka.connect.transforms.Flatten$Value") for f in res["findings"]), res["findings"])
    cls, verdict = log_report.verdict(res, "ERROR/FATAL")
    check("not a ✅ (#4)", cls == "warn" and verdict.startswith("🔎 No ERROR/FATAL record") and "1 critical / high finding(s)" in verdict, verdict)


def test_no_kafka_log_in_the_input():
    """#14: an input of host captures and a GC log: no period covered from their dates, no gap, and the verdict says that
    there is no Kafka / Connect log instead of a ✅; a real log next to them keeps its period"""
    with tempfile.TemporaryDirectory() as tmp:
        capture = os.path.join(tmp, "capture_broker01.txt")
        with open(capture, "w") as fh:
            fh.write("=== uptime\n 16:48:00 up 120 days\n=== ls -l /var/lib/kafka\n-rw-r--r-- 1 kafka kafka 10 2025-06-25 16:09:06 meta.properties\n")
        gc = os.path.join(tmp, "kafkaServer-gc.log")
        with open(gc, "w") as fh:
            for i in range(6):
                fh.write(f"[2026-09-07T21:4{i}:28.000+0000][info][gc] GC({i}) Pause Young (Normal) (G1 Evacuation Pause) 100M->50M(1G) 12.3ms\n")
        log = os.path.join(tmp, "server.log")
        with open(log, "w") as fh:
            fh.write("[2026-10-25 15:00:00,000] INFO [KafkaServer id=1] started (kafka.server.KafkaServer)\n")
        sources = os.path.join(tmp, "sources")
        with open(sources, "w") as fh:
            fh.write(f"capture_broker01.txt\t{capture}\t1\nkafkaServer-gc.log\t{gc}\t1\nserver.log\t{log}\t1\n")
        check("unleveled", log_overview.unleveled(sources) == ["capture_broker01.txt"], log_overview.unleveled(sources))
        check("GC log", bundle_triage.kind_of("kafkaServer-gc.log", gc) == "gc_log")
        not_logs = os.path.join(tmp, "not-logs")
        with open(not_logs, "w") as fh:
            fh.write("kafkaServer-gc.log\tgc\ncapture_broker01.txt\tunleveled\n")
        only = ("@@PGFILE@@|capture_broker01.txt|4|0|0|2025-06-25T16:09:06|2025-06-25T16:09:06\n"
                "@@PGFILE@@|kafkaServer-gc.log|6|0|0|2026-09-07T21:40:28|2026-09-07T21:45:28\n")
        files = log_report.parse_records(records_file(tmp, only))
        log_report.mark_not_logs(files, not_logs)
        res = log_report.analyze(files)
        s = res["summary"]
        check("no period", s["log_first_timestamp"] is None and s["log_duration_seconds"] is None and not res["coverage"]["gaps"], s)
        cls, verdict = log_report.verdict(res, "ERROR/FATAL")
        check("no Kafka log verdict", cls == "warn" and verdict.startswith("🔎 No Kafka / Connect log in the input")
              and "1 GC log(s)" in verdict and "1 file(s) without a line with a log level" in verdict, verdict)
        check("ticket", "**Period covered:** none (no Kafka / Connect log)" in log_report.ticket_markdown(res, "t", "ERROR/FATAL"))
        files = log_report.parse_records(records_file(tmp, only + "@@PGFILE@@|server.log|1|0|0|2026-10-25T15:00:00|2026-10-25T15:30:00\n"))
        log_report.mark_not_logs(files, not_logs)
        res = log_report.analyze(files)
        check("period of the real log only", res["summary"]["log_first_timestamp"].startswith("2026-10-25T15:00")
              and not res["summary"]["no_kafka_log"], res["summary"])
        check("✅ with a real log", log_report.verdict(res, "ERROR/FATAL")[1].startswith("✅ No ERROR/FATAL record"))


def test_cfk_bundle_detection():
    """#3a: one CFK custom resource next to a .txt log is not a CFK bundle (the log was never digested); several CRs,
    a CR with a pod log, an operator log, a support bundle are"""
    import subprocess
    logs_sh = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "..", "scripts", "cli", "src", "commands", "analyze", "logs.sh")
    funcs = subprocess.run(["sed", "-n", "/^function is_cfk_bundle/,/^}/p", logs_sh], capture_output=True, text=True).stdout
    cr = "apiVersion: platform.confluent.io/v1beta1\nkind: Connector\nmetadata:\n  name: orders-sink\n"

    def bundle(files):
        with tempfile.TemporaryDirectory() as tmp:
            for name, content in files.items():
                path = os.path.join(tmp, name)
                os.makedirs(os.path.dirname(path), exist_ok=True)
                with open(path, "w") as fh:
                    fh.write(content)
            return subprocess.run(["bash", "-c", funcs + '\nis_cfk_bundle "$1"', "x", tmp]).returncode == 0
    check("one CR and a .txt log", not bundle({"orders-sink.yaml": cr, "evidence.txt": "[2026-11-06 06:16:24,209] ERROR x\n"}))
    check("one CR alone", not bundle({"orders-sink.yaml": cr}))
    check("two CRs", bundle({"orders-sink.yaml": cr, "kafka.yaml": cr.replace("Connector", "Kafka")}))
    check("a CR and a pod log", bundle({"connect.yaml": cr, "connect-0.log": "x\n"}))
    check("operator log", bundle({"confluent-operator-5c94578d76-fjlb5.log": "x\n"}))
    check("support bundle", bundle({"cluster-details.txt": "x\n"}))


def analyzed(text):
    with tempfile.TemporaryDirectory() as tmp:
        files = log_report.parse_records(records_file(tmp, text))
        res = log_report.analyze(files)
        res["data_to_request"] = log_report.data_to_request(res, files)
    return res


def test_root_cause_keys_without_names_and_durations():
    """the same message of the Connect runtime for several connectors is one root cause (a graceful stop of 149 tasks at
    once: one row, not 149), so are a duration ([7336us] / [19ms]) and a one-shot client id; the timeline has no "first
    ERROR" row for a root cause that a known cause already covers, except where that known cause starts"""
    def rec(level, line, t, body, count=1):
        return f"@@PGREC@@|{level}|{count}|{line}|{line}|2026-10-23T{t}|2026-10-23T{t}\n{body}\n@@PGTS@@|2026-10-23T{t}\n"
    text = ("@@PGFILE@@|connect.log|1000|6|6|2026-10-23T18:00:00|2026-10-23T19:00:00\n"
            + rec("ERROR", 10, "18:30:24", "[2026-10-23 18:30:24,000] ERROR [orders-sink|task-0] Graceful stop of task orders-sink-0 failed. (org.apache.kafka.connect.runtime.Worker:1393)")
            + rec("ERROR", 11, "18:31:29", "[2026-10-23 18:31:29,000] ERROR [payments-src|task-0] Graceful stop of task payments-src-0 failed. (org.apache.kafka.connect.runtime.Worker:1393)")
            + rec("ERROR", 12, "18:31:35", "[2026-10-23 18:31:35,000] ERROR [audit-sink|task-3] Graceful stop of task audit-sink-3 failed. (org.apache.kafka.connect.runtime.Worker:1393)")
            + rec("ERROR", 20, "18:40:00", "[2026-10-23 18:40:00,000] ERROR [cb-src|task-0] [com.example.io][AuthFailedEvent][7336us] User authentication failed; check username and password. {\"remote\":\"db.example.com:11207\"} (com.example.Core:1)")
            + rec("ERROR", 21, "18:41:00", "[2026-10-23 18:41:00,000] ERROR [cb-src|task-0] [com.example.io][AuthFailedEvent][19ms] User authentication failed; check username and password. {\"remote\":\"db.example.com:11207\"} (com.example.Core:1)")
            + rec("WARN", 30, "18:42:00", "[2026-10-23 18:42:00,000] WARN [cdc-src|task-4] App info kafka.consumer for consumer-cdc-src-4-ORDERS-9967419 unregistered (org.apache.kafka.common.utils.AppInfoParser:1)")
            + rec("WARN", 31, "18:43:00", "[2026-10-23 18:43:00,000] WARN [cdc-src|task-5] App info kafka.consumer for consumer-cdc-src-5-PAYMENTS-9967422 unregistered (org.apache.kafka.common.utils.AppInfoParser:1)"))
    res = analyzed(text)
    stops = [c for c in res["root_causes"] if "Graceful stop of task" in c["label"]]
    check("one root cause for the graceful stops of 3 connectors", len(stops) == 1 and stops[0]["occurrences"] == 3
          and set(stops[0]["connectors"]) == {"orders-sink", "payments-src", "audit-sink"}, [c["label"] for c in res["root_causes"]])
    auth = [c for c in res["root_causes"] if "AuthFailedEvent" in c["label"]]
    check("one root cause for [7336us] and [19ms]", len(auth) == 1 and auth[0]["occurrences"] == 2, [c["label"] for c in res["root_causes"]])
    apps = [c for c in res["root_causes"] if "App info kafka.consumer" in c["label"]]
    check("one root cause for the one-shot client ids", len(apps) == 1 and apps[0]["occurrences"] == 2, [c["label"] for c in res["root_causes"]])
    rows = [ev for ev in res["timeline"] if "Graceful stop" in ev["text"] or "🛑" in " ".join(ev.get("known_causes") or [])]
    check("one timeline row for the stops, with its known cause", len(rows) == 1 and rows[0].get("known_causes") == ["🛑 Task or connector did not stop in time"]
          and rows[0]["time"] == "2026-10-23T18:30:24", [(ev["time"], ev["text"], ev.get("known_causes")) for ev in res["timeline"]])
    check("mask_names", log_report.mask_ids(log_report.mask_names("WorkerSinkTask{id=orders-sink-3} Commit of offsets timed out", "orders-sink"))
          == "WorkerSinkTask{id=<task>} Commit of offsets timed out")
    check("a connector name is masked as a whole word only", log_report.mask_names("at io.confluent.connect.jdbc.sink.JdbcSinkTask, group connect-jdbc", "jdbc")
          == "at io.confluent.connect.jdbc.sink.JdbcSinkTask, group connect-<connector>")


def test_known_causes_and_fixed_bugs_from_audit():
    """causes found missing by the audit of past cases (synthetic lines of the same shape): S3 tombstones skipped (and 🩹
    CC-43920 from the plugin version), Kerberos without a ticket, a JDBC table missing, DEBUG_ traces at ERROR, a license
    that could not be checked is 📜 / 🧷 and not ⚙️ (librdkafka advice), and 🩹 KAFKA-19697 from the CP version"""
    def causes_of(body, events="", cp=""):
        text = ("@@PGFILE@@|connect.log|100|1|3|2026-10-24T17:00:00|2026-10-24T18:00:00\n"
                f"@@PGREC@@|ERROR|3|10|20|2026-10-24T17:00:01|2026-10-24T17:00:09\n{body}\n@@PGTS@@|2026-10-24T17:00:01 2026-10-24T17:00:09\n"
                + events + (f"@@PGEVT@@|kafka_version|1|2026-10-24T17:00:00||{cp}\n" if cp else ""))
        res = analyzed(text)
        return [h["title"] for h in res["known_causes"]], res
    got, res = causes_of("[2026-10-24 17:00:01,000] ERROR [s3-sink|task-0] Error encountered in task s3-sink-0. Executing stage 'TASK_PUT' with class "
                         "'org.apache.kafka.connect.sink.SinkTask'. (org.apache.kafka.connect.runtime.errors.LogReporter)\n"
                         "    org.apache.kafka.connect.errors.DataException: Skipping null value record.",
                         "@@PGEVT@@|plugin_version|1|2026-10-24T17:00:00|s3-sink|12.1.13 io.confluent.connect.s3.S3SinkConnector\n")
    check("S3 tombstones: 🫥, not 🔀", "🫥 Null value (tombstone) records skipped by the sink" in got and "🔀 Serialization or conversion error" not in got, got)
    bug = next((b for b in res["fixed_bugs"] if b["ref"].startswith("CC-43920")), None)
    check("🩹 CC-43920 affected on 12.1.13", bug and bug["connectors"][0]["verdict"] == "affected" and bug["connectors"][0]["upgrade_to"] == "12.1.14", res["fixed_bugs"])
    got, _ = causes_of("[2026-10-24 17:00:01,000] ERROR [hdfs-sink|task-0] Exception on topic partition orders-1:  (io.confluent.connect.hdfs.TopicPartitionWriter:487)\n"
                       "    org.apache.kafka.connect.errors.ConnectException: java.io.IOException: javax.security.sasl.SaslException: GSS initiate failed "
                       "[Caused by GSSException: No valid credentials provided (Mechanism level: Failed to find any Kerberos tgt)]\n"
                       "    Caused by: GSSException: No valid credentials provided (Mechanism level: Failed to find any Kerberos tgt)")
    check("Kerberos: 🎫 first", got and got[0] == "🎫 Kerberos ticket not found or not valid", got)
    got, _ = causes_of("[2026-10-24 17:00:01,000] ERROR [jdbc-sink|task-0] Error encountered in task jdbc-sink-0. Executing stage 'TASK_PUT' (org.apache.kafka.connect.runtime.errors.LogReporter)\n"
                       "    io.confluent.connect.jdbc.sink.TableAlterOrCreateException: Table \"db\".\"public\".\"orders\" is missing and auto-creation is disabled")
    check("JDBC table missing: 🗄️", "🗄️ JDBC sink: table or column missing (auto.create / auto.evolve off)" in got, got)
    got, _ = causes_of("[2026-10-24 17:00:01,000] ERROR DEBUG_ADD_RECORD: #198 - topic=orders, partition=10, offset=15, opType=i (io.confluent.connect.jdbc.sink.BufferedRecords:120)")
    check("DEBUG_ traces at ERROR: 🪵 only", got == ["🪵 Debug traces logged at ERROR"], got)
    got, _ = causes_of("[2026-10-24 17:00:01,000] ERROR [hub-sink|task-0] Failed to start task hub-sink-0 (org.apache.kafka.connect.runtime.Worker:1)\n"
                       "    org.apache.kafka.common.config.ConfigException: Invalid value io.confluent.connect.utils.licensing.LicenseValidator$Failure: "
                       "Could not verify '${secret:hub-sink:confluent.license}' for configuration confluent.license")
    check("license not verified: 📜 and 🧷, not ⚙️", "📜 License cannot be verified" in got
          and "🧷 Config provider placeholder not resolved" in got
          and "⚙️ Invalid client configuration" not in got, got)
    got, _ = causes_of("[2026-11-30 14:05:14,352] ERROR [mqtt-src|worker] WorkerConnector{id=mqtt-src} Error while starting connector "
                       "(org.apache.kafka.connect.runtime.WorkerConnector:201)\n"
                       "    org.apache.kafka.common.KafkaException: Failed to create new KafkaAdminClient\n"
                       "    Caused by: org.apache.kafka.common.config.ConfigException: Invalid url in bootstrap.servers: <no value>")
    check("a bootstrap.servers never rendered: 🔗, not ⚙️", "🔗 bootstrap.servers is not a valid url" in got
          and "⚙️ Invalid client configuration" not in got, got)
    got, _ = causes_of("[2026-10-24 17:00:01,000] ERROR [app] %3|1793896102.923|CONFERR|rdkafka#producer-1| No such configuration property: \"bogus.property\"")
    check("⚙️ kept for a client property", "⚙️ Invalid client configuration" in got, got)
    npe = ("[2026-10-24 17:00:01,000] ERROR [mq-src|task-1] Failed to start task mq-src-1 (org.apache.kafka.connect.runtime.Worker:1)\n"
           "    java.lang.NullPointerException\n"
           "        at org.apache.kafka.connect.runtime.Worker$ConnectorStatusMetricsGroup.recordTaskRemoved(Worker.java:2760)")
    _, res = causes_of(npe, cp="7.9.5-ce")
    bug = next((b for b in res["fixed_bugs"] if b["ref"].startswith("KAFKA-19697")), None)
    check("🩹 KAFKA-19697 affected on CP 7.9.5", bug and bug["connectors"] == [{"connector": "mq-src", "version": "7.9.5", "verdict": "affected", "upgrade_to": "7.9.8"}], res["fixed_bugs"])
    check("CP upgrade line", "upgrade Confluent Platform to 7.9.8" in log_report.fixed_bug_lines(bug)[0], log_report.fixed_bug_lines(bug))
    _, res = causes_of(npe, cp="8.3.0-ce")
    bug = next((b for b in res["fixed_bugs"] if b["ref"].startswith("KAFKA-19697")), None)
    check("🩹 KAFKA-19697 fixed on CP 8.3.0", bug and bug["verdict"] == "fixed", res["fixed_bugs"])
    _, res = causes_of(npe)
    bug = next((b for b in res["fixed_bugs"] if b["ref"].startswith("KAFKA-19697")), None)
    check("🩹 KAFKA-19697 unknown without a CP version", bug and bug["verdict"] == "unknown" and "CP version not in the logs" in log_report.fixed_bug_lines(bug)[0], res["fixed_bugs"])


def test_fixed_bugs_from_release_notes():
    """🩹 entries from the release notes (synthetic lines of the same shape): a plugin bug gets ⛔ / ✅ / ❔ from the
    version of the connector, a regression (ORA-00310, CC-23454) does not affect a version before it, the same ORA- code
    logged by a connector of another plugin is not that bug, and a bug of the runtime (MirrorMaker 2, KAFKA-15607) gets
    its verdict from the CP version"""
    def bugs_of(body, events="", cp=""):
        text = ("@@PGFILE@@|connect.log|100|1|3|2026-10-24T17:00:00|2026-10-24T18:00:00\n"
                f"@@PGREC@@|ERROR|3|10|20|2026-10-24T17:00:01|2026-10-24T17:00:09\n{body}\n@@PGTS@@|2026-10-24T17:00:01 2026-10-24T17:00:09\n"
                + events + (f"@@PGEVT@@|kafka_version|1|2026-10-24T17:00:00||{cp}\n" if cp else ""))
        return {b["ref"]: b for b in analyzed(text)["fixed_bugs"]}
    def card(name, version, cls):
        return f"@@PGEVT@@|plugin_version|1|2026-10-24T17:00:00|{name}|{version} {cls}\n"
    cdc = "io.confluent.connect.oracle.cdc.OracleCdcSourceConnector"
    npe = ("[2026-10-24 17:00:01,000] ERROR [cdc-src|task-0] WorkerSourceTask{id=cdc-src-0} Task threw an uncaught and unrecoverable exception (org.apache.kafka.connect.runtime.WorkerTask:1)\n"
           "    java.lang.NullPointerException\n"
           "        at io.confluent.connect.oracle.cdc.transaction.TransactionAwareBlockingQueue.isRemoveTransactionRecord(TransactionAwareBlockingQueue.java:349)")
    got = bugs_of(npe, card("cdc-src", "2.10.2", cdc)).get("CC-27327")
    check("⛔ CC-27327 on 2.10.2", got and got["connectors"] == [{"connector": "cdc-src", "version": "2.10.2", "verdict": "affected", "upgrade_to": "2.10.6"}], got)
    got = bugs_of(npe, card("cdc-src", "2.12.5", cdc)).get("CC-27327")
    check("✅ CC-27327 on 2.12.5", got and got["verdict"] == "fixed", got)
    got = bugs_of(npe).get("CC-27327")
    check("❔ CC-27327 without a version", got and got["verdict"] == "unknown", got)
    ora = ("[2026-10-24 17:00:01,000] ERROR [cdc-src|task-0] Exception in RecordQueue thread (io.confluent.connect.oracle.cdc.util.RecordQueue:1)\n"
           "    java.sql.SQLException: ORA-00310: archived log contains sequence 1203; sequence 1200 required")
    got = bugs_of(ora, card("cdc-src", "2.8.5", cdc)).get("CC-23454")
    check("⛔ ORA-00310 regression on 2.8.5", got and got["connectors"][0]["verdict"] == "affected" and got["connectors"][0]["upgrade_to"] == "2.8.6", got)
    got = bugs_of(ora, card("cdc-src", "2.8.2", cdc)).get("CC-23454")
    check("✅ ORA-00310 before the regression (2.8.2)", got and got["verdict"] == "fixed", got)
    got = bugs_of(ora, card("cdc-src", "2.15.2", cdc)).get("CC-23454")
    check("✅ ORA-00310 on 2.15.2", got and got["verdict"] == "fixed", got)
    other = ora.replace("cdc-src", "jdbc-src")
    check("ORA-00310 of a JDBC source: not the Oracle CDC bug",
          "CC-23454" not in bugs_of(other, card("jdbc-src", "10.8.4", "io.confluent.connect.jdbc.JdbcSourceConnector")))
    mm2 = ("[2026-10-24 17:00:01,000] ERROR [mm2-checkpoint|worker] Scheduler for MirrorCheckpointConnector caught exception in scheduled task: syncing offsets (org.apache.kafka.connect.mirror.Scheduler:1)\n"
           "    java.lang.NullPointerException\n"
           "        at org.apache.kafka.connect.mirror.MirrorCheckpointTask.syncGroupOffset(MirrorCheckpointTask.java:338)")
    got = bugs_of(mm2, cp="7.5.1-ce").get("KAFKA-15607 (PR-14587)")
    check("⛔ KAFKA-15607 on CP 7.5.1", got and got["connectors"][0]["verdict"] == "affected" and got["connectors"][0]["upgrade_to"] == "7.5.3", got)
    got = bugs_of(mm2, cp="7.6.0-ccs").get("KAFKA-15607 (PR-14587)")
    check("✅ KAFKA-15607 on CP 7.6.0", got and got["verdict"] == "fixed", got)
    warn = ("[2026-10-24 17:00:01,000] ERROR Ignoring offset partition key with an unexpected format for the second element in the partition key list. "
            "Expected type: java.util.Map, actual type: null (org.apache.kafka.connect.storage.OffsetUtils:1)")
    check("KAFKA-16392 on CP 7.5.0", bugs_of(warn, cp="7.5.0-ce").get("KAFKA-16392 (PR-15562)", {}).get("verdict") == "affected")
    check("a Map partition is not KAFKA-16392", "KAFKA-16392 (PR-15562)" not in bugs_of(warn.replace("actual type: null", "actual type: java.lang.String"), cp="7.5.0-ce"))


def test_zombie_task_after_failed_graceful_stop():
    """🧟 errors of a task on a worker after its graceful stop failed there, while it started on another worker: a HIGH
    finding; not when the task was started again on the same worker"""
    def start(t, task, w=""):
        return f"@@PGEVT@@|task_start|1|2026-10-23T{t}|{task.rsplit('-', 1)[0]}|{task}\n"
    late = " ".join(f"2026-10-23T{h}:{m:02d}:00" for h in ("11", "12") for m in range(0, 60, 10))
    def text(restart_here=""):
        return ("@@PGFILE@@|w1/connect.log|100|0|0|2026-10-23T09:00:00|2026-10-23T13:00:00\n" + start("09:00:00", "other-0") + start("10:31:00", "orders-0")
                + "@@PGFILE@@|w2/connect.log|100|2|13|2026-10-23T09:00:00|2026-10-23T13:00:00\n"
                "@@PGREC@@|ERROR|1|50|50|2026-10-23T10:30:24|2026-10-23T10:30:24\n"
                "[2026-10-23 10:30:24,000] ERROR [orders|task-0] Graceful stop of task orders-0 failed. (org.apache.kafka.connect.runtime.Worker:1393)\n"
                "@@PGTS@@|2026-10-23T10:30:24\n"
                "@@PGREC@@|ERROR|12|60|90|2026-10-23T11:00:00|2026-10-23T12:50:00\n"
                "[2026-10-23 11:00:00,000] ERROR [orders|task-0] Failed to authenticate (org.apache.kafka.common.security.oauthbearer.OAuthBearerLoginModule:319)\n"
                f"@@PGTS@@|{late}\n" + start("09:00:00", "orders-0") + restart_here)
    res = analyzed(text())
    z = res["task_workers"].get("zombies") or []
    check("one zombie", len(z) == 1 and z[0]["task"] == "orders-0" and z[0]["worker"] == "w2/connect.log" and z[0]["errors"] == 12
          and z[0]["verified"] and z[0]["started_elsewhere"] == [{"worker": "w1/connect.log", "time": "2026-10-23T10:31:00"}], z)
    check("a HIGH finding", any(f.get("zombie") and f["severity"] == "HIGH" and "🧟 orders-0 still runs on w2/connect.log" in f["text"] for f in res["findings"]),
          [f["text"][:80] for f in res["findings"]])
    check("in the summary", "🧟 orders-0 still runs on w2/connect.log" in log_report.text_summary(res, []))
    check("in the ticket", "### Tasks still running after a failed graceful stop" in log_report.ticket_markdown(res, "t", "ERROR/FATAL/WARN"))
    res = analyzed(text(start("10:32:00", "orders-0")))
    check("restarted on the same worker: no zombie", not res["task_workers"].get("zombies"), res["task_workers"].get("zombies"))
    # logs without any "Starting task" line (no INFO lines): a few errors after the stop are not enough (the task may have
    # been started again there), a loop of them is reported, unverified, a MEDIUM finding
    res = analyzed(re.sub(r"@@PGEVT@@[^\n]*\n", "", text()))
    check("no INFO lines, 12 errors: no zombie", not res["task_workers"].get("zombies"), res["task_workers"].get("zombies"))
    res = analyzed(re.sub(r"@@PGEVT@@[^\n]*\n", "", text()).replace("@@PGREC@@|ERROR|12|60|90|", "@@PGREC@@|ERROR|1200|60|90|")
                   .replace(f"@@PGTS@@|{late}", f"@@PGTS@@|x100 {late}"))
    z = res["task_workers"].get("zombies") or []
    check("no INFO lines: unverified zombie", len(z) == 1 and not z[0]["verified"] and "may still run" in log_report.zombie_text(z[0])
          and "unverified" in log_report.zombie_text(z[0]), z)
    check("no INFO lines: a MEDIUM finding", any(f.get("zombie") and f["severity"] == "MEDIUM" for f in res["findings"]))
    # the card: a short title, then one line per fact (not one long sentence)
    card = log_report.finding_view(next(f for f in res["findings"] if f.get("zombie")), {}, "file")
    check("card: title, count, one line per fact", card["html"].count("<div class='fi-advice'>") == 3 and "🧟 orders-0 may still run on" in card["html"]
          and "fi-count medium" in card["html"], card["html"])
    lines = log_report.zombie_lines(z[0])
    check("terminal: title then indented facts", len(lines) == 5 and lines[0].startswith("🧟 orders-0") and all(x.startswith("   ") for x in lines[1:]), lines)


def test_confluent_cloud_kb_and_data_to_request():
    """the Confluent Cloud article of 🔑 and the API key / audit log request only when the records point at Confluent
    Cloud; a self-managed cluster gets the broker logs, not the Confluent Cloud article"""
    def run(host):
        text = ("@@PGFILE@@|connect.log|100|1|3|2026-11-06T08:00:00|2026-11-06T09:00:00\n"
                "@@PGREC@@|ERROR|3|128|130|2026-11-06T08:50:22|2026-11-06T08:50:30\n"
                f"[2026-11-06 08:50:22,000] ERROR [AdminClient clientId=adminclient-3] Connection to node -1 ({host}/10.0.0.1:9092) failed authentication due to: "
                "Authentication failed (org.apache.kafka.clients.NetworkClient:1)\n"
                "    org.apache.kafka.common.errors.SaslAuthenticationException: Authentication failed\n"
                "@@PGTS@@|2026-11-06T08:50:22 2026-11-06T08:50:30\n")
        res = analyzed(text)
        auth = next(h for h in res["known_causes"] if h["title"] == "🔑 Authentication failure")
        return res, [a["title"] for a in auth.get("kb_articles") or []], [x["what"] for x in res["data_to_request"]]
    res, kb, asks = run("pkc-abc12.us-west-2.aws.confluent.cloud")
    check("ccloud detected", res["summary"]["confluent_cloud"] is True)
    check("ccloud: the Confluent Cloud article", any("Confluent Cloud" in t for t in kb), kb)
    kc = log_report.known_causes
    check("ccloud input, auth failure of another system: no Confluent Cloud article", not any("Confluent Cloud" in a["title"] for a in kc.links("🔑 Authentication failure", ["User authentication failed; check username and password. {\"remote\":\"db.example.com:11207\"}"], True).get("kb_articles", [])))
    check("ccloud input: the ACL article of a Connect cluster on Confluent Cloud", any("Confluent Cloud" in a["title"] for a in kc.links("🚫 Authorization failure", ["AuthorizationException: Principal = User:sa-1 is denied operation Describe"], True)["kb_articles"]))
    check("self-managed: no ACL article of Confluent Cloud", not any("Confluent Cloud" in a["title"] for a in kc.links("🚫 Authorization failure", ["AuthorizationException: Principal = User:sa-1 is denied operation Describe"], False).get("kb_articles", [])))
    check("ccloud: the API key and audit log, no broker logs", any("API key" in w for w in asks) and not any("broker logs" in w for w in asks), asks)
    res, kb, asks = run("broker-1.example.com")
    check("self-managed: no Confluent Cloud article", not any("Confluent Cloud" in t for t in kb), kb)
    check("self-managed: the broker logs", any("broker logs" in w for w in asks) and not any("API key" in w for w in asks), asks)


def test_short_connect_logs():
    """⚠️ Connect workers whose logs cover less than 2 minutes, while the brokers of the input cover days: in the 🧭
    summary, the ticket and the data to request"""
    text = ("@@PGFILE@@|bundle/connect/logs/connect-0.log|50|1|1|2026-10-25T11:21:07|2026-10-25T11:21:17\n"
            "@@PGREC@@|ERROR|1|5|5|2026-10-25T11:21:10|2026-10-25T11:21:10\n[2026-10-25 11:21:10,000] ERROR [jdbc-sink|task-0] boom (x:1)\n@@PGTS@@|2026-10-25T11:21:10\n"
            "@@PGFILE@@|bundle/connect/logs/connect-1.log|50|0|0|2026-10-25T11:21:00|2026-10-25T11:22:55\n"
            "@@PGFILE@@|bundle/kafka/logs/kafka-0.log|5000|0|0|2026-10-15T00:00:00|2026-10-25T14:00:00\n"
            "@@PGFILE@@|bundle/connect/connect-distributed.properties|100|0|0|2026-10-20T08:00:00|2026-10-20T08:00:00\n")
    res = analyzed(text)
    short = res["summary"]["short_connect_logs"]
    check("two short workers", [x["seconds"] for x in short] == [10, 115], short)
    out = log_report.text_summary(res, [])
    check("summary", "⚠️ the logs of connect-0.log, connect-1.log cover only 10 s to 1 min 55 s" in out, out[:600])
    check("ticket", "**Short logs:**" in log_report.ticket_markdown(res, "t", "ERROR/FATAL/WARN"))
    check("data to request", any(x["what"].startswith("the Connect logs of") for x in res["data_to_request"]), res["data_to_request"])


def test_digest_format_notes_auth_failures_and_sink_livelock():
    """⚠️ the lines logged twice collapsed and the newest-first exports said by the digest (@@PGFILE@@ fields 8 and 9);
    🚷 the failed authentications seen by a broker, with the exact count per client IP and error; 🔂 a sink of files that
    rotates with empty offsets and never commits"""
    rot = "".join(f"@@PGEVT@@|sink_empty_rotation|{10 + i}|2026-11-07T10:{i:02d}:00|hdfs-sink|hdfs-sink · orders-0\n" for i in range(12))
    text = ("@@PGFILE@@|connect.log|400|1|1|2026-11-07T10:00:00|2026-11-07T11:00:00|42|\n"
            "@@PGREC@@|ERROR|1|1|1|2026-11-07T10:40:00|2026-11-07T10:40:00\n"
            "[2026-11-07 10:40:00,000] ERROR boom (x)\n"
            "@@PGTS@@|2026-11-07T10:40:00\n" + rot +
            "@@PGEVTN@@|sink_empty_rotation|hdfs-sink|12|0\n"
            "@@PGEVT@@|sink_empty_rotation|30|2026-11-07T10:30:00|ok-sink|ok-sink · pay-0\n"
            "@@PGEVTN@@|sink_empty_rotation|ok-sink|12|0\n@@PGEVTN@@|sink_commit|ok-sink|3|0\n"
            "@@PGFILE@@|export.txt|10|1|1|2026-11-07T10:00:00|2026-11-07T10:05:00|0|newest_first\n"
            "@@PGREC@@|ERROR|1|1|1|2026-11-07T10:01:00|2026-11-07T10:01:00\n"
            "[2026-11-07 10:01:00,000] ERROR boom (x)\n"
            "@@PGTS@@|2026-11-07T10:01:00\n"
            "@@PGFILE@@|broker-1/server.log|1000|0|0|2026-11-07T10:00:00|2026-11-07T11:00:00|0|\n"
            + "".join(f"@@PGEVT@@|auth_failure|{i}|2026-11-07T10:{i:02d}:00||broker 1 · /10.0.0.1 failed authentication: bad\n" for i in range(3))
            + "@@PGEVTN@@|auth_failure|broker 1|5000|0\n"
            "@@PGEVTN@@|auth_failure_by|broker 1 · /10.0.0.1 failed authentication: bad|4000|0\n"
            "@@PGEVTN@@|auth_failure_by|broker 1 · /10.0.0.2 failed re-authentication: bad|1000|0\n")
    with tempfile.TemporaryDirectory() as tmp:
        files = log_report.parse_records(records_file(tmp, text))
        res = log_report.analyze(files)
    check("fields of @@PGFILE@@", files[0]["duplicated_lines"] == 42 and not files[0]["newest_first"] and files[1]["newest_first"],
          [(f["duplicated_lines"], f["newest_first"]) for f in files])
    out = log_report.text_summary(res, [])
    check("duplicated lines in the summary", "⚠️ 42 duplicated line(s) collapsed (the same line logged twice in a row: two appenders?) in connect.log" in out, out)
    check("newest-first in the summary", "⚠️ newest-first export (the times go down from line to line) in export.txt" in out, out)
    rows = {(r["kind"], r["who"]): r for r in res["lifecycle"]["rows"]}
    auth = rows.get(("auth_failure", "broker 1"))
    check("an auth row for broker 1, exact counts per IP", auth and auth["count"] == 5000 and auth["storm"]
          and auth["reason"] == "/10.0.0.1 failed authentication: bad ×4,000, /10.0.0.2 failed re-authentication: bad ×1,000", auth)
    check("🐢 broker signals text", any("broker 1: 5,000 failed client authentications" in x for x in log_report.broker_signals_text(res["lifecycle"])),
          log_report.broker_signals_text(res["lifecycle"]))
    lock = rows.get(("sink_empty_rotation", "hdfs-sink"))
    check("🔂 livelock of hdfs-sink", lock and lock["livelock"] and log_report.SINK_LIVELOCK_TEXT in lock["reason"], lock)
    check("a sink that commits is not", not rows[("sink_empty_rotation", "ok-sink")]["livelock"], rows[("sink_empty_rotation", "ok-sink")])
    check("🔂 in the text", any(x.startswith("   🔂 LIVELOCK hdfs-sink: 12 sink rotations") for x in log_report.lifecycle_text(res["lifecycle"])),
          log_report.lifecycle_text(res["lifecycle"]))


def test_no_kafka_log_with_thread_dumps():
    """an input of thread dumps only (2 dumps of a worker + a capture): the 🔎 verdict names the files of thread dumps
    (🧵 below) instead of calling them files without a log level, and does not say that nothing here can show an error"""
    with tempfile.TemporaryDirectory() as tmp:
        only = ("@@PGFILE@@|worker-a-dump-1.txt|300|0|0||\n"
                "@@PGFILE@@|worker-a-dump-2.txt|300|0|0||\n"
                "@@PGFILE@@|mysql-notes.txt|20|0|0||\n")
        not_logs = os.path.join(tmp, "not-logs")
        with open(not_logs, "w") as fh:
            fh.write("worker-a-dump-1.txt\tunleveled\nworker-a-dump-2.txt\tunleveled\nmysql-notes.txt\tunleveled\n")
        files = log_report.parse_records(records_file(tmp, only))
        log_report.mark_not_logs(files, not_logs)
        res = log_report.analyze(files)
    res["thread_dumps"] = [{"files": ["worker-a-dump-1.txt", "worker-a-dump-2.txt"], "dumps": [{}, {}], "findings": []}]
    log_report.mark_thread_dump_files(res)
    reasons = sorted(x["reason"] for x in res["summary"]["not_logs"])
    check("thread dump files", reasons == ["thread_dump", "thread_dump", "unleveled"], reasons)
    text = log_report.not_logs_text(res["summary"])
    check("in words", text == "2 file(s) of thread dumps (🧵 below) and 1 file(s) without a line with a log level (captures of commands, tables…)", text)
    cls, head, _ = log_report.logs_verdict_parts(res, "ERROR/FATAL")
    check("verdict", cls == "warn" and "the thread dumps are analyzed below" in head and "nothing here can show an error" not in head, head)


def test_jt400_ibm_i_causes_and_connector_class_logger():
    """IBM i (jt400) connection failures have their own causes (server mapper port 449 timed out, connection dropped at the
    first exchange), next to the generic ones; a connector whose class logs itself (in a package shared with its sink) is
    known without "Instantiated connector" line"""
    def causes_of(body):
        text = ("@@PGFILE@@|connect.log|100|1|0|2026-11-07T14:00:00|2026-11-07T15:00:00\n"
                f"@@PGREC@@|ERROR|1|10|10|2026-11-07T14:02:20|2026-11-07T14:02:20\n{body}\n@@PGTS@@|2026-11-07T14:02:20\n")
        with tempfile.TemporaryDirectory() as tmp:
            res = log_report.analyze(log_report.parse_records(records_file(tmp, text)))
        return [h["title"] for h in res["known_causes"]]
    got = causes_of("[2026-11-07 14:02:20,000] ERROR [db-source|worker] Failed to start connector 'db-source' (org.apache.kafka.connect.runtime.distributed.DistributedHerder:2246)\n"
                    "    Caused by: java.sql.SQLNonTransientConnectionException: The application requester cannot establish the connection. (Connect timed out)\n"
                    "    Caused by: java.net.SocketTimeoutException: Connect timed out\n"
                    "        at com.ibm.as400.access.PortMapper.getSocketConnection(PortMapper.java:289)\n"
                    "        at com.ibm.as400.access.PortMapper.getServerSocket(PortMapper.java:177)\n"
                    "        at com.ibm.as400.access.AS400ImplRemote.hostcnnConnect(AS400ImplRemote.java:3781)")
    check("jt400 449: 🖥️", "🖥️ IBM i (jt400): server mapper port 449 unreachable" in got, got)
    check("jt400 449: not dropped", "🖥️ IBM i (jt400): connection dropped at the first exchange" not in got, got)
    got = causes_of("[2026-11-07 14:02:20,000] ERROR [db-source|worker] Failed to start connector 'db-source' (org.apache.kafka.connect.runtime.distributed.DistributedHerder:2246)\n"
                    "    Caused by: java.sql.SQLNonTransientConnectionException: The application requester cannot establish the connection. (Connection was dropped unexpectedly.)\n"
                    "    Caused by: com.ibm.as400.access.ConnectionDroppedException: Connection was dropped unexpectedly.\n"
                    "        at com.ibm.as400.access.AS400XChgRandSeedReplyDS.read(AS400XChgRandSeedReplyDS.java:67)")
    check("jt400 dropped: 🖥️", "🖥️ IBM i (jt400): connection dropped at the first exchange" in got, got)
    check("jt400 dropped: not 449", "🖥️ IBM i (jt400): server mapper port 449 unreachable" not in got, got)
    # the connector class as logger: the class, not the package io.confluent.connect.jdbc (shared by source and sink)
    cls, pkg = log_report.plugin_of_loggers(["io.confluent.connect.jdbc.dialect.DatabaseDialects",
                                             "io.confluent.connect.jdbc.JdbcSourceConnector"])
    check("class logger", cls == "io.confluent.connect.jdbc.JdbcSourceConnector" and pkg == "io.confluent.connect.jdbc", (cls, pkg))
    cls, pkg = log_report.plugin_of_loggers(["io.confluent.connect.jdbc.dialect.DatabaseDialects"])
    check("shared package only: no class", cls is None, (cls, pkg))


def test_verdict_cause_weighted_by_severity():
    """👉 start with: a lower severity cause comes first only when its ERROR occurrences weigh more (x10 per level);
    within a severity the order of the catalogue stays (a precise cause before its consequence); the story says the same"""
    kc = lambda title, sev, errors: {"title": title, "severity": sev, "_errors": errors, "occurrences": errors}  # noqa: E731
    pick = lambda causes: (log_report.verdict_cause({"known_causes": causes}) or {}).get("title")  # noqa: E731
    check("166,071 MEDIUM errors before 6,024 HIGH ones",
          pick([kc("🎫 Kerberos", "HIGH", 6024), kc("🪄 SMT", "MEDIUM", 166071)]) == "🪄 SMT")
    check("3,302 MEDIUM errors before 20 HIGH ones", pick([kc("🪪 MDS", "HIGH", 20), kc("🌩️ 5xx", "MEDIUM", 3302)]) == "🌩️ 5xx")
    check("not 10 times more: the HIGH one", pick([kc("🔑 auth", "HIGH", 500), kc("⏱️ timeouts", "MEDIUM", 4000)]) == "🔑 auth")
    check("same severity: the order, not the volume", pick([kc("🌐 DNS", "HIGH", 23), kc("🔌 connection", "HIGH", 172)]) == "🌐 DNS")
    check("CRITICAL wins", pick([kc("💥 OOM", "CRITICAL", 1), kc("🪄 SMT", "MEDIUM", 90)]) == "💥 OOM")
    check("WARN only: none", pick([kc("🔌 connection", "HIGH", 0)]) is None)
    check("crossing to MEDIUM: the MEDIUM cause of the most errors (more than 10x the first one)",
          pick([kc("🪪 MDS", "HIGH", 10), kc("🪄 SMT", "MEDIUM", 102), kc("🚦 throttled", "MEDIUM", 2927), kc("🌩️ 5xx", "MEDIUM", 1994)]) == "🚦 throttled")
    check("same severity, more than 10x: the later one", pick([kc("🧨 killed", "HIGH", 3), kc("🔌 connection", "HIGH", 40)]) == "🔌 connection")
    check("log hygiene never", pick([kc("🛂 protocol", "HIGH", 30451), kc("🪵 Debug traces logged at ERROR", "LOW", 4116560)]) == "🛂 protocol"
          and pick([kc("🪵 Debug traces logged at ERROR", "LOW", 9)]) is None)


def test_regenerate_button():
    """🔁 Regenerate of the header copies the command that generated the report, escaped (a quote in a path cannot break
    out of the attribute); none without --regenerate"""
    cmd = "playground analyze logs -f /tmp/in/it\\'s\\ a\\ log.txt --output-dir /tmp/out"
    html = log_report.regenerate_button_html(cmd)
    check("button", "class='lr-regen'" in html and "🔁 Regenerate" in html, html[-300:])
    m = re.search(r"data-copy='([^']*)'", html)
    import html as html_mod
    check("the exact command, escaped", m and html_mod.unescape(m.group(1)) == cmd, m and m.group(1))
    with tempfile.TemporaryDirectory() as tmp:
        res = log_report.analyze(log_report.parse_records(records_file(tmp, "@@PGFILE@@|connect.log|10|0|0||\n")))
    check("in the header", "lr-regen" in log_report.html_report(res, "t", "ERROR/FATAL", 0, regenerate=cmd))
    check("none without it", "lr-regen" not in log_report.html_report(res, "t", "ERROR/FATAL", 0))


def test_kb_lookup_by_error_message():
    """📚 the private error-text index (kb_index.json, $PLAYGROUND_KB_INDEX_FILE): an article whose signature matches the
    records is linked to the root cause no known cause explains (card, summary for a ticket, terminal) and to a known
    cause after its curated articles; an article naming a product only when the records mention it; never an article of
    the curated links; and no knowledge-base URL in this public repository"""
    kc = log_report.known_causes
    src = open(kc.__file__, encoding="utf-8").read()
    check("no knowledge-base article URL in the public catalogue", not re.search(r"support\.confluent\.io/hc/[^\s\"']*articles/\d", src)
          and not any(e.get("kb") for v in kc.LINKS.values() for e in (v if isinstance(v, list) else [v])))
    saved_index, saved_env = kc._kb_index, os.environ.get("PLAYGROUND_KB_INDEX_FILE")
    with tempfile.TemporaryDirectory() as tmp:
        path = os.path.join(tmp, "kb_index.json")
        with open(path, "w") as fh:
            json.dump({"articles": [
                {"url": "https://kb.example/generic", "title": "generic", "patterns": [r"Out\s+of\s+order\s+sequence\s+number"]},
                {"url": "https://kb.example/precise", "title": "precise", "patterns": [r"Out\s+of\s+order\s+sequence\s+number\s+for\s+producer"]},
                {"url": "https://kb.example/jdbc-only", "title": "jdbc only", "patterns": [r"Out\s+of\s+order\s+sequence"], "context": r"JdbcSink"},
                {"url": "https://kb.example/sr-api-key", "title": "curated", "patterns": [r"Unauthorized;\s+error\s+code:\s+401"]},
                {"url": "https://kb.example/npe-ksqldb", "title": "npe of a ksqlDB query", "patterns": [r"java\.lang\.NullPointerException"]},
                {"url": "https://kb.example/backing-store", "title": "a class name", "patterns": [r"KafkaConfigBackingStore"]},
                {"url": "https://kb.example/not-leader", "title": "not leader", "patterns": [r"NotLeaderForPartitionException"]}]}, fh)
        os.environ["PLAYGROUND_KB_INDEX_FILE"] = path
        kc._kb_index = None
        try:
            got = kc.kb_for_texts(["org.apache.kafka.common.errors.OutOfOrderSequenceException: Out  of ORDER sequence number for producer 42"])
            check("most specific first, case and spaces ignored, product articles only with their product", [a["title"] for a in got] == ["precise", "generic"], got)
            check("a generic exception or a bare class name links no article, a precise Kafka exception does",
                  not kc.kb_for_texts(["java.lang.NullPointerException: Cannot invoke \"x.close()\" at org.apache.kafka.connect.storage.KafkaConfigBackingStore.stop"])
                  and [a["title"] for a in kc.kb_for_texts(["org.apache.kafka.common.errors.NotLeaderForPartitionException: This server is not the leader"])] == ["not leader"])
            check("an article of the curated links keeps its own rule (never looked up)",
                  not kc.kb_for_texts(["io.confluent.security.auth.client.rest.exceptions.RestClientException: Unauthorized; error code: 401"]))
            text = ("@@PGFILE@@|connect.log|100|1|0|2026-10-24T17:00:00|2026-10-24T18:00:00\n"
                    "@@PGREC@@|ERROR|3|10|20|2026-10-24T17:00:01|2026-10-24T17:00:09\n"
                    "[2026-10-24 17:00:01,000] ERROR [orders-src|task-0] failed to send (org.apache.kafka.clients.producer.internals.Sender)\n"
                    "    org.apache.kafka.common.errors.OutOfOrderSequenceException: Out of order sequence number for producer 7 at offset 12\n"
                    "@@PGTS@@|2026-10-24T17:00:01 2026-10-24T17:00:09\n")
            with tempfile.TemporaryDirectory() as tmp2:
                res = log_report.analyze(log_report.parse_records(records_file(tmp2, text)))
            rc = next(c for c in res["root_causes"] if "OutOfOrderSequence" in (c["root_cause"] or ""))
            check("root cause: its KB", [a["title"] for a in rc.get("kb_articles") or []] == ["precise", "generic"], rc.get("kb_articles"))
            md = log_report.ticket_markdown(res, "t", "ERROR/FATAL", "file")
            # (the summary for a ticket is sanitized: the host of these synthetic URLs is a placeholder there)
            check("summary for a ticket", "📚 [KB: precise](" in md, md[-600:])
            check("terminal", "📚 KB: precise: https://kb.example/precise" in log_report.text_summary(res, []))
            card = next(log_report.finding_view(f, {}, "file") for f in res["findings"] if (f.get("_view") or {}).get("kind") == "root")
            check("🌳 card", "📚 KB: precise" in card["html"], card["html"][-400:])
            got = kc.links("📜 License error", ["Out of order sequence number for producer 1"])
            check("known cause: its curated article first, the looked-up ones after",
                  [a["title"] for a in got["kb_articles"]] == ["synthetic: Invalid License", "precise", "generic"], got)
        finally:
            kc._kb_index = saved_index
            if saved_env is None:
                os.environ.pop("PLAYGROUND_KB_INDEX_FILE", None)
            else:
                os.environ["PLAYGROUND_KB_INDEX_FILE"] = saved_env


def test_weak_verdict():
    """🤔 when more than half of the ERROR / FATAL occurrences have no known cause, the verdict says so under its 👉 start
    with (link to 🌳 All root causes); not at half or less"""
    def run(unknown_count):
        text = ("@@PGFILE@@|connect.log|100|2|0|2026-10-24T17:00:00|2026-10-24T18:00:00\n"
                "@@PGREC@@|ERROR|10|10|20|2026-10-24T17:00:01|2026-10-24T17:00:09\n"
                "[2026-10-24 17:00:01,000] ERROR [orders-sink|task-0] failed (org.example.Sink)\n"
                "    org.apache.kafka.common.errors.SaslAuthenticationException: Authentication failed\n"
                "@@PGTS@@|2026-10-24T17:00:01 2026-10-24T17:00:09\n"
                f"@@PGREC@@|ERROR|{unknown_count}|30|40|2026-10-24T17:10:01|2026-10-24T17:10:09\n"
                "[2026-10-24 17:10:01,000] ERROR [orders-sink|task-0] boom (org.example.Sink)\n"
                "    org.example.WidgetException: the widget is broken\n"
                "@@PGTS@@|2026-10-24T17:10:01 2026-10-24T17:10:09\n")
        with tempfile.TemporaryDirectory() as tmp:
            res = log_report.analyze(log_report.parse_records(records_file(tmp, text)))
        return log_report.logs_verdict_parts(res, "ERROR/FATAL")[2]
    lines = run(30)
    weak = [l for l in lines if l["icon"] == "🤔"]
    check("75% unexplained: a 🤔 line", weak and weak[0]["href"] == "#all-root-causes"
          and weak[0]["text"].startswith("75% of the ERROR/FATAL occurrences have no known cause"), lines)
    check("half unexplained: none", not [l for l in run(10) if l["icon"] == "🤔"], run(10))



def test_info_anomalies():
    """📈 INFO templates that repeat abnormally (@@PGINFO@@ of the digest): steady and high (the rotated files of a worker
    merged), a burst, normal chatter left out (unless it runs at 5/s or more), a burst at a startup left out, a template a
    lifecycle signal reports in .covered only; in the terminal, the HTML report and the summary for a ticket"""
    def minutes(start, n, per):
        return " ".join(f"2026-11-07T{10 + (start + i) // 60:02d}:{(start + i) % 60:02d}={per}" for i in range(n))
    ex = "[2026-11-07 10:00:00,000] INFO [{c}|task-0] {m} (x.Y:1)"
    text = ("@@PGFILE@@|w1/connect.log.1|1000|0|0|2026-11-07T10:00:00|2026-11-07T10:29:59|0|\n"
            "@@PGINFON@@|400|3|0\n@@PGINFOC@@|db-source|200\n@@PGINFOC@@||200\n"
            f"@@PGINFO@@|180|2026-11-07T10:00:00|2026-11-07T10:29:50|6|db-source|Reconnecting to the database (x.Source:#)|5|{ex.format(c='db-source', m='Reconnecting to the database')}\n"
            f"@@PGINFOB@@|{minutes(0, 30, 6)}\n"
            "@@PGFILE@@|w1/connect.log|100000|0|0|2026-11-07T10:30:00|2026-11-07T11:00:00|0|\n"
            "@@PGINFON@@|40000|8|0\n@@PGINFOC@@|db-source|400\n@@PGINFOC@@|orders-sink|200\n@@PGINFOC@@|jdbc-src|19000\n@@PGINFOC@@||1000\n"
            f"@@PGINFO@@|180|2026-11-07T10:30:00|2026-11-07T10:59:50|6|db-source|Reconnecting to the database (x.Source:#)|5|{ex.format(c='db-source', m='Reconnecting to the database')}\n"
            f"@@PGINFOB@@|{minutes(30, 30, 6)}\n"
            f"@@PGINFO@@|180|2026-11-07T10:30:00|2026-11-07T10:59:50|6|db-source|WorkerSourceTask{{#}} Committing offsets for # acknowledged messages (x.W:#)|6|{ex.format(c='db-source', m='Committing offsets for 3 acknowledged messages')}\n"
            f"@@PGINFOB@@|{minutes(30, 30, 6)}\n"
            f"@@PGINFO@@|18000|2026-11-07T10:30:00|2026-11-07T11:00:00|600|jdbc-src|Database connection established. (x.Cached:#)|7|{ex.format(c='jdbc-src', m='Database connection established.')}\n"
            f"@@PGINFOB@@|{minutes(30, 30, 600)}\n"
            f"@@PGINFO@@|180|2026-11-07T10:30:00|2026-11-07T11:00:00|6|orders-sink|Starting commit and rotation for topic partition orders-# with start offsets {{}} and end offsets {{}} (x.T:#)|8|{ex.format(c='orders-sink', m='Starting commit and rotation for topic partition orders-0 with start offsets {} and end offsets {}')}\n"
            f"@@PGINFOB@@|{minutes(30, 30, 6)}\n"
            "@@PGINFO@@|170|2026-11-07T10:40:00|2026-11-07T10:41:50|150||Request to leader failed, retrying (x.Herder:#)|9|[2026-11-07 10:40:00,000] INFO Request to leader failed, retrying (x.Herder:1)\n"
            "@@PGINFOB@@|2026-11-07T10:40=150 2026-11-07T10:41=20\n"
            "@@PGINFO@@|300|2026-11-07T10:50:00|2026-11-07T10:50:30|300||Added plugin # (x.Scanner:#)|10|[2026-11-07 10:50:00,000] INFO Added plugin a (x.Scanner:1)\n"
            "@@PGINFOB@@|2026-11-07T10:50=300\n"
            "@@PGEVT@@|process_start|11|2026-11-07T10:50:40|||Kafka Connect worker started\n"
            "@@PGINFO@@|120|2026-11-07T10:30:00|2026-11-07T10:49:50|6||Polling for new data (x.Poller:#)|12|[2026-11-07 10:30:00,000] INFO Polling for new data (x.Poller:1)\n"
            f"@@PGINFOB@@|{minutes(30, 20, 6)}\n")
    with tempfile.TemporaryDirectory() as tmp:
        files = log_report.parse_records(records_file(tmp, text))
        res = log_report.analyze(files)
    check("parsed", files[1]["info"]["by_connector"]["jdbc-src"] == 19000 and len(files[1]["info_templates"]) == 7
          and files[1]["info_templates"][0]["buckets"]["2026-11-07T10:30"] == 6, files[1].get("info"))
    ia = res["info_anomalies"]
    got = [(r["kind"], r["severity"], r["connector"], r["count"]) for r in ia["rows"]]
    check("anomalies: the connections of jdbc-src at 10/s (chatter, but above 5/s), the burst of the worker, the steady "
          "reconnections of db-source over its two rotated files; not its offset commits, not the burst of the startup, not "
          "the 20 min of polls",
          got == [("steady", "MEDIUM", "jdbc-src", 18000), ("burst", "MEDIUM", None, 170), ("steady", "LOW", "db-source", 360)], got)
    check("covered: the empty rotations (🔂 of the lifecycle)", [(r["covered_by"], r["connector"]) for r in ia["covered"]] == [("sink_empty_rotation", "orders-sink")], ia["covered"])
    db = ia["rows"][2]
    check("db-source: rate and share", db["per_minute"] == 6.0 and db["every_seconds"] == 10.0 and db["share"] == 0.6, db)
    out = log_report.text_summary(res, [])
    check("terminal", "📈 INFO messages repeating abnormally" in out
          and "   LOW db-source: ×360 steady, 6/min (one every 10 s) over 59 min 50 s, 60 % of its INFO lines · 2026-11-07 10:00:00 → 10:59:50" in out
          and "burst, 150 in the minute 2026-11-07 10:40 (median 0/min)" in out, out[out.find("📈"):][:900])
    md = log_report.ticket_markdown(res, "t", "ERROR/FATAL/WARN")
    check("summary for a ticket", "**📈 INFO messages repeating abnormally:** 3: `Database connection established. (x.Cached:#)`" in md, md[:1500])
    html = log_report.info_anomalies_html(ia, {})
    check("HTML card", "id='info-anomalies'" in html and "Reconnecting to the database" in html and "Committing offsets" not in html, html[:300])
    check("nothing on a file without INFO templates", log_report.info_anomalies_text(log_report.info_anomalies(res, files[:0])) == [])

def test_sample_connect_workers_bugs():
    """found by the connect_workers sample: a thread dump file (no log level) is not a short Connect log; a REST status
    dump is not a worker log missing its startup; 🎯 errors on one worker only steps aside for the 🧟 task left on that
    worker; a thread dump finding is a title then one line per fact"""
    files = log_report.parse_records(records_file(tempfile.mkdtemp(), (
        "@@PGFILE@@|worker-a/worker-a-dump-1.txt|300|0|0|2026-11-10T10:00:00|2026-11-10T10:00:00\n"
        "@@PGFILE@@|worker-a/connectors-status.txt|40|1|1||\n"
        "@@PGREC@@|ERROR|1|1|5||\n"
        "ERROR [orders-sink|task-0] REST status: task orders-sink-0 is FAILED on worker 10.0.0.3:8083 (rest)\n"
        "    org.apache.kafka.connect.errors.ConnectException: boom\n"
        "@@PGTS@@|\n")))
    files[0]["not_log"] = "unleveled"
    check("a thread dump file is not a short Connect log", log_report.short_connect_logs(files) == [], log_report.short_connect_logs(files))
    res = log_report.analyze(files)
    asks = " ".join(x["what"] for x in log_report.data_to_request(res, files))
    check("a REST status dump is not a worker log missing its startup", "since the last (re)start" not in asks, asks)
    # 🎯 / 🧟: the connector card and the task_workers entry lose only_on when a zombie of its task is on that worker
    res2 = {"task_workers": {"connectors": [{"connector": "orders-cdc", "only_on": "worker-b", "workers": []}]},
            "connectors": [{"connector": "orders-cdc", "only_on": "worker-b"}]}
    z = {"task": "orders-cdc-0", "worker": "worker-b/connect.log"}
    log_report.drop_only_on_for_zombies(res2, [z])
    check("🎯 steps aside for the 🧟 of its task (worker-b and worker-b/connect.log)",
          res2["task_workers"]["connectors"][0]["only_on"] is None and res2["connectors"][0]["only_on"] is None, res2)
    html = log_report.jvm_finding_html({"severity": "HIGH", "text": "Lock stall, the same in all 2 dumps (60s apart): a waits for b.",
                                        "details": ["⏳ waiting: a", "🔒 Held by b", "👉 why"]})
    check("dump finding: the badge in its own column, a title, one line per fact",
          "<span class='jd-title'>Lock stall, the same in all 2 dumps (60s apart)</span>" in html and html.count("<div class='jd-line'>") == 3
          and "<div class='jd-body'>" in html, html)
    plain = log_report.jvm_finding_html({"severity": "MEDIUM", "text": "Stuck in a socket write in all 2 dumps: thread x is RUNNABLE."})
    check("dump finding without details: title then the rest", "<span class='jd-title'>Stuck in a socket write in all 2 dumps</span>" in plain
          and "thread x is RUNNABLE." in plain, plain)


def test_archive_inputs_robustness():
    """found on unused archived inputs: an input with nothing to read is not a ✅; a database alert log (appended to for
    years) does not stretch the period covered nor the coverage"""
    with tempfile.TemporaryDirectory() as tmp:
        res = log_report.analyze(log_report.parse_records(records_file(tmp, "")))
    cls, head, _ = log_report.logs_verdict_parts(res, "ERROR/FATAL")
    check("nothing read: not a ✅", cls == "warn" and head.startswith("🔎 Nothing to read in the input"), (cls, head))
    text = ("@@PGFILE@@|bundle/alert_ORCL.log|500|1|1|2019-04-18T07:21:33|2026-11-03T19:07:09\n"
            "@@PGREC@@|ERROR|1|10|12|2026-11-03T19:00:00|2026-11-03T19:00:00\n"
            "2026-11-03T19:00:00.000000+00:00 ORA-00600: internal error code\n@@PGTS@@|2026-11-03T19:00:00\n"
            "@@PGFILE@@|bundle/connect.log|100|0|0|2026-11-03T18:00:00|2026-11-03T19:30:00\n")
    with tempfile.TemporaryDirectory() as tmp:
        files = log_report.parse_records(records_file(tmp, text))
        files[0]["log_first_ts"], files[0]["log_last_ts"] = "2019-04-18T07:21:33", "2026-11-03T19:07:09"
        files[1]["log_first_ts"], files[1]["log_last_ts"] = "2026-11-03T18:00:00", "2026-11-03T19:30:00"
        res = log_report.analyze(files)
    s = res["summary"]
    check("alert log: not the period covered", s["log_first_timestamp"] == "2026-11-03T18:00:00", (s["log_first_timestamp"], s["log_last_timestamp"]))
    check("alert log: its ORA- error still a record", s["by_level"]["ERROR"] == 1, s["by_level"])
    check("alert log: not in the coverage", all("alert_ORCL" not in x["label"] for x in res["coverage"]["files"]), res["coverage"]["files"])
    # catalogue: 🪵 with an index, 🎟️ the OAuth token, the harmless messages of several unrelated bundles
    kc = log_report.known_causes
    t = {x[2]: x[0] for x in kc.hints()}
    check("🪵 DEBUG_X[3]:", re.search(t["🪵 Debug traces logged at ERROR"], "[2026-11-02 12:00:00,000] ERROR DEBUG_FLUSH_RECORD[3]: offset=1, opType=I"))
    for line in ("javax.security.auth.login.LoginException: An internal error occurred while retrieving token from callback handler",
                 "org.jose4j.jwt.consumer.InvalidJwtException: JWT (claims->{...}) rejected due to invalid claims",
                 "org.jose4j.lang.UnresolvableKeyException: Unable to find a suitable verification key for JWS w/ header {alg=RS256}"):
        check(f"🎟️ {line[:40]}", re.search(t["🎟️ OAuth token cannot be obtained or validated"], line))
    for line in ("[ControllerServer id=1] Renouncing the leadership due to a metadata log event. We were the leader at epoch 7",
                 "Catching up to assignment's config offset.", "Jolokia Access Control is not enabled. Please consider enabling it",
                 "app=kafka, clusterId=c1, server=1 - Unable to submit events without credentials",
                 "Switching to END_SESSION because sequences have incremented due to a log switch. Previous sequences: [1]"):
        check(f"harmless: {line[:40]}", kc.harmless(line), line)
    check("not harmless: a real error", not kc.harmless("ERROR WorkerSinkTask{id=x-0} Task threw an uncaught and unrecoverable exception"))


def test_plugin_older_kafka_and_connector_without_mdc():
    """a task the worker cannot create because the plugin uses a class Kafka 4 (Confluent Platform 8) hid: 🧱 known cause,
    🩹 of the JDBC source (fixed in 10.7.14 / 10.8.2) with its verdict, and the record tied to its connector although the
    worker logs without the connector context (Failed to start task <connector>-0)"""
    def run(body, events=""):
        text = ("@@PGFILE@@|connect.log|100|1|1|2026-11-07T14:00:00|2026-11-07T15:00:00\n"
                f"@@PGREC@@|ERROR|1|10|10|2026-11-07T14:00:01|2026-11-07T14:00:01\n{body}\n@@PGTS@@|2026-11-07T14:00:01\n" + events)
        with tempfile.TemporaryDirectory() as tmp:
            return log_report.analyze(log_report.parse_records(records_file(tmp, text)))
    body = ("[2026-11-07 14:00:01,000] ERROR Failed to start task db-source-0 (org.apache.kafka.connect.runtime.Worker)\n"
            "    org.apache.kafka.connect.errors.ConnectException: Instantiation error\n"
            "    Caused by: org.apache.kafka.common.KafkaException: Could not instantiate class io.confluent.connect.jdbc.source.JdbcSourceTask\n"
            "    Caused by: java.lang.IllegalAccessError: failed to access class org.apache.kafka.common.utils.SystemTime from class "
            "io.confluent.connect.jdbc.source.JdbcSourceTask (org.apache.kafka.common.utils.SystemTime is in unnamed module of loader 'app'; "
            "io.confluent.connect.jdbc.source.JdbcSourceTask is in unnamed module of loader org.apache.kafka.connect.runtime.isolation.PluginClassLoader @1a2b3c)\n"
            "        at io.confluent.connect.jdbc.source.JdbcSourceTask.<init>(JdbcSourceTask.java:78)")
    res = run(body, "@@PGEVT@@|plugin_version|1|2026-11-07T14:00:00|db-source|10.8.1 io.confluent.connect.jdbc.JdbcSourceConnector\n")
    got = [h["title"] for h in res["known_causes"]]
    check("🧱 older Kafka", "🧱 Plugin built for an older Apache Kafka than the worker" in got, got)
    check("🧱 before 📦", "📦 Class loading error" not in got, got)
    bug = next((b for b in res["fixed_bugs"] if b["ref"] == "PR-1481"), None)
    check("🩹 PR-1481 affected on 10.8.1", bug and bug["connectors"][0]["verdict"] == "affected" and bug["connectors"][0]["upgrade_to"] == "10.8.2", res["fixed_bugs"])
    res = run(body, "@@PGEVT@@|plugin_version|1|2026-11-07T14:00:00|db-source|10.9.10 io.confluent.connect.jdbc.JdbcSourceConnector\n")
    bug = next((b for b in res["fixed_bugs"] if b["ref"] == "PR-1481"), None)
    check("🩹 PR-1481 fixed on 10.9.10", bug and bug["connectors"][0]["verdict"] == "fixed", res["fixed_bugs"])
    # without the connector context: the task named by the runtime
    rec = {"lines": ["[2026-11-07 14:00:01,000] ERROR Failed to start task db-source-0 (org.apache.kafka.connect.runtime.Worker)"]}
    log_report.finish_record(rec)
    check("Failed to start task", rec["connector"] == "db-source", rec["connector"])
    rec = {"lines": ["[2026-11-07 14:00:01,000] ERROR Failed to start connector 'db-source' (org.apache.kafka.connect.runtime.distributed.DistributedHerder:2246)"]}
    log_report.finish_record(rec)
    check("Failed to start connector", rec["connector"] == "db-source", rec["connector"])
    rec = {"lines": ["[2026-11-07 14:00:01,000] ERROR [db-source|task-0] Failed to start task db-source-0 (org.apache.kafka.connect.runtime.Worker)"]}
    log_report.finish_record(rec)
    check("the context first", rec["connector"] == "db-source", rec["connector"])
    # a NoSuchMethodError on a Kafka class is 🧱 too, not only 📦
    res = run("[2026-11-07 14:00:01,000] ERROR [x|task-0] boom (x.Y:1)\n"
              "    java.lang.NoSuchMethodError: 'java.util.Set org.apache.kafka.common.utils.Utils.mkSet(java.lang.Object[])'")
    got = [h["title"] for h in res["known_causes"]]
    check("NoSuchMethodError mkSet: 🧱", "🧱 Plugin built for an older Apache Kafka than the worker" in got, got)


def test_jdbc_source_no_tables():
    """a JDBC source whose table filters match no table: the task killed and the WARN of the connector have their own cause
    (the names the driver returns, query mode), not only 🧨 for the first one and nothing for the WARN"""
    def run(body, level):
        text = ("@@PGFILE@@|connect.log|100|1|1|2026-11-07T14:00:00|2026-11-07T15:00:00\n"
                f"@@PGREC@@|{level}|1|10|10|2026-11-07T14:00:01|2026-11-07T14:00:01\n{body}\n@@PGTS@@|2026-11-07T14:00:01\n")
        with tempfile.TemporaryDirectory() as tmp:
            res = log_report.analyze(log_report.parse_records(records_file(tmp, text)))
        return [h["title"] for h in res["known_causes"]]
    got = run("[2026-11-07 14:00:01,000] ERROR [db-source|task-0] WorkerSourceTask{id=db-source-0} Task threw an uncaught and unrecoverable exception. "
              "Task is being killed and will not recover until manually restarted: (org.apache.kafka.connect.runtime.WorkerTask:234)\n"
              "    org.apache.kafka.common.config.ConfigException: Task is being killed because it was not assigned a table nor a query to execute. "
              "If run in table mode please make sure that the tables exist on the database.", "ERROR")
    check("killed task: 🗂️ and 🧨", "🗂️ JDBC source: no table matches the table filters" in got and "🧨 A connector task was killed" in got, got)
    got = run("[2026-11-07 14:00:01,000] WARN [db-source|worker] No tables were found so there's no work to be done. (io.confluent.connect.jdbc.JdbcSourceConnector:205)", "WARN")
    check("WARN: 🗂️", got == ["🗂️ JDBC source: no table matches the table filters"], got)



def test_plugin_discovery_manifests():
    """KIP-898 plugin.discovery: the WARN of hybrid_warn (the default) is a LOW cause of its own, the startup failure of
    hybrid_fail (same text, in a ConnectException) is the critical one and not the LOW one, and the advice of 🧩 Plugin
    not found names service_load (lines of other/connect-plugin-discovery, CP 8.4.1)"""
    def run(body, level):
        text = ("@@PGFILE@@|connect.log|100|1|1|2026-12-15T12:00:00|2026-12-15T13:00:00\n"
                f"@@PGREC@@|{level}|1|10|10|2026-12-15T12:53:32|2026-12-15T12:53:32\n{body}\n@@PGTS@@|2026-12-15T12:53:32\n")
        with tempfile.TemporaryDirectory() as tmp:
            res = log_report.analyze(log_report.parse_records(records_file(tmp, text)))
        return res["known_causes"]
    manifests = ("One or more plugins are missing ServiceLoader manifests may not be usable with plugin.discovery=service_load: [\n"
                 "file:/usr/share/confluent-hub-components/confluentinc-kafka-connect-datagen/lib/\tio.confluent.kafka.connect.datagen.DatagenConnector\tsource\t0.7.4\n"
                 "]\nRead the documentation at https://kafka.apache.org/documentation.html#connect_plugindiscovery for instructions on migrating your plugins "
                 "to take advantage of the performance improvements of service_load mode. To silence this warning, set plugin.discovery=only_scan in the "
                 "worker config. (org.apache.kafka.connect.runtime.isolation.Plugins:132)")
    got = [h["title"] for h in run("[2026-12-15 12:53:32,031] WARN " + manifests, "WARN")]
    check("hybrid_warn: 🧩 LOW", got == ["🧩 Plugins without a ServiceLoader manifest (plugin.discovery=hybrid_warn)"], got)
    got = [h["title"] for h in run("[2026-12-15 13:02:31,234] ERROR Stopping due to error (org.apache.kafka.connect.cli.AbstractConnectCli:114)\n"
                                   "org.apache.kafka.connect.errors.ConnectException: " + manifests, "ERROR")]
    check("hybrid_fail: 🧩 critical first", got[:1] == ["🧩 Worker refuses to start: plugins without a ServiceLoader manifest (plugin.discovery=hybrid_fail)"], got)
    check("hybrid_fail: not the LOW one", "🧩 Plugins without a ServiceLoader manifest (plugin.discovery=hybrid_warn)" not in got, got)
    causes = run("[2026-12-15 13:07:03,000] ERROR [datagen-users|worker] Failed to start connector datagen-users (org.apache.kafka.connect.runtime.Worker:445)\n"
                 "org.apache.kafka.connect.errors.ConnectException: Failed to find any class that implements Connector and which name matches "
                 "io.confluent.kafka.connect.datagen.DatagenConnector, available connectors are: PluginDesc{klass=class io.confluent.connect.jdbc.JdbcSinkConnector}", "ERROR")
    hit = next((h for h in causes if h["title"] == "🧩 Plugin not found"), None)
    check("plugin not found: names service_load", hit and "plugin.discovery=service_load" in hit["advice"], [h["title"] for h in causes])

def test_powershell_wrapped_json_lines():
    """JSON lines of Google Cloud Logging shape ({"severity", "timestamp", "textPayload", "sourceLocation"}) saved by
    PowerShell: a UTF-8 BOM, CRLF and each record hard-wrapped at the 120 columns of the console, cut mid-string. The
    records are joined back: level, time, message, stack trace, Caused by and logger, not fragments of JSON"""
    error = {"severity": "ERROR", "timestamp": "2026-11-20T10:00:01.500Z",
             "textPayload": "Failed to create AzureBlobFileSystem\njava.io.IOException: Invalid UID, could not determine effective user\n"
                            "\tat org.apache.hadoop.security.UserGroupInformation.doSubjectLogin(UserGroupInformation.java:2066)\n"
                            "\tat org.apache.hadoop.security.UserGroupInformation.getCurrentUser(UserGroupInformation.java:590)\n"
                            "Caused by: javax.security.auth.login.LoginException: java.lang.NullPointerException: invalid null input: name\n"
                            "\tat jdk.security.auth/com.sun.security.auth.UnixPrincipal.<init>(Unknown Source)\n",
             "sourceLocation": {"file": "Validations.java", "line": "507", "function": "io.confluent.connect.azure.datalake.gen2.validation.Validations"},
             "thread": "pool-8-thread-7"}
    info = {"severity": "INFO", "timestamp": "2026-11-20T10:00:00.100Z",
            "textPayload": "[adls-sink|task-0] Initializing AzureBlobFileSystem for abfs://container@mystorageaccount.dfs.core.windows.net\n",
            "sourceLocation": {"file": "AzureBlobFileSystem.java", "line": "188", "function": "org.apache.hadoop.fs.azurebfs.AzureBlobFileSystem"},
            "thread": "my-connect-0-thread-1"}
    def wrapped(events, width=119):
        out = []
        for e in events:
            line = json.dumps(e, separators=(",", ":"))
            out += [line[i:i + width] for i in range(0, len(line), width)]
        return "\ufeff\r\n" + "\r\n".join(out) + "\r\n"
    with tempfile.TemporaryDirectory() as d:
        src, dst = os.path.join(d, "connect-0.log"), os.path.join(d, "out.log")
        with open(src, "w", encoding="utf-8", newline="") as fh:
            fh.write(wrapped([info, error]))
        first, is_wrapped = jle.first_object_and_layout(src)
        check("wrapped first record", first == info and is_wrapped, (first, is_wrapped))
        nb = jle.stream_json_lines(src, dst, is_wrapped)
        out = open(dst, encoding="utf-8").read()
        check("2 events", nb == 2, (nb, out))
        check("error record", "[2026-11-20T10:00:01.500Z] ERROR Failed to create AzureBlobFileSystem\n"
              "java.io.IOException: Invalid UID, could not determine effective user\n" in out, out)
        check("caused by kept", "\nCaused by: javax.security.auth.login.LoginException: java.lang.NullPointerException: invalid null input: name" in out, out)
        check("logger from sourceLocation", "(org.apache.hadoop.fs.azurebfs.AzureBlobFileSystem)" in out, out)
        check("connector context", "INFO [adls-sink|task-0] Initializing" in out, out)
        check("no JSON fragments", '"sourceLocation"' not in out and '"textPayload"' not in out, out)
        # a pretty-printed JSON document is not taken for wrapped JSON lines
        with open(src, "w", encoding="utf-8") as fh:
            json.dump({"events": [{"message": "m", "timestamp": 1}]}, fh, indent=2)
        check("pretty JSON", jle.first_object_and_layout(src) == (None, False), jle.first_object_and_layout(src))


def test_required_field_null_known_cause():
    """JsonSchemaConverter builds every property as required by default: a known cause that names
    use.optional.for.nonrequired and where Connect reads it, not only the generic serialization error"""
    body = ("[2026-11-19 09:05:34,269] ERROR [sink-a|task-0] WorkerSinkTask{id=sink-a-0} Task threw an uncaught and unrecoverable exception. Task is being killed and will not recover until manually restarted (org.apache.kafka.connect.runtime.WorkerTask:234)\n"
            "    org.apache.kafka.connect.errors.ConnectException: Tolerance exceeded in error handler\n"
            '    org.apache.kafka.connect.errors.DataException: Invalid value: null used for required field: "field1", schema type: STRING')
    text = ("@@PGFILE@@|connect.log|100|1|1|2026-11-19T09:00:00|2026-11-19T10:00:00\n"
            f"@@PGREC@@|ERROR|1|10|10|2026-11-19T09:05:34|2026-11-19T09:05:34\n{body}\n@@PGTS@@|2026-11-19T09:05:34\n")
    with tempfile.TemporaryDirectory() as tmp:
        res = log_report.analyze(log_report.parse_records(records_file(tmp, text)))
    titles = [h["title"] for h in res["known_causes"]]
    check("known cause", "🕳️ Null value for a required field" in titles, titles)
    hint = next(h for h in res["known_causes"] if h["title"].startswith("🕳️"))
    check("advice", "use.optional.for.nonrequired=true" in hint["advice"] and "using the worker config" in hint["advice"], hint["advice"])


def test_unix_user_without_name():
    """the Hadoop client of a connector on a worker whose UID has no /etc/passwd entry (CFK default pod UID 1001): a
    known cause with the runAsUser advice, not a root cause left unexplained"""
    def run(body):
        text = ("@@PGFILE@@|connect.log|100|1|1|2026-11-20T10:00:00|2026-11-20T11:00:00\n"
                f"@@PGREC@@|ERROR|3|10|30|2026-11-20T10:00:01|2026-11-20T10:00:21\n{body}\n@@PGTS@@|2026-11-20T10:00:01\n")
        with tempfile.TemporaryDirectory() as tmp:
            res = log_report.analyze(log_report.parse_records(records_file(tmp, text)))
        return res
    for body in ("[2026-11-20 10:00:01,500] ERROR Failed to create AzureBlobFileSystem (io.confluent.connect.azure.datalake.gen2.validation.Validations:507)\n"
                 "    java.io.IOException: Invalid UID, could not determine effective user\n"
                 "    javax.security.auth.login.LoginException: java.lang.NullPointerException: invalid null input: name",
                 "[2026-11-20 10:00:01,500] ERROR [hdfs-sink|task-0] WorkerSinkTask{id=hdfs-sink-0} Task threw an uncaught and unrecoverable exception (org.apache.kafka.connect.runtime.WorkerTask:234)\n"
                 "    org.apache.hadoop.security.KerberosAuthException: failure to login: javax.security.auth.login.LoginException: java.lang.NullPointerException: invalid null input: name"):
        res = run(body)
        titles = [h["title"] for h in res["known_causes"]]
        check("known cause", "👤 Worker user without a name (Hadoop client)" in titles, titles)
        hint = next(h for h in res["known_causes"] if h["title"].startswith("👤"))
        check("advice", "runAsUser: 1000" in hint["advice"] and "HADOOP_USER_NAME" in hint["advice"], hint["advice"])



def test_cluster_startup_known_causes():
    """the startup errors of a cluster configured by hand (a copied properties file, a data folder reused, nodes formatted
    one by one, a ZooKeeper ensemble on one host): each one is the known cause that names the setting to fix, and the
    ZooKeeper ones are neither a 🗳️ KRaft error nor a 🦓 session error"""
    def causes_of(body, name="server.log"):
        text = (f"@@PGFILE@@|{name}|100|1|0|2026-10-19T12:00:00|2026-10-19T14:00:00\n"
                f"@@PGREC@@|ERROR|1|10|20|2026-10-19T13:00:01|2026-10-19T13:00:01\n{body}\n@@PGTS@@|2026-10-19T13:00:01\n")
        with tempfile.TemporaryDirectory() as tmp:
            res = log_report.analyze(log_report.parse_records(records_file(tmp, text)))
        return [h["title"] for h in res["known_causes"]]
    cases = [
        ("broker port", "🚪 Port already in use",
         "[2026-10-19 13:00:01,002] ERROR Unable to start acceptor for PLAINTEXT (kafka.network.DataPlaneAcceptor)\n"
         "    org.apache.kafka.common.KafkaException: Socket server failed to bind to localhost:9093: Address already in use."),
        ("REST port 8090", "🚪 Port already in use",
         "[2026-10-19 13:00:01,152] WARN KafkaHttpServer transitioned from STARTING to FAILED.: Failed to bind to /0.0.0.0:8090. (io.confluent.http.server.KafkaHttpServerImpl)\n"
         "    java.io.IOException: Failed to bind to /0.0.0.0:8090"),
        ("ZooKeeper election port", "🚪 Port already in use",
         "[2026-10-19 13:00:01,195] ERROR Exception while listening to address localhost/127.0.0.1:3888 (org.apache.zookeeper.server.quorum.QuorumCnxManager)\n"
         "    java.net.BindException: Address already in use"),
        ("data folder of another node", "🪪 Data folder of another node (node.id / broker.id mismatch)",
         "[2026-10-19 13:00:01,846] ERROR Fatal error during KafkaServer startup. Prepare to shutdown (kafka.server.KafkaServer)\n"
         "    java.lang.RuntimeException: Stored node id 1 doesn't match previous node id 2 in /var/lib/kafka/data/meta.properties. If you moved your data, make sure your configured node id matches."),
        ("KRaft cluster id", "🆔 Cluster id mismatch",
         "[2026-10-19 13:00:01,973] ERROR [RaftManager id=1] Unexpected error INCONSISTENT_CLUSTER_ID in FETCH response: InboundResponse(correlationId=0, data=FetchResponseData(errorCode=104)) (org.apache.kafka.raft.KafkaRaftClient)"),
        ("ZooKeeper cluster id", "🆔 Cluster id mismatch",
         "[2026-10-19 13:00:01,409] ERROR Fatal error during KafkaServer startup. Prepare to shutdown (kafka.server.KafkaServer)\n"
         "    java.lang.RuntimeException: Invalid cluster.id in: /var/lib/kafka/data/meta.properties. Expected 60APs_EiRtWlSdVZ6P1wng, but read VA00mkF7R0-Ww8BYYx_f8Q"),
        ("ZooKeeper duplicate broker.id", "👯 Two brokers with the same node.id / broker.id",
         "[2026-10-19 13:00:01,794] ERROR [KafkaServer id=1] Fatal error during KafkaServer startup. Prepare to shutdown (kafka.server.KafkaServer)\n"
         "    org.apache.zookeeper.KeeperException$NodeExistsException: KeeperErrorCode = NodeExists\n"
         "    at org.apache.zookeeper.KeeperException.create(KeeperException.java:126)\n"
         "[2026-10-19 13:00:01,784] ERROR Error while creating ephemeral at /brokers/ids/1, node already exists and owner '0x2' does not match current session '0x1' (kafka.zk.KafkaZkClient$CheckedEphemeral)"),
        ("KRaft registration", "📝 Broker could not register with the KRaft controllers",
         "[2026-10-19 13:00:01,478] ERROR [BrokerLifecycleManager id=1] Shutting down because we were unable to register with the controller quorum. (org.apache.kafka.server.BrokerLifecycleManager)"),
        ("not formatted", "🧱 KRaft storage not formatted",
         "[2026-10-19 13:00:01,701] ERROR Exiting Kafka due to fatal exception (kafka.Kafka$)\n"
         "    java.lang.RuntimeException: No readable meta.properties files found."),
        ("no quorum config", "🗳️ KRaft quorum not configured",
         "[2026-10-19 13:00:01,000] ERROR Exiting Kafka due to fatal exception (kafka.Kafka$)\n"
         "    org.apache.kafka.common.config.ConfigException: If using process.roles, either controller.quorum.bootstrap.servers must contain the set of bootstrap controllers or controller.quorum.voters must contain a parseable set of controllers."),
        ("advertised listener taken", "📣 Advertised listener already used by another broker",
         "[2026-10-19 13:00:01,063] ERROR [KafkaServer id=2] Fatal error during KafkaServer startup. Prepare to shutdown (kafka.server.KafkaServer)\n"
         "    java.lang.IllegalArgumentException: requirement failed: Configured end points localhost:9092 in advertised listeners are already registered by broker 1"),
        ("initLimit", "🦓 ZooKeeper configuration invalid",
         "[2026-10-19 13:00:01,322] ERROR Invalid config, exiting abnormally (org.apache.zookeeper.server.quorum.QuorumPeerMain)\n"
         "    org.apache.zookeeper.server.quorum.QuorumPeerConfig$ConfigException: Error processing /etc/kafka/zookeeper.properties\n"
         "    java.lang.IllegalArgumentException: initLimit is not set"),
        ("myid", "🦓 ZooKeeper configuration invalid",
         "[2026-10-19 13:00:01,507] ERROR Invalid config, exiting abnormally (org.apache.zookeeper.server.quorum.QuorumPeerMain)\n"
         "    org.apache.zookeeper.server.quorum.QuorumPeerConfig$ConfigException: Error processing /etc/kafka/zookeeper.properties\n"
         "    java.lang.IllegalArgumentException: myid file is missing"),
        ("ZooKeeper unreachable", "🦓 ZooKeeper unreachable",
         "[2026-10-19 13:00:01,569] ERROR Fatal error during KafkaServer startup. Prepare to shutdown (kafka.server.KafkaServer)\n"
         "    kafka.zookeeper.ZooKeeperClientTimeoutException: Timed out waiting for connection while in state: CONNECTING"),
    ]
    for label, want, body in cases:
        got = causes_of(body)
        check(f"{label}: {want}", want in got, got)
        if label in ("initLimit", "myid", "ZooKeeper unreachable", "ZooKeeper duplicate broker.id"):
            check(f"{label}: not a KRaft or ZooKeeper session error",
                  "🗳️ KRaft quorum error" not in got and "🦓 ZooKeeper session error" not in got, got)
    # a real session expiry keeps its cause
    got = causes_of("[2026-10-19 13:00:01,000] ERROR Session expired (kafka.zookeeper.ZooKeeperClient)\n"
                    "    org.apache.zookeeper.KeeperException$SessionExpiredException: KeeperErrorCode = Session expired for /brokers/ids")
    check("session expired: 🦓 session error", "🦓 ZooKeeper session error" in got, got)
    got = causes_of("[2026-10-19 13:00:01,000] ERROR [RaftManager id=4] Unexpected quorum error, no leader elected (org.apache.kafka.raft.KafkaRaftClient)")
    check("a KRaft quorum error keeps its cause", "🗳️ KRaft quorum error" in got, got)


def test_foreign_offsets_topic_known_cause():
    """a source connector whose offsets.storage.topic holds business records (string keys): OffsetUtils logs a WARN per
    record and per store (connector and each task), hundreds of thousands of lines, nothing at ERROR before the
    OutOfMemoryError. A known cause, so the summary names it instead of leaving the flood unexplained"""
    body = ("[2026-11-20 09:12:01,101] WARN [orders-jdbc-source|worker] Ignoring offset partition key with an unexpected format. Expected type: java.util.List, actual type: java.lang.String (org.apache.kafka.connect.storage.OffsetUtils:101)\n"
            "[2026-11-20 09:12:01,102] WARN [orders-jdbc-source|task-0] Ignoring offset partition key with an unexpected format. Expected type: java.util.List, actual type: java.lang.String (org.apache.kafka.connect.storage.OffsetUtils:101)\n"
            "[2026-11-20 09:12:01,103] WARN [customers-jdbc-source|worker] Ignoring offset partition key with an unexpected format for the second element in the partition key list. Expected type: java.util.Map, actual type: null (org.apache.kafka.connect.storage.OffsetUtils:112)")
    text = ("@@PGFILE@@|connect.log|100|0|3|2026-11-20T09:00:00|2026-11-20T10:00:00\n"
            f"@@PGREC@@|WARN|3|10|12|2026-11-20T09:12:01|2026-11-20T09:12:01\n{body}\n@@PGTS@@|2026-11-20T09:12:01\n")
    with tempfile.TemporaryDirectory() as tmp:
        res = log_report.analyze(log_report.parse_records(records_file(tmp, text)))
    titles = [h["title"] for h in res["known_causes"]]
    check("known cause", "🗃️ Offsets topic holds records that are not Connect offsets" in titles, titles)
    hint = next(h for h in res["known_causes"] if h["title"].startswith("🗃️"))
    check("advice names the property", "offsets.storage.topic" in hint["advice"], hint["advice"])
    check("advice gives the way out", "PATCH /connectors/<name>/offsets" in hint["advice"], hint["advice"])


def test_broker_quota_throttled_known_cause():
    """a Kafka client over a client quota: its NetworkClient logs "Connection to node N is throttled" at WARN, nothing
    fails. A known cause that points at the quotas, not the 🚦 of the external systems (HTTP 429)"""
    body = ("[2026-11-26 18:21:14,350] WARN [Producer clientId=orders-service] Connection to node 1 is throttled for 931 ms until timestamp 1795717275281 (org.apache.kafka.clients.NetworkClient)\n"
            "[2026-11-26 18:21:15,288] WARN [Consumer clientId=connector-consumer-sink-0, groupId=connect-sink] Connection to node 2 (broker2/10.0.0.2:9092) is throttled for 935 ms until timestamp 1795717276222 (org.apache.kafka.clients.NetworkClient)")
    text = ("@@PGFILE@@|client.log|100|0|2|2026-11-26T18:00:00|2026-11-26T19:00:00\n"
            f"@@PGREC@@|WARN|2|10|11|2026-11-26T18:21:14|2026-11-26T18:21:15\n{body}\n@@PGTS@@|2026-11-26T18:21:14\n")
    with tempfile.TemporaryDirectory() as tmp:
        res = log_report.analyze(log_report.parse_records(records_file(tmp, text)))
    titles = [h["title"] for h in res["known_causes"]]
    check("known cause", "🚥 Throttled by a broker quota" in titles, titles)
    check("not the external system one", "🚦 Throttled by the external system" not in titles, titles)
    hint = next(h for h in res["known_causes"] if h["title"].startswith("🚥"))
    check("advice", "playground quota get" in hint["advice"], hint["advice"])


def test_wrong_security_protocol_non_java_and_broker():
    """a client without SASL on a SASL listener (academy 000030): librdkafka 2.x only logs a bootstrap connection closed
    by the broker right after it was opened, and the broker logs at INFO "Unexpected Kafka request of type METADATA during
    SASL handshake" (a 🚷 storm of failed authentications): both are 🛂, not the generic 🔑"""
    def causes_of(body, level="WARN"):
        text = ("@@PGFILE@@|client.log|100|0|1|2026-11-27T09:00:00|2026-11-27T10:00:00\n"
                f"@@PGREC@@|{level}|1|10|10|2026-11-27T09:05:08|2026-11-27T09:05:08\n{body}\n@@PGTS@@|2026-11-27T09:05:08\n")
        with tempfile.TemporaryDirectory() as tmp:
            res = log_report.analyze(log_report.parse_records(records_file(tmp, text)))
        return [h["title"] for h in res["known_causes"]]
    got = causes_of("%4|1795770308.990|FAIL|rdkafka#producer-1| [thrd:broker:9092/bootstrap]: broker:9092/bootstrap: Disconnected: connection closed by peer: receive 0 after POLLIN (after 295ms in state UP)")
    check("librdkafka quick disconnect: 🛂", "🛂 Wrong security.protocol or SASL mechanism" in got, got)
    got = causes_of("%6|1795770308.990|FAIL|rdkafka#producer-1| [thrd:broker:9092/bootstrap]: broker:9092/bootstrap: Disconnected: connection closed by peer: receive 0 after POLLIN (after 600012ms in state UP)")
    check("librdkafka idle disconnect: not 🛂", "🛂 Wrong security.protocol or SASL mechanism" not in got, got)
    reason = "/192.168.112.4 failed authentication: Unexpected Kafka request of type METADATA during SASL handshake. ×61"
    check("broker storm: 🛂", log_report.signal_known_cause(reason) == "🛂 Wrong security.protocol or SASL mechanism",
          log_report.signal_known_cause(reason))
    reason = "/10.0.0.5 failed authentication: Authentication failed: Invalid username or password ×12"
    check("broker storm, wrong password: 🔑", log_report.signal_known_cause(reason) == "🔑 Authentication failure",
          log_report.signal_known_cause(reason))


def test_oauth_token_endpoint_refused_and_license_detector_harmless():
    """academy 000032 / 000033: the token endpoint refusing the client credentials of a connector is 🎟️; the license
    broker detector of a connector with its own principal, not allowed to read its internal topic, is known harmless"""
    def causes_of(body, level="ERROR"):
        text = ("@@PGFILE@@|connect.log|100|1|0|2026-11-27T09:00:00|2026-11-27T10:00:00\n"
                f"@@PGREC@@|{level}|1|10|10|2026-11-27T09:53:05|2026-11-27T09:53:05\n{body}\n@@PGTS@@|2026-11-27T09:53:05\n")
        with tempfile.TemporaryDirectory() as tmp:
            res = log_report.analyze(log_report.parse_records(records_file(tmp, text)))
        return [h["title"] for h in res["known_causes"]]
    got = causes_of("[2026-11-27 09:53:05,413] ERROR [shipments-sink|task-0] Failed to start task shipments-sink-0 (org.apache.kafka.connect.runtime.Worker:978)\n"
                    "    org.apache.kafka.common.KafkaException: Failed to construct kafka consumer\n"
                    '    java.io.IOException: The response code 401 and error response {"unauthorized_client" - "Invalid client or Invalid client credentials"} was encountered reading the token endpoint response; will not attempt further retries')
    check("token endpoint 401: 🎟️", "🎟️ OAuth token cannot be obtained or validated" in got, got)
    reason = log_report.known_causes.harmless("Error while detecting broker type from topic __internal_confluent_only_broker_info: Not authorized to access topics: [__internal_confluent_only_broker_info] (io.confluent.license.kafka.BrokerDetectorImpl:115)")
    check("license broker detector: harmless", reason is not None and "license" in reason, reason)
    got = causes_of("[2026-11-27 11:01:36,171] ERROR Exiting Kafka due to fatal exception (kafka.Kafka$)\n"
                    "    java.lang.IllegalArgumentException: requirement failed: Must have link coordinator enabled during migration.")
    check("ZK migration without link coordinator: 🚚", "🚚 ZooKeeper to KRaft migration: link coordinator not enabled" in got, got)

def test_reporter_topic_fallback_harmless_and_sink_graceful_stop_replay():
    """the reporter of a sink that may not create its result topic falls back to auto topic creation: known harmless, not
    🚫; a failed graceful stop tells that a cancelled sink task skips its final commit (replay, duplicates)"""
    text = ("@@PGFILE@@|connect.log|100|1|1|2026-12-01T10:00:00|2026-12-01T11:00:00\n"
            "@@PGREC@@|ERROR|1|10|10|2026-12-01T10:27:38|2026-12-01T10:27:38\n"
            "[2026-12-01 10:27:38,911] ERROR [orders-http-sink|task-0] Graceful stop of task orders-http-sink-0 failed. (org.apache.kafka.connect.runtime.Worker:1511)\n"
            "@@PGTS@@|2026-12-01T10:27:38\n"
            "@@PGREC@@|WARN|1|20|21|2026-12-01T10:27:39|2026-12-01T10:27:39\n"
            "[2026-12-01 10:27:39,316] WARN [orders-http-sink|task-0] Not authorized to create topics, so falling back to broker auto topic creation of topic orders_result (io.confluent.connect.reporter.ReporterAdminClient:100)\n"
            "    java.util.concurrent.ExecutionException: org.apache.kafka.common.errors.TopicAuthorizationException: Authorization failed.\n"
            "@@PGTS@@|2026-12-01T10:27:39\n")
    with tempfile.TemporaryDirectory() as tmp:
        files = log_report.parse_records(records_file(tmp, text))
        dropped = log_report.drop_harmless(files)
        res = log_report.analyze(files)
    check("reporter fallback: dropped as harmless", len(dropped) == 1, dropped)
    titles = [h["title"] for h in res["known_causes"]]
    check("reporter fallback: not 🚫", "🚫 Authorization failure" not in titles, titles)
    check("reporter fallback: harmless", log_report.known_causes.harmless(
        "Not authorized to create topics, so falling back to broker auto topic creation of topic orders_result") is not None)
    stop = next((h for h in res["known_causes"] if h["title"] == "🛑 Task or connector did not stop in time"), None)
    check("graceful stop: sink replay advice", stop is not None and "skips its final offset commit" in stop["advice"]
          and "/stop" in stop["advice"], stop)


def test_streams_two_applications_in_one_jvm():
    """Two KafkaStreams in one JVM (streams-serde-errors and its fail-on-poison-pill demo): an error line without a
    Kafka Streams context goes to the application it names (the longest id: one is the prefix of the other), never
    to the last application seen; a dead instance is not a second owner of its last tasks; first <= last across files."""
    sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "streams-analyzer"))
    import streams_report
    main = "streams-serde-errors-cc80c63d-ce10-453d-b5b7-188a141a9f99"
    demo = "streams-serde-errors-fail-on-poison-pill-76a0237a-f8c1-42e5-b105-92856a07167d"

    def log(ts, dead_at=None):
        lines = [
            f"[2026-11-27 {ts},000] INFO stream-client [{main}] State transition from REBALANCING to RUNNING (org.apache.kafka.streams.KafkaStreams)",
            f"[2026-11-27 {ts},001] INFO stream-client [{demo}] State transition from REBALANCING to RUNNING (org.apache.kafka.streams.KafkaStreams)",
            f"[2026-11-27 {ts},002] INFO stream-thread [{demo}-StreamThread-1] Handle new assignment with:",
            "\tNew active tasks: [0_2]",
            "\tNew standby tasks: []",
            f"[2026-11-27 {ts},003] INFO stream-thread [{main}-StreamThread-1] Processed 1 records",
            f"[2026-11-27 {ts},004] ERROR Exception caught during Deserialization, taskId: 0_2, topic: payments, partition: 2, offset: 2 (org.apache.kafka.streams.errors.LogAndFailExceptionHandler)",
            f"[2026-11-27 {ts},005] ERROR 💀 Uncaught exception in a stream thread of streams-serde-errors-fail-on-poison-pill, shutting down the client: org.apache.kafka.streams.errors.StreamsException: Deserialization exception handler is set to fail upon a deserialization error.",
            f"[2026-11-27 {ts},006] INFO stream-thread [{demo}-StreamThread-1] State transition from RUNNING to DEAD (org.apache.kafka.streams.processor.internals.StreamThread)",
            f"[2026-11-27 {ts},007] INFO stream-client [{demo}] State transition from RUNNING to ERROR (org.apache.kafka.streams.KafkaStreams)",
        ]
        return lines

    p = streams_report.Parser()
    p.parse("streams", log("13:21:56"))
    p.parse("streams3", log("13:20:26"))
    rep = {a["application_id"]: a for a in p.report()["applications"]}
    assert not rep["streams-serde-errors"]["errors"], rep["streams-serde-errors"]["errors"]
    demo_errors = {e["key"]: e for e in rep["streams-serde-errors-fail-on-poison-pill"]["errors"]}
    assert len(demo_errors) == 1, demo_errors
    uncaught = next(iter(demo_errors.values()))
    assert uncaught["first"] < uncaught["last"], uncaught
    # the deserialization line names no application: not given to the healthy one
    assert "(unknown application)" in rep, list(rep)
    assert not any("zombie" in f for f in rep["streams-serde-errors-fail-on-poison-pill"]["findings"])
    # stream-thread [main] is the main thread of the JVM, not an application; the invalid partitions of an internal topic
    # have their own cause; the skipped co-partitioning validation is recorded for the application
    p = streams_report.Parser()
    p.parse("streams", [
        f"[2026-11-27 14:18:01,000] INFO stream-client [{demo}] State transition from CREATED to REBALANCING (org.apache.kafka.streams.KafkaStreams)",
        f"[2026-11-27 14:18:01,027] INFO stream-thread [{demo}-StreamThread-1-consumer] Skipping the repartition topic validation since there are no repartition topics. (org.apache.kafka.streams.processor.internals.RepartitionTopics)",
        "[2026-11-27 14:22:48,660] ERROR stream-thread [main] Existing internal topic streams-serde-errors-fail-on-poison-pill-customers-STATE-STORE-0000000000-changelog has invalid partitions: expected: 3; actual: 6. Use 'org.apache.kafka.tools.StreamsResetter' tool to clean up invalid topics before processing. (org.apache.kafka.streams.processor.internals.InternalTopicManager)",
    ])
    rep = {a["application_id"]: a for a in p.report()["applications"]}
    assert "main" not in rep, list(rep)
    assert rep["streams-serde-errors-fail-on-poison-pill"]["copartition_check_skipped"] is True
    assert [e["key"] for e in rep["streams-serde-errors-fail-on-poison-pill"]["errors"]] == ["internal_topic_partitions"], rep


def test_certificate_not_yet_valid_clock_behind():
    """academy 000037: a certificate not valid yet (the clock of the worker behind) or expired is 🕰️, on top of the
    generic 🔐 TLS handshake failure"""
    def causes_of(body):
        text = ("@@PGFILE@@|connect.log|100|1|0|2026-11-25T13:00:00|2026-11-25T14:00:00\n"
                f"@@PGREC@@|ERROR|1|10|10|2026-11-25T13:52:37|2026-11-25T13:52:37\n{body}\n@@PGTS@@|2026-11-25T13:52:37\n")
        with tempfile.TemporaryDirectory() as tmp:
            res = log_report.analyze(log_report.parse_records(records_file(tmp, text)))
        return [h["title"] for h in res["known_causes"]]
    got = causes_of("[2026-11-25 13:52:37,761] ERROR Error while getting broker list. (io.confluent.admin.utils.ClusterStatus:72)\n"
                    "    Caused by: javax.net.ssl.SSLHandshakeException: (bad_certificate) PKIX path validation failed: java.security.cert.CertPathValidatorException: validity check failed\n"
                    "    Caused by: java.security.cert.CertificateNotYetValidException: NotBefore: Fri Nov 27 13:47:59 GMT 2026")
    check("not yet valid: 🕰️", "🕰️ Certificate outside its validity period" in got, got)
    got = causes_of("[2026-11-25 13:52:37,761] ERROR Connection to node -1 failed authentication due to: SSL handshake failed\n"
                    "    Caused by: java.security.cert.CertificateExpiredException: NotAfter: Sat Nov 27 13:47:59 GMT 2027")
    check("expired: 🕰️", "🕰️ Certificate outside its validity period" in got, got)
    got = causes_of("[2026-11-25 13:52:37,761] ERROR Connection to node -1 failed authentication due to: SSL handshake failed\n"
                    "    Caused by: javax.net.ssl.SSLHandshakeException: No subject alternative names matching IP address 192.168.1.5 found")
    check("SAN mismatch: not 🕰️", "🕰️ Certificate outside its validity period" not in got and "🔐 TLS handshake failure" in got, got)


def test_transactional_id_not_authorized():
    """academy 000042: an exactly-once source task refused on its transactional id is 🧾, not only 🚫"""
    text = ("@@PGFILE@@|connect.log|100|1|0|2026-11-30T08:00:00|2026-11-30T09:00:00\n"
            "@@PGREC@@|ERROR|1|10|10|2026-11-30T08:39:22|2026-11-30T08:39:22\n"
            "[2026-11-30 08:39:22,100] ERROR [events-source|task-0] WorkerSourceTask{id=events-source-0} Task threw an uncaught and unrecoverable exception. Task is being killed and will not recover until manually restarted (org.apache.kafka.connect.runtime.WorkerTask:234)\n"
            "    org.apache.kafka.common.errors.TransactionalIdAuthorizationException: Transactional Id authorization failed.\n"
            "@@PGTS@@|2026-11-30T08:39:22\n")
    with tempfile.TemporaryDirectory() as tmp:
        res = log_report.analyze(log_report.parse_records(records_file(tmp, text)))
    got = [h["title"] for h in res["known_causes"]]
    check("transactional id: 🧾", "🧾 Transactional id not authorized" in got, got)


def test_schema_version_not_in_subject_of_converter():
    """academy 000041: the converter looks the version of a schema id up in the subject of its own naming strategy: 🔎,
    not the deleted schema of 🔍"""
    text = ("@@PGFILE@@|connect.log|100|1|0|2026-11-30T08:00:00|2026-11-30T09:00:00\n"
            "@@PGREC@@|ERROR|1|10|10|2026-11-30T08:46:00|2026-11-30T08:46:00\n"
            "[2026-11-30 08:46:00,100] ERROR [postgres-sink|task-0] Error converting message value in topic 'orders' partition 0 at offset 5 (org.apache.kafka.connect.runtime.WorkerSinkTask)\n"
            "    Caused by: org.apache.kafka.common.errors.SerializationException: Error retrieving Avro value schema version for id SchemaId{schemaType='AVRO', id=2, guid='null', messageIndexes=null}\n"
            "    Caused by: io.confluent.kafka.schemaregistry.client.rest.exceptions.RestClientException: Schema not found; error code: 40403\n"
            "@@PGTS@@|2026-11-30T08:46:00\n")
    with tempfile.TemporaryDirectory() as tmp:
        res = log_report.analyze(log_report.parse_records(records_file(tmp, text)))
    got = [h["title"] for h in res["known_causes"]]
    check("version lookup: 🔎", "🔎 Schema id not in the subject the converter looks in" in got, got)


def test_streams_late_record_dropped():
    """academy 000045: Kafka Streams drops a record of a closed window (WARN Skipping record for expired window): ⏰"""
    sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "streams-analyzer"))
    import streams_report
    client = "streams-windowed-cc80c63d-ce10-453d-b5b7-188a141a9f99"
    p = streams_report.Parser()
    p.parse("streams2", [
        f"[2026-11-30 09:22:00,000] INFO stream-client [{client}] State transition from REBALANCING to RUNNING (org.apache.kafka.streams.KafkaStreams)",
        "[2026-11-30 09:22:28,278] WARN Skipping record for expired window. topic=[windowed-input] partition=[0] offset=[10] timestamp=[1767225645000] window=[1767225600000,1767225660000) expiration=[1767225700000] streamTime=[1767225730000] (org.apache.kafka.streams.kstream.internals.KStreamWindowAggregate)",
    ])
    rep = {a["application_id"]: a for a in p.report()["applications"]}
    assert [e["key"] for e in rep["streams-windowed"]["errors"]] == ["late_record"], rep


def test_schema_registry_refused_converter():
    """academy 000048: Schema Registry refusing the user of a converter (RBAC on subjects) is 🔰, not only 🚫"""
    text = ("@@PGFILE@@|connect.log|100|1|0|2026-11-30T10:00:00|2026-11-30T11:00:00\n"
            "@@PGREC@@|ERROR|1|10|10|2026-11-30T10:58:40|2026-11-30T10:58:40\n"
            "[2026-11-30 10:58:40,100] ERROR [invoices-sink|task-0] Error converting message value in topic 'invoices' partition 0 at offset 0 (org.apache.kafka.connect.runtime.WorkerSinkTask)\n"
            "    Caused by: io.confluent.kafka.schemaregistry.client.rest.exceptions.RestClientException: User is denied operation on this server.; error code: 40301\n"
            "@@PGTS@@|2026-11-30T10:58:40\n")
    with tempfile.TemporaryDirectory() as tmp:
        res = log_report.analyze(log_report.parse_records(records_file(tmp, text)))
    got = [h["title"] for h in res["known_causes"]]
    check("40301: 🔰", "🔰 Schema Registry refused the client" in got, got)


def test_connector_without_context():
    """🫥 --connector on the logs of a worker that runs none of its tasks (only REST calls / config validations mention it):
    said in the summary, the ticket and 📥, instead of a bare "no record found"; not said for a connector with INFO lines
    only, nor for logs without the connector context (no MDC)"""
    text = ("@@PGFILE@@|connect.log|1000|1|0|2026-11-27T12:55:56|2026-12-02T18:09:36\n"
            "@@PGREC@@|ERROR|3|10|30|2026-11-27T12:57:03|2026-11-27T13:00:00\n"
            "[2026-11-27 12:57:03,643] ERROR [orders-slow-sink|task-6] Error while processing HTTP request with Url : https://api.example.com/orders, Status code : 429, Reason Phrase : Too Many Requests,  (io.confluent.connect.http.writer.HttpWriterImpl:504)\n"
            "@@PGTS@@|2026-11-27T12:57:03\n"
            "@@PGINFON@@|900|5|0\n@@PGINFOC@@|orders-slow-sink|50\n@@PGINFOC@@|payments-fast-sink|20\n@@PGINFOC@@||830\n")
    no_mdc = ("@@PGFILE@@|connect.log|100|0|0|2026-11-27T12:55:56|2026-11-27T13:55:56\n"
              "@@PGINFON@@|100|2|0\n@@PGINFOC@@||100\n")
    with tempfile.TemporaryDirectory() as tmp:
        files = log_report.parse_records(records_file(tmp, text))
        got = log_report.connectors_without_context(files, ["payments-slow-sink", "payments-fast-sink", "orders-slow-sink"])
        log_report.filter_connectors(files, ["payments-slow-sink"])
        res = log_report.analyze(files)
        res["filter"] = {"connectors": ["payments-slow-sink"], "with_worker": False}
        res["summary"]["connectors_without_context"] = log_report.connectors_without_context(files, ["payments-slow-sink"])
        res["data_to_request"] = log_report.data_to_request(res, files)
        without_mdc = log_report.connectors_without_context(log_report.parse_records(records_file(tmp, no_mdc)), ["payments-slow-sink"])
    check("only the connector without a line", got == ["payments-slow-sink"], got)
    check("no MDC: not decided", without_mdc == [], without_mdc)
    summary = log_report.text_summary(res, ["payments-slow-sink"])
    check("summary", "🫥 --connector payments-slow-sink: no line of its tasks" in summary, summary)
    ticket = log_report.ticket_markdown(res, "connect.log", "ERROR/FATAL/WARN")
    check("ticket", "**Not in these logs:**" in ticket, ticket)
    asks = [x["what"] for x in res["data_to_request"]]
    check("📥 first", asks and asks[0] == "the Connect logs of the worker(s) that run the tasks of payments-slow-sink", asks)


def test_license_topic_not_configured_or_not_reachable():
    """📜 the license manager of a connector without confluent.topic.bootstrap.servers (the connector sets one
    confluent.* key, so the worker injects none of its license properties) or that cannot reach the license topic: its
    own known cause, with the deep dive; an expired trial stays 📜 License error"""
    text = ("@@PGFILE@@|connect.log|100|1|3|2026-12-17T09:38:00|2026-12-17T09:42:00\n"
            "@@PGREC@@|ERROR|1|10|10|2026-12-17T09:38:37|2026-12-17T09:38:37\n"
            "[2026-12-17 09:38:37,512] ERROR [filestream-sink2|worker] WorkerConnector{id=filestream-sink2} Error while starting connector "
            "(org.apache.kafka.connect.runtime.WorkerConnector:238)\n"
            "org.apache.kafka.common.config.ConfigException: Missing required configuration \"confluent.topic.bootstrap.servers\" "
            "which has no default value.\n"
            "@@PGTS@@|2026-12-17T09:38:37\n"
            "@@PGREC@@|ERROR|1|20|20|2026-12-17T09:41:58|2026-12-17T09:41:58\n"
            "[2026-12-17 09:41:58,101] ERROR [filestream-sink3|worker] WorkerConnector{id=filestream-sink3} Error while starting connector "
            "(org.apache.kafka.connect.runtime.WorkerConnector:238)\n"
            "org.apache.kafka.connect.errors.ConnectException: Unexpected exception while validating license\n"
            "Caused by: org.apache.kafka.common.errors.TimeoutException: License topic could not be created\n"
            "@@PGTS@@|2026-12-17T09:41:58\n"
            "@@PGREC@@|ERROR|1|30|30|2026-12-17T09:37:32|2026-12-17T09:37:32\n"
            "[2027-01-17 09:37:32,277] ERROR [filestream-sink|worker] WorkerConnector{id=filestream-sink} Error while starting connector "
            "(org.apache.kafka.connect.runtime.WorkerConnector:238)\n"
            "org.apache.kafka.connect.errors.ConnectException: Error validating license\n"
            "Caused by: io.confluent.license.ExpiredLicensesException: Stored License has expired. Please install a valid license.\n"
            "@@PGTS@@|2026-12-17T09:37:32\n")
    causes = {h["title"]: h for h in analyzed(text)["known_causes"]}
    topic = causes.get("📜 License topic not configured or not reachable")
    check("📜 License topic not configured or not reachable, both records", topic is not None and len(topic["records"]) == 2,
          {k: v.get("records") for k, v in causes.items()})
    check("its advice links the deep dive", topic and "deep-dive-licensing" in topic["advice"], topic)
    check("the expired trial stays 📜 License error", "📜 License error" in causes
          and "30-day trial" in causes["📜 License error"]["advice"], list(causes))



def test_old_producer_acks_default_known_cause():
    """📼 NOT_LEADER_FOR_PARTITION logged by a producer: kafka-clients 2.5 or older, acks=1 by default. Reported next
    to 👑 Partition leadership changed, never for the 2.6+ name NOT_LEADER_OR_FOLLOWER, nor for a consumer"""
    title = "📼 Producer on kafka-clients 2.5 or older (acks=1 by default)"
    text = ("@@PGFILE@@|app.log|100|0|2|2026-12-01T00:00:00|2026-12-01T01:00:00\n"
            "@@PGREC@@|WARN|2|10|11|2026-12-01T00:25:52|2026-12-01T00:25:52\n"
            "2026-12-01 00:25:52.154  WARN 1234 --- [kafka-producer-network-thread | producer-1] "
            "o.a.k.clients.producer.internals.Sender  : [Producer clientId=producer-1] Got error produce response with "
            "correlation id 42 on topic-partition my-topic-0, retrying (2147483646 attempts left). Error: NOT_LEADER_FOR_PARTITION\n"
            "@@PGTS@@|2026-12-01T00:25:52 2026-12-01T00:25:52\n")
    causes = {h["title"]: h for h in analyzed(text)["known_causes"]}
    check("📼 reported for an old producer", title in causes, list(causes))
    check("👑 still reported", "👑 Partition leadership changed" in causes, list(causes))
    check("advice names acks and the topic settings", title in causes
          and "acks defaults to 1" in causes[title]["advice"] and "min.insync.replicas" in causes[title]["advice"],
          causes.get(title))
    check("docs link to acks", title in causes and causes[title].get("docs", "").endswith("#acks"), causes.get(title))
    for other in (text.replace("NOT_LEADER_FOR_PARTITION", "NOT_LEADER_OR_FOLLOWER"),
                  text.replace("[Producer clientId=producer-1]", "[Consumer clientId=consumer-1, groupId=g]")):
        causes = {h["title"]: h for h in analyzed(other)["known_causes"]}
        check("📼 not reported for a 2.6+ producer or a consumer", title not in causes
              and "👑 Partition leadership changed" in causes, list(causes))

def test_mds_intermittent_401_and_ldap_causes():
    """🔀 MDS answers 401 to a principal that still gets new tokens between the 401s: the 🪪 card says its credentials are
    valid and where to look (the LDAP server behind MDS, one MDS host configured differently), 📥 asks for the
    metadata-service.log and the per-host curl. Not said when no token was obtained between the first and the last 401.
    📒 the LDAP errors of the metadata-service.log of a broker (error 52, error 49 with its Active Directory data code).
    Synthetic lines"""
    def rec(t, line, body, level="ERROR"):
        return (f"@@PGREC@@|{level}|1|{line}|{line + 3}|2026-12-01T{t}|2026-12-01T{t}\n{body}\n"
                f"@@PGTS@@|2026-12-01T{t}\n")
    unauthorized = ("[2026-12-01 {t},000] ERROR Error while refreshing active metadata server urls, retrying "
                    "(io.confluent.security.auth.client.rest.RestClient:204)\n"
                    "io.confluent.security.auth.client.rest.exceptions.RestClientException: Unauthorized; error code: 401")
    login = ("[2026-12-01 {t},000] ERROR [sink|worker] Failed to authenticate (org.apache.kafka.common.security.oauthbearer.OAuthBearerLoginModule:319)\n"
             "Caused by: io.confluent.security.auth.client.rest.exceptions.RestClientException: Unauthorized; error code: 401")

    def ev(t, line, who="svc-connect"):
        return f"@@PGEVT@@|token_login_ok|{line}|2026-12-01T{t}||{who}\n"
    head = "@@PGFILE@@|connect.log|1000|2|0|2026-12-01T08:00:00|2026-12-01T12:00:00\n"
    recs = rec("08:30:00", 10, unauthorized.format(t="08:30:00")) + rec("11:30:00", 900, login.format(t="11:30:00"))
    tokens = ev("09:00:00", 100) + ev("09:00:00", 101) + ev("10:00:00", 200) + ev("11:00:00", 300) + ev("07:00:00", 5, "early")
    res = analyzed(head + recs + tokens)
    mds = next((h for h in res["known_causes"] if h["title"] == "🪪 MDS / RBAC token error"), None)
    mi = (mds or {}).get("mds_intermittent")
    check("🔀 principal with tokens between the 401s", mi is not None
          and mi["principals"] == [{"principal": "svc-connect", "tokens": 3}] and mi["occurrences_401"] == 2, mi)
    check("🔀 detail line names the LDAP server and the per-host curl", mds is not None and any(
        d.startswith("🔀 the 401s come and go: svc-connect (3 tokens)") and "error code 52" in d
        and "/security/1.0/authenticate" in d for d in mds.get("details") or []), (mds or {}).get("details"))
    check("advice: a 401 is not retried on another MDS host", mds is not None and "not retried on another one" in mds["advice"], mds)
    check("📥 metadata-service.log and per-host curl", any("metadata-service.log of every broker running MDS" in x["what"]
                                                         for x in res["data_to_request"]), res["data_to_request"])
    # no token between the first and the last 401: nothing said
    res = analyzed(head + recs + ev("07:00:00", 5) + ev("12:00:00", 950))
    mds = next((h for h in res["known_causes"] if h["title"] == "🪪 MDS / RBAC token error"), None)
    check("🔀 not said without a token between the 401s", mds is not None and "mds_intermittent" not in mds
          and not mds.get("details"), mds)
    # 📒 the metadata-service.log of a broker
    mdslog = "@@PGFILE@@|metadata-service.log|1000|2|0|2026-12-01T08:00:00|2026-12-01T12:00:00\n"
    res = analyzed(mdslog + rec("08:30:00", 10, (
        "[2026-12-01 08:30:00,000] ERROR Failed to obtain user DN for svc-connect. (io.confluent.security.auth.provider.ldap.LdapAuthenticateCallbackHandler)\n"
        "javax.naming.ServiceUnavailableException: [LDAP: error code 52 - Proxy operation retry failed]")))
    titles = [h["title"] for h in res["known_causes"]]
    check("📒 LDAP error 52", "📒 LDAP server behind MDS unavailable" in titles, titles)
    res = analyzed(mdslog + rec("08:30:00", 10, (
        "[2026-12-01 08:30:00,000] ERROR LDAP bind failed (io.confluent.security.auth.provider.ldap.LdapContextCreator)\n"
        "javax.naming.AuthenticationException: [LDAP: error code 49 - 80090308: LdapErr: DSID-0C09044E, comment: "
        "AcceptSecurityContext error, data 775, v4563]")))
    causes = {h["title"]: h for h in res["known_causes"]}
    title = "📒 LDAP refused the credentials (error 49)"
    check("📒 LDAP error 49 with the AD data codes", title in causes and "775 account locked out" in causes[title]["advice"],
          list(causes))
    check("📒 error 49 is not error 52", "📒 LDAP server behind MDS unavailable" not in causes, list(causes))


if __name__ == "__main__":
    tests = [v for k, v in sorted(globals().items()) if k.startswith("test_") and callable(v)]
    failed = 0
    for t in tests:
        try:
            t()
            print(f"✅ {t.__name__}")
        except Exception as ex:  # noqa: BLE001
            failed += 1
            print(f"❌ {t.__name__}: {type(ex).__name__}: {ex}")
    sys.exit(1 if failed else 0)
