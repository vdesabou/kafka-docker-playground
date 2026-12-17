#!/usr/bin/env python3
"""Turn a JSON or CSV export of log events back into plain log lines, for playground analyze logs.

Exports recognized (a JSON array, JSON lines, or one object wrapping the events; .gz accepted):
  - AWS CloudWatch Logs Insights console export: [{"@timestamp": ..., "@message": ...}]
  - CloudWatch Logs Insights API (get-query-results): {"results": [[{"field": "@message", "value": ...}]]}
  - CloudWatch filter-log-events / get-log-events: {"events": [{"timestamp": <ms>, "message": ...}]}
  - Elasticsearch / OpenSearch hits: {"hits": {"hits": [{"_source": {"message": ...}}]}}, or a list of _source
  - Kubernetes / fluentd / Loki style events: {"log": ...}, {"msg": ...}, {"line": ...}
  - structured JSON logs (logback / log4j2 JSON layout, ECS): {"@timestamp", "level", "logger_name", "message",
    "stack_trace"} become "[<ts>] <LEVEL> <message> (<logger>)" followed by the stack trace
  - the logs of a fully managed connector, confluent connect logs: --output-file ({"Timestamp", "Level", "TaskId",
    "Message", "Exception"}, keys of any case) and -o json ({"timestamp", "level", "task_id", "message", "exception":
    {"stacktrace"}}); with PG_LOG_CONNECTOR_NAME, each line gets the context of the connector logs, [<name>|task-0]
    (its task) or [<name>|worker], so that the report ties it to the connector
  - Splunk JSON exports (Export > JSON, the search REST API with output_mode=json): one {"preview": false, "result":
    {"_raw", "_time", <extracted fields>}} per line; the fields Splunk extracted from a JSON log layout ("level",
    "loggerName", "message", "connector": "[<name>|task-0] ") are used, else the JSON of _raw itself
  - CSV exports (.csv, .csv.gz) with a header row: Kibana / OpenSearch Dashboards Discover ("Share > CSV report",
    "Oct 14, 2026 @ 19:13:28.977" timestamps, "-" for an empty cell), Splunk, Datadog, Grafana / Loki, CloudWatch
    Logs Insights: one event per row, the columns are its fields; a cell holding a JSON object (a "log" or "message"
    column with the structured JSON log line of the container) is parsed and its fields win

  - JSON lines saved by PowerShell at the width of its console (kubectl logs > file.log): each record hard-wrapped
    at 120 columns, cut mid-string: the lines of a record are joined back before it is read

JSON lines are streamed one event at a time (a dump of several GB), whatever the extension of the file (.log, .txt):
analyze logs sends the files whose first line is a JSON object here. Events are written oldest first (exports of the console are newest first), a multi-line message stays multi-line.

usage: json_log_export.py <input> <output>
exit 0: converted (output written), 2: not an export of log events, 1: error
"""
import csv
import gzip
import json
import os
import re
import sys
from datetime import datetime, timezone
from typing import Any, List, Optional, Tuple

MESSAGE_KEYS = ("@message", "message", "log", "msg", "line", "textPayload", "_raw")
# _time: Splunk (its CSV exports are newest first: the time decides the order)
TIME_KEYS = ("@timestamp", "timestamp", "time", "ts", "@t", "date", "eventTime", "_time")
LEVEL_KEYS = ("level", "log.level", "severity", "loglevel", "@l")
# sourceLocation.function: the GCP structured logging layout ({"severity", "textPayload", "sourceLocation"})
LOGGER_KEYS = ("logger_name", "logger", "loggerName", "log.logger", "class", "sourceLocation.function")
STACK_KEYS = ("stack_trace", "exception", "error.stack_trace", "stacktrace", "throwable")
# the task of an event of a fully managed connector (confluent connect logs): "task-0", or none for the connector itself
TASK_KEYS = ("task_id", "taskId")
# [connector|task-0] / [connector|worker] already in the message: the MDC context of Connect
CONTEXT_RE = re.compile(r"\[[^\s|\]]+\|(?:task-\d+|worker)")


def load(path: str) -> Any:
    opener = gzip.open if path.endswith(".gz") else open
    with opener(path, "rt", encoding="utf-8", errors="replace") as fh:
        text = fh.read()
    text = text.lstrip("﻿")
    try:
        return json.loads(text)
    except ValueError:
        pass
    # JSON lines
    events = []
    for line in text.splitlines():
        line = line.strip()
        if not line:
            continue
        try:
            events.append(json.loads(line))
        except ValueError:
            return None
    return events or None


# Kibana / OpenSearch Dashboards Discover: "Oct 14, 2026 @ 19:13:28.977"
KIBANA_TIME = re.compile(r"^([A-Z][a-z]{2} \d{1,2}, \d{4}) @ (\d{2}:\d{2}:\d{2})(\.\d+)?$")


def csv_time(value: str) -> str:
    """the Kibana time of a cell as ISO 8601 (sortable, read by the digest), any other value unchanged"""
    m = KIBANA_TIME.match(value)
    if not m:
        return value
    try:
        day = datetime.strptime(m.group(1), "%b %d, %Y").strftime("%Y-%m-%d")
    except ValueError:
        return value
    return f"{day}T{m.group(2)}{m.group(3) or ''}"


def load_csv(path: str) -> Any:
    opener = gzip.open if path.endswith(".gz") else open
    csv.field_size_limit(sys.maxsize)
    with opener(path, "rt", encoding="utf-8", errors="replace", newline="") as fh:
        text = fh.read().lstrip("\ufeff")
    try:
        dialects = [csv.Sniffer().sniff(text[:65536], delimiters=",;\t"), csv.excel]
    except csv.Error:
        dialects = [csv.excel]
    # the sniffer can guess wrong: a first row longer than its sample, full of single quotes (a Splunk export of
    # Schema Registry "Authorizing actions [Action(scope='…')]" lines), makes it pick ' as the quote character, and
    # the "_raw" column of the header is then never found: retry with the standard dialect
    reader = None
    for dialect in dialects:
        reader = csv.DictReader(text.splitlines(keepends=True), dialect=dialect)
        if reader.fieldnames and any(f in MESSAGE_KEYS or f in ("Message", "Line", "_source")
                                     for f in reader.fieldnames):
            break
    else:
        return None
    events = []
    for row in reader:
        event: dict = {}
        inner: dict = {}
        for key, value in row.items():
            if key is None or value is None:
                continue
            value = value.strip("\r\n")
            if value in ("", "-"):
                continue
            # Datadog, Splunk and Grafana CSV columns: Date, Message, Line, Level…
            if key in ("Message", "Line", "Date", "Time", "Timestamp", "Level", "Severity", "Logger"):
                key = key.lower()
            if value.startswith("{") and value.endswith("}"):
                try:
                    parsed = json.loads(value)
                except ValueError:
                    parsed = None
                # the JSON log line of the container (a message in it): its fields win; any other JSON (the value of a
                # record in the message column) stays the value of its column, else the row lost its message
                if isinstance(parsed, dict) and get(parsed, MESSAGE_KEYS) is not None:
                    inner.update(parsed)
                    continue
            event[key] = csv_time(value) if key in TIME_KEYS else value
        # the structured JSON log line wins over the columns of the export
        event.update(inner)
        events.append(event)
    return events or None


# the keys of the last event in lower case (get() is called several times per event, on dumps of millions of them)
_LOWER: List[Any] = [None, {}]


def lower_keys(obj: dict) -> dict:
    if _LOWER[0] is not obj:
        _LOWER[0], _LOWER[1] = obj, {key.lower(): key for key in obj if isinstance(key, str)}
    return _LOWER[1]


def get(obj: dict, keys) -> Any:
    for k in keys:
        if k in obj and obj[k] not in (None, ""):
            return obj[k]
        # any case: the --output-file of confluent connect logs writes "Timestamp", "Level", "Message", "TaskId"
        key = lower_keys(obj).get(k.lower())
        if key is not None and obj[key] not in (None, ""):
            return obj[key]
        # dotted keys of ECS: {"log": {"level": ...}}
        if "." in k:
            cur: Any = obj
            for part in k.split("."):
                cur = cur.get(part) if isinstance(cur, dict) else None
            if cur not in (None, ""):
                return cur
    return None


def events_of(data: Any) -> Optional[List[dict]]:
    if isinstance(data, list):
        # Logs Insights API results: a list of rows, each a list of {field, value}
        if data and all(isinstance(r, list) for r in data[:50]):
            rows = []
            for r in data:
                row = {c.get("field"): c.get("value") for c in r if isinstance(c, dict)}
                rows.append(row)
            return rows
        objs = [e for e in data if isinstance(e, dict)]
        if not objs:
            return None
        # Elasticsearch hits
        if all("_source" in e for e in objs[:50]):
            return [dict(e["_source"]) if isinstance(e["_source"], dict) else {} for e in objs]
        # OpenSearch / Elasticsearch hits with "fields" (arrays of values) instead of _source
        if all(isinstance(e.get("fields"), dict) for e in objs[:50]):
            return [{k: (v[0] if isinstance(v, list) and len(v) == 1 else v) for k, v in e["fields"].items()} for e in objs]
        return objs
    if isinstance(data, dict):
        # Loki query API: {"data": {"result": [{"stream": {labels}, "values": [["<epoch ns>", "<line>"], …]}]}}, all the
        # streams merged in time order, the labels (level, container…) kept with each line
        loki = data.get("data")
        if isinstance(loki, dict) and isinstance(loki.get("result"), list) and \
                all(isinstance(r, dict) and isinstance(r.get("values"), list) for r in loki["result"]):
            rows = []
            for r in loki["result"]:
                labels = r.get("stream") if isinstance(r.get("stream"), dict) else {}
                for v in r["values"]:
                    if isinstance(v, list) and len(v) >= 2:
                        rows.append(dict(labels, timestamp=v[0], message=v[1]))
            rows.sort(key=lambda row: int(row["timestamp"]) if str(row["timestamp"]).isdigit() else 0)
            return rows or None
        for key in ("results", "events", "logEvents", "records", "data", "logs", "entries"):
            if isinstance(data.get(key), list):
                return events_of(data[key])
        hits = data.get("hits")
        if isinstance(hits, dict) and isinstance(hits.get("hits"), list):
            return events_of(hits["hits"])
    return None


# a timestamp at the start of a message that carries its own (log4j, logback, GC logs with uptime only do not)
# ("2026-10-14 19:02:34,492 INFO", "[2026-10-14T19:02:34Z] INFO", "[INFO] 2026-10-14 19:02:34", "INFO 2026-10-14…"), not a
# date inside the data ("key CRIMS.123.2026-10-14T00:00:00Z")
TS_NEAR_START = re.compile(r"^\[?(?:[A-Za-z]+\]?\s+\[?)?\d{4}-\d{2}-\d{2}[ T]\d{2}:\d{2}:\d{2}")


# a day first timestamp of a custom log4j2 JsonLayout pattern ("dd-MM-yyyy'T'HH:mm:ss.SSS'Z'": 19-11-2026T09:25:56.517Z)
DAY_FIRST_TS = re.compile(r"^(\d{2})-(\d{2})-(\d{4})([ T]\d{2}:\d{2}:\d{2}.*)$")


def iso_ts(ts: Any) -> Any:
    """epoch seconds / milliseconds / nanoseconds of the CloudWatch and Loki exports as ISO 8601 UTC, a day first
    timestamp as ISO 8601, anything else as it is"""
    if isinstance(ts, str):
        m = DAY_FIRST_TS.match(ts)
        if m and int(m.group(1)) <= 31 and int(m.group(2)) <= 12:
            return f"{m.group(3)}-{m.group(2)}-{m.group(1)}{m.group(4).replace(' ', 'T', 1)}"
    if isinstance(ts, str) and re.fullmatch(r"\d+(?:\.\d+)?", ts):
        ts = float(ts) if "." in ts else int(ts)
    if isinstance(ts, (int, float)) and not isinstance(ts, bool):
        seconds = float(ts)
        while seconds > 1e11:
            seconds /= 1000
        try:
            return datetime.fromtimestamp(seconds, timezone.utc).strftime("%Y-%m-%dT%H:%M:%S.%f")[:-3] + "Z"
        except (OverflowError, OSError, ValueError):
            return ts
    return ts


# the first line of an exception: org.apache.kafka.common.errors.TimeoutException: …
EXCEPTION_LINE = re.compile(r"^[A-Za-z0-9_$]+(\.[A-Za-z0-9_$]+)+(Exception|Error|Throwable)(:|$)")
# a Java stack trace inside a record: "at a.b.C(C.java:1)" frames, or a "Caused by:" chain
STACK_FRAME = re.compile(r"^[ \t]+at [A-Za-z0-9_$.<>/]+\(", re.M)
CAUSED_BY_LINE = re.compile(r"^[ \t]*Caused by: [A-Za-z0-9_$]+(\.[A-Za-z0-9_$]+)+", re.M)


def has_stack_trace(text: str) -> bool:
    """the record carries a Java stack trace (used to mark a record of an export without a level field as an error)"""
    return bool(STACK_FRAME.search(text) or CAUSED_BY_LINE.search(text))


# a time of day near the start of a message: 19:02:34
TIME_NEAR_START = re.compile(r"\d{2}:\d{2}:\d{2}")


def looks_like_log_line(message: str) -> bool:
    """a message that already carries its timestamp and level (log4j layout of Kafka, Connect, CP). A level word alone
    is not enough: "Task failed: WARN threshold reached" of a logback JSON event with "level":"ERROR" lost its level, its
    logger and its stack trace"""
    head = message[:60]
    return bool(TIME_NEAR_START.search(head)) and any(
        f" {lvl} " in head or head.startswith((f"{lvl} ", f"[{lvl}]")) for lvl in
        ("ERROR", "WARN", "INFO", "DEBUG", "TRACE", "FATAL", "WARNING", "SEVERE"))


# numeric levels: pino / bunyan (10 trace … 60 fatal), syslog / GELF (0 emergency … 7 debug)
PINO_LEVELS = {10: "TRACE", 20: "DEBUG", 30: "INFO", 40: "WARN", 50: "ERROR", 60: "FATAL"}
SYSLOG_LEVELS = {0: "FATAL", 1: "FATAL", 2: "FATAL", 3: "ERROR", 4: "WARN", 5: "INFO", 6: "INFO", 7: "DEBUG"}


def level_name(level: Any) -> Any:
    """a numeric level as its name ({"level":50} of pino is an ERROR), anything else as it is"""
    if isinstance(level, str) and level.isdigit():
        level = int(level)
    if isinstance(level, int) and not isinstance(level, bool):
        if level in SYSLOG_LEVELS:
            return SYSLOG_LEVELS[level]
        return PINO_LEVELS.get(min(PINO_LEVELS, key=lambda k: abs(k - level))) if level >= 10 else None
    return level


def splunk_result(event: dict) -> dict:
    """the event of a line of a Splunk JSON export ({"preview": false, "result": {...}}, {"lastrow": true, ...} on the
    last one). Its _raw is the line as it was indexed: a structured JSON log line (log4j2 JsonLayout) whose fields
    Splunk did not extract gives them (the fields Splunk extracted win)"""
    result = event.get("result")
    if not (isinstance(result, dict) and ("preview" in event or "lastrow" in event) and "_raw" in result):
        return event
    raw = result.get("_raw")
    if isinstance(raw, str) and raw.lstrip().startswith("{") and get(result, ("message", "msg", "log")) is None:
        try:
            inner = json.loads(raw)
        except ValueError:
            inner = None
        if isinstance(inner, dict):
            return dict(inner, **{k: v for k, v in result.items() if k != "_raw"})
    return result


def to_lines(event: dict) -> Tuple[Any, List[str]]:
    event = splunk_result(event)
    message = get(event, MESSAGE_KEYS)
    ts = get(event, TIME_KEYS)
    if message is None:
        return ts, []
    if not isinstance(message, str):
        message = json.dumps(message)
    message = message.rstrip("\n")
    # the next lines of a multi-line message, indented: they continue its record in the digest (a line with a
    # date of the data must not start a record or count as a timestamp of the log). Exception lines and
    # "Caused by:" are left as they are, for the cause chain
    if "\n" in message:
        head, *rest = message.split("\n")
        message = "\n".join([head] + [r if not r or r[0] in " \t" or r.startswith("Caused by:") or EXCEPTION_LINE.match(r)
                                       else "    " + r for r in rest])
    level = level_name(get(event, LEVEL_KEYS))
    ts = iso_ts(ts)
    stack = get(event, STACK_KEYS)
    if isinstance(stack, dict):
        stack = stack.get("stack_trace") or stack.get("stacktrace") or stack.get("message")
    if not (isinstance(level, str) and not looks_like_log_line(message)) and ts is not None \
            and not TS_NEAR_START.match(message):
        # a message without its time (the second part of a line split by docker at 16 KB, a GC log line with the JVM
        # uptime, a plain message): the time of the event in front, for the period and the order of the digest
        body = message
        # the stack trace of an event without level ({"message": "boom", "stack_trace": "java.lang.X…"})
        if isinstance(stack, str) and stack.strip() and stack.strip() not in body:
            body += "\n" + stack.rstrip("\n")
        # an export whose events have no level field at all (a Kibana / OpenSearch Discover CSV of @timestamp +
        # message, the most common export of a Connect log): the digest keeps only the records that carry a level, so
        # every error of such a file would be dropped and the report would say "no ERROR/FATAL/WARN record". A record
        # that carries a Java stack trace is an error: mark it ERROR, from the trace only, never from words of the
        # message ("Error" in a sentence is not a level)
        inferred = " ERROR" if not isinstance(level, str) and not looks_like_log_line(body) \
            and has_stack_trace(body) else ""
        head, *rest = body.split("\n")
        message = "\n".join([f"[{ts}]{inferred} {head}"] + rest)
    elif isinstance(level, str) and not looks_like_log_line(message):
        level = level.upper()
        level = {"WARNING": "WARN", "CRITICAL": "FATAL", "SEVERE": "ERROR"}.get(level, level)
        logger = get(event, LOGGER_KEYS)
        message = connector_context(event) + message
        line = f"[{ts}] {level} {message}" if ts is not None else f"{level} {message}"
        if isinstance(logger, str):
            line += f" ({logger})"
        message = line
        if isinstance(stack, str) and stack.strip():
            message += "\n" + stack.rstrip("\n")
    return ts, message.split("\n")


def connector_context(event: dict) -> str:
    """the [<connector>|task-0] / [<connector>|worker] context of an event of a fully managed connector, when
    PG_LOG_CONNECTOR_NAME names it (playground connector logs) and the message has none"""
    message = get(event, MESSAGE_KEYS)
    if isinstance(message, str) and CONTEXT_RE.search(message[:300]):
        return ""
    # the MDC context of Connect in its own field of a JSON layout ({"connector": "[<name>|task-0] "}, %X{connector.context})
    mdc = get(event, ("connector", "connector.context", "connector_context"))
    if isinstance(mdc, str) and CONTEXT_RE.match(mdc.strip()):
        return mdc.strip() + " "
    name = os.environ.get("PG_LOG_CONNECTOR_NAME", "")
    if not name:
        return ""
    task = get(event, TASK_KEYS)
    if isinstance(task, int) or (isinstance(task, str) and task.isdigit()):
        task = f"task-{task}"
    return f"[{name}|{task}] " if isinstance(task, str) and re.match(r"^task-\d+$", task) else f"[{name}|worker] "


def sortable(ts: Any) -> Any:
    """a value to compare the first and last times of an export (newest first: reversed). A time with an offset is
    compared in UTC (21:00:00+02:00 is before 19:30:00Z): as a string, the export was reversed"""
    if isinstance(ts, (int, float)):
        return float(ts)
    if ts is None:
        return None
    text = str(ts)
    if re.search(r"(?:Z|[+-]\d\d:?\d\d)$", text):
        try:
            return datetime.fromisoformat(re.sub(r"Z$", "+00:00", text.replace(" ", "T", 1))).timestamp()
        except ValueError:
            pass
    return text


# a JSON record hard-wrapped over several lines (PowerShell writes the output of kubectl logs at the width of its
# console, 120 columns, each record cut mid-string): the lines of one record joined back, at most this many lines
WRAPPED_MAX_LINES = 2000
WRAPPED_MAX_BYTES = 4 * 1024 * 1024
# the first record decides: joined over at most this many lines, and it must start like a log event cut mid-way
WRAPPED_DETECT_LINES = 1000
WRAPPED_DETECT_BYTES = 1024 * 1024
WRAP_CANDIDATE = re.compile(rb'^\{"[\w@.$-]+"\s*:')


def first_object(path: str) -> Optional[dict]:
    """the first line of a JSON lines file, when it is a JSON object (None: anything else, a pretty-printed JSON…).
    A first record hard-wrapped over several lines is joined back (see read_wrapped)"""
    obj, _ = first_object_and_layout(path)
    return obj


def first_object_and_layout(path: str) -> Tuple[Optional[dict], bool]:
    """the first JSON object of a JSON lines file, and True when its records are hard-wrapped over several lines"""
    opener = gzip.open if path.endswith(".gz") else open
    with opener(path, "rb") as fh:
        buf = b""
        nb = 0
        for raw in fh:
            line = raw.rstrip(b"\r\n")
            if not buf:
                line = line.strip().lstrip(b"\xef\xbb\xbf")
                if not line:
                    continue
                if not line.startswith(b"{"):
                    return None, False
            buf += line
            nb += 1
            # a pretty-printed JSON (a lone "{" first) is not wrapped: only lines cut mid-record
            if nb == 1 and (buf.strip() == b"{" or not buf.startswith(b'{"')):
                try:
                    obj = json.loads(buf)
                except ValueError:
                    return None, False
                return (obj if isinstance(obj, dict) else None), False
            if buf.rstrip().endswith(b"}"):
                try:
                    obj = json.loads(buf)
                except ValueError:
                    pass
                else:
                    return (obj if isinstance(obj, dict) else None), nb > 1
            if nb == 1 and not WRAP_CANDIDATE.match(buf):
                return None, False
            if nb >= WRAPPED_DETECT_LINES or len(buf) > WRAPPED_DETECT_BYTES:
                return None, False
    return None, False


def read_wrapped(fh):
    """the records of a JSON lines file whose records are hard-wrapped over several lines (the line breaks of the
    console width, the content kept): the lines joined until they form a JSON object. A line that never completes one
    (a plain line in the dump) is given as it is"""
    buf = b""
    pending: List[bytes] = []
    for raw in fh:
        line = raw.rstrip(b"\r\n")
        if not buf:
            line = line.lstrip(b"\xef\xbb\xbf")
            if not line.strip():
                continue
            if not line.lstrip().startswith(b"{"):
                yield line, len(raw)
                continue
        buf += line
        pending.append(raw)
        if buf.rstrip().endswith(b"}"):
            try:
                json.loads(buf)
            except ValueError:
                pass
            else:
                yield buf, sum(len(p) for p in pending)
                buf, pending = b"", []
                continue
        if len(pending) >= WRAPPED_MAX_LINES or len(buf) > WRAPPED_MAX_BYTES:
            for p in pending:
                yield p.rstrip(b"\r\n"), len(p)
            buf, pending = b"", []
    for p in pending:
        yield p.rstrip(b"\r\n"), len(p)


def stream_json_lines(path: str, out_path: str, wrapped: bool = False) -> int:
    """JSON lines (a fluentd / Kubernetes / logstash dump of several GB), converted one event at a time instead of
    loaded in memory. Returns the number of events written, 0 when it is not a log export"""
    try:
        # no __pycache__ next to the tools of the repository
        sys.dont_write_bytecode = True
        sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
        from progress import Progress
    except ImportError:
        Progress = None
    size = None if path.endswith(".gz") else os.path.getsize(path)
    progress = Progress(path, size, f"🔄 converting the JSON lines of {path}") if Progress else None
    opener = gzip.open if path.endswith(".gz") else open
    nb_events = nb_with_message = 0
    first_ts = last_ts = None
    offsets: List[int] = []
    with opener(path, "rb") as fh, open(out_path, "w", encoding="utf-8") as out:
        try:
            records = read_wrapped(fh) if wrapped else ((raw, len(raw)) for raw in fh)
            for raw, nb_bytes in records:
                if progress:
                    progress.update(nb_bytes)
                line = raw.strip().lstrip(b"\xef\xbb\xbf")
                if not line:
                    continue
                nb_events += 1
                try:
                    event = json.loads(line)
                except ValueError:
                    event = None
                if isinstance(event, dict):
                    ts, lines = to_lines(event)
                else:
                    # a plain line in the dump: kept as it is
                    ts, lines = None, [line.decode("utf-8", "replace")]
                if not lines:
                    continue
                nb_with_message += 1
                if ts is not None:
                    if first_ts is None:
                        first_ts = sortable(ts)
                    last_ts = sortable(ts)
                offsets.append(out.tell())
                out.write("\n".join(lines) + "\n")
        finally:
            if progress:
                progress.close()
    if nb_with_message < max(1, nb_events // 2):
        os.remove(out_path)
        return 0
    # newest first (console exports): the events written again in the other order
    if first_ts is not None and last_ts is not None and type(first_ts) is type(last_ts) and first_ts > last_ts:
        reversed_path = out_path + ".reversed"
        with open(out_path, "rb") as src, open(reversed_path, "wb") as dst:
            end = os.path.getsize(out_path)
            for start in reversed(offsets):
                src.seek(start)
                dst.write(src.read(end - start))
                end = start
        os.replace(reversed_path, out_path)
    return nb_with_message


def main() -> int:
    if len(sys.argv) != 3:
        print(__doc__, file=sys.stderr)
        return 1
    try:
        first, wrapped = (None, False) if sys.argv[1].lower().endswith((".csv", ".csv.gz")) else first_object_and_layout(sys.argv[1])
        # JSON lines whose first event is a log event: streamed (a dump can be several GB), each record joined back
        # first when they are hard-wrapped over several lines
        if first is not None and to_lines(first)[1]:
            nb = stream_json_lines(sys.argv[1], sys.argv[2], wrapped)
            if not nb:
                return 2
            print(nb)
            return 0
        if sys.argv[1].lower().endswith((".csv", ".csv.gz")):
            data = load_csv(sys.argv[1])
        else:
            data = load(sys.argv[1])
    except (OSError, EOFError, UnicodeError) as e:
        print(f"cannot read {sys.argv[1]}: {e}", file=sys.stderr)
        return 1
    nb = write_events(events_of(data), sys.argv[2])
    if not nb:
        return 2
    print(nb)
    return 0


def write_events(events: Optional[List[dict]], out_path: str) -> int:
    """the log events as log lines, oldest first, in out_path: their number, 0 when they are not log events (most of
    them without a message). Also used by office_export.py for the sheet of an Excel export"""
    if not events:
        return 0
    converted = [to_lines(e) for e in events]
    # a log export: most events have a message
    with_message = [c for c in converted if c[1]]
    if len(with_message) < max(1, len(converted) // 2):
        return 0
    # newest first (console exports): reverse, which keeps the lines of a same millisecond in their order
    first, last = sortable(with_message[0][0]), sortable(with_message[-1][0])
    if first is not None and last is not None and type(first) is type(last) and first > last:
        with_message.reverse()
    with open(out_path, "w", encoding="utf-8") as out:
        for _, lines in with_message:
            for line in lines:
                out.write(line + "\n")
    return len(with_message)


if __name__ == "__main__":
    sys.exit(main())
