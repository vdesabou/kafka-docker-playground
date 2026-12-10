"""
Data Sanitizer of the log analyzers: redacts secrets, IPs, hostnames, emails and LDAP DNs.

- cfk-analysis/analyzer_cli.py sanitizes the results of a CFK support bundle (DataSanitizer.sanitize_results).
- playground analyze logs pipes the digest of each file and the records file of tools/log-analyzer/log_report.py
  through the command line below, with one --state file per run, so a value gets the same placeholder (<IP-1>,
  <HOST-2>…) in the text digest, the HTML report and the JSON:

    python3 -I sanitizer.py --state <file> < text > sanitized-text
    python3 -I sanitizer.py --state <file> --summary        # what was redacted, as JSON
    python3 -I sanitizer.py --state <file> --no-count < t   # same placeholders, secrets not counted twice

  Lines starting with @@PG (the markers of the records file: counts, line numbers, timestamps) are kept as they are,
  except the log text of the @@PGCTX@@ (context of a record) and @@PGCFGL@@ (config) lines, sanitized.

- the output of the CI runs (run-tests.sh before the upload to the ci-results branch, see sanitize_ci_log) keeps its
  IPs (docker networks), LDAP DNs (test users of the ldap environments) and hashes, and also loses the values of the CI
  secrets, which GitHub masks in the job logs only, and of the CI variables that identify an account or a resource
  (*ENVIRONMENT, *CLUSTER_NAME, *_ID, *_ARN, *_EMAIL: run-tests.sh masks them in the job logs with ::add-mask::, see
  ci_mask_identifiers):

    python3 -I sanitizer.py --keep ips,ldap-dns,hashes --workflow-secrets .github/workflows/ci.yml < log > sanitized-log

Best effort: always review the output before sharing it outside Confluent. Leaks, over-redaction and the speed on
adversarial lines are tested by test_sanitizer.py (python3 -I tools/report-common/test_sanitizer.py), run by the Tools tests workflow on the pull requests that change it.
"""

import argparse
import json
import os
import re
import sys
from collections import defaultdict
from typing import Dict, Any, Tuple


# Key names whose value is a secret. Keys ending with ref/name/file/path/location/type
# (secretRef, jaas.config.file…) point to a secret but are not one, and are kept, like the settings around a secret
# (credentials.provider, credentials.source, token.auth.enable, *.callback.handler.class, cipher.algorithm,
# token.max.lifetime.ms…).
_SECRET_KEY = (
    r'[\w.-]*(?:password|passwd|pwd|secret|token|api[_.-]?key|apikey|credentials?|'
    r'user\.info|auth\.info|private[_.-]?key|client[_.-]?secret|access[_.-]?key|account[_.-]?key|consumer[_.-]?(?:key|secret)|'
    r'master[_.-]?key|encryption[_.-]?key|signing[_.-]?key|shared[_.-]?key|sas[_.-]?key|'
    # the value a config provider resolved, logged by in-house vault providers (resolvedPropValue:Zx9Qa7Lm3Kp2)
    # (it ends the key: resolvedValueCount=3 is not one)
    r'resolved[_.-]?(?:prop(?:erty)?[_.-]?)?value(?![a-z0-9]))[\w.-]*'
)
# (?<![\w.-]): a key starts at the beginning of a token. Without it, a long run of word characters (a base64 payload of
# 100 KB on one line) was scanned again from each of its characters: quadratic, 10 s for 20,000 characters
# The key may be quoted with an escaped quote (\"password\": \"x\"), the JSON of a JSON log line (fluentd, Kubernetes,
# a log4j JSON layout, a CloudWatch export). Spaces and tabs only around the : or =, never a newline: a key at the end
# of a line ("Failed to refresh token:") must not take the start of the next line as its value.
_SECRET_KV_RE = re.compile(
    r'(?<![\w.-])(\\?["\']|)(' + _SECRET_KEY + r')\1([ \t]*[:=][ \t]*|\t+)'
    # an unquoted value goes on after a , a ; or a & that does not start the next key (password=abc,def;ghi is one
    # value, password=abc, retries=3 stops at the comma, client_secret=abc&scope=read at the &); a tab separates the
    # key of a TSV export from its value; an escaped quoted value (\"my secret\") is a value with its spaces
    r'(\\"(?:[^"\\]|\\[^"])*\\"|"(?:[^"\\]|\\.)*"|\'[^\']*\'|\[hidden\]|'
    r'(?:[^\s,;&}\]\)]|[,;&](?![\s\w.-]*[=:]|\s|$))+)',
    re.IGNORECASE,
)
# the users of a broker-side JAAS PlainLoginModule (user_alice="alice-secret"): their value is the password, on a line
# with a LoginModule only (user_id=42 elsewhere is not a secret)
_JAAS_LINE_RE = re.compile(r'LoginModule[^\n]*')
_JAAS_USER_RE = re.compile(r'(?<![\w.-])(user_[\w.-]+[ \t]*=[ \t]*)(\\?"(?:[^"\\]|\\[^"])*?\\?"|[^\s;"]+)')
# a Kerberos principal with a host: service/host@REALM (the realm in capitals, by convention and in every krb5.conf)
_PRINCIPAL_RE = re.compile(r'(?<![\w.-])([A-Za-z][\w-]*)/((?:[A-Za-z0-9-]+\.)*[A-Za-z0-9-]+)@([A-Z0-9][A-Z0-9-]*(?:\.[A-Z0-9-]+)+)(?![\w.-])')
_SECRET_KEY_KEEP_RE = re.compile(r'(?:ref|refs|name|file|path|location|type|mechanisms?|enabled?|algorithm|provider|source|'
                                 r'class|\.ms|seconds|length|iterations|url|uri|property|region)$', re.IGNORECASE)
# values that are not a secret: unset (null, ""), a boolean, the type of a config key in a validate / config-def output
# ("connection.password": "PASSWORD")
_SECRET_VALUE_KEEP_RE = re.compile(r'(["\']?)(?:|null|none|true|false|\*+|\[hidden\]|PASSWORD|STRING|LIST|BOOLEAN|INT|LONG|'
                                   r'SHORT|DOUBLE|CLASS)\1')

_SIMPLE_RULES = [
    # PEM blocks (keys and certificates)
    (re.compile(r'-----BEGIN [A-Z ]+-----.*?-----END [A-Z ]+-----', re.DOTALL), '<PEM-REDACTED>'),
    # JWT
    (re.compile(r'\beyJ[\w-]{5,}\.[\w-]{5,}\.[\w-]*'), '<JWT-REDACTED>'),
    # HTTP auth headers, on the same line (BASIC at the end of a line is a value, like credentials.provider=BASIC)
    (re.compile(r'\b(Basic|Bearer)[ \t]+[A-Za-z0-9+/=._~-]{8,}', re.IGNORECASE), r'\1 <REDACTED>'),
    # Credentials embedded in URLs: scheme://user:pass@host
    # (the password may hold a @: up to the last @ before the host). The scheme starts at the beginning of a token, not
    # at each \b of a dotted run (a.a.a.… of 50,000 characters took 3 s)
    (re.compile(r'((?<![a-z0-9+.-])[a-z][a-z0-9+.-]*://)[^\s/:@]*:[^\s/]+@', re.IGNORECASE), r'\1<REDACTED>@'),
    # Oracle thin URLs: jdbc:oracle:thin:scott/tiger@//host:1521/ORCL, jdbc:oracle:thin:scott/tiger@host:1521:ORCL
    (re.compile(r'(jdbc:oracle:[a-z0-9]+:)[^/\s@"\']+/[^@\s"\']+@', re.IGNORECASE), r'\1<REDACTED>@'),
    # the signature of an Azure SAS URL or token (…?sv=2022-11-02&ss=b&sig=AbCd%2B…%3D)
    (re.compile(r'([?&;]sig=)[^&\s"\';]+', re.IGNORECASE), r'\1<REDACTED>'),
    # XML elements of a secret: <password>x</password>, <ns:clientSecret>…</ns:clientSecret>
    (re.compile(r'(<(?:[\w.-]+:)?[\w.-]*(?:password|passwd|secret|token|api[_.-]?key|credentials?|private[_.-]?key)[\w.-]*>)'
                r'([^<]+)(</)', re.IGNORECASE), r'\1<REDACTED>\3'),
    # a property of a Hadoop / Hive XML config (<name>fs.s3a.secret.key</name><value>x</value>), an attribute pair
    # (<property name="password" value="x"/>) or a keyed entry (<entry key="password">x</entry>)
    (re.compile(r'(<name>[ \t]*' + _SECRET_KEY + r'[ \t]*</name>\s*<value>)([^<]+)(</value>)', re.IGNORECASE),
     r'\1<REDACTED>\3'),
    (re.compile(r'(\b(?:name|key)=(["\'])' + _SECRET_KEY + r'\2[ \t]+value=(["\']))([^"\']*)(\3)', re.IGNORECASE),
     r'\1<REDACTED>\5'),
    (re.compile(r'(<(?:entry|property)\b[^<>]*\b(?:name|key)=(["\'])' + _SECRET_KEY + r'\2[^<>/]*>)([^<]+)(<)', re.IGNORECASE),
     r'\1<REDACTED>\4'),
    # cookies of an HTTP request or response, and curl -u / --user user:password
    (re.compile(r'\b((?:Set-)?Cookie:)[ \t]*[^\r\n]+', re.IGNORECASE), r'\1 <REDACTED>'),
    (re.compile(r'(\bcurl\b[^\n]*?\s(?:-u|--user)[ \t=]+)[^\s:]+:\S+'), r'\1<REDACTED>'),
    # tokens of known services: Slack, Stripe, GitHub
    (re.compile(r'\bxox[abposr]-[A-Za-z0-9-]{10,}'), '<TOKEN-REDACTED>'),
    (re.compile(r'\b[sr]k_(?:live|test)_[A-Za-z0-9]{16,}'), '<TOKEN-REDACTED>'),
    (re.compile(r'\bgh[pousr]_[A-Za-z0-9]{36,}'), '<TOKEN-REDACTED>'),
    # Cloud keys
    (re.compile(r'\bAKIA[0-9A-Z]{16}\b'), '<AWS-KEY-REDACTED>'),
    (re.compile(r'\bAIza[0-9A-Za-z\-_]{35}\b'), '<GCP-KEY-REDACTED>'),
]
# Long base64 blobs (Secret data, keystores). Dotted / slashed identifiers don't match, nor the phase / sub-phase of a
# CFK KRaftMigrationJob (SETUP/SubPhaseMoveToKRaftControllerEnsureKRaftControllerMigrationModeRemovalComplete), nor a
# path without digit (java.lang.NoClassDefFoundError: org/apache/kafka/common/utils/AppInfoParser)
_BASE64_RE = re.compile(r'(?<![\w/+=.-])(?![A-Za-z-]*/?SubPhase[A-Za-z]+(?![\w/+=.-]))(?=[A-Za-z+/]*[0-9])'
                        r'[A-Za-z0-9+/]{40,}={0,2}(?![\w/+=.-])')
# what the base64 rule matches but is not a secret: a path of lower case or capitalized words
# (/usr/share/java/confluentinc/kafkaconnectjdbc/lib/postgresql42, io/confluent/connect/jdbc/dialect/PostgreSqlDialect2),
# a CamelCase name (MyVeryLongConnectorNameForOrdersTopicV2Production: never two capitals in a row, at most one capital
# in 4 characters, one digit in 8, lower case words of 3 letters on average). A random base64 value of 40 characters or
# more has about 40 % of capitals placed at random: about 1 in a million looks like one
_PATH_SEGMENT_RE = re.compile(r'[a-z][a-z0-9]*|(?:[A-Z][a-z]{2,}[0-9]*)+')
# letters and digits only, a capital always followed by a lower case letter or a digit (no nested quantifier: linear)
_CAMEL_CASE_RE = re.compile(r'[A-Za-z0-9]+')
_TWO_CAPITALS_RE = re.compile(r'[A-Z](?:[A-Z]|$)')


def _not_base64(token: str) -> bool:
    if '/' in token and not _HEX_RE.fullmatch(token.replace('/', '')):
        return all(_PATH_SEGMENT_RE.fullmatch(x) for x in token.split('/') if x)
    capitals = sum(c.isupper() for c in token)
    digits = sum(c.isdigit() for c in token)
    words = re.findall(r'[a-z]+', token)
    # words of 3 letters or more on average, few digits: random characters have lower case runs of less than 2
    return (capitals >= 2 and capitals * 4 <= len(token) and digits * 8 <= len(token)
            and sum(map(len, words)) >= 3 * len(words) and bool(_CAMEL_CASE_RE.fullmatch(token))
            and not _TWO_CAPITALS_RE.search(token))
_SIMPLE_RULES.append((_BASE64_RE, '<BASE64-REDACTED>'))
# checksums, image digests, container ids, commit ids: kept with --keep hashes (CI logs, whose real secrets are
# redacted by value)
_HEX_RE = re.compile(r'[0-9a-f]{40,}')

# Hostname-looking tokens that are not hostnames
_JAVA_ROOTS = {'java', 'javax', 'jdk', 'sun', 'org', 'io', 'com', 'net', 'scala', 'akka', 'reactor'}
# Java packages whose first label can also start a hostname (oracle.acme.ch): the packages of the Oracle JDBC driver, UCP
# and XStream, named alone as a logger ("log4j.logger.oracle.net.nt=DEBUG", "/admin/loggers/oracle.net.nt"), nt being a TLD
_JAVA_PACKAGE_PREFIXES = ('oracle.jdbc', 'oracle.net', 'oracle.ucp', 'oracle.sql', 'oracle.streams', 'oracle.security',
                          'oracle.i18n', 'oracle.xml', 'oracle.core')
_KEEP_HOST_SUFFIXES = (
    '.svc.cluster.local', '.svc', 'confluent.io', 'confluent.cloud', 'kubernetes.io', 'k8s.io',
    'docker.io', 'docker.com', 'github.com', 'githubusercontent.com', 'apache.org', 'oracle.com',
    'amazonaws.com', 'googleapis.com', 'azure.com', 'microsoft.com', 'gcr.io', 'quay.io', 'redhat.com',
    'cert-manager.io', 'openshift.io', 'example.com',
    # public sites and registries of the docs links, image pulls and banners of the logs
    'ghcr.io', 'icr.io', 'docker.elastic.co', 'shields.io', 'prometheus.io', 'debezium.io', 'mongodb.com', 'mongodb.org',
    'snowflake.com', 'azul.com', 'centos.org', 'solace.com', 'slf4j.org', 'login.salesforce.com', 'test.salesforce.com',
    # the docker / k3d host seen from a container, the playground and the hosts of its kerberos environments
    'host.docker.internal', 'host.k3d.internal', 'kafka-docker-playground.io', 'kerberos-demo.local',
)
# TLDs considered for hostnames: every 2-letter ccTLD plus common generic / internal ones.
# `state.change.logger` or `ssl.keystore.location` are not hostnames.
_GENERIC_TLDS = {
    'com', 'net', 'org', 'io', 'dev', 'cloud', 'local', 'internal', 'corp', 'lan', 'intra',
    'intranet', 'edu', 'gov', 'mil', 'biz', 'info', 'app', 'ai', 'tech', 'online', 'site',
    'priv', 'private', 'home', 'test', 'cluster', 'global', 'group', 'bank', 'insurance',
}


# Last label of a file name, not a TLD: connect-distributed.properties:12 is a file and a line number, log/log.go:53 the Go
# source location of a CFK operator log line
_FILE_EXTENSIONS = {
    'properties', 'java', 'scala', 'kt', 'py', 'go', 'js', 'ts', 'rs', 'rb', 'sh', 'yaml', 'yml', 'json', 'xml', 'log',
    'conf', 'cfg', 'txt', 'jar', 'so', 'cpp',
    'html', 'md', 'sql', 'gz', 'zip', 'tar', 'tgz', 'jks', 'pem', 'crt', 'key', 'p12', 'keytab', 'jaas', 'avsc', 'proto',
}
# 2-letter endings of config keys (retry.backoff.ms, group.id), not ccTLDs unless the name is in a URL or has a port
_CONFIG_KEY_ENDINGS = {'ms', 'id'}
# a config key: key = value, "key": value, key: value (not host:9092)
_CONFIG_KEY_AFTER_RE = re.compile(r'["\']?[ \t]*(?:=|:(?!\d))')
# a name in a URL (https://host), with a port (host:9092) or with its IP (host/10.0.0.1:2888, a java InetSocketAddress,
# the IP being already <IP-1>): a hostname whatever its TLD (.anz, .corp…)
_HOST_AFTER_RE = re.compile(r':\d{2,5}\b|/(?:<IP-|\d{1,3}\.\d)')
# a name that a DNS lookup failed on: a hostname whatever its TLD and what follows it
_HOST_BEFORE_RE = re.compile(r'(?:UnknownHostException|No such host is known|could not resolve host|Name or service not known for)'
                             r'[:\s(]+["\']?$', re.IGNORECASE)


class DataSanitizer:
    """Sanitizes sensitive data from analysis results"""

    def __init__(self, keep=(), known_secrets: Dict[str, str] = None):
        # categories not redacted (KEEP_CATEGORIES)
        self.keep = set(keep)
        # exact values to redact (value -> name), longest first so that a value containing another one goes first
        self.known_secrets = dict(sorted((known_secrets or {}).items(), key=lambda kv: -len(kv[0])))
        self.ip_map = {}
        self.hostname_map = {}
        self.email_map = {}
        self.dn_map = {}
        # Kerberos realms of the principals (kafka/broker-1.acme.corp@ACME.CORP)
        self.realm_map = {}
        self.secrets_redacted = 0
        # domains of the hostnames seen in a URL / with a port (emh-irdc.test.anz -> test.anz): another name in
        # them is a hostname too, whatever its TLD
        self.learned_suffixes = set()
        # defaultdict so new prefixes (e.g. 'ipv6') don't KeyError on first use.
        self.counter = defaultdict(lambda: 1)

        self.patterns = {
            # not a Java version with its build number (OpenJDK 21.0.12.1+1-LTS)
            'ipv4': re.compile(r'(?<![\w.])(?:(?:25[0-5]|2[0-4]\d|1?\d?\d)\.){3}(?:25[0-5]|2[0-4]\d|1?\d?\d)(?![\w.]|\+\d)'),
            'ipv6': re.compile(r'\b(?:[0-9a-fA-F]{1,4}:){7}[0-9a-fA-F]{1,4}\b'),
            # compressed (2001:db8::1, fe80::1%eth0, [fe80::1ff:fe23:4567:890a]): a :: and a digit, never inside a token
            # (a C++ / Rust path like Foo::bar has no digit, a timestamp has no ::)
            'ipv6_compressed': re.compile(r'(?<![\w:.])(?=[0-9a-fA-F:]*\d)(?:[0-9a-fA-F]{1,4}:){1,6}:'
                                          r'(?:[0-9a-fA-F]{1,4}(?::[0-9a-fA-F]{1,4}){0,5})?(?:%[\w.]+)?(?![\w:])'),
            # starts at the beginning of a run of local-part characters only: with \b, a long run without @ (an URL-encoded
            # query of Control Center, 366 KB on one line) was scanned again from each word boundary in it (quadratic, 24 s)
            'email': re.compile(r'(?<![A-Za-z0-9._%+-])[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}\b'),
            'ldap_dn': re.compile(r'\b(?:uid|cn|ou|dc|o)=[^,\s"\']+(?:,\s*(?:uid|cn|ou|dc|o|c|l|st)=[^,\s"\']+)+', re.IGNORECASE),
            'hostname': re.compile(r'(?<![\w.-])(?:[a-zA-Z0-9](?:[a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?\.)+[a-zA-Z]{2,}(?![\w-])'),
        }

    def sanitize_results(self, results: Dict[str, Any]) -> Dict[str, Any]:
        """Sanitize entire analysis results"""
        sanitized = results.copy()
        # the domains of the bundle first, so that the first texts get them too
        self.learn(json.dumps(results, default=str))

        if 'issues' in sanitized:
            sanitized['issues'] = [self.sanitize_issue(issue) for issue in sanitized['issues']]

        if 'metadata' in sanitized:
            sanitized['metadata'] = self.sanitize_dict(sanitized['metadata'])

        if sanitized.get('environment'):
            sanitized['environment'] = self.sanitize_dict(sanitized['environment'])

        if sanitized.get('configuration'):
            sanitized['configuration'] = self.sanitize_dict(sanitized['configuration'])

        if sanitized.get('timeline'):
            sanitized['timeline'] = [self.sanitize_dict(c) for c in sanitized['timeline']]

        if 'coverage' in sanitized:
            coverage = dict(sanitized['coverage'])
            coverage['unparsable_files'] = [self.sanitize_path(p) for p in coverage.get('unparsable_files', [])]
            sanitized['coverage'] = coverage

        sanitized['redaction_summary'] = self.get_redaction_summary()
        return sanitized

    def sanitize_issue(self, issue: Dict[str, Any]) -> Dict[str, Any]:
        """Sanitize a single issue"""
        sanitized = issue.copy()

        for key in ('message', 'context'):
            if key in sanitized:
                sanitized[key] = self.sanitize_text(sanitized[key])

        if 'caused_by' in sanitized:
            sanitized['caused_by'] = [self.sanitize_text(c) for c in sanitized['caused_by']]

        if sanitized.get('affected'):
            sanitized['affected'] = [self.sanitize_text(a) for a in sanitized['affected']]

        if 'file' in sanitized:
            sanitized['file'] = self.sanitize_path(sanitized['file'])

        if sanitized.get('instance'):
            sanitized['instance'] = self.sanitize_path(f"/{sanitized['instance']}/").strip('/')

        return sanitized

    def sanitize_text(self, text: str) -> str:
        """Sanitize sensitive data from text.

        Secrets are redacted first, on the full value (quoted strings included), so a
        later rule can't rewrite the key name and let the value through.
        """
        if not text:
            return text

        if 'hostnames' not in self.keep:
            self.learn(text)
        sanitized = text
        for value, name in self.known_secrets.items():
            n = sanitized.count(value)
            if n:
                sanitized = sanitized.replace(value, f'<REDACTED:{name}>')
                self.secrets_redacted += n
        sanitized = self._redact_secret_values(sanitized)
        for pattern, repl in _SIMPLE_RULES:
            if pattern is _BASE64_RE:
                repl = self._redact_base64
            sanitized, n = pattern.subn(repl, sanitized)
            self.secrets_redacted += n

        if 'emails' not in self.keep:
            sanitized = self._redact_principals(sanitized)
            sanitized = self._redact_with_map(sanitized, self.patterns['email'], self.email_map, 'EMAIL')
        if 'ldap-dns' not in self.keep:
            sanitized = self._redact_with_map(sanitized, self.patterns['ldap_dn'], self.dn_map, 'LDAP-DN')
        if 'ips' not in self.keep:
            sanitized = self._redact_ips(sanitized)
            sanitized = self._redact_with_map(sanitized, self.patterns['ipv6'], self.ip_map, 'IPV6')
            sanitized = self._redact_with_map(sanitized, self.patterns['ipv6_compressed'], self.ip_map, 'IPV6')
        if 'hostnames' not in self.keep:
            sanitized = self._redact_hostnames(sanitized)
        return sanitized

    def sanitize_path(self, path: str) -> str:
        """Sanitize file paths: hostnames / IPs / emails, plus customer-looking cluster folders"""
        if not path:
            return path

        sanitized = re.sub(r'/[a-z]+-(?:prod|production|staging|dev)[^/]*/', '/cluster-prod/', path)
        sanitized = re.sub(r'/[a-z]+-cluster[^/]*/', '/cluster/', sanitized)
        sanitized = self._redact_with_map(sanitized, self.patterns['email'], self.email_map, 'EMAIL')
        sanitized = self._redact_ips(sanitized)
        return sanitized

    def sanitize_dict(self, data: Dict[str, Any]) -> Dict[str, Any]:
        """Recursively sanitize dictionary"""
        sanitized = {}
        for key, value in data.items():
            if isinstance(value, str):
                sanitized[key] = self.sanitize_text(value)
            elif isinstance(value, dict):
                sanitized[key] = self.sanitize_dict(value)
            elif isinstance(value, list):
                sanitized[key] = [
                    self.sanitize_text(v) if isinstance(v, str)
                    else self.sanitize_dict(v) if isinstance(v, dict)
                    else v
                    for v in value
                ]
            else:
                sanitized[key] = value
        return sanitized

    def _redact_base64(self, match) -> str:
        token = match.group(0)
        # a checksum, an image digest or a container id with --keep hashes (containerd://<id>), a path, a CamelCase name
        if ('hashes' in self.keep and _HEX_RE.fullmatch(token.lstrip('/'))) or _not_base64(token):
            self.secrets_redacted -= 1  # counted by subn
            return token
        return '<BASE64-REDACTED>'

    def _redact_secret_values(self, text: str) -> str:
        def replacer(match):
            quote, key, sep, value = match.group(1), match.group(2), match.group(3), match.group(4)
            if _SECRET_KEY_KEEP_RE.search(key) or value.startswith('<') or value.startswith('${'):
                return match.group(0)
            # already masked by the application (password=********, [hidden]), unset, a type name
            if _SECRET_VALUE_KEEP_RE.fullmatch(value):
                return match.group(0)
            # a java source location (com.snowflake.kafka.connector.internal.PrivateKeyTool:46)
            if sep == ':' and value.isdigit():
                return match.group(0)
            self.secrets_redacted += 1
            return f"{quote}{key}{quote}{sep}<REDACTED>"

        def jaas_user(match):
            if match.group(2).lstrip('\\').startswith('"<') or match.group(2).startswith(('<', '${')):
                return match.group(0)
            self.secrets_redacted += 1
            return f"{match.group(1)}<REDACTED>"

        text = _SECRET_KV_RE.sub(replacer, text)
        if 'LoginModule' in text:
            text = _JAAS_LINE_RE.sub(lambda m: _JAAS_USER_RE.sub(jaas_user, m.group(0)), text)
        return text

    def _host_placeholder(self, host: str) -> str:
        key = host.lower()
        if key not in self.hostname_map:
            self.hostname_map[key] = f'<HOST-{self.counter["host"]}>'
            self.counter['host'] += 1
        return self.hostname_map[key]

    def _redact_principals(self, text: str) -> str:
        """a Kerberos principal (kafka/broker-1.acme.corp@ACME.CORP) is not an email: the service kept, the host with the
        placeholder it has everywhere else, the realm with its own (kafka/<HOST-1>@<REALM-1>)"""
        def replacer(match):
            service, host, realm = match.group(1), match.group(2), match.group(3)
            # a name without a dot (localhost) is not redacted by the hostname rule either
            if 'hostnames' not in self.keep and "." in host and not host.lower().endswith(_KEEP_HOST_SUFFIXES):
                host = self._host_placeholder(host)
            if realm not in self.realm_map:
                self.realm_map[realm] = f'<REALM-{self.counter["realm"]}>'
                self.counter['realm'] += 1
            return f"{service}/{host}@{self.realm_map[realm]}"

        return _PRINCIPAL_RE.sub(replacer, text)

    def _redact_with_map(self, text: str, pattern, mapping: Dict, prefix: str) -> str:
        """Redact matches with consistent placeholders"""
        def replacer(match):
            original = match.group(0)
            if original not in mapping:
                mapping[original] = f'<{prefix}-{self.counter[prefix.lower()]}>'
                self.counter[prefix.lower()] += 1
            return mapping[original]

        return pattern.sub(replacer, text)

    def _redact_ips(self, text: str) -> str:
        """Redact IPv4 addresses, but not 4-part versions (7.6.0.1, image:7.6.0.1, v7.6.0.1)"""
        def replacer(match):
            original = match.group(0)
            before = text[max(0, match.start() - 60):match.start()]
            if re.search(r'(?:(?<![a-z])v|version[\s=:"]*|(?<![a-z])(?:jdk|jre|java|openjdk|cp)[\s-]*|[\w.-]+/[\w.-]+:)$', before, re.IGNORECASE):
                return original
            if original not in self.ip_map:
                self.ip_map[original] = f'<IP-{self.counter["ip"]}>'
                self.counter['ip'] += 1
            return self.ip_map[original]

        return self.patterns['ipv4'].sub(replacer, text)

    def _confident_host(self, text: str, match) -> bool:
        """a name in a URL, with a port or with its IP: a hostname whatever its TLD"""
        return (text[max(0, match.start() - 3):match.start()] == '://'
                or _HOST_AFTER_RE.match(text, match.end()) is not None)

    def learn(self, text: str):
        """Domains of the hostnames of the text that are sure to be hostnames (see learned_suffixes)"""
        for match in self.patterns['hostname'].finditer(text):
            labels = match.group(0).lower().split('.')
            if (len(labels) >= 3 and labels[-1] not in _FILE_EXTENSIONS and labels[0] not in _JAVA_ROOTS
                    and not match.group(0).lower().endswith(_KEEP_HOST_SUFFIXES) and self._confident_host(text, match)):
                self.learned_suffixes.add('.'.join(labels[-2:]))

    def _redact_hostnames(self, text: str) -> str:
        """Redact hostnames while keeping Java classes / packages, Kubernetes identifiers and public domains"""
        def is_hostname(match) -> bool:
            host = match.group(0)
            labels = host.split('.')
            tld = labels[-1]
            after = text[match.end():match.end() + 1]
            if host.lower().endswith(_KEEP_HOST_SUFFIXES):
                return False
            if labels[0].lower() in _JAVA_ROOTS:
                return False  # org.apache.kafka…, io.confluent…, java.lang…
            if any(host.lower() == p or host.lower().startswith(p + '.') for p in _JAVA_PACKAGE_PREFIXES):
                return False  # oracle.net.nt, oracle.jdbc.driver
            # already redacted elsewhere (db.acme.corp:5432): the same name is a hostname everywhere, even followed by
            # ". " (end of a sentence) or ": " (UnknownHostException: db.acme.corp: Name or service not known), whatever its case
            if host.lower() in self.hostname_map:
                return True
            if after in ('.', '(', '$', '='):
                return False  # dotted identifier (kafka.server.KafkaServer) or config key (basic.auth.user.info=)
            if tld.lower() in _FILE_EXTENSIONS:
                return False
            if self._confident_host(text, match):
                return True
            if _HOST_BEFORE_RE.search(text, max(0, match.start() - 40), match.start()):
                return True
            if tld.lower() in _CONFIG_KEY_ENDINGS or _CONFIG_KEY_AFTER_RE.match(text, match.end()):
                return False  # retry.backoff.ms = 100, "report.errors.as": "error_string"
            if any(host.lower().endswith('.' + suffix) for suffix in self.learned_suffixes):
                return True
            if any(c.isupper() for c in host):
                return False  # hostnames are lower case in practice, Java classes are not
            if not (len(tld) == 2 or tld.lower() in _GENERIC_TLDS):
                return False
            return True

        def replacer(match):
            hostname = match.group(0)
            if not is_hostname(match):
                return hostname
            # one placeholder per name whatever its case (DB.ACME.CORP and db.acme.corp)
            return self._host_placeholder(hostname)

        return self.patterns['hostname'].sub(replacer, text)

    def get_redaction_summary(self) -> Dict[str, int]:
        """Get summary of what was redacted"""
        return {
            'ip_addresses': len(self.ip_map),
            'hostnames': len(self.hostname_map),
            'emails': len(self.email_map),
            'ldap_dns': len(self.dn_map),
            'secrets': self.secrets_redacted,
        }


def _load_state(sanitizer: DataSanitizer, path: str):
    try:
        with open(path, encoding="utf-8") as f:
            state = json.load(f)
    except (OSError, ValueError):
        return
    sanitizer.ip_map = state.get("ip_map", {})
    sanitizer.hostname_map = state.get("hostname_map", {})
    sanitizer.email_map = state.get("email_map", {})
    sanitizer.dn_map = state.get("dn_map", {})
    sanitizer.realm_map = state.get("realm_map", {})
    sanitizer.secrets_redacted = state.get("secrets_redacted", 0)
    sanitizer.counter.update(state.get("counter", {}))
    sanitizer.learned_suffixes = set(state.get("learned_suffixes", []))


def _save_state(sanitizer: DataSanitizer, path: str):
    with open(path, "w", encoding="utf-8") as f:
        json.dump({"ip_map": sanitizer.ip_map, "hostname_map": sanitizer.hostname_map, "email_map": sanitizer.email_map,
                   "dn_map": sanitizer.dn_map, "realm_map": sanitizer.realm_map, "secrets_redacted": sanitizer.secrets_redacted,
                   "counter": dict(sanitizer.counter), "learned_suffixes": sorted(sanitizer.learned_suffixes)}, f)


# marker lines of a records file whose payload (after the first tab) is log text: the context of a record, the lines of
# a config, the keys of a config that changed between restarts (key=previous<tab>key=new). The other markers (counts,
# line numbers, timestamps) are kept as they are.
PAYLOAD_MARKERS = ("@@PGCTX@@", "@@PGCFGL@@", "@@PGCFGCHG@@")


_PEM_BEGIN_RE = re.compile(r'-----BEGIN [A-Z ]+-----')
_PEM_END_RE = re.compile(r'-----END [A-Z ]+-----')


def redact_pem_lines(lines: list) -> None:
    """a PEM block spread over consecutive lines (a key in the context of a record, one line per marker line), redacted
    line by line in place: the block rule of sanitize_text would make one line of it, and the marker lines would then
    be sanitized one by one, where it no longer matches (the key body stayed). Each line keeps its line number."""
    inside = False
    for i, line in enumerate(lines):
        begin = None if inside else _PEM_BEGIN_RE.search(line)
        if begin:
            end = _PEM_END_RE.search(line, begin.end())
            if end:
                continue  # on one line: the block rule of sanitize_text
            lines[i] = line[:begin.start()] + '<PEM-REDACTED>'
            inside = True
        elif inside:
            end = _PEM_END_RE.search(line)
            # the base64 of the key; a line number prefix (fewer than 8 digits) stays
            lines[i] = (re.sub(r'[A-Za-z0-9+/=]{8,}', '<PEM-REDACTED>', line[:end.start()]) + line[end.end():] if end
                        else re.sub(r'[A-Za-z0-9+/=]{8,}', '<PEM-REDACTED>', line))
            inside = not end


def sanitize_stream(sanitizer: DataSanitizer, text: str) -> str:
    """Sanitizes text, keeping the @@PG marker lines of a records file as they are, except the payload of
    PAYLOAD_MARKERS lines, sanitized like the records (consecutive lines of a marker together, for multi-line secrets)"""
    out, block, payload, payload_marker = [], [], [], None

    def flush_block():
        if block:
            out.append(sanitizer.sanitize_text("\n".join(block)))
            block.clear()

    def flush_payload():
        if payload:
            redact_pem_lines(payload)
            sanitized = sanitizer.sanitize_text("\n".join(payload)).split("\n")
            # a PEM block or a multi-line secret collapsed: line by line, so each line keeps its marker
            if len(sanitized) != len(payload):
                sanitized = [sanitizer.sanitize_text(p) for p in payload]
            out.extend(f"{payload_marker}\t{p}" for p in sanitized)
            payload.clear()

    for line in text.split("\n"):
        marker = line.split("\t", 1)[0] if line.startswith("@@PG") else None
        if marker in PAYLOAD_MARKERS and "\t" in line:
            flush_block()
            if marker != payload_marker:
                flush_payload()
                payload_marker = marker
            payload.append(line.split("\t", 1)[1])
        elif marker:
            flush_block()
            flush_payload()
            out.append(line)
        else:
            flush_payload()
            block.append(line)
    flush_block()
    flush_payload()
    return "\n".join(out)


# what --keep can leave as it is
KEEP_CATEGORIES = ("ips", "hostnames", "emails", "ldap-dns", "hashes")

# env: VAR: ${{ secrets.NAME }} lines of a GitHub workflow
_WORKFLOW_SECRET_RE = re.compile(r'^\s*([A-Za-z_][A-Za-z0-9_]*)\s*:\s*\$\{\{\s*secrets\.', re.MULTILINE)
# env: VAR: ${{ vars.NAME }} lines whose variable identifies an account or a resource (environment and cluster names,
# org / tenant / project / integration ids, role ARNs, account emails), not public either: same rule as ci_mask_identifiers
_WORKFLOW_ID_VAR_RE = re.compile(r'^\s*([A-Za-z0-9_]*(?:ENVIRONMENT|CLUSTER_NAME|_ID|_ARN|_EMAIL))\s*:\s*\$\{\{\s*vars\.',
                                 re.MULTILINE)
# shorter values (true, a region…) would redact unrelated words of the logs
_MIN_SECRET_LENGTH = 6


def workflow_secrets(workflow: str) -> Dict[str, str]:
    """Values of the environment variables that the workflow maps from ${{ secrets.* }}, or from the ${{ vars.* }}
    that identify an account or a resource (value -> variable name): the whole value, the value of each key = value
    line of a multi-line one (AWS credentials file) and the secret strings of a JSON one (private_key of a GCP
    keyfile)"""
    with open(workflow, encoding="utf-8") as f:
        workflow_text = f.read()
    names = sorted(set(_WORKFLOW_SECRET_RE.findall(workflow_text)) | set(_WORKFLOW_ID_VAR_RE.findall(workflow_text)))
    secret_key = re.compile(_SECRET_KEY, re.IGNORECASE)
    secrets = {}
    for name in names:
        value = os.environ.get(name, "")
        parts = [value]
        if "\n" in value.strip():
            parts += [line.split("=", 1)[1].strip() for line in value.splitlines() if "=" in line]
        try:
            parsed = json.loads(value)
        except ValueError:
            parsed = None
        if isinstance(parsed, dict):
            parts += [v for k, v in parsed.items() if isinstance(v, str) and secret_key.fullmatch(k)]
        for part in parts:
            if len(part) >= _MIN_SECRET_LENGTH:
                secrets.setdefault(part, name)
    return secrets


def main() -> int:
    ap = argparse.ArgumentParser(description="Redact secrets, IPs, hostnames, emails and LDAP DNs of the text on stdin")
    ap.add_argument("--state", help="JSON file with the placeholders given so far, read and updated")
    ap.add_argument("--summary", action="store_true", help="print what was redacted (JSON) instead of filtering stdin")
    ap.add_argument("--no-count", action="store_true",
                    help="do not count the secrets of this text (a digest of records sanitized again later)")
    ap.add_argument("--keep", type=lambda v: [c for c in v.split(",") if c], default=[], metavar="CATEGORIES",
                    help=f"comma-separated categories not to redact: {','.join(KEEP_CATEGORIES)} (hashes: hexadecimal "
                         "checksums, digests and ids, otherwise redacted as base64)")
    ap.add_argument("--workflow-secrets", metavar="WORKFLOW",
                    help="also redact the values of the environment variables set from ${{ secrets.* }} in this GitHub workflow, "
                         "and from the ${{ vars.* }} named *ENVIRONMENT, *CLUSTER_NAME, *_ID, *_ARN or *_EMAIL")
    args = ap.parse_args()
    unknown = set(args.keep) - set(KEEP_CATEGORIES)
    if unknown:
        ap.error(f"--keep: unknown categories {','.join(sorted(unknown))}, expected {','.join(KEEP_CATEGORIES)}")
    sanitizer = DataSanitizer(keep=args.keep,
                              known_secrets=workflow_secrets(args.workflow_secrets) if args.workflow_secrets else None)
    if args.state and os.path.exists(args.state):
        _load_state(sanitizer, args.state)
    if args.summary:
        print(json.dumps(sanitizer.get_redaction_summary()))
        return 0
    secrets = sanitizer.secrets_redacted
    sys.stdout.write(sanitize_stream(sanitizer, sys.stdin.read()))
    if args.no_count:
        sanitizer.secrets_redacted = secrets
    if args.state:
        _save_state(sanitizer, args.state)
    return 0


def sanitize_for_sharing(results: Dict[str, Any]) -> Tuple[Dict[str, Any], Dict[str, int]]:
    """
    Convenience function to sanitize results for sharing
    Returns: (sanitized_results, redaction_summary)
    """
    sanitizer = DataSanitizer()
    sanitized = sanitizer.sanitize_results(results)
    summary = sanitizer.get_redaction_summary()
    return sanitized, summary


if __name__ == "__main__":
    sys.exit(main())
