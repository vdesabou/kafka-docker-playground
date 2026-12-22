#!/usr/bin/env python3
"""playground debug kerberos: plan the checks from the files of a container, then render the results.

    kerberos_check.py plan --dir <folder with the files read from the container> [--principal p] [--keytab k]
                           [--service-name s] [--bootstrap-server h:p,...]
    kerberos_check.py render --plan plan.json --results results.txt [--json]

The folder holds what the CLI read from the container: properties (worker or broker properties file), cmdline (the
command lines of its java processes), env (its environment), jaas (the JAAS file of -Djava.security.auth.login.config,
when there is one), brokers/<name>.properties (the properties of the local broker containers).

plan prints a JSON plan: one entry per distinct (principal, keytab) found, with the krb5.conf path, the service name,
the broker hosts and the scopes using it (worker, producer, consumer, KafkaClient section...), plus the config
findings. render reads the RESULT|status|check|detail|fix lines of the sidecar script and prints the verdict.
Standard library only, so it runs with python3 -I.
"""
import argparse
import json
import os
import re
import sys

ICONS = {"ok": "✅", "fail": "❌", "warn": "⚠️ ", "info": "ℹ️ "}
OPTION_RE = re.compile(r'([A-Za-z]+)\s*=\s*("([^"]*)"|[^\s;]+)')


def read(path):
    try:
        with open(path, errors="replace") as fh:
            return fh.read()
    except OSError:
        return ""


def parse_properties(text):
    cfg, logical = {}, ""
    for raw in text.splitlines():
        line = raw.strip() if not logical else raw.strip()
        if not logical and (not line or line[0] in "#!"):
            continue
        if line.endswith("\\") and not line.endswith("\\\\"):
            logical += line[:-1] + " "
            continue
        logical += line
        m = re.match(r"^([^=:\s]+)\s*[=:\s]\s*(.*)$", logical)
        if m:
            cfg[m.group(1)] = m.group(2).strip()
        logical = ""
    return cfg


def parse_jaas_entry(text):
    """'com.sun...Krb5LoginModule required useKeyTab=true keyTab="..." principal="...";' -> dict"""
    out = {"module": ""}
    m = re.search(r"([A-Za-z0-9_.]+LoginModule)", text)
    if m:
        out["module"] = m.group(1)
    for key, raw, quoted in OPTION_RE.findall(text):
        out[key] = quoted if raw.startswith('"') else raw
    return out


def parse_jaas_file(text):
    """sections of a JAAS file: {name: entry}"""
    text = re.sub(r"/\*.*?\*/", "", text, flags=re.S)
    text = re.sub(r"(?m)^\s*//.*$", "", text)
    sections = {}
    for name, body in re.findall(r"([A-Za-z0-9_.\-]+)\s*\{(.*?)\}\s*;", text, flags=re.S):
        sections[name] = parse_jaas_entry(body)
    return sections


def java_flag(cmdline_and_env, flag):
    m = re.search(r"-D" + re.escape(flag) + r"=(\S+)", cmdline_and_env)
    return m.group(1).strip("'\"") if m else None


def hosts_of(value):
    hosts = []
    for item in (value or "").split(","):
        item = item.strip()
        if not item:
            continue
        item = re.sub(r"^[A-Za-z0-9_\-]+://", "", item)
        host = item.rsplit(":", 1)[0] if ":" in item else item
        host = host.strip("[]")
        if host and host not in hosts:
            hosts.append(host)
    return hosts


def sasl_advertised_hosts(props):
    """the hosts advertised by a broker on its SASL listeners (the service principals the clients need)"""
    pmap = {}
    for item in props.get("listener.security.protocol.map", "").split(","):
        if ":" in item:
            k, v = item.split(":", 1)
            pmap[k.strip().upper()] = v.strip().upper()
    hosts = []
    for item in props.get("advertised.listeners", "").split(","):
        m = re.match(r"^\s*([A-Za-z0-9_\-]+)://(\[[^\]]*\]|[^:]*):(\d+)", item)
        if not m:
            continue
        name = m.group(1).upper()
        protocol = pmap.get(name, name)
        if protocol.startswith("SASL_") and m.group(2) and m.group(2) not in hosts:
            hosts.append(m.group(2))
    return hosts


def plan(args):
    d = args.dir
    props = parse_properties(read(os.path.join(d, "properties")))
    runtime = read(os.path.join(d, "cmdline")) + "\n" + read(os.path.join(d, "env"))
    jaas_sections = parse_jaas_file(read(os.path.join(d, "jaas")))
    env = {}
    for line in read(os.path.join(d, "env")).splitlines():
        if "=" in line:
            k, v = line.split("=", 1)
            env[k] = v

    krb5 = java_flag(runtime, "java.security.krb5.conf") or env.get("KRB5_CONFIG") or "/etc/krb5.conf"
    findings = []

    candidates = []  # (scope, entry)
    for key in sorted(props):
        m = re.match(r"^((producer|consumer|admin)\.)?sasl\.jaas\.config$", key) or \
            re.match(r"^listener\.name\.[a-z0-9_\-]+\.gssapi\.sasl\.jaas\.config$", key)
        if m:
            scope = key[: -len("sasl.jaas.config")].rstrip(".") or "top level"
            candidates.append((scope, parse_jaas_entry(props[key])))
    for name in ("KafkaClient", "KafkaServer"):
        if name in jaas_sections:
            candidates.append((f"JAAS file {name}", jaas_sections[name]))
    krb = [(s, e) for s, e in candidates if "Krb5LoginModule" in e.get("module", "")]

    if args.principal or args.keytab:
        base = krb[0][1] if krb else {}
        krb = [("--principal / --keytab", dict(base, principal=args.principal or base.get("principal", ""),
                                               keyTab=args.keytab or base.get("keyTab", ""), useKeyTab="true"))]

    # service name: Kafka config first, then the old JAAS serviceName option
    service = args.service_name or props.get("sasl.kerberos.service.name") or \
        next((e.get("serviceName") for _, e in krb if e.get("serviceName")), None)

    # broker hosts: bootstrap.servers of a client, the advertised SASL hosts of a broker and of the local brokers
    hosts = hosts_of(args.bootstrap_server) if args.bootstrap_server else []
    if not hosts:
        hosts = hosts_of(props.get("bootstrap.servers", ""))
        hosts += [h for h in sasl_advertised_hosts(props) if h not in hosts]
        brokers_dir = os.path.join(d, "brokers")
        if os.path.isdir(brokers_dir):
            for f in sorted(os.listdir(brokers_dir)):
                if f.endswith(".properties"):
                    for h in sasl_advertised_hosts(parse_properties(read(os.path.join(brokers_dir, f)))):
                        if h not in hosts:
                            hosts.append(h)

    groups = {}
    for scope, e in krb:
        key = (e.get("principal", ""), e.get("keyTab", ""))
        g = groups.setdefault(key, {"principal": key[0], "keytab": key[1], "scopes": [],
                                    "use_keytab": str(e.get("useKeyTab", "false")).lower() == "true",
                                    "use_ticket_cache": str(e.get("useTicketCache", "false")).lower() == "true"})
        g["scopes"].append(scope)
    entries = list(groups.values())

    if not candidates and not args.principal:
        findings.append({"status": "fail", "check": "JAAS",
                         "detail": "no sasl.jaas.config and no JAAS file (-Djava.security.auth.login.config) found",
                         "fix": "give --principal and --keytab (paths inside the container)"})
    elif not entries:
        modules = ", ".join(sorted({e.get('module') or '?' for _, e in candidates}))
        findings.append({"status": "fail", "check": "JAAS",
                         "detail": f"no Krb5LoginModule in the JAAS configs found ({modules}): not a Kerberos client",
                         "fix": "check sasl.mechanism=GSSAPI and sasl.jaas.config"})
    for g in entries:
        if not g["principal"]:
            findings.append({"status": "fail", "check": "JAAS", "detail": f"no principal in {', '.join(g['scopes'])}",
                             "fix": 'add principal="<user>@<REALM>" to the JAAS config'})
        if not g["use_keytab"] and g["keytab"]:
            findings.append({"status": "warn", "check": "JAAS",
                             "detail": f"keyTab is set but useKeyTab is not true in {', '.join(g['scopes'])}: the keytab is ignored",
                             "fix": "add useKeyTab=true"})
        if not g["keytab"] and g["use_ticket_cache"]:
            findings.append({"status": "info", "check": "JAAS",
                             "detail": f"{', '.join(g['scopes'])} use the ticket cache (useTicketCache=true), no keytab: "
                                       f"a ticket must be there (kinit) and renewed",
                             "fix": "use useKeyTab=true with a keytab for a long-running process"})
    if not service:
        findings.append({"status": "fail", "check": "service name",
                         "detail": "no sasl.kerberos.service.name (nor serviceName in the JAAS config): the client "
                                   "fails with 'No serviceName defined in either JAAS or Kafka config'",
                         "fix": "set sasl.kerberos.service.name=kafka (the first part of the broker principals)"})
    if not hosts:
        findings.append({"status": "warn", "check": "brokers",
                         "detail": "no broker host found (bootstrap.servers, advertised.listeners)",
                         "fix": "give --bootstrap-server <host:port>"})
    dns_lookup = props.get("client.dns.lookup", "use_all_dns_ips")
    out = {"krb5_conf": krb5, "service": service or "", "hosts": hosts, "entries": entries, "findings": findings,
           "security_protocol": props.get("security.protocol", ""), "sasl_mechanism": props.get("sasl.mechanism", ""),
           "client_dns_lookup": dns_lookup}
    print(json.dumps(out, indent=2))
    return 0


def render(args):
    with open(args.plan) as fh:
        p = json.load(fh)
    results = []
    for line in read(args.results).splitlines():
        if not line.startswith("RESULT|"):
            continue
        parts = line.split("|", 5)
        while len(parts) < 6:
            parts.append("")
        _, entry, status, check, detail, fix = parts
        results.append({"entry": entry, "status": status, "check": check, "detail": detail, "fix": fix})
    all_items = [dict(f, entry="config") for f in p["findings"]] + results
    failed = [r for r in all_items if r["status"] == "fail"]
    warned = [r for r in all_items if r["status"] == "warn"]
    if args.json:
        print(json.dumps({"plan": p, "results": all_items, "failures": len(failed), "warnings": len(warned),
                          "ok": not failed}, indent=2))
        return 1 if failed else 0
    print(f"🔐 krb5.conf {p['krb5_conf']}, service name {p['service'] or '(none)'}, brokers "
          f"{', '.join(p['hosts']) or '(none)'}")
    for f in p["findings"]:
        print_item(f)
    for r in results:
        if r["entry"] == "global":
            print_item(r)
    for i, e in enumerate(p["entries"]):
        print()
        print(f"👤 {e['principal'] or '(no principal)'}  keytab {e['keytab'] or '(none)'}  ({', '.join(e['scopes'])})")
        for r in results:
            if r["entry"] == str(i):
                print_item(r)
    print()
    if failed:
        print(f"❌ {len(failed)} check(s) failed, {len(warned)} warning(s): first failure: {failed[0]['check']}: "
              f"{failed[0]['detail']}")
        print("   🎓 JVM side: playground debug java-debug --type kerberos, then playground container logs --grep krb5")
        return 1
    print(f"✅ Kerberos works from this container ({len(warned)} warning(s))")
    return 0


def print_item(r):
    print(f"  {ICONS.get(r['status'], '•')} {r['check']}: {r['detail']}")
    if r.get("fix") and r["status"] in ("fail", "warn"):
        print(f"     👉 {r['fix']}")


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = ap.add_subparsers(dest="cmd", required=True)
    p = sub.add_parser("plan")
    p.add_argument("--dir", required=True)
    p.add_argument("--principal")
    p.add_argument("--keytab")
    p.add_argument("--service-name")
    p.add_argument("--bootstrap-server")
    r = sub.add_parser("render")
    r.add_argument("--plan", required=True)
    r.add_argument("--results", required=True)
    r.add_argument("--json", action="store_true")
    a = ap.parse_args(argv)
    return plan(a) if a.cmd == "plan" else render(a)


if __name__ == "__main__":
    sys.exit(main())
