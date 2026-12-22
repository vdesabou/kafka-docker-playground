#!/usr/bin/env python3
"""playground debug oauth: plan the checks from the files of a container, then judge the token the IdP returns.

    oauth_check.py plan --dir <folder with the files read from the container> --secrets-dir <folder>
                        [--token-endpoint-url u] [--client-id c] [--client-secret s] [--scope s]
    oauth_check.py render --plan plan.json --results results.txt --out-dir <folder> [--now epoch]
                          [--broker-now epoch] [--json]

The folder holds what the CLI read from the container: properties (worker, broker or client properties file),
runtime (command lines of its java processes + its environment), kafka_version (version of its kafka-clients jar),
brokers/<name>.properties and brokers/<name>.runtime (the local broker containers).

plan prints a JSON plan: one entry per distinct (token endpoint, client id, scope) of the sasl.jaas.config values
using OAuthBearerLoginModule, the validation settings of the broker (JWKS, expected issuer and audience, sub claim)
and the config findings. The client secrets go to <secrets-dir>/secret-<index> files, never in the plan.

render reads the RESULT|entry|status|check|detail|fix lines of the sidecar script plus the token endpoint answers
(<out-dir>/token-<index>.json and .code) and the JWKS (<out-dir>/jwks.json), decodes the token (never printed) and
checks it the way the broker does. Standard library only, so it runs with python3 -I.
"""
import argparse
import base64
import hashlib
import json
import os
import re
import sys

ICONS = {"ok": "✅", "fail": "❌", "warn": "⚠️ ", "info": "ℹ️ "}
OPTION_RE = re.compile(r'([A-Za-z_]+)\s*=\s*("([^"]*)"|[^\s;]+)')
ALLOWED_URLS_FLAG = "org.apache.kafka.sasl.oauthbearer.allowed.urls"
DIGEST_INFO = {
    "RS256": (hashlib.sha256, bytes.fromhex("3031300d060960864801650304020105000420")),
    "RS384": (hashlib.sha384, bytes.fromhex("3041300d060960864801650304020205000430")),
    "RS512": (hashlib.sha512, bytes.fromhex("3051300d060960864801650304020305000440")),
}


def read(path):
    try:
        with open(path, errors="replace") as fh:
            return fh.read()
    except OSError:
        return ""


def parse_properties(text):
    cfg, logical = {}, ""
    for raw in text.splitlines():
        line = raw.strip()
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
    out = {"module": ""}
    m = re.search(r"([A-Za-z0-9_.]+LoginModule)", text)
    if m:
        out["module"] = m.group(1)
    for key, raw, quoted in OPTION_RE.findall(text):
        out[key] = quoted if raw.startswith('"') else raw
    return out


# environment variables the start scripts of the Kafka / Confluent images pass to java
JVM_ENV = ("KAFKA_OPTS", "KAFKA_JVM_PERFORMANCE_OPTS", "KAFKA_HEAP_OPTS", "JAVA_TOOL_OPTIONS", "JDK_JAVA_OPTIONS")


def java_flag(runtime, flag):
    """a -D flag of the JVM: from its command line when the container runs, else from the environment variables the
    start script passes to java (not SCHEMA_REGISTRY_OPTS of a connect container)"""
    lines = runtime.splitlines()
    java = [ln for ln in lines if re.search(r"(^|/)java\s", ln)]
    if not java:
        java = [ln.split("=", 1)[1] for ln in lines if "=" in ln and ln.split("=", 1)[0] in JVM_ENV]
    m = re.search(r"-D" + re.escape(flag) + r"=(\S*)", "\n".join(java))
    return m.group(1).strip("'\"") if m else None


def allowed_urls_required(version):
    """the JVM allows no URL by default from Apache Kafka 4.0 (Confluent Platform 8.0); before, all URLs"""
    m = re.match(r"^(\d+)\.(\d+)", version or "")
    if not m:
        return None
    major = int(m.group(1))
    return major >= 8 or 4 <= major < 7


def scope_name(prefix):
    return prefix.rstrip(".") or "top level"


def lookup(props, prefix, key):
    """<prefix><key>, then the top-level key for a listener prefix (the broker reads both)"""
    if prefix + key in props:
        return props[prefix + key]
    if prefix.startswith("listener.name.") and key in props:
        return props[key]
    return ""


def broker_settings(props, runtime, name):
    def find(suffix):
        if suffix in props:
            return props[suffix]
        for k in sorted(props):
            if k.endswith("." + suffix) and k.startswith("listener.name."):
                return props[k]
        return ""
    jwks = find("sasl.oauthbearer.jwks.endpoint.url")
    if not jwks:
        return None
    return {"container": name, "jwks_url": jwks,
            "expected_issuer": find("sasl.oauthbearer.expected.issuer"),
            "expected_audience": find("sasl.oauthbearer.expected.audience"),
            "sub_claim": find("sasl.oauthbearer.sub.claim.name") or "sub",
            "scope_claim": find("sasl.oauthbearer.scope.claim.name") or "scope",
            "clock_skew": int(find("sasl.oauthbearer.clock.skew.seconds") or 30),
            "allowed_urls": java_flag(runtime, ALLOWED_URLS_FLAG)}


def plan(args):
    d = args.dir
    props = parse_properties(read(os.path.join(d, "properties")))
    runtime = read(os.path.join(d, "runtime"))
    version = read(os.path.join(d, "kafka_version")).strip()
    findings = []

    groups = {}
    for key in sorted(props, key=lambda k: (k != "sasl.jaas.config", k)):
        if not key.endswith("sasl.jaas.config"):
            continue
        jaas = parse_jaas_entry(props[key])
        if not jaas["module"].endswith("OAuthBearerLoginModule"):
            continue
        prefix = key[: -len("sasl.jaas.config")]
        handler = lookup(props, prefix, "sasl.login.callback.handler.class")
        url = args.token_endpoint_url or lookup(props, prefix, "sasl.oauthbearer.token.endpoint.url")
        client_id = args.client_id or jaas.get("clientId") or \
            lookup(props, prefix, "sasl.oauthbearer.client.credentials.client.id")
        secret = args.client_secret or jaas.get("clientSecret") or \
            lookup(props, prefix, "sasl.oauthbearer.client.credentials.client.secret")
        scope = args.scope if args.scope is not None else \
            (jaas.get("scope") or lookup(props, prefix, "sasl.oauthbearer.scope"))
        assertion = any(lookup(props, prefix, "sasl.oauthbearer.assertion." + k)
                        for k in ("file", "private.key.file", "template.file"))
        if not url and not handler.endswith("OAuthBearerLoginCallbackHandler"):
            kind = "unsecured"
        elif assertion:
            kind = "assertion"
        elif url.startswith("file:"):
            kind = "file"
        else:
            kind = "client_credentials"
        gkey = (kind, url, client_id, scope, secret, handler)
        g = groups.setdefault(gkey, {"kind": kind, "token_url": url, "client_id": client_id, "scope": scope,
                                     "handler": handler, "scopes": [], "_secret": secret,
                                     "mechanism": lookup(props, prefix, "sasl.mechanism")})
        g["scopes"].append(scope_name(prefix))

    if not groups and (args.client_id or args.token_endpoint_url):
        groups[("client_credentials",)] = {"kind": "client_credentials", "token_url": args.token_endpoint_url or "",
                                           "client_id": args.client_id or "", "scope": args.scope or "",
                                           "handler": "", "scopes": ["--client-id / --token-endpoint-url"],
                                           "_secret": args.client_secret or "", "mechanism": "OAUTHBEARER"}

    entries = []
    os.makedirs(args.secrets_dir, exist_ok=True)
    for i, g in enumerate(groups.values()):
        secret = g.pop("_secret")
        where = ", ".join(g["scopes"])
        g["has_secret"] = bool(secret) and not secret.startswith("${")
        if g["has_secret"]:
            path = os.path.join(args.secrets_dir, f"secret-{i}")
            with open(os.open(path, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600), "w") as fh:
                fh.write(secret)
        g["findings"] = []
        if g["kind"] == "unsecured":
            g["findings"].append({"status": "warn", "check": "login",
                                  "detail": "OAuthBearerLoginModule without sasl.login.callback.handler.class nor "
                                            "token endpoint: the unsecured JWS login (unsecuredLoginStringClaim_sub, "
                                            "development only), a broker validating with a JWKS rejects it",
                                  "fix": "sasl.login.callback.handler.class=org.apache.kafka.common.security."
                                         "oauthbearer.OAuthBearerLoginCallbackHandler + sasl.oauthbearer.token."
                                         "endpoint.url"})
        elif g["kind"] in ("assertion", "file"):
            g["findings"].append({"status": "info", "check": "login",
                                  "detail": "token from a JWT assertion or a file: only client_credentials is checked "
                                            "against the token endpoint", "fix": ""})
        else:
            if not g["handler"].endswith("OAuthBearerLoginCallbackHandler"):
                g["findings"].append({"status": "fail", "check": "login callback handler",
                                      "detail": f"sasl.login.callback.handler.class is "
                                                f"'{g['handler'] or '(not set)'}' in {where}: without "
                                                f"OAuthBearerLoginCallbackHandler the token endpoint is never called",
                                      "fix": "sasl.login.callback.handler.class=org.apache.kafka.common.security."
                                             "oauthbearer.OAuthBearerLoginCallbackHandler"})
            if not g["token_url"]:
                g["findings"].append({"status": "fail", "check": "token endpoint",
                                      "detail": f"no sasl.oauthbearer.token.endpoint.url for {where}",
                                      "fix": "set sasl.oauthbearer.token.endpoint.url (or --token-endpoint-url)"})
            if not g["client_id"]:
                g["findings"].append({"status": "fail", "check": "client id",
                                      "detail": f"no clientId in the JAAS config of {where} (nor "
                                                f"sasl.oauthbearer.client.credentials.client.id)",
                                      "fix": 'add clientId="<id>" to sasl.jaas.config'})
            if secret.startswith("${"):
                g["findings"].append({"status": "warn", "check": "client secret",
                                      "detail": f"the secret of {where} comes from a config provider "
                                                f"({secret.split(':')[0]}…}}): not resolved here",
                                      "fix": "give --client-secret"})
            elif not secret:
                g["findings"].append({"status": "fail", "check": "client secret",
                                      "detail": f"no clientSecret in the JAAS config of {where} (nor "
                                                f"sasl.oauthbearer.client.credentials.client.secret)",
                                      "fix": 'add clientSecret="<secret>" to sasl.jaas.config'})
            if g["mechanism"] and g["mechanism"].upper() != "OAUTHBEARER":
                g["findings"].append({"status": "warn", "check": "sasl.mechanism",
                                      "detail": f"sasl.mechanism is {g['mechanism']} in {where}: the "
                                                f"OAuthBearerLoginModule is not used",
                                      "fix": "sasl.mechanism=OAUTHBEARER"})
        entries.append(g)

    if not entries:
        findings.append({"status": "fail", "check": "JAAS",
                         "detail": "no sasl.jaas.config with OAuthBearerLoginModule found in the properties of the "
                                   "container: not an OAuth client",
                         "fix": "give --token-endpoint-url, --client-id and --client-secret"})

    # validation settings: the container itself when it is a broker, else the first local broker that has them
    broker = broker_settings(props, runtime, "target")
    brokers_dir = os.path.join(d, "brokers")
    if broker is None and os.path.isdir(brokers_dir):
        for f in sorted(os.listdir(brokers_dir)):
            if f.endswith(".properties"):
                name = f[: -len(".properties")]
                broker = broker_settings(parse_properties(read(os.path.join(brokers_dir, f))),
                                         read(os.path.join(brokers_dir, name + ".runtime")), name)
                if broker:
                    break

    required = allowed_urls_required(version)
    client_allowed = java_flag(runtime, ALLOWED_URLS_FLAG)
    out = {"kafka_version": version, "allowed_urls_required": required, "allowed_urls": client_allowed,
           "entries": entries, "broker": broker, "findings": findings}
    print(json.dumps(out, indent=2))
    return 0


def b64url(s):
    return base64.urlsafe_b64decode(s + "=" * (-len(s) % 4))


def decode_jwt(token):
    parts = token.split(".")
    if len(parts) != 3:
        return None
    try:
        return json.loads(b64url(parts[0])), json.loads(b64url(parts[1])), parts
    except (ValueError, UnicodeDecodeError):
        return None


def verify_rs(alg, parts, jwk):
    """PKCS#1 v1.5 signature check of a RS256/384/512 JWT with the n and e of a JWK"""
    hfunc, prefix = DIGEST_INFO[alg]
    n = int.from_bytes(b64url(jwk["n"]), "big")
    e = int.from_bytes(b64url(jwk["e"]), "big")
    k = (n.bit_length() + 7) // 8
    sig = int.from_bytes(b64url(parts[2]), "big")
    em = pow(sig, e, n).to_bytes(k, "big")
    t = prefix + hfunc((parts[0] + "." + parts[1]).encode()).digest()
    return em == b"\x00\x01" + b"\xff" * (k - len(t) - 3) + b"\x00" + t


def url_allowed(url, allowed):
    return url in [u.strip() for u in (allowed or "").split(",") if u.strip()]


def human(seconds):
    seconds = int(seconds)
    if abs(seconds) < 120:
        return f"{seconds}s"
    if abs(seconds) < 7200:
        return f"{seconds // 60}min"
    return f"{seconds // 3600}h"


def check_entry(i, e, p, out_dir, now, broker_now):
    """the checks of one client, from the answer of its token endpoint"""
    items = list(e["findings"])
    if e["kind"] != "client_credentials":
        return items, None
    required = p["allowed_urls_required"]
    if e["token_url"] and not e["token_url"].startswith("file:"):
        if url_allowed(e["token_url"], p["allowed_urls"]):
            items.append({"status": "ok", "check": "allowed URLs",
                          "detail": f"{ALLOWED_URLS_FLAG} of the JVM lists the token endpoint", "fix": ""})
        elif required:
            have = "is not set" if p["allowed_urls"] is None else f"does not list it ('{p['allowed_urls']}')"
            items.append({"status": "fail", "check": "allowed URLs",
                          "detail": f"Kafka clients {p['kafka_version']} allow no URL by default and -D"
                                    f"{ALLOWED_URLS_FLAG} {have}: the login fails before calling the token endpoint "
                                    f"with ConfigException 'The URL cannot be accessed due to restrictions'",
                          "fix": f"add -D{ALLOWED_URLS_FLAG}={e['token_url']} to KAFKA_OPTS of the container"})
        elif required is None and p["allowed_urls"] is None:
            items.append({"status": "info", "check": "allowed URLs",
                          "detail": f"Kafka clients version unknown: from Kafka 4.0 / CP 8.0, -D{ALLOWED_URLS_FLAG} "
                                    f"must list the token endpoint", "fix": ""})
    code = read(os.path.join(out_dir, f"token-{i}.code")).strip()
    if not code:
        return items, None  # the sidecar did not reach the endpoint: its RESULT lines say why
    body_text = read(os.path.join(out_dir, f"token-{i}.json"))
    try:
        body = json.loads(body_text)
    except ValueError:
        body = {}
    if not isinstance(body, dict):
        body = {}
    if code != "200" or "access_token" not in body:
        err = body.get("error", "")
        desc = body.get("error_description", "")
        fix = {"invalid_client": "check clientId / clientSecret against the IdP (and that the client exists in "
                                 "this realm / tenant)",
               "unauthorized_client": "check clientSecret (some IdPs, Keycloak included, answer unauthorized_client "
                                      "to a wrong secret), then that the client_credentials grant is allowed for this "
                                      "client in the IdP (service account)",
               "invalid_scope": "fix sasl.oauthbearer.scope (or the scope JAAS option): a scope the IdP knows "
                                "for this client",
               "invalid_request": "check the token endpoint URL and the scope"}.get(err, "")
        if not fix and code == "404":
            fix = "wrong sasl.oauthbearer.token.endpoint.url (realm, tenant or path)"
        if not fix and code in ("401", "403"):
            fix = "check clientId / clientSecret against the IdP"
        snippet = f"{err}: {desc}".strip(": ") if (err or desc) else re.sub(r"\s+", " ", body_text)[:160]
        items.append({"status": "fail", "check": "token request",
                      "detail": f"HTTP {code} from the token endpoint (client_credentials, client id "
                                f"{e['client_id']}){': ' + snippet if snippet else ''}", "fix": fix})
        return items, None
    token = body["access_token"]
    lifetime = body.get("expires_in")
    items.append({"status": "ok", "check": "token request",
                  "detail": f"HTTP 200, token_type {body.get('token_type', '?')}"
                            f"{', expires_in ' + human(lifetime) if isinstance(lifetime, (int, float)) else ''}",
                  "fix": ""})
    decoded = decode_jwt(token)
    if decoded is None:
        items.append({"status": "fail", "check": "token format",
                      "detail": "the access_token is not a JWT (opaque token): OAuthBearerValidatorCallbackHandler "
                                "of the broker only validates JWTs",
                      "fix": "configure the IdP to issue JWT access tokens for this client"})
        return items, None
    header, claims, parts = decoded
    alg = header.get("alg", "")
    claims_out = {k: claims[k] for k in ("iss", "aud", "sub", "azp", "exp", "iat", "nbf", "scope", "scp")
                  if k in claims}
    claims_out["alg"] = alg
    claims_out["kid"] = header.get("kid", "")
    b = p.get("broker")
    sub_claim = b["sub_claim"] if b else "sub"
    if now and not (b and b["container"] == "target"):
        client_clock(items, claims, now)
    if alg in ("", "none") or alg.startswith("HS"):
        items.append({"status": "fail", "check": "signature algorithm",
                      "detail": f"alg {alg or '(none)'}: the broker validates with the public keys of a JWKS "
                                f"(RS*, ES*, PS*)", "fix": "sign the access tokens with an asymmetric key"})
    if not b:
        items.append({"status": "info", "check": "broker settings",
                      "detail": "no local broker with sasl.oauthbearer.jwks.endpoint.url: the claims are not checked "
                                "against the broker validation settings", "fix": ""})
    else:
        validate_claims(items, header, claims, parts, b, out_dir, broker_now or now)
    principal = claims.get(sub_claim)
    if isinstance(principal, str) and principal:
        claims_out["principal"] = f"User:{principal}"
    elif b:
        items.append({"status": "fail", "check": "principal",
                      "detail": f"no '{sub_claim}' claim in the token (sasl.oauthbearer.sub.claim.name"
                                f"{'' if sub_claim != 'sub' else ', default sub'}): the broker rejects it",
                      "fix": "set sasl.oauthbearer.sub.claim.name on the broker to a claim the IdP puts in the token "
                             f"(the token has: {', '.join(sorted(claims))})"})
    return items, claims_out


def client_clock(items, claims, now, skew=30):
    """the login of the client validates the token too (exp, iat) with its own clock"""
    exp, iat = claims.get("exp"), claims.get("iat")
    if isinstance(exp, (int, float)) and exp + skew <= now:
        items.append({"status": "fail", "check": "clock",
                      "detail": f"the token expired {human(now - exp)} ago on the clock of this container: the "
                                f"login fails with 'Could not validate the access token' (its clock is ahead of the "
                                f"IdP)", "fix": "sync the clocks (NTP); a clock shifted with playground debug clock: "
                                                "--reset"})
    elif isinstance(iat, (int, float)) and iat > now + skew:
        items.append({"status": "fail", "check": "clock",
                      "detail": f"iat is {human(iat - now)} in the future on the clock of this container: the login "
                                f"fails with 'Could not validate the access token' (its clock is behind the IdP)",
                      "fix": "sync the clocks (NTP); a clock shifted with playground debug clock: --reset"})


def faketime_epoch(rc, host_now):
    """epoch of a container that runs with libfaketime (playground debug clock): +2h, -30m, +0, @2026-12-31 23:59:50"""
    import calendar
    import time
    rc = (rc or "").strip()
    m = re.match(r"^([+-])(\d+(?:\.\d+)?)([smhdy]?)$", rc)
    if m:
        mult = {"": 1, "s": 1, "m": 60, "h": 3600, "d": 86400, "y": 365 * 86400}[m.group(3)]
        delta = float(m.group(2)) * mult
        return int(host_now + (delta if m.group(1) == "+" else -delta))
    m = re.match(r"^@(\d{4}-\d{2}-\d{2} \d{2}:\d{2}:\d{2})", rc)
    if m:
        return calendar.timegm(time.strptime(m.group(1), "%Y-%m-%d %H:%M:%S"))
    return int(host_now)


def validate_claims(items, header, claims, parts, b, out_dir, now):
    """what OAuthBearerValidatorCallbackHandler of the broker checks: signature (JWKS), exp / iat / nbf, iss, aud,
    sub claim"""
    alg = header.get("alg", "")
    kid = header.get("kid", "")
    jwks_text = read(os.path.join(out_dir, "jwks.json"))
    try:
        keys = json.loads(jwks_text).get("keys", [])
    except (ValueError, AttributeError):
        keys = None
    if keys is not None:
        match = [k for k in keys if k.get("kid") == kid] if kid else [k for k in keys if k.get("kty") == "RSA"]
        if not match:
            items.append({"status": "fail", "check": "JWKS",
                          "detail": f"kid {kid or '(none)'} of the token is not in the JWKS of the broker "
                                    f"({b['jwks_url']}, kids: {', '.join(k.get('kid', '?') for k in keys) or 'none'}): "
                                    f"the broker cannot verify the signature",
                          "fix": "point sasl.oauthbearer.jwks.endpoint.url of the broker to the JWKS of the IdP that "
                                 "issued the token (same realm / tenant)"})
        elif alg in DIGEST_INFO and match[0].get("n"):
            try:
                good = verify_rs(alg, parts, match[0])
            except (ValueError, KeyError):
                good = False
            if good:
                items.append({"status": "ok", "check": "signature",
                              "detail": f"{alg}, kid {kid}, verified with the JWKS of the broker", "fix": ""})
            else:
                items.append({"status": "fail", "check": "signature",
                              "detail": f"{alg} signature does not verify with key {kid} of the JWKS of the broker",
                              "fix": "the JWKS and the token come from different keys: check the JWKS URL"})
        else:
            items.append({"status": "info", "check": "signature",
                          "detail": f"kid {kid} found in the JWKS of the broker; {alg} signature not verified here",
                          "fix": ""})
    skew = b["clock_skew"]
    if now:
        exp, iat, nbf = claims.get("exp"), claims.get("iat"), claims.get("nbf")
        if isinstance(exp, (int, float)):
            if exp + skew <= now:
                items.append({"status": "fail", "check": "expiry",
                              "detail": f"the token expired {human(now - exp)} ago on the clock of the broker: its "
                                        f"clock is ahead of the IdP",
                              "fix": "sync the clocks (NTP); a clock shifted with playground debug clock: --reset"})
            else:
                items.append({"status": "ok", "check": "expiry",
                              "detail": f"valid for {human(exp - now)} on the clock of the broker", "fix": ""})
        else:
            items.append({"status": "fail", "check": "expiry", "detail": "no exp claim: the broker rejects it",
                          "fix": "configure the IdP to set exp"})
        for name, value in (("iat", iat), ("nbf", nbf)):
            if isinstance(value, (int, float)) and value > now + skew:
                items.append({"status": "fail", "check": "clock",
                              "detail": f"{name} is {human(value - now)} in the future on the clock of the broker "
                                        f"(sasl.oauthbearer.clock.skew.seconds={skew}): its clock is behind the IdP",
                              "fix": "sync the clocks (NTP), or raise sasl.oauthbearer.clock.skew.seconds"})
    if b["expected_issuer"]:
        if claims.get("iss") == b["expected_issuer"]:
            items.append({"status": "ok", "check": "issuer", "detail": f"iss {claims.get('iss')}", "fix": ""})
        else:
            items.append({"status": "fail", "check": "issuer",
                          "detail": f"iss is '{claims.get('iss', '(none)')}', the broker expects "
                                    f"'{b['expected_issuer']}' (sasl.oauthbearer.expected.issuer)",
                          "fix": "align sasl.oauthbearer.expected.issuer with the iss of the tokens (the IdP builds "
                                 "it from the host name the client used for the token endpoint)"})
    if b["expected_audience"]:
        aud = claims.get("aud", [])
        aud = [aud] if isinstance(aud, str) else (aud or [])
        expected = [a.strip() for a in b["expected_audience"].split(",") if a.strip()]
        if any(a in aud for a in expected):
            items.append({"status": "ok", "check": "audience",
                          "detail": f"aud {', '.join(aud)} contains {', '.join(expected)}", "fix": ""})
        else:
            items.append({"status": "fail", "check": "audience",
                          "detail": f"aud is '{', '.join(aud) or '(none)'}', the broker expects one of "
                                    f"'{', '.join(expected)}' (sasl.oauthbearer.expected.audience)",
                          "fix": "add an audience mapper for this client in the IdP, or fix "
                                 "sasl.oauthbearer.expected.audience"})
    sub_claim = b["sub_claim"]
    principal = claims.get(sub_claim)
    if isinstance(principal, str) and principal:
        items.append({"status": "ok", "check": "principal",
                      "detail": f"User:{principal} (claim {sub_claim}): the principal of the ACLs / RBAC bindings",
                      "fix": ""})
    scope_claim = b["scope_claim"]
    if scope_claim in claims:
        items.append({"status": "info", "check": "scope",
                      "detail": f"{scope_claim}: {claims[scope_claim]}", "fix": ""})


def broker_items(p, results):
    """allowed URLs of the broker JVM for its JWKS, plus the sidecar lines about the JWKS"""
    b = p.get("broker")
    items = []
    if not b:
        return items
    if url_allowed(b["jwks_url"], b["allowed_urls"]):
        items.append({"status": "ok", "check": "allowed URLs",
                      "detail": f"{ALLOWED_URLS_FLAG} of the broker JVM lists the JWKS URL", "fix": ""})
    elif p["allowed_urls_required"]:
        have = "is not set" if b["allowed_urls"] is None else f"does not list it ('{b['allowed_urls']}')"
        items.append({"status": "fail", "check": "allowed URLs",
                      "detail": f"-D{ALLOWED_URLS_FLAG} {have} on the broker: with Kafka 4.0 / CP 8.0 it cannot "
                                f"fetch the JWKS ('The URL cannot be accessed due to restrictions') and rejects every token",
                      "fix": f"add -D{ALLOWED_URLS_FLAG}={b['jwks_url']} to KAFKA_OPTS of the broker"})
    items += [r for r in results if r["entry"] == "broker"]
    return items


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
    per_entry, claims = [], []
    for i, e in enumerate(p["entries"]):
        sidecar = [r for r in results if r["entry"] == str(i)]
        items, c = check_entry(i, e, p, args.out_dir, args.now, args.broker_now)
        # what the JVM checks before any request (config, allowed URLs), then the network lines of the sidecar
        # (dns, tcp, tls), then the token
        pre = [x for x in items if x in e["findings"] or x["check"] == "allowed URLs"]
        per_entry.append(pre + sidecar + [x for x in items if x not in pre])
        claims.append(c)
    b_items = broker_items(p, results)
    global_items = [r for r in results if r["entry"] == "global"]
    all_items = [dict(f, entry="config") for f in p["findings"]] + global_items + \
        [dict(r, entry="broker") for r in b_items] + \
        [dict(r, entry=str(i)) for i, its in enumerate(per_entry) for r in its]
    failed = [r for r in all_items if r["status"] == "fail"]
    warned = [r for r in all_items if r["status"] == "warn"]
    if args.json:
        entries = [dict(e, claims=claims[i]) for i, e in enumerate(p["entries"])]
        print(json.dumps({"kafka_version": p["kafka_version"], "broker": p["broker"], "entries": entries,
                          "results": all_items, "failures": len(failed), "warnings": len(warned), "ok": not failed},
                         indent=2))
        return 1 if failed else 0
    b = p.get("broker")
    print(f"🔑 Kafka clients {p['kafka_version'] or '(unknown version)'}, -D{ALLOWED_URLS_FLAG}="
          f"{p['allowed_urls'] if p['allowed_urls'] is not None else '(not set)'}")
    for f in p["findings"]:
        print_item(f)
    for r in global_items:
        print_item(r)
    if b:
        print()
        name = "this container" if b["container"] == "target" else b["container"]
        print(f"🛡️  broker validation ({name}): JWKS {b['jwks_url']}, issuer {b['expected_issuer'] or '(any)'}, "
              f"audience {b['expected_audience'] or '(any)'}, principal claim {b['sub_claim']}")
        for r in b_items:
            print_item(r)
    for i, e in enumerate(p["entries"]):
        print()
        target = e["token_url"] or "(no token endpoint)"
        print(f"👤 client id {e['client_id'] or '(none)'}{' scope ' + e['scope'] if e['scope'] else ''} → {target}"
              f"  ({', '.join(e['scopes'])})")
        for r in per_entry[i]:
            print_item(r)
    print()
    if failed:
        print(f"❌ {len(failed)} check(s) failed, {len(warned)} warning(s): first failure: {failed[0]['check']}: "
              f"{failed[0]['detail']}")
        print("   🎓 JVM side: playground container logs --grep OAuth (the login and the validation errors)")
        return 1
    print(f"✅ OAuth works from this container: every client gets a token the broker accepts "
          f"({len(warned)} warning(s))")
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
    p.add_argument("--secrets-dir", required=True)
    p.add_argument("--token-endpoint-url")
    p.add_argument("--client-id")
    p.add_argument("--client-secret")
    p.add_argument("--scope")
    r = sub.add_parser("render")
    r.add_argument("--plan", required=True)
    r.add_argument("--results", required=True)
    r.add_argument("--out-dir", required=True)
    r.add_argument("--now", type=int)
    r.add_argument("--broker-now", type=int)
    r.add_argument("--json", action="store_true")
    c = sub.add_parser("clock")
    c.add_argument("--faketime", default="")
    c.add_argument("--host-now", type=int, required=True)
    a = ap.parse_args(argv)
    if a.cmd == "clock":
        print(faketime_epoch(a.faketime, a.host_now))
        return 0
    return plan(a) if a.cmd == "plan" else render(a)


if __name__ == "__main__":
    sys.exit(main())
