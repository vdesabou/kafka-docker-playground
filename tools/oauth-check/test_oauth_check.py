#!/usr/bin/env python3
"""Tests of oauth_check.py: python3 -I -m unittest discover -s tools/oauth-check"""
import base64
import contextlib
import io
import json
import os
import sys
import tempfile
import unittest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import oauth_check  # noqa: E402

TOKEN_URL = "http://keycloak:8080/realms/kafka/protocol/openid-connect/token"
JWKS_URL = "http://keycloak:8080/realms/kafka/protocol/openid-connect/certs"
ALLOWED = f"/usr/lib/jvm/bin/java -Xmx1g -Dorg.apache.kafka.sasl.oauthbearer.allowed.urls={TOKEN_URL},{JWKS_URL} -cp x"

WORKER = f"""bootstrap.servers=broker:9092
sasl.mechanism=OAUTHBEARER
security.protocol=SASL_PLAINTEXT
sasl.login.callback.handler.class=org.apache.kafka.common.security.oauthbearer.OAuthBearerLoginCallbackHandler
sasl.oauthbearer.token.endpoint.url={TOKEN_URL}
sasl.jaas.config=org.apache.kafka.common.security.oauthbearer.OAuthBearerLoginModule required clientId="connect" clientSecret="connect-secret";
producer.sasl.mechanism=OAUTHBEARER
producer.sasl.login.callback.handler.class=org.apache.kafka.common.security.oauthbearer.OAuthBearerLoginCallbackHandler
producer.sasl.oauthbearer.token.endpoint.url={TOKEN_URL}
producer.sasl.jaas.config=org.apache.kafka.common.security.oauthbearer.OAuthBearerLoginModule required clientId="connect" clientSecret="connect-secret";
"""

BROKER = f"""advertised.listeners=BROKER://broker:9092
sasl.oauthbearer.jwks.endpoint.url={JWKS_URL}
sasl.oauthbearer.expected.issuer=http://keycloak:8080/realms/kafka
sasl.oauthbearer.expected.audience=kafka
sasl.oauthbearer.sub.claim.name=azp
"""

# a 640-bit RSA key (test only): n = p * q, d = e^-1 mod lcm
P = 0x90f1bc81448aaa9e66b2bc5b50c187fcce177b4e0837b8a3d261a7ab3aa2e4f90e51f30dc6a7ee39
Q = 0x93364f7e83efa9f3a1c7cc8a04351b64893ad23298c3e3ca7ff4cec6e7b7b4c6d6312a801c612ec3
N = P * Q
E = 65537
D = pow(E, -1, (P - 1) * (Q - 1))


def b64(data):
    return base64.urlsafe_b64encode(data).rstrip(b"=").decode()


def make_token(claims, kid="k1", alg="RS256", n=N, d=D):
    header = b64(json.dumps({"alg": alg, "kid": kid, "typ": "JWT"}).encode())
    payload = b64(json.dumps(claims).encode())
    hfunc, prefix = oauth_check.DIGEST_INFO["RS256"]
    t = prefix + hfunc(f"{header}.{payload}".encode()).digest()
    k = (n.bit_length() + 7) // 8
    em = b"\x00\x01" + b"\xff" * (k - len(t) - 3) + b"\x00" + t
    sig = pow(int.from_bytes(em, "big"), d, n).to_bytes(k, "big")
    return f"{header}.{payload}.{b64(sig)}"


def jwks(n=N, kid="k1"):
    return {"keys": [{"kid": kid, "kty": "RSA", "alg": "RS256", "e": b64(E.to_bytes(3, "big")),
                      "n": b64(n.to_bytes((n.bit_length() + 7) // 8, "big"))}]}


class Case(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.d = os.path.join(self.tmp.name, "target")
        os.makedirs(os.path.join(self.d, "brokers"))
        self.out = os.path.join(self.tmp.name, "out")
        os.makedirs(self.out)
        self.secrets = os.path.join(self.tmp.name, "oc")

    def tearDown(self):
        self.tmp.cleanup()

    def write(self, rel, text):
        with open(os.path.join(self.d, rel), "w") as fh:
            fh.write(text)

    def setup_files(self, worker=WORKER, runtime=ALLOWED, version="8.1.0-ccs", broker=BROKER, broker_runtime=ALLOWED):
        self.write("properties", worker)
        self.write("runtime", runtime)
        self.write("kafka_version", version)
        if broker:
            self.write("brokers/broker.properties", broker)
            self.write("brokers/broker.runtime", broker_runtime)

    def plan(self, *extra):
        buf = io.StringIO()
        with contextlib.redirect_stdout(buf):
            oauth_check.main(["plan", "--dir", self.d, "--secrets-dir", self.secrets, *extra])
        path = os.path.join(self.tmp.name, "plan.json")
        with open(path, "w") as fh:
            fh.write(buf.getvalue())
        return json.loads(buf.getvalue()), path

    def render(self, plan_path, results="", now=1_000_000, as_json=True):
        rpath = os.path.join(self.tmp.name, "results.txt")
        with open(rpath, "w") as fh:
            fh.write(results)
        buf = io.StringIO()
        args = ["render", "--plan", plan_path, "--results", rpath, "--out-dir", self.out, "--now", str(now)]
        if as_json:
            args.append("--json")
        with contextlib.redirect_stdout(buf):
            ret = oauth_check.main(args)
        return ret, (json.loads(buf.getvalue()) if as_json else buf.getvalue())

    def answer(self, index, code, body):
        with open(os.path.join(self.out, f"token-{index}.code"), "w") as fh:
            fh.write(str(code))
        with open(os.path.join(self.out, f"token-{index}.json"), "w") as fh:
            fh.write(json.dumps(body) if isinstance(body, dict) else body)

    def good_claims(self, **over):
        c = {"iss": "http://keycloak:8080/realms/kafka", "aud": ["kafka", "account"], "azp": "connect",
             "exp": 1_000_300, "iat": 1_000_000, "scope": "profile email"}
        c.update(over)
        return c

    def checks(self, out, status):
        return [r["check"] for r in out["results"] if r["status"] == status]


class TestPlan(Case):
    def test_groups_scopes_and_hides_secret(self):
        self.setup_files()
        p, _ = self.plan()
        self.assertEqual(len(p["entries"]), 1)
        e = p["entries"][0]
        self.assertEqual(e["scopes"], ["top level", "producer"])
        self.assertEqual(e["client_id"], "connect")
        self.assertTrue(p["allowed_urls_required"])
        self.assertNotIn("connect-secret", json.dumps(p))
        with open(os.path.join(self.secrets, "secret-0")) as fh:
            self.assertEqual(fh.read(), "connect-secret")
        self.assertEqual(p["broker"]["sub_claim"], "azp")

    def test_missing_handler_and_unsecured(self):
        worker = WORKER.replace("sasl.login.callback.handler.class=org.apache.kafka.common.security.oauthbearer."
                                "OAuthBearerLoginCallbackHandler\n", "", 1)
        worker += ('consumer.sasl.jaas.config=org.apache.kafka.common.security.oauthbearer.OAuthBearerLoginModule '
                   'required unsecuredLoginStringClaim_sub="thePrincipal";\n')
        self.setup_files(worker=worker)
        p, _ = self.plan()
        kinds = {tuple(e["scopes"]): e["kind"] for e in p["entries"]}
        self.assertEqual(kinds[("consumer",)], "unsecured")
        top = [e for e in p["entries"] if "top level" in e["scopes"]][0]
        self.assertIn("login callback handler", [f["check"] for f in top["findings"]])

    def test_config_provider_secret(self):
        self.setup_files(worker=WORKER.replace('clientSecret="connect-secret"',
                                               'clientSecret="${file:/secrets/oauth.properties:secret}"'))
        p, _ = self.plan()
        self.assertIn("client secret", [f["check"] for e in p["entries"] for f in e["findings"]])
        self.assertTrue(any(not e["has_secret"] for e in p["entries"]))
        p, _ = self.plan("--client-secret", "s3cr3t")
        self.assertTrue(all(e["has_secret"] for e in p["entries"]))

    def test_not_an_oauth_client(self):
        self.setup_files(worker="sasl.mechanism=PLAIN\nsasl.jaas.config=org.apache.kafka.common.security.plain."
                                "PlainLoginModule required username=\"a\" password=\"b\";\n")
        p, path = self.plan()
        self.assertEqual(p["entries"], [])
        ret, out = self.render(path)
        self.assertEqual(ret, 1)
        self.assertIn("JAAS", self.checks(out, "fail"))

    def test_allowed_urls_version_gate(self):
        self.assertTrue(oauth_check.allowed_urls_required("8.1.0-ccs"))
        self.assertTrue(oauth_check.allowed_urls_required("4.1.0"))
        self.assertFalse(oauth_check.allowed_urls_required("7.9.1-ccs"))
        self.assertFalse(oauth_check.allowed_urls_required("3.9.1"))
        self.assertIsNone(oauth_check.allowed_urls_required(""))


class TestRender(Case):
    def test_all_good(self):
        self.setup_files()
        _, path = self.plan()
        self.answer(0, 200, {"access_token": make_token(self.good_claims()), "token_type": "Bearer",
                             "expires_in": 300})
        with open(os.path.join(self.out, "jwks.json"), "w") as fh:
            json.dump(jwks(), fh)
        ret, out = self.render(path)
        self.assertEqual(self.checks(out, "fail"), [])
        self.assertEqual(ret, 0)
        self.assertIn("signature", self.checks(out, "ok"))
        self.assertEqual(out["entries"][0]["claims"]["principal"], "User:connect")
        self.assertNotIn("access_token", json.dumps(out))
        ret, text = self.render(path, as_json=False)
        self.assertIn("OAuth works from this container", text)

    def test_wrong_claims(self):
        self.setup_files()
        _, path = self.plan()
        claims = self.good_claims(iss="http://localhost:8080/realms/kafka", aud="account", exp=999_000)
        del claims["azp"]
        self.answer(0, 200, {"access_token": make_token(claims), "token_type": "Bearer"})
        with open(os.path.join(self.out, "jwks.json"), "w") as fh:
            json.dump(jwks(kid="other"), fh)
        ret, out = self.render(path)
        self.assertEqual(ret, 1)
        fails = self.checks(out, "fail")
        for check in ("issuer", "audience", "expiry", "principal", "JWKS"):
            self.assertIn(check, fails)

    def test_bad_signature(self):
        self.setup_files()
        _, path = self.plan()
        self.answer(0, 200, {"access_token": make_token(self.good_claims()), "token_type": "Bearer"})
        other = jwks(n=N + 2)
        with open(os.path.join(self.out, "jwks.json"), "w") as fh:
            json.dump(other, fh)
        ret, out = self.render(path)
        self.assertIn("signature", self.checks(out, "fail"))

    def test_iat_in_future(self):
        self.setup_files()
        _, path = self.plan()
        self.answer(0, 200, {"access_token": make_token(self.good_claims(iat=1_000_200, exp=1_000_500)),
                             "token_type": "Bearer"})
        ret, out = self.render(path)
        self.assertIn("clock", self.checks(out, "fail"))

    def test_idp_errors(self):
        self.setup_files()
        _, path = self.plan()
        self.answer(0, 401, {"error": "invalid_client", "error_description": "Invalid client or Invalid client "
                                                                             "credentials"})
        ret, out = self.render(path)
        self.assertEqual(ret, 1)
        r = [x for x in out["results"] if x["check"] == "token request"][0]
        self.assertIn("invalid_client", r["detail"])
        self.assertIn("clientSecret", r["fix"])
        self.answer(0, 404, "<html>Not Found</html>")
        _, out = self.render(path)
        r = [x for x in out["results"] if x["check"] == "token request"][0]
        self.assertIn("realm", r["fix"])

    def test_opaque_token_and_hs256(self):
        self.setup_files()
        _, path = self.plan()
        self.answer(0, 200, {"access_token": "opaque-abc", "token_type": "Bearer"})
        _, out = self.render(path)
        self.assertIn("token format", self.checks(out, "fail"))
        self.answer(0, 200, {"access_token": make_token(self.good_claims(), alg="HS256"), "token_type": "Bearer"})
        _, out = self.render(path)
        self.assertIn("signature algorithm", self.checks(out, "fail"))

    def test_allowed_urls_missing(self):
        self.setup_files(runtime="java -cp x", broker_runtime="java -cp y")
        _, path = self.plan()
        ret, out = self.render(path)
        fails = [r for r in out["results"] if r["check"] == "allowed URLs" and r["status"] == "fail"]
        self.assertEqual(sorted(r["entry"] for r in fails), ["0", "broker"])
        # CP 7: everything allowed by default
        self.setup_files(version="7.9.1-ccs", runtime="java -cp x", broker_runtime="java -cp y")
        _, path = self.plan()
        _, out = self.render(path)
        self.assertNotIn("allowed URLs", self.checks(out, "fail"))

    def test_allowed_urls_from_env_of_a_stopped_container(self):
        # no java command line (container restarting): KAFKA_OPTS counts, SCHEMA_REGISTRY_OPTS does not
        self.setup_files(runtime=f"KAFKA_OPTS=-Dfoo=bar\nSCHEMA_REGISTRY_OPTS={ALLOWED.split(' ')[2]}\n")
        _, path = self.plan()
        _, out = self.render(path)
        self.assertIn("0", [r["entry"] for r in out["results"] if r["check"] == "allowed URLs" and r["status"] == "fail"])
        self.setup_files(runtime=f"KAFKA_OPTS={ALLOWED.split(' ')[2]}\n")
        _, path = self.plan()
        _, out = self.render(path)
        self.assertNotIn("allowed URLs", self.checks(out, "fail"))

    def test_client_clock_ahead(self):
        self.setup_files()
        _, path = self.plan()
        self.answer(0, 200, {"access_token": make_token(self.good_claims()), "token_type": "Bearer"})
        ret, out = self.render(path, now=1_000_000 + 7200)
        clock = [r for r in out["results"] if r["check"] == "clock"]
        self.assertTrue(clock and "this container" in clock[0]["detail"])

    def test_faketime_epoch(self):
        self.assertEqual(oauth_check.faketime_epoch("+2h", 1000), 8200)
        self.assertEqual(oauth_check.faketime_epoch("-30m", 3600), 1800)
        self.assertEqual(oauth_check.faketime_epoch("+0", 5), 5)
        self.assertEqual(oauth_check.faketime_epoch("@1970-01-02 00:00:00", 5), 86400)
        self.assertEqual(oauth_check.faketime_epoch("garbage", 5), 5)

    def test_sidecar_lines_and_no_broker(self):
        self.setup_files(broker=None)
        _, path = self.plan()
        ret, out = self.render(path, results="RESULT|0|fail|DNS|keycloak (token endpoint) does not resolve|fix it\n")
        self.assertEqual(ret, 1)
        self.assertEqual(self.checks(out, "fail"), ["DNS"])


if __name__ == "__main__":
    unittest.main()
