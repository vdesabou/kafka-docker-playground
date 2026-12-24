"""
Known causes of log records, shared by the log analyzers of the playground:

- tools/log-analyzer/log_report.py (playground analyze logs, container logs --errors --html, get-ci-result --logs,
  connector diagnose, and tools/dlq-tool through its HINTS): the entries with a title are its "known causes",
  shown with their advice. Entries sharing a title are one known cause.
- cfk-analysis/analyzer.py (playground analyze logs on a CFK support bundle): every entry is a pattern of its
  classification, the category picks the remediation steps of cfk-analysis/recommendations.py.

Patterns are matched case-insensitively. In declaration order: the CFK analyzer keeps the first entry that matches a
record, so a specific cause comes before a generic one (`No space left on device` is a storage issue, not an
IOException). Unbounded `.*` are written `.{0,N}`: millions of records go through them.

`hint: False` marks a catch-all (any ConnectException, any Kafka exception): it sorts a record into a category for
the CFK report, but explains nothing, so the log report does not take it as a known cause (its root causes keep
the record).
"""

import json
import os
import re
import sys

KILLED_TASK_PATTERN = r"Task threw an uncaught and unrecoverable exception|Task is being killed and will not recover"
# the log report lists the exception chains of this known cause: hints() rewrites the patterns, so match it by title
KILLED_TASK_TITLE = "🧨 A connector task was killed"

KNOWN_CAUSES = [
    # not "oom_killed": the CFK analyzer shows the name ("Oom Killed"), and a JVM OutOfMemoryError in a log is not a
    # container OOMKilled by Kubernetes (its own k8s pattern, from the pod status and the events)
    {"name": "out_of_memory", "severity": "critical", "category": "Resource Issues",
     "pattern": r"OOMKilled|OutOfMemoryError|Out of memory",
     "title": "💥 OutOfMemoryError",
     "advice": "the JVM ran out of heap (or metaspace / direct memory): raise -Xmx (KAFKA_HEAP_OPTS) or lower the batch "
               "sizes, and look at what fills the heap with playground debug heap-dump + playground analyze heap-dump"},
    # a license key that the component refuses to verify ("Invalid value …LicenseValidator$Failure: Could not verify
    # 'eyJ0eXAiOiJKV1QiLCJhbGciOiJSUzI1NiJ9.…' for configuration confluent.license"): the key is not expired, its
    # signature or its shape was rejected. Before license_error, which keeps the expiries. The log report decodes the
    # key quoted in the record (license_summary of log_report.py) and says which format it is
    {"name": "license_not_verified", "severity": "critical", "category": "License Issues",
     "pattern": r"LicenseValidator\$Failure: Could not verify|error 14 \(missing subject\)",
     "title": "📜 License cannot be verified",
     "advice": "the key is not expired: its signature or its format was rejected. The usual cause since 2026 is the new "
               "Confluent Enterprise license key (Customer-Managed Confluent Platform for Confluent Cloud subscription), "
               "which has no 'sub' (subject) claim, on a Confluent Platform older than the minimum patch of its release "
               "line: 7.6.8, 7.7.6, 7.8.5, 7.9.4, 8.0.2, 8.1.0, 8.2.0, 8.3.0, 8.4.0 (no 7.5.x or older accepts it). Check "
               "the Confluent Platform version of the component, then upgrade it or ask for a key in the previous format. "
               "A '${...}' value instead of a key is a config provider that did not resolve"},
    {"name": "license_error", "severity": "critical", "category": "License Issues",
     "pattern": r"license has expired|license is invalid|LicenseManagerException|license verification failed"
                r"|License manager.{0,40}error"
                # "LicenseValidator$Failure: Expired as of 2026-01-18 for configuration confluent.license" and the other
                # failures; "Could not verify" is the one above
                r"|LicenseValidator\$Failure(?!: Could not verify)",
     "title": "📜 License error",
     "advice": "the Confluent license is expired, invalid or cannot be verified: check confluent.license (worker, "
               "connector, Control Center) and the _confluent-command topic. 'Stored License has expired' with no key "
               "set is the 30-day trial: set a license key, deleting the topic only starts a new trial. See "
               "https://kafka-docker-playground.io/#/deep-dive-licensing"},
    # the license manager of a connector without the license properties of the worker: since CP 8.1 the worker checks a
    # license before starting any connector, and injects its confluent.license / confluent.topic.* into the connector,
    # unless the connector sets one of them itself ("Missing required configuration "confluent.topic.bootstrap.servers"
    # which has no default value"), or it cannot reach the cluster of the license topic ("License topic could not be
    # created", after about 3 minutes: wrong bootstrap servers, no security settings on a secured cluster)
    {"name": "license_topic_unreachable", "severity": "critical", "category": "License Issues",
     "pattern": r"Missing required configuration .{0,2}confluent\.topic\.bootstrap\.servers|License topic could not be created",
     "title": "📜 License topic not configured or not reachable",
     "advice": "the license manager has no confluent.topic.bootstrap.servers, or cannot reach that cluster: a connector "
               "that sets one confluent.license / confluent.topic.* key gets none of the worker, so it must set them all "
               "(bootstrap servers and security), or drop them. See https://kafka-docker-playground.io/#/deep-dive-licensing"},
    # the log cleaner thread of a broker died (or gave up on a partition): before storage_error, its exception can be a
    # KafkaStorageException. Nothing else is logged after it: compacted topics grow until the disk is full
    {"name": "log_cleaner_died", "severity": "high", "category": "Storage Issues",
     "pattern": r"kafka-log-cleaner-thread-\d+\]?:? *Error due to|marked as uncleanable|LogCleaner.{0,80}Unexpected exception",
     "title": "🧽 Log cleaner stopped",
     "advice": "the log cleaner of the broker died or skipped a partition (the exception of the record says why): "
               "compacted topics (__consumer_offsets, connect-offsets, _schemas, changelogs) stop being compacted and "
               "grow until the disk is full. Fix the cause, then restart the broker to restart its cleaner; watch "
               "kafka.log:type=LogCleanerManager,name=time-since-last-run-ms and max-dirty-percent"},
    # Tiered Storage uploads of Confluent Server that fail: logged at INFO only, as retries of the archive task ("retrying
    # ArchiveTask(…) after 3000ms", then TierObjectStoreRetriableException: Failed to upload segment, Caused by: …), the
    # tier_upload_retry signal of the log report. The S3 compatible store without KMS first (MinIO): its message is precise
    {"name": "tier_upload_sse_without_kms", "severity": "high", "category": "Storage Issues",
     "pattern": r"Server side encryption specified but KMS is not configured",
     "title": "☁️ Tiered Storage: server-side encryption refused by the object store",
     "advice": "Confluent Server asks for S3 server-side encryption (confluent.tier.s3.sse.algorithm, AES256 by default) and "
               "the object store has no KMS (MinIO and other S3 compatible stores, 501 NotImplemented): set "
               "confluent.tier.s3.sse.algorithm=none on the brokers. Until then no segment is uploaded and the local disk "
               "keeps growing"},
    {"name": "tier_upload_failed", "severity": "high", "category": "Storage Issues",
     "pattern": r"Failed to upload segment|TierObjectStoreRetriableException",
     "title": "☁️ Tiered Storage uploads failing",
     "advice": "the broker cannot write the segments to the object store and keeps retrying (INFO lines only): check the "
               "bucket (confluent.tier.s3.bucket, it must exist), the credentials, the region (confluent.tier.s3.region), "
               "and for an S3 compatible store confluent.tier.s3.aws.endpoint.override and "
               "confluent.tier.s3.force.path.style.access=true. On a repro, playground storage ls lists what reached the bucket"},
    {"name": "storage_error", "severity": "critical", "category": "Storage Issues",
     "pattern": r"no space left on device|disk.{0,20}full|KafkaStorageException|log director(?:y|ies).{0,60}offline"
                r"|PersistentVolumeClaim.{0,80}pending",
     "title": "💾 Storage failure",
     "advice": "a disk is full or a log directory went offline: free or grow the volume, then restart the broker"},
    # the JVM default truststore (javax.net.ssl.trustStore) has no trusted certificate: a PKCS12 store read without
    # javax.net.ssl.trustStorePassword, an empty or missing file. Before tls_handshake: it is also an SSLException
    {"name": "empty_truststore", "severity": "high", "category": "JVM Truststore Issues",
     "pattern": r"trustAnchors parameter must be non-empty|Keystore was tampered with, or password was incorrect"
                r"|FileNotFoundException: \S*(?:truststore|keystore)\S*",
     "title": "🗝️ Empty or unreadable truststore",
     "advice": "the truststore has no trusted certificate (a PKCS12 store read without its password, a missing or empty "
               "file): set javax.net.ssl.trustStorePassword with javax.net.ssl.trustStore, or fix the path"},
    # an SSLException that only wraps a socket error (an LDAPS or HTTPS connection, already open, that times out, is
    # reset or closed) is not a TLS problem: it goes to ⏱️ / 🔌 like the same error on a plaintext connection
    # a certificate outside its validity period: expired, or not valid yet, which is almost always the clock of the host
    # that validates it (behind: no NTP, a VM restored from a snapshot). Before tls_handshake, which also matches
    {"name": "tls_certificate_validity", "severity": "high", "category": "Certificate/TLS Issues",
     "pattern": r"CertificateNotYetValidException|CertificateExpiredException|certificate (?:is )?not yet valid",
     "title": "🕰️ Certificate outside its validity period",
     "advice": "a certificate of the chain is expired (NotAfter) or not valid yet (NotBefore) for the clock of the host "
               "that logs it: an expired one is renewed; 'not yet valid' is almost always that host's clock behind (no NTP, "
               "a VM restored from a snapshot): compare its date with NotBefore (playground debug clock -c <container> "
               "shows and resets it in a repro, playground tools cert inspect shows the validity)"},
    {"name": "tls_handshake", "severity": "high", "category": "Certificate/TLS Issues",
     "pattern": r"SSLHandshakeException"
                r"|SSLException(?!: (?:Connection (?:reset|timed out|closed|or outbound has closed)|Read timed out"
                r"|Broken pipe|Socket closed))"
                r"|SSL handshake failed|PKIX path|unable to find valid certification path"
                r"|No subject alternative names|certificate verify failed|x509:|tls: bad certificate"
                r"|tls handshake (?:error|failure|timeout)|bad_certificate|certificate_unknown|handshake_failure"
                r"|certificate (?:has )?expired",
     "title": "🔐 TLS handshake failure",
     "advice": "the truststore does not trust the server certificate, the hostname does not match it, or it expired"},
    # an AWS SDK error ("(Service: S3, Status Code: 403, Request ID: …"): the credentials or the IAM permissions of the
    # connector on the cloud service, not a Kafka ACL. Before rbac_error, which skips these 403
    {"name": "cloud_credentials", "severity": "high", "category": "Authentication Issues",
     "pattern": r"SignatureDoesNotMatch|request signature we calculated does not match|InvalidAccessKeyId"
                r"|security token included in the request is (?:invalid|expired)|ExpiredToken"
                r"|\(Service: [\w .-]{1,40}[,;] Status Code: 40[13]\b",
     "title": "☁️ Cloud credentials or permission refused",
     "advice": "the cloud service (AWS S3, Kinesis, Lambda…) refused the request of the connector: a wrong secret key "
               "(SignatureDoesNotMatch), an access key or session token deleted, rotated or expired, a clock skew of "
               "the worker, or an IAM / bucket policy that denies the action (403 AccessDenied): check the credentials "
               "of the connector (aws.access.key.id / aws.secret.access.key, or its credentials provider) and the IAM "
               "policy"},
    # the Hadoop client of a connector (ADLS Gen2 Sink, HDFS 3, HBase) asks the OS for the name of the user of the JVM
    # (UserGroupInformation: JAAS UnixLoginModule, REQUIRED) and the UID has no /etc/passwd entry: the CFK default pod
    # UID 1001 in the cp images. Hadoop 3.4 rethrows it as "Invalid UID, could not determine effective user", older
    # versions as a KerberosAuthException: before the Kerberos entries. HADOOP_USER_NAME is read after that login
    {"name": "unix_user_without_name", "severity": "high", "category": "Authentication Issues",
     "pattern": r"Invalid UID, could not determine effective user|invalid null input: name",
     "title": "👤 Worker user without a name (Hadoop client)",
     "advice": "the Connect worker runs as a UID with no /etc/passwd entry (whoami in the pod: \"cannot find name for "
               "user ID 1001\", the default pod UID of CFK): the Hadoop client of the connector (ADLS Gen2 Sink, HDFS 3 "
               "Source / Sink, HBase Sink) needs a user name. Run the worker as appuser (CFK: spec.podTemplate."
               "podSecurityContext runAsUser: 1000, fsGroup: 1000; docker: user 1000) or add a passwd entry for the UID "
               "in the image. HADOOP_USER_NAME does not help (Hadoop reads it after the OS login has failed)"},
    # the ticket expiry of a Kafka GSSAPI client (KerberosLogin), lines reproduced by other/kerberos-ticket-expiry. The
    # refresh thread fails, but the open connections keep working (connections.max.reauth.ms 0): the break shows at the
    # next reconnect (broker restart, roll, rebalance), as "terminated during authentication". Before kerberos_no_ticket
    {"name": "kerberos_ticket_cache_expired", "severity": "high", "category": "Authentication Issues",
     "pattern": r"Could not renew TGT due to problem running shell command|Ticket expired while renewing credentials"
                # a last ticket (capped by renew-until) that expires in less than the minimum refresh interval: the
                # thread exits with an ERROR that blames the clock
                r"|NextRefresh: .{0,60} is in the past: exiting refresh thread",
     "title": "🎫 Kerberos ticket cache past its renewable lifetime",
     "advice": "the client logs in from a ticket cache (useTicketCache=true in sasl.jaas.config, after a kinit) and "
               "Kafka renews it with kinit -R, which fails once the renew-until time of the ticket has passed: the "
               "refresh thread exits, the open connections keep working until they reconnect (or until "
               "connections.max.reauth.ms on the broker), then every new connection fails. Use a keytab instead "
               "(useKeyTab=true keyTab=… principal=…: Kafka logs in again by itself), or renew the cache outside the "
               "client before renew-until; check the dates with klist (renew until). \"NextRefresh … is in the past: "
               "exiting refresh thread. Check clock sync\" is often the same end of the renewable lifetime (a last "
               "ticket of less than 60 s, sasl.kerberos.min.time.before.relogin), not a clock skew: compare the TGT "
               "expires lines of KerberosLogin with the renew until time first"},
    {"name": "kerberos_keytab_outdated", "severity": "high", "category": "Authentication Issues",
     "pattern": r"LoginException: (?:Checksum failed|Pre-authentication information was invalid)"
                r"|Specified version of key is not available",
     "title": "🎫 Kerberos keytab out of date (key changed on the KDC)",
     "advice": "the keytab of the client no longer matches the key of its principal on the KDC (a ktadd without "
               "-norandkey, a password change in Active Directory): the process keeps working with the ticket it "
               "already has and fails at its next login (Kafka logs in again at about 80 % of the ticket lifetime). "
               "Deploy the new keytab and compare the key version: klist -kte <keytab> on the worker, "
               "kvno <principal> or getprinc <principal> on the KDC"},
    {"name": "kerberos_relogin_failed", "severity": "high", "category": "Authentication Issues",
     "pattern": r"Error when trying to re-Login|No TGT found: will try again"
                r"|Principal could not be determined from Subject",
     "title": "🎫 Kerberos re-login failing",
     "advice": "the Kerberos refresh thread of the Kafka client (KerberosLogin) cannot log in again: the exception "
               "logged with it says why (Checksum failed: keytab out of date, Cannot contact any KDC: network or "
               "krb5.conf, Clock skew too great: time of the host). The client keeps its open connections, but after a "
               "failed re-login it has no principal any more: every new connection fails with \"Principal could not "
               "be determined from Subject\" (a broker restart or roll is enough to stop it). Fix the login, then "
               "restart the client"},
    # "Unable to obtain password from user" (Krb5LoginModule.promptForPass with doNotPrompt=true): the JVM read no key
    # for the principal from the keytab, so it fell back to a password prompt, before any request to the KDC (a KDC
    # error carries a code: Pre-authentication information was invalid (24), Client not found (6)…). The usual cause is
    # a keytab the process user cannot open (the file, or a parent directory such as a home directory), which a kinit
    # run as root does not show. Before kerberos_no_ticket
    {"name": "kerberos_keytab_no_key", "severity": "high", "category": "Authentication Issues",
     "pattern": r"Unable to obtain password from user",
     "title": "🎫 Keytab gives no key for the principal",
     "advice": "the JVM found no key for the principal in the keytab it opened, so it fell back to asking for a password "
               "(\"Unable to obtain password from user\"): the KDC was not contacted. The keytab cannot be read by the "
               "user that runs the process (the file, or a parent directory such as a home directory: a kinit or klist "
               "run as root does not show it), the path is wrong (connect.hdfs.keytab, keyTab= of sasl.jaas.config), "
               "the principal is not in it (realm included, case-sensitive), or its encryption types are not permitted "
               "by krb5.conf. Check as the user of the process: sudo -u <user> klist -kte <keytab>, namei -l <keytab>"},
    # a Kerberos client without a valid ticket (a connector writing to HDFS / Hive, a SASL GSSAPI client): its keytab,
    # principal, ticket renewal or krb5.conf, not a wrong password of another system. Before authentication_failed
    {"name": "kerberos_no_ticket", "severity": "high", "category": "Authentication Issues",
     "pattern": r"Failed to find any Kerberos tgt|GSS initiate failed|No valid credentials provided \(Mechanism level"
                r"|Clock skew too great"
                r"|client is being asked for a password, but the Kafka client code does not currently support",
     "title": "🎫 Kerberos ticket not found or not valid",
     "advice": "the client has no valid Kerberos ticket (TGT): the keytab or the principal of the client is wrong or "
               "unreadable (connect.hdfs.keytab / connect.hdfs.principal of an HDFS / Hive connector, sasl.jaas.config "
               "of a GSSAPI client), the ticket expired and was not renewed (a password rotated, renew_lifetime of "
               "krb5.conf), krb5.conf is not found (java.security.krb5.conf) or the clock of the host is off: run kinit "
               "-kt <keytab> <principal> then klist on the worker"},
    # the LDAP server behind the metadata service (MDS, RBAC) does not answer the lookup of a user: metadata-service.log
    # of a broker, "Failed to obtain user DN for alice. (io.confluent.security.auth.provider.ldap.LdapAuthenticateCallbackHandler)"
    # with "javax.naming.ServiceUnavailableException: [LDAP: error code 52 - Unavailable]" ("Proxy operation retry failed"
    # from an LDAP proxy). MDS then answers 401 to the clients that log in as that user, often only part of the time.
    # Not "Failed to obtain user DN" alone: it is also logged when the LDAP server cannot be reached (🔌 Connection failure)
    {"name": "ldap_unavailable", "severity": "high", "category": "MDS/RBAC Issues",
     "pattern": r"\[LDAP: error code 52\b|Proxy operation retry failed",
     "title": "📒 LDAP server behind MDS unavailable",
     "advice": "the metadata service (MDS) could not look the user up in its LDAP server (error 52: the server, or the LDAP "
               "proxy in front of the directory, is unavailable), so it answers 401 to the clients that log in as that "
               "user: the token logins of the Kafka clients (OAuthBearerLoginModule: Failed to authenticate), the REST "
               "logins of Connect, Schema Registry and REST Proxy. When only some lookups fail, the 401s look random. "
               "Compare ldap.java.naming.provider.url on every MDS host (one host on another LDAP server behaves "
               "differently), run ldapsearch against that server several times from a broker host (each attempt should "
               "return 0 Success), and send the result with the start time to the LDAP / Active Directory team. After "
               "the fix, restart a broker whose MDS still answers 401 while ldapsearch succeeds"},
    # the LDAP server refused a bind: "[LDAP: error code 49 - 80090308: LdapErr: DSID-0C09044E, comment: AcceptSecurityContext
    # error, data 775, v4563]" (Active Directory gives the reason in "data <code>"). The bind account of the broker
    # (ldap.java.naming.security.principal) or the user being authenticated
    {"name": "ldap_invalid_credentials", "severity": "high", "category": "MDS/RBAC Issues",
     "pattern": r"\[LDAP: error code 49\b",
     "title": "📒 LDAP refused the credentials (error 49)",
     "advice": "the LDAP server refused a bind: either the account the broker binds with "
               "(ldap.java.naming.security.principal / ldap.java.naming.security.credentials of the MDS config), which "
               "breaks every login, or the user being authenticated. Active Directory says why after 'data': 52e wrong "
               "password, 525 user not found, 530 / 531 logon hours or workstation not allowed, 532 password expired, 533 "
               "account disabled, 701 account expired, 773 password must be reset, 775 account locked out (often by a "
               "client still sending an old password: find it before unlocking)"},
    {"name": "authentication_failed", "severity": "high", "category": "Authentication Issues",
     "pattern": r"SaslAuthenticationException|AuthenticationException|authentication failed"
                r"|failed authentication(?![^\n]{0,300}Client SASL mechanism '[^']+' not enabled)"
                r"|invalid credentials|ORA-01017|Access denied for user|Login failed for user|\b401 unauthorized\b"
                r"|\bunauthorized\b|http (?:status|code|error)[ :=]*401|Status code\s*:?\s*401",
     "title": "🔑 Authentication failure",
     "advice": "check the credentials (user, password, API key, keytab) of the client or of the external system"},
    # an OAUTHBEARER login that cannot get its token (the callback handler of the client fails: the token endpoint, the
    # metadata server or the credentials) or a token the broker cannot validate (JWKS keys, issuer, audience, expiry)
    {"name": "oauth_token", "severity": "high", "category": "Authentication Issues",
     "pattern": r"(?:Login|Sasl)Exception: An internal error occurred while retrieving token from callback handler"
                r"|InvalidJwtException|UnresolvableKeyException: Unable to find a suitable verification key"
                # the token endpoint refused the client credentials (OAuthBearerLoginCallbackHandler, client_credentials):
                # "The response code 401 and error response {"unauthorized_client" - "Invalid client or Invalid client
                # credentials"} was encountered reading the token endpoint response"
                r"|was encountered reading the token endpoint response",
     "title": "🎟️ OAuth token cannot be obtained or validated",
     "advice": "SASL/OAUTHBEARER: either the client cannot get its token (its callback handler fails: the token endpoint "
               "or the metadata server is unreachable, or the client id / secret / user is wrong: look at the error just "
               "before), or the broker cannot validate it (InvalidJwtException, no verification key: the JWKS endpoint "
               "of the broker, the expected issuer and audience, a key rotated at the identity provider)"},
    {"name": "mds_error", "severity": "high", "category": "MDS/RBAC Issues",
     "pattern": r"MDS.{0,40}failed|metadata service.{0,40}error|TokenBasedSecurityStore.{0,80}Exception|RBAC.{0,40}token"
                r"|MdsException"
                # the MDS client of the token login (TokenUserLoginCallbackHandler, metadataServerUrls): its exceptions,
                # "Unexpected exception sending HTTP Request (io.confluent.security.auth.client.rest.RestClient)", and the
                # refresh of the MDS URLs
                r"|security\.auth\.client\.rest\.exceptions\.RestClientException|\(io\.confluent\.security\.auth\.client\.rest\.\w+(?::\d+)?\)"
                r"|Error while refreshing active metadata server urls|Failed to fetch MDS URLs",
     "title": "🪪 MDS / RBAC token error",
     "advice": "the client cannot get or validate its token from the metadata service (MDS): check its URL, the "
               "token keypair and the credentials of the principal. A principal that still gets new tokens between the "
               "401s (Expiring credential valid from …) has valid credentials. Each MDS request goes to one URL of the "
               "list picked at random, and a 401 is not retried on another one, so the 401s come from the LDAP server "
               "behind MDS failing part of its lookups ([LDAP: error code 52], Failed to obtain user DN in "
               "metadata-service.log) or from one MDS host configured differently (ldap.java.naming.provider.url). Test "
               "each host: curl -u <user> http://<mds host>:8090/security/1.0/authenticate, a few times each"},
    # a transactional producer refused on its transactional id: an exactly-once Connect source task (KIP-618, its
    # transactional.id is <worker group.id>-<connector>-<task>), Kafka Streams exactly_once_v2, a transactional client.
    # Before rbac_error, which also matches
    {"name": "transactional_id_authorization", "severity": "high", "category": "RBAC Issues",
     "pattern": r"TransactionalIdAuthorizationException|Transactional Id authorization failed",
     "title": "🧾 Transactional id not authorized",
     "advice": "a transactional producer needs WRITE and DESCRIBE on its TransactionalId (an ACL, or DeveloperWrite on "
               "TransactionalId with RBAC), on top of WRITE on its topics. An exactly-once Connect source task "
               "(exactly.once.source.support=enabled) uses <worker group.id>-<connector>-<task>, Kafka Streams "
               "exactly_once_v2 <application.id>-<process id>-<thread>: a PREFIXED ACL covers them all"},
    # Schema Registry refusing the user of a serializer / converter (RBAC role bindings or ACLs on subjects). Its message
    # often does not name the subject ("User is denied operation on this server."). Before rbac_error, which also matches
    {"name": "schema_registry_authorization", "severity": "high", "category": "RBAC Issues",
     "pattern": r"User is denied operation on this server|User is denied operation .{0,80} on (?:Subject|subject)"
                r"|(?:RestClientException|Schema Registry).{0,200}error code:? ?40301",
     "title": "🔰 Schema Registry refused the client",
     "advice": "the Schema Registry user of the client (basic.auth.user.info of the serializer or the converter, or its "
               "token) has no permission on the subject: DeveloperRead to read schemas (a consumer, the converter of a "
               "sink), DeveloperWrite or ResourceOwner to register them (a producer, a source) on Subject:<topic>-value "
               "(the subject of its naming strategy). 'denied operation on this server' does not name it: it is the "
               "subject of the topic the client reads or writes"},
    {"name": "rbac_error", "severity": "high", "category": "RBAC Issues",
     "pattern": r"forbidden: User .{0,80} cannot|is forbidden|(?:Topic|Group|Cluster|TransactionalId)?AuthorizationException"
                r"|not authorized to access|\b403 forbidden\b|http (?:status|code|error)[ :=]*403"
                r"|(?<![,;] )Status code\s*:?\s*403"
                r"|(?:Topic|Group|Cluster|Transactional Id) authorization failed"
                r"|error code:? ?40301|User is denied operation .{0,80} on (?:Subject|subject)",
     "title": "🚫 Authorization failure",
     "advice": "an ACL or an RBAC role binding is missing for the principal of the client"},
    # 🚀 a broker, controller or ZooKeeper node that does not start: the mistakes of a cluster configured by hand (a
    # copied properties file, a data folder reused, nodes formatted one by one). Before kraft_error, zookeeper_error and
    # timeout: the CFK analyzer keeps the first entry that matches, and these say which setting to fix
    {"name": "port_in_use", "severity": "critical", "category": "Network Issues",
     "pattern": r"Socket server failed to bind to|Failed to bind to /?[\w.:\[\]-]{0,80}:\d+"
                r"|BindException: Address already in use|Exception while listening to address",
     "title": "🚪 Port already in use",
     "advice": "the process cannot listen on its port: another process has it (another broker, controller or ZooKeeper "
               "node on the same host, a container publishing the same host port). The address of the record names it: "
               "a Kafka listener (listeners: one port per node on a host, with advertised.listeners matching), 8090 the "
               "embedded REST server of Confluent Server on every broker (confluent.http.server.listeners: one port per "
               "broker on a host), 2181 the clientPort of ZooKeeper, 2888 / 3888 its peer and election ports (server.N "
               "lines: one pair per node on a host). lsof -nP -iTCP:<port> -sTCP:LISTEN shows who has it"},
    {"name": "node_id_mismatch", "severity": "critical", "category": "Storage Issues",
     "pattern": r"Stored node id -?\d+ doesn'?t match previous node id",
     "title": "🪪 Data folder of another node (node.id / broker.id mismatch)",
     "advice": "the meta.properties of log.dirs records another node id than node.id / broker.id: two nodes share a data "
               "folder (a copied log.dirs, the same volume mounted twice), or the id of the node was changed. Give each "
               "node its own log.dirs; never copy a data folder from one node to another. A node id changed on purpose "
               "makes it a new node: its data folder must be emptied (and formatted again in KRaft)"},
    {"name": "cluster_id_mismatch", "severity": "critical", "category": "KRaft Issues",
     "pattern": r"INCONSISTENT_CLUSTER_ID|InconsistentClusterIdException|Invalid cluster\.id in"
                r"|doesn'?t match stored clusterId",
     "title": "🆔 Cluster id mismatch",
     "advice": "the nodes do not agree on the cluster id. KRaft: they were formatted with different ids (kafka-storage "
               "random-uuid run once per node, a CLUSTER_ID that differs between nodes): the controllers reject them with "
               "INCONSISTENT_CLUSTER_ID. ZooKeeper: ZooKeeper was rebuilt or wiped while the brokers kept their data, so "
               "/cluster/id no longer matches the cluster.id of their meta.properties. Compare cluster.id in the "
               "meta.properties of every node. On a test cluster, wipe and format every node with one id; in production "
               "do not wipe data: point the nodes back at the right quorum or ZooKeeper"},
    {"name": "duplicate_node_id", "severity": "critical", "category": "Kafka Issues",
     "pattern": r"DUPLICATE_BROKER_REGISTRATION|DuplicateBrokerRegistrationException"
                r"|Error while creating ephemeral at /brokers/ids/\d+, node already exists",
     "title": "👯 Two brokers with the same node.id / broker.id",
     "advice": "the controller (KRaft: DUPLICATE_BROKER_REGISTRATION, logged at INFO and retried until "
               "initial.broker.registration.timeout.ms, 60 s) or ZooKeeper (/brokers/ids/<id> already exists) has a live "
               "broker with this id. Make node.id / broker.id unique; a node that already wrote the wrong id in its "
               "meta.properties needs its data folder re-created. ZooKeeper mode only: a broker restarted at once can "
               "hit it until the session of its previous run expires (zookeeper.session.timeout.ms)"},
    {"name": "broker_registration_failed", "severity": "critical", "category": "KRaft Issues",
     "pattern": r"Shutting down because we were unable to register with the controller quorum"
                r"|Unable to register broker -?\d+ because the controller returned error",
     "title": "📝 Broker could not register with the KRaft controllers",
     "advice": "the broker gave up after initial.broker.registration.timeout.ms (60 s). The INFO lines of "
               "BrokerLifecycleManager just before say why: DUPLICATE_BROKER_REGISTRATION (another live broker has the "
               "same node.id), INCONSISTENT_CLUSTER_ID (formatted with another cluster id); none: the controllers are not "
               "reachable or have no leader (controller.quorum.voters / controller.quorum.bootstrap.servers, the "
               "CONTROLLER listener, the controllers that are down)"},
    {"name": "storage_not_formatted", "severity": "critical", "category": "Storage Issues",
     "pattern": r"No readable meta\.properties files found|No meta\.properties found in",
     "title": "🧱 KRaft storage not formatted",
     "advice": "the data folder of this KRaft node was never formatted: run kafka-storage format with the cluster id of "
               "the other nodes before starting it (the CP images do it from CLUSTER_ID). An empty volume (new disk or "
               "PVC, log.dirs pointing at another path than the mounted one) gives the same error. Never format a node "
               "of an existing cluster with a new cluster id"},
    {"name": "kraft_quorum_not_configured", "severity": "critical", "category": "KRaft Issues",
     "pattern": r"either controller\.quorum\.bootstrap\.servers must contain"
                r"|controller\.quorum\.voters is not set on this controller, you must specify",
     "title": "🗳️ KRaft quorum not configured",
     "advice": "the node has no way to find the controllers. Static quorum: controller.quorum.voters, id@host:port of "
               "every controller, identical on every node. Dynamic quorum (KIP-853, the controller.properties sample of "
               "CP 8): controller.quorum.bootstrap.servers, and the controllers formatted with --standalone or "
               "--initial-controllers. Do not mix the two: a file that deletes one line without adding the other fails"},
    {"name": "advertised_listener_taken", "severity": "critical", "category": "Kafka Issues",
     "pattern": r"in advertised listeners are already registered by broker",
     "title": "📣 Advertised listener already used by another broker",
     "advice": "two brokers advertise the same host:port (advertised.listeners copied from another broker). ZooKeeper "
               "mode refuses it at startup; KRaft accepts it and sends clients to the wrong broker instead "
               "(NOT_LEADER_OR_FOLLOWER for the partitions of one broker only). Each broker advertises its own address, "
               "matching its listeners: kafka-broker-api-versions or playground broker describe lists the endpoints"},
    {"name": "zookeeper_config_invalid", "severity": "critical", "category": "Zookeeper Issues",
     "pattern": r"QuorumPeerConfig\$ConfigException|(?:initLimit|syncLimit) is not set|myid file is missing",
     "title": "🦓 ZooKeeper configuration invalid",
     "advice": "the ZooKeeper node exits at startup, the Caused by names the setting: initLimit and syncLimit are "
               "required as soon as the file has server.N lines (an ensemble), the myid file in dataDir holds the number "
               "of the server.N line of this node, and every node lists the same server.N lines"},
    {"name": "zookeeper_unreachable", "severity": "critical", "category": "Zookeeper Issues",
     "pattern": r"ZooKeeperClientTimeoutException|Timed out waiting for connection while in state: CONNECTING",
     "title": "🦓 ZooKeeper unreachable",
     "advice": "the broker got no ZooKeeper session within zookeeper.connection.timeout.ms. The ensemble is down or has "
               "no quorum (a lone member does not serve: echo srvr | nc <host> 2181 says \"not currently serving "
               "requests\"), zookeeper.connect is wrong, or the network / TLS to the client port fails. Start ZooKeeper "
               "first and check one leader and the followers before starting the brokers"},
    # a ZooKeeper to KRaft migration: Confluent Server brokers in migration mode need the cluster link metadata topic
    {"name": "zk_migration_link_coordinator", "severity": "critical", "category": "KRaft Issues",
     "pattern": r"Must have link coordinator enabled during migration",
     "title": "🚚 ZooKeeper to KRaft migration: link coordinator not enabled",
     "advice": "a Confluent Server broker refuses to start with zookeeper.metadata.migration.enable=true unless "
               "confluent.cluster.link.metadata.topic.enable=true is set too (on every broker, during the whole "
               "migration): add it and restart the broker"},
    {"name": "replication_error", "severity": "high", "category": "Replication Issues",
     "pattern": r"InvalidReplicationFactorException|NotEnoughReplicas(?:AfterAppend)?Exception"
                r"|replication factor.{0,60}(?:larger|greater) than|under.?min.?isr|replica fetcher.{0,60}(?:error|failed)"
                r"|replication.{0,40}failed",
     "title": "🧬 Not enough replicas",
     "advice": "fewer brokers or in-sync replicas than the replication factor / min.insync.replicas: check the brokers "
               "that are down and the replication factor of the internal topics"},
    {"name": "kraft_error", "severity": "high", "category": "KRaft Issues",
     # (not the org.apache.zookeeper.server.quorum package: QuorumPeerConfig$ConfigException: Error processing … is
     # ZooKeeper, zookeeper_config_invalid)
     "pattern": r"KRaft.{0,80}error|controller.{0,40}election.{0,40}failed|quorum(?![.]|Peer|Cnx).{0,40}(?:error|timeout|unavailable)"
                r"|NotControllerException|RaftClient.{0,80}(?:error|exception)|metadata log.{0,40}(?:corrupt|failed|error)",
     "title": "🗳️ KRaft quorum error",
     "advice": "the KRaft controllers have no leader or cannot reach each other: check controller.quorum.voters and "
               "the controllers that are down"},
    {"name": "zookeeper_error", "severity": "high", "category": "Zookeeper Issues",
     # (not an invalid config, a ZooKeeper unreachable at startup nor a node that already exists: no session issue,
     # zookeeper_config_invalid, zookeeper_unreachable and duplicate_node_id say what to fix; nor the frames of a stack
     # trace, at org.apache.zookeeper.KeeperException.create(KeeperException.java:126))
     "pattern": r"zookeeper.{0,160}exception(?![$\w.])(?<!ConfigException)(?<!ClientTimeoutException)(?<!NodeExistsException)"
                r"|SessionExpiredException|zookeeper.{0,80}session.{0,40}expired|KeeperException(?![.]|\$NodeExists)"
                r"|ConnectionLoss",
     "title": "🦓 ZooKeeper session error",
     "advice": "the ZooKeeper session expired or was lost: look for long GC pauses on the client and for ZooKeeper "
               "nodes that are down"},
    # the Connect Secret Registry (ConnectSecretRegistryExtension) cannot join its group: two members advertise the same
    # URL. Either two workers share rest.advertised.host.name / port, or one worker joins twice: since CP 7.9.11 and 8.4
    # (ce-kafka "Refactor REST extension registration", CC-43384), Connect calls register() of each REST extension a
    # second time for the admin resources when admin.listeners is a separate listener, and the extension initializes
    # the registry again ("Initializing REST with URI" twice in one start). The worker then fails to start
    {"name": "secret_registry_duplicate_urls", "severity": "critical", "category": "Connect Issues",
     "pattern": r"secret registry group contained multiple members advertising the same URL"
                r"|Found duplicate URLs for secret registry group members",
     "title": "🪞 Secret registry: duplicate URLs, Connect does not start",
     "advice": "two members of the secret registry group advertise the same URL, so ConnectSecretRegistryExtension times "
               "out (\"Timed out waiting for join group to complete\") and the worker exits. Count the \"Initializing REST "
               "with URI\" lines of one start: two in the same worker on CP 7.9.11+ / 8.4+ with a separate admin.listeners "
               "means the extension is registered twice (regular and admin REST resources): remove admin.listeners (admin "
               "endpoints back on the main listeners) or set it empty (admin endpoints disabled) until a fixed release. One "
               "per worker: two workers share rest.advertised.host.name / rest.advertised.port, give each its own"},
    # the worker process exits during its startup (AbstractConnectCli): the Caused by chain says why, and a service
    # manager (systemd, Kubernetes) restarting it makes a restart loop with the same error every few minutes
    {"name": "connect_failed_to_start", "severity": "critical", "category": "Connect Issues",
     "pattern": r"ERROR Failed to start Connect\b|ERROR Stopping due to error \(org\.apache\.kafka\.connect",
     "title": "🚫 Connect worker failed to start",
     "advice": "the Connect worker exited during its startup, before its REST API was up (Control Center and the REST "
               "calls see no connector): the Caused by chain of the record says why. When it repeats, the service manager "
               "(systemd, Kubernetes) restarts the worker in a loop: fix the cause first, restarts do not help"},
    # a connector received the literal ${provider:path:key} of a config provider instead of its value: the provider is not
    # in config.providers of the worker, the path or key does not exist, or the provider was not ready (secret registry)
    {"name": "config_provider_unresolved", "severity": "high", "category": "Connect Issues",
     "pattern": r"(?:Exception|error|invalid|failed)[^\n]{0,300}\$\{(?:secret|file|directory|env|vault|keyvault|aws"
                r"|azure|gcp|securepass)[\w-]{0,20}:[^}\s]{1,200}",
     "title": "🧷 Config provider placeholder not resolved",
     "advice": "a connector used the literal ${provider:path:key} placeholder of a config provider instead of its value "
               "(for example as a password or a token): check that the provider is in config.providers of every worker, "
               "with its config.providers.<name>.class, and that the path and key exist; with the Connect Secret Registry "
               "(${secret:…}), check that it started on the worker"},
    {"name": "plugin_not_found", "severity": "high", "category": "Plugin Issues",
     "pattern": r"Failed to find any class that implements Connector|Failed to find any class that implements Converter",
     "title": "🧩 Plugin not found",
     "advice": "the connector or converter class is not installed in the plugin.path of the worker (or has a typo). "
               "With plugin.discovery=service_load (KIP-898, Apache Kafka 3.6+), a plugin of the plugin path without a "
               "ServiceLoader manifest is not loaded either: connect-plugin-path list --worker-config <worker config> "
               "(hasManifest), then connect-plugin-path sync-manifests, or plugin.discovery=hybrid_warn (the default)"},
    # KIP-898 plugin.discovery=hybrid_fail: the worker stops at startup ("ERROR Stopping due to error" + this
    # ConnectException) when a plugin has no ServiceLoader manifest; hybrid_warn (the default) logs the same text at WARN
    {"name": "plugin_missing_manifest_fail", "severity": "critical", "category": "Plugin Issues",
     "pattern": r"ConnectException: One or more plugins are missing ServiceLoader manifests",
     "title": "🧩 Worker refuses to start: plugins without a ServiceLoader manifest (plugin.discovery=hybrid_fail)",
     "advice": "with plugin.discovery=hybrid_fail, the worker stops when a plugin of the plugin path has no ServiceLoader "
               "manifest (the list follows the message): add them with connect-plugin-path sync-manifests --worker-config "
               "<worker config> (--dry-run first), upgrade the plugin, or go back to plugin.discovery=hybrid_warn"},
    {"name": "plugin_missing_manifest", "severity": "low", "category": "Plugin Issues",
     "pattern": r"(?<!ConnectException: )One or more plugins are missing ServiceLoader manifests",
     "title": "🧩 Plugins without a ServiceLoader manifest (plugin.discovery=hybrid_warn)",
     "advice": "nothing fails today: the worker scans the jars of the plugin path (slow startup: the ReflectionScanner line "
               "gives the time), and the plugins listed after the message would not be loaded with "
               "plugin.discovery=service_load (\"Failed to find any class that implements Connector\"). connect-plugin-path "
               "sync-manifests adds the manifests; plugin.discovery=only_scan silences the warning"},
    # a plugin compiled against an older Apache Kafka than the worker: Kafka 4 (Confluent Platform 8) made internal classes
    # package-private (org.apache.kafka.common.utils.SystemTime: "Use Time.SYSTEM"), moved others (AppInfoParser to
    # ...utils.internals) and removed helpers (Utils.mkSet). Before class_loading: also a NoSuchMethodError / NoClassDefFoundError
    {"name": "plugin_older_kafka", "severity": "high", "category": "Plugin Issues",
     "pattern": r"IllegalAccessError: (?:failed to access|class|tried to access) .{0,80}org[./]apache[./]kafka[./]"
                r"|NoSuchMethodError: .{0,40}org[./]apache[./]kafka[./](?:common|connect)[./]"
                r"|NoClassDefFoundError: org/apache/kafka/common/utils/",
     "title": "🧱 Plugin built for an older Apache Kafka than the worker",
     "advice": "the plugin uses a Kafka class or method that the Kafka of the worker hides, moved or removed (Confluent Platform 8 "
               "is Apache Kafka 4: SystemTime package-private, AppInfoParser moved, Utils.mkSet removed): upgrade the plugin "
               "to a version released for that Confluent Platform version (🩹 below when the fixed version is known, playground "
               "connector-plugin changelog --grep <class>), and check that it does not bundle its own kafka-clients jar"},
    {"name": "class_loading", "severity": "high", "category": "Plugin Issues",
     "pattern": r"ClassNotFoundException|NoClassDefFoundError|NoSuchMethodError|NoSuchFieldError",
     "title": "📦 Class loading error",
     "advice": "a jar is missing from the plugin, or two versions of a library clash in the plugin path"},
    # Kafka Streams (the 🌊 Kafka Streams section of analyze logs and playground streams status explain the same errors,
    # tools/streams-analyzer/streams_report.py). Before the generic serialization and Kafka entries: a Kafka Streams
    # deserialization error is also a SerializationException
    {"name": "streams_copartition", "severity": "high", "category": "Kafka Streams Issues",
     "pattern": r"Topics not co-partitioned",
     "title": "🪢 Kafka Streams: topics not co-partitioned",
     "advice": "the source topics of a join do not have the same number of partitions: repartition one side or create "
               "them with the same partition count. Since Kafka Streams 3.2 two source topics joined directly are no "
               "longer refused and join results are silently missing for some keys (other/kafka-streams/join.sh)"},
    {"name": "streams_missing_source", "severity": "high", "category": "Kafka Streams Issues",
     "pattern": r"MissingSourceTopicException|One or more source topics were missing",
     "title": "🕳️ Kafka Streams: missing source topic",
     "advice": "a source topic of the topology does not exist, or the application cannot describe it (ACL): create it "
               "before starting the application"},
    {"name": "streams_fenced", "severity": "high", "category": "Kafka Streams Issues",
     "pattern": r"Detected that the thread is being fenced|Producer got fenced",
     "title": "🧟 Kafka Streams: producer fenced (exactly-once)",
     "advice": "another instance took over the tasks of this thread (paused, too slow, session lost): its transaction is "
               "aborted and the tasks migrate. Look at GC pauses, max.poll.interval.ms and transaction.timeout.ms "
               "(other/kafka-streams/eos.sh, playground streams status)"},
    {"name": "streams_task_migrated", "severity": "medium", "category": "Kafka Streams Issues",
     "pattern": r"TaskMigratedException",
     "title": "🚚 Kafka Streams: task migrated",
     "advice": "a stream thread lost the ownership of its tasks (rebalance during processing, fenced producer, kicked out "
               "of the group) and rejoins: frequent occurrences point at slow processing between polls "
               "(max.poll.interval.ms), GC pauses or unstable members (playground streams status counts the rebalances)"},
    {"name": "streams_deserialization", "severity": "high", "category": "Kafka Streams Issues",
     "pattern": r"Exception caught during Deserialization|deserialization error callback",
     "title": "🧪 Kafka Streams: deserialization error",
     "advice": "a record does not match the serdes (poison pill, wrong format): deserialization.exception.handler "
               "(default.deserialization.exception.handler before 4.0) stops the thread with LogAndFailExceptionHandler, "
               "skips it with LogAndContinueExceptionHandler (other/kafka-streams/serde-errors.sh)"},
    {"name": "streams_state_dir_lock", "severity": "high", "category": "Kafka Streams Issues",
     "pattern": r"Failed to lock the state directory|Failed to lock state directory|streams\.errors\.LockException",
     "title": "🔒 Kafka Streams: state directory locked",
     "advice": "two threads or instances use the same state.dir for a task (two instances on one volume, a previous "
               "instance still running): give each instance its own state.dir"},
    {"name": "streams_uncaught", "severity": "high", "category": "Kafka Streams Issues",
     "pattern": r"Encountered the following exception during processing|stream thread will shut down"
                r"|Replacing thread in the streams uncaught exception handler",
     "title": "💀 Kafka Streams: stream thread died",
     "advice": "an exception killed a stream thread: the StreamsUncaughtExceptionHandler replaces the thread, shuts down "
               "the client or the application. The cause is in the exception chain of the record"},
    {"name": "unknown_magic_byte", "severity": "high", "category": "Serialization Issues",
     "pattern": r"Unknown magic byte",
     "title": "🧲 Unknown magic byte",
     "advice": "the records were not written with the Schema Registry serializer the converter expects: check "
               "key.converter / value.converter against the producer (playground topic consume shows the real format)"},
    # the 3 most common Schema Registry errors, each with the playground schema command that explains it: before
    # serialization_error, the first match wins in the CFK analyzer (DataException: … error code: 40403 is a deleted schema)
    # a converter that looks the version of the schema of a record up in the subject of ITS subject naming strategy:
    # the id exists, but in another subject (the producer uses RecordNameStrategy / TopicRecordNameStrategy). Before
    # schema_id_not_found, which also matches
    {"name": "schema_version_not_in_subject", "severity": "high", "category": "Schema Registry Issues",
     "pattern": r"Error retrieving (?:Avro|JSON|Protobuf) (?:value|key) schema version for id",
     "title": "🔎 Schema id not in the subject the converter looks in",
     "advice": "the converter (AvroConverter, JsonSchemaConverter, ProtobufConverter) looks the version of the schema of "
               "the record up in the subject of its own subject naming strategy (<topic>-value with TopicNameStrategy, "
               "the default): the id is registered under another subject when the producer uses another strategy "
               "(RecordNameStrategy, TopicRecordNameStrategy). playground schema describe --id <id> shows its subjects; "
               "set value.converter.value.subject.name.strategy (key.converter.key.subject.name.strategy) to the "
               "producer's. A schema deleted from that subject gives the same error"},
    {"name": "schema_id_not_found", "severity": "high", "category": "Schema Registry Issues",
     "pattern": r"Error retrieving (?:Avro|JSON|Protobuf) (?:unknown )?schema(?: version)? for id|Schema \d+ not found"
                r"|error code:? ?40403",
     "title": "🔍 Schema id not found",
     "advice": "the schema id written in the records doesn't resolve any more: it was permanently deleted (a soft delete "
               "keeps ids readable), or the consumer reads another registry. playground schema history shows when "
               "and how it was deleted (💀), playground schema describe --id <id> who uses it"},
    # before schema_incompatible (the CFK analyzer keeps the first match): this one is not refused by Schema Registry,
    # it is the client-side check of the serializer (use.latest.version=true + latest.compatibility.strict=true)
    {"name": "latest_compatibility_strict", "severity": "high", "category": "Schema Registry Issues",
     # the distinctive text of the serializer, matched early in the record: the advice of the message
     # ("Set latest.compatibility.strict=false") comes after the whole schema and is often past the truncation
     "pattern": r"Incompatible schema (?:of type )?'"
                r"|Set latest\.compatibility\.strict=false to disable this check"
                r"|reader type: \w+ not compatible with writer type: NULL",
     "title": "🧷 Latest registered schema cannot read the schema of the record",
     "advice": "this check is done by the serializer, not by Schema Registry: with auto.register.schemas=false and "
               "use.latest.version=true, latest.compatibility.strict (true by default) makes it verify that the latest "
               "registered version can read the schema the client built, and the compatibility level of the subject "
               "(FORWARD, NONE…) is not used by it. 'writer type: NULL' means the client built an optional field where "
               "the registered schema has a required one. A JDBC source rebuilds that schema at every query run from "
               "ResultSetMetaData.isNullable(), so a column the driver does not report NOT NULL becomes optional: on "
               "Oracle, a NOT NULL constraint left DISABLE or ENABLE NOVALIDATE by a maintenance job is reported "
               "nullable (check all_tab_columns.nullable and all_constraints status/validated while it fails). "
               "value.converter.latest.compatibility.strict=false skips the check and keeps writing with the "
               "registered schema; playground schema diff --subject <s> --to @<schema of the error> shows the fields "
               "that differ"},
    {"name": "schema_incompatible", "severity": "high", "category": "Schema Registry Issues",
     "pattern": r"Schema being registered is incompatible with an earlier schema|error code:? ?409\b|error code:? ?40901",
     "title": "🛡️ Incompatible schema refused",
     "advice": "a producer (or source connector) registers a version the compatibility rule refuses: "
               "playground schema check-compatibility and playground schema diff --subject <s> --to @<new schema> show "
               "the field that breaks it and which rule would accept it"},
    {"name": "subject_not_found", "severity": "medium", "category": "Schema Registry Issues",
     "pattern": r"Subject .{0,80}not found|error code:? ?40401",
     "title": "📛 Subject not found",
     "advice": "the client looks up a subject that doesn't exist: the subject name strategy differs between producer "
               "and consumer, or auto.register.schemas=false / use.latest.version with an unregistered schema. "
               "playground schema list shows the real subject names"},
    # before serialization_error (the CFK analyzer keeps the first match): a record without a value for a field that the
    # Connect schema built by the converter says is required. JsonSchemaConverter builds every property as required
    # unless use.optional.for.nonrequired=true, and Connect reads that key only next to the converter it configures
    {"name": "required_field_null", "severity": "high", "category": "Serialization Issues",
     "pattern": r"Invalid value: null used for required field",
     "title": "🕳️ Null value for a required field",
     "advice": "a record has no value for a field that the Connect schema says is required. With JsonSchemaConverter "
               "(JsonSchemaData in the stack trace), every property is required unless use.optional.for.nonrequired=true "
               "(default false); a property listed in a required array stays required. Connect reads that key only where "
               "the converter is set: in a connector config, only if the same config sets value.converter (otherwise the "
               "worker converter runs with the worker value.converter.* keys, see the log line 'Set up the value converter "
               "… using the worker config'); in the worker config, only for the connectors without their own value.converter. "
               "With Avro, Protobuf or an SMT, the schema of the producer or of the SMT declares the field required: make it "
               "optional there"},
    # the same conversion failure on a SOURCE task: the advice of 🔀 below does not hold. A source connector has no
    # dead letter queue (DLQs are sink-only), and when the exception comes out of SourceTask.poll() the runtime
    # catches only a RetriableException there (KIP-298, row "poll() in SourceTask"): errors.tolerance=all does not
    # skip the record and the task fails. Must come before 🔀 serialization_error, which it excludes.
    # Matched on "WorkerSourceTask" (the record header) rather than the AbstractWorkerSourceTask.poll frame, because
    # a record is condensed to its exception chain plus the frames of the deepest cause: the outer frames are gone
    {"name": "source_task_record_error", "severity": "high", "category": "Connect Issues",
     "pattern": r"^(?=[\s\S]*WorkerSourceTask)(?![\s\S]*Executing stage 'TRANSFORMATION')[\s\S]*?"
                r"(?:DataException|Converting byte\[\] to Kafka Connect data failed|SerializationException)",
     "title": "📤 Source connector failed on a record (no dead letter queue)",
     "advice": "a source connector has no dead letter queue (DLQs are sink-only). errors.tolerance=all skips a "
               "record that fails in a transform or in the converter (errors.log.enable=true logs it), but it does "
               "not cover reading the source system: an exception out of SourceTask.poll() (for example 'Error "
               "while polling for records') is tolerated only when it is a RetriableException (KIP-298), so the "
               "task fails whatever errors.tolerance is set to, and the records already read in the same batch are "
               "lost with it. Read the trace to see which stage failed: if it is the read, fix the data at the "
               "source (for example cast the offending column in a view or in the query the connector runs)"},
    {"name": "serialization_error", "severity": "medium", "category": "Serialization Issues",
     # (not an SMT that throws: 🪄, nor a tombstone skipped by a sink: 🫥, nor a source task: 📤, which has no dead
     # letter queue and does not tolerate a failure of the read itself)
     "pattern": r"^(?![\s\S]*WorkerSourceTask)[\s\S]*?"
                r"(?:Converting byte\[\] to Kafka Connect data failed|SerializationException)"
                r"|^(?![\s\S]*(?:Executing stage 'TRANSFORMATION'|Skipping null value record"
                r"|WorkerSourceTask))[\s\S]*?DataException",
     "title": "🔀 Serialization or conversion error",
     "advice": "the converter does not match the format of the records, or a record does not match the schema; "
               "errors.tolerance=all + a dead letter queue keeps the task running (playground topic dlq inspect)"},
    {"name": "record_too_large", "severity": "medium", "category": "Kafka Issues",
     "pattern": r"RecordTooLargeException|MESSAGE_TOO_LARGE|MSG_SIZE_TOO_LARGE|Message size too large|message\.max\.bytes",
     "title": "📏 Record too large",
     "advice": "raise max.request.size of the producer (producer.override.max.request.size for a source connector) and "
               "message.max.bytes / max.message.bytes on the broker or topic"},
    {"name": "unknown_topic", "severity": "medium", "category": "Kafka Issues",
     "pattern": r"UnknownTopicOrPartitionException|UNKNOWN_TOPIC_OR_PARTITION|Unknown topic or partition",
     "title": "❓ Unknown topic or partition",
     "advice": "the topic does not exist and is not auto-created: create it, or check its name"},
    {"name": "offset_out_of_range", "severity": "medium", "category": "Kafka Issues",
     "pattern": r"OffsetOutOfRangeException|OFFSET_OUT_OF_RANGE|Offset out of range",
     "title": "⏮️ Offset out of range",
     "advice": "the committed offset was deleted by retention: the consumer restarts from auto.offset.reset"},
    {"name": "task_killed", "severity": "high", "category": "Connect Issues",
     "pattern": KILLED_TASK_PATTERN,
     "title": KILLED_TASK_TITLE,
     "advice": "it stays FAILED until it is restarted: fix the cause (the exception chain of the record), then "
               "playground connector restart --connector <connector>"},
    # what a task's clients log when the task is stopped from another thread (restart, rebalance, a graceful stop that timed
    # out): the consumer closed by an interrupted thread ("Failed to close fetcher with a timeout(ms)=30000" +
    # InterruptException), the producer closed with records in flight (LogReporter "Producer is closed forcefully."). Many
    # of them, and no cause of their own: a consequence, not the problem
    {"name": "clients_aborted_on_stop", "severity": "low", "category": "Connect Issues",
     "pattern": r"Failed to close (?:fetcher|coordinator) with a timeout|Producer is closed forcefully",
     "title": "🧹 Clients aborted while a task stopped",
     "advice": "a consequence: the task was stopped (restart, rebalance, a graceful stop that timed out, a killed task) "
               "and its consumer or producer was closed while it was still working. A source task sends the records "
               "aborted again from its last committed offset. Look at why the task stopped (🧨, 🛑, 🔁 and the "
               "restarts) rather than at these errors"},
    # a host name that does not resolve. "No resolvable bootstrap urls given in bootstrap.servers": a Java client created
    # while none of its bootstrap servers resolves fails in its constructor (ConfigException), it is not retried: fatal to
    # the code that creates clients on the fly (the Oracle CDC source commits its redo log offsets with a new consumer)
    {"name": "dns_error", "severity": "high", "category": "Network Issues",
     "pattern": r"no such host|DNS resolution failed|dial tcp: lookup|UnknownHostException|Couldn't resolve server"
                r"|Failed to resolve '|Name or service not known|getaddrinfo (?:ENOTFOUND|EAI_AGAIN)"
                r"|Temporary failure in name resolution|No resolvable bootstrap urls",
     "title": "🌐 Host name not resolved (DNS)",
     "advice": "a host name did not resolve: a typo or a missing DNS record when it never works; a DNS outage when it "
               "stops on its own (the window and hosts below). A Java client created during the outage fails in its "
               "constructor (\"No resolvable bootstrap urls given in bootstrap.servers\", not retried), the clients "
               "already running reconnect. The JVM caches a failed lookup for networkaddress.cache.negative.ttl (10 s "
               "in java.security) and hands it to every client of the process: a lower value (2 to 5 s) shortens the "
               "impact of a short outage. With networkaddress.cache.negative.ttl set in java.security, "
               "-Dsun.net.inetaddr.negative.ttl is ignored: override it with -Djava.security.properties=<file>"},
    # librdkafka (C/C++, Python, Go, .NET, JavaScript clients) logs a FAIL when the broker closes an idle connection
    # (connections.max.idle.ms): "Disconnected (after 600013ms in state UP)". Before connection_refused
    {"name": "client_idle_disconnect", "severity": "low", "category": "Network Issues",
     "pattern": r"Disconnected \(after \d{5,}ms in state UP",
     "title": "💤 Idle connection closed by the broker",
     "advice": "usually harmless: the broker closes a connection idle for connections.max.idle.ms (10 minutes by "
               "default) and librdkafka reconnects when it needs it; log.connection.close=false silences it. A "
               "disconnection a few ms after connecting is not this one: look at security.protocol and the TLS / SASL "
               "settings"},
    # librdkafka: "Disconnected while requesting ApiVersion: might be caused by incorrect security.protocol configuration
    # (connecting to a SSL listener?)", "Disconnected: verify that security.protocol is correctly configured, broker
    # might require SASL authentication"
    {"name": "client_security_protocol", "severity": "high", "category": "Network Issues",
     "pattern": r"incorrect security\.protocol|verify that security\.protocol|broker might require SASL authentication"
                r"|connecting to a SSL listener|Unexpected handshake request with client mechanism"
                r"|Client SASL mechanism '[^']+' not enabled|UnsupportedSaslMechanismException"
                # the broker: a client without SASL (security.protocol PLAINTEXT or SSL) on a SASL listener sends its
                # ApiVersions / Metadata request instead of the SASL handshake
                r"|Unexpected Kafka request of type \w+ during SASL handshake"
                # librdkafka 2.x no longer says "incorrect security.protocol": a bootstrap connection closed by the broker
                # a few hundred ms after it was opened (not an idle one, closed after connections.max.idle.ms, minutes)
                r"|/bootstrap: Disconnected: connection closed by peer: receive 0 after POLLIN \(after \d{1,4}ms in state UP\)"
                # a TLS or HTTP client on a PLAINTEXT listener: the broker reads its first bytes as a size (369296128 is
                # the start of a TLS record 0x16030100, 1195725856 "GET ")
                r"|Invalid receive \(size = \d{7,}",
     "title": "🛂 Wrong security.protocol or SASL mechanism",
     "advice": "the client does not speak the protocol of the listener: PLAINTEXT on an SSL or SASL listener, or another "
               "SASL mechanism: check security.protocol, sasl.mechanism(s) and the port against the listeners of the "
               "brokers (playground debug tcp-dump shows the handshake)"},
    # the Java client closed the connection before its SASL / TLS authentication completed. Its own text blames a
    # firewall or TLS, but a GSSAPI client whose Kerberos ticket expired (other/kerberos-ticket-expiry) logs only this,
    # on a SASL_PLAINTEXT listener too, and the broker logs nothing
    {"name": "terminated_during_authentication", "severity": "high", "category": "Authentication Issues",
     "pattern": r"Connection to node -?\d+ .{0,200} terminated during authentication",
     "title": "🪓 Connection terminated during authentication",
     "advice": "the client gave up before the authentication with the broker completed. Despite the TLS hint of the "
               "message, check the client side first: a SASL GSSAPI client with no valid Kerberos ticket (look for the "
               "🎫 Kerberos causes and for KerberosLogin lines: a ticket cache past its renew-until, a keytab out of "
               "date) fails like this, and the broker logs nothing; then security.protocol against the listener, "
               "the truststore, and a firewall or proxy that cuts the connection (playground debug tcp-dump)"},
    # a producer record not acknowledged in time: librdkafka "Local: Message timed out" (message.timeout.ms), Java
    # "Expiring 3 record(s) for orders-0: 120001 ms has passed since batch creation" (delivery.timeout.ms). Before timeout
    {"name": "client_message_timed_out", "severity": "high", "category": "Kafka Issues",
     "pattern": r"Message timed out|MSG_TIMED_OUT|Expiring \d+ record\(s\) for",
     "title": "⌛ Records not delivered in time",
     "advice": "the producer gave up on records not acknowledged within message.timeout.ms (librdkafka) / "
               "delivery.timeout.ms (Java): records are lost unless the application retries them. The cause comes "
               "before it: brokers unreachable (connection errors), no leader for the partition, authorization, or a "
               "cluster too slow for the load"},
    # Java producer "Topic orders not present in metadata after 60000 ms." (max.block.ms), the same words in the Rust client
    {"name": "client_topic_not_in_metadata", "severity": "high", "category": "Kafka Issues",
     "pattern": r"not present in metadata after",
     "title": "🗺️ Topic not found in the metadata",
     "advice": "the producer did not get the partitions of the topic within max.block.ms: the topic does not exist and "
               "is not auto-created, the principal cannot describe it (ACL), or the brokers are unreachable or "
               "bootstrap.servers points at another cluster. Look at the connection errors before it, then playground "
               "topic describe --topic <topic>"},
    # "ConfigException: Invalid url in bootstrap.servers: <no value>": the client could not even be created. "<no value>"
    # is what a Go template prints for a key that does not exist, so the value was never rendered (a Helm chart, the
    # connect.properties a CFK operator renders, an Ansible / envsubst template). Before client_invalid_config, whose
    # advice is about librdkafka properties
    {"name": "bootstrap_servers_invalid", "severity": "high", "category": "Kafka Issues",
     "pattern": r"Invalid url in bootstrap\.servers",
     "title": "🔗 bootstrap.servers is not a valid url",
     "advice": "the client could not be created: bootstrap.servers (or confluent.topic.bootstrap.servers of a licensed "
               "connector, which the license store uses) is empty or is not <host>:<port>. A value of '<no value>' is "
               "what a Go template prints for a key that does not exist: the property was never rendered (a Helm chart, "
               "the properties a CFK operator renders from the CR, a template) — fix the source of the value, then "
               "check the rendered configuration of the component"},
    # an unknown or invalid client property: librdkafka "No such configuration property: \"bogus.property\"", "Invalid value
    # \"x\" for configuration property \"acks\"", Java ConfigException
    {"name": "client_invalid_config", "severity": "high", "category": "Kafka Issues",
     "pattern": r"No such configuration property|Invalid value .{0,200} for configuration property"
                # (not the license of a connector or a ${provider:…} placeholder not resolved: 📜 and 🧷 explain them, with
                # their own advice)
                r"|ConfigException: (?:Invalid value(?![^\n]{0,400}(?:LicenseValidator\$Failure|\$\{[\w-]{1,30}:"
                r"|for configuration confluent\.license))|Missing required configuration)",
     "title": "⚙️ Invalid client configuration",
     "advice": "a property is unknown to this client, misspelled, or has an invalid value: librdkafka clients (C/C++, "
               "Python, Go, .NET, JavaScript) do not take the Java-only properties, and a client too old does not know "
               "the newer ones: check the key and its values in the CONFIGURATION.md of the librdkafka version of the "
               "client (https://github.com/confluentinc/librdkafka/blob/master/CONFIGURATION.md)"},
    # librdkafka "Local: Queue full" / BufferError (queue.buffering.max.messages / .kbytes), Java BufferExhaustedException
    {"name": "client_queue_full", "severity": "medium", "category": "Kafka Issues",
     "pattern": r"Local: Queue full|QUEUE_FULL|BufferExhaustedException|Failed to allocate memory within the configured max"
                r" blocking time",
     "title": "📥 Producer buffer full",
     "advice": "the application produces faster than the records are delivered: brokers slow or unreachable, or "
               "delivery reports not served (librdkafka: call poll() / flush() regularly). Look at the errors before it, "
               "then queue.buffering.max.messages / queue.buffering.max.kbytes (librdkafka) or buffer.memory / "
               "max.block.ms (Java)"},
    # librdkafka "Application maximum poll interval (300000ms) exceeded by 123ms" (MAX_POLL_EXCEEDED), Java "consumer poll
    # timeout has expired", CommitFailedException ("…longer than the configured max.poll.interval.ms…"). Not the key alone:
    # the client config check "Configuration 'connections.max.idle.ms' with value '540000' is lower than configuration
    # 'max.poll.interval.ms'…" (Control Center logs it 48 times at startup) is not a consumer leaving its group
    {"name": "client_max_poll_exceeded", "severity": "high", "category": "Kafka Issues",
     "pattern": r"maximum poll interval|MAX_POLL_EXCEEDED|poll timeout has expired"
                r"|longer than the configured max\.poll\.interval\.ms",
     "title": "🐢 Consumer left its group: max.poll.interval.ms exceeded",
     "advice": "the application took longer than max.poll.interval.ms between two polls (slow processing, a blocking "
               "call, a GC pause): the consumer leaves the group, its partitions are reassigned and its commits fail. "
               "Process faster or in smaller batches (max.poll.records in Java), or raise max.poll.interval.ms"},
    # errors.tolerance=none (the default): the first record that fails in a stage kills the task
    # a single message transform (SMT) that throws: "Executing stage 'TRANSFORMATION' with class '…Flatten$Value'".
    # Flatten "does not support ARRAY" on a worker of Apache Kafka 3.1 or later (KAFKA-12305 added arrays, kept as is) is
    # an older connect-transforms jar on the plugin path that shadows the one of the worker
    {"name": "transformation_failed", "severity": "medium", "category": "Connect Issues",
     "pattern": r"Executing stage 'TRANSFORMATION'|Flatten transformation does not support ARRAY",
     "title": "🪄 Transformation (SMT) failed",
     "advice": "a single message transform threw on a record (the class is in the Executing stage line): its config does "
               "not fit the records, or the record has a field type it does not handle (playground connector smt test "
               "replays it on a record). Flatten \"does not support ARRAY\" on Apache Kafka 3.1 or later (CP 7.1+) is an "
               "old connect-transforms jar on the plugin path that shadows the one of the worker: compare the "
               "connector-plugins of the workers (GET /connector-plugins?connectorsOnly=false)"},
    # errors.log.enable=true: the LogReporter logs every record that failed in a stage, "Error encountered in task
    # orders-0. Executing stage 'KAFKA_PRODUCE' with class …". With errors.tolerance=all the record is skipped
    {"name": "record_failed_in_stage", "severity": "medium", "category": "Connect Issues",
     "pattern": r"Error encountered in task \S+\. Executing stage '",
     "title": "⏭️ Records failed in a stage (errors.log.enable)",
     "advice": "each line is a record that failed in the stage it names (KAFKA_PRODUCE, TASK_PUT, VALUE_CONVERTER, "
               "TRANSFORMATION…). With errors.tolerance=all the task skips it and keeps running: a sink sends it to its "
               "dead letter queue when one is set (playground topic dlq inspect), a source drops it and its offset still "
               "moves on (data loss). With errors.tolerance=none, a 🧯 errors.tolerance exceeded follows and the task fails"},
    {"name": "tolerance_exceeded", "severity": "high", "category": "Connect Issues",
     "pattern": r"Tolerance exceeded in error handler",
     "title": "🧯 errors.tolerance exceeded",
     "advice": "a record failed in the stage named by the exception (Executing stage 'VALUE_CONVERTER', 'KEY_CONVERTER', "
               "'TRANSFORMATION', 'TASK_PUT') and errors.tolerance=none (the default) stops the task: fix the cause in the "
               "chain below it, or set errors.tolerance=all with a dead letter queue (errors.deadletterqueue.topic.name, "
               "sink connectors) and read it with playground topic dlq inspect; playground connector smt test replays an "
               "SMT on a record"},
    # a transactional producer replaced by a newer one with the same transactional.id (Connect exactly-once source,
    # a transactional application), or its transaction aborted by the broker
    {"name": "producer_fenced", "severity": "high", "category": "Kafka Issues",
     "pattern": r"ProducerFencedException|InvalidProducerEpochException|Producer attempted an operation with an old epoch"
                r"|There is a newer producer with the same transactionalId",
     "title": "🤺 Producer fenced (transactions, exactly-once)",
     "advice": "another producer with the same transactional.id took over (the same task running on two workers after a "
               "rebalance, a zombie instance), or the transaction outlived transaction.timeout.ms and the broker aborted "
               "it: check that the task or application does not run twice, and the transaction timeout against the time "
               "a transaction takes; playground broker transactions list and playground broker transactions find-hanging show the open and hanging ones"},
    # a source task whose producer did not acknowledge its records within offset.flush.timeout.ms
    {"name": "offset_flush_timeout", "severity": "medium", "category": "Connect Issues",
     "pattern": r"Failed to flush, timed out while waiting for producer to flush outstanding"
                r"|Failed to commit offsets.{0,120}timed out|Timed out while waiting for producer to flush",
     "title": "⏳ Source offsets not committed in time",
     "advice": "the producer of the source task had records not yet acknowledged when offset.flush.timeout.ms (5 s by "
               "default) ended: brokers slow or unreachable, or bursts larger than the producer sends in that time. The "
               "records are sent again after a restart (duplicates): look at the producer errors around it, then raise "
               "offset.flush.timeout.ms or tune producer.override.batch.size / linger.ms"},
    # OffsetUtils.processPartitionKey (Apache Kafka 3.5+, KIP-875) logs it at WARN for every record of an offsets topic
    # whose key is not ["<connector>", {partition}]. Each offset store reads the whole topic and keeps every record in a
    # HashMap whatever the key: a source connector with offsets.storage.topic set to a topic of business records (or
    # of another tool) gets one store for the connector and one per task, each a full copy of that topic in the heap.
    # Seen as hundreds of thousands of lines in a few seconds, then GC stalls, failed probes and OutOfMemoryError
    {"name": "foreign_offsets_topic", "severity": "high", "category": "Connect Issues",
     "pattern": r"Ignoring offset partition key with ",
     "title": "🗃️ Offsets topic holds records that are not Connect offsets",
     "advice": "the offsets topic read by a source connector holds records whose key is not a Connect offset key "
               "[\"<connector>\", {partition}]: most often the connector sets offsets.storage.topic to a topic of "
               "business records. Connect keeps every record of that topic in the heap anyway, once for the connector and "
               "once per task (consumers connector-consumer-<connector>), and reads it again at each restart: heap "
               "pressure, long GC pauses, failed probes, OutOfMemoryError. Look for offsets.storage.topic in the connector "
               "configs (Stopping KafkaBasedLog for topic <name> in the log names the topic). To move a connector to the "
               "worker offsets topic: stop it, save GET /connectors/<name>/offsets, remove offsets.storage.topic from its "
               "config, write the offsets back with PATCH /connectors/<name>/offsets, then resume it"},
    # group membership lost or moving: a member joined or left, a session timeout, the coordinator moved
    {"name": "group_rebalance", "severity": "medium", "category": "Kafka Issues",
     "pattern": r"RebalanceInProgressException|UnknownMemberIdException|REBALANCE_IN_PROGRESS|UNKNOWN_MEMBER_ID"
                r"|Group coordinator .{0,120} is unavailable or invalid|Attempt to heartbeat failed since group is rebalancing"
                r"|CommitFailedException",
     "title": "🔁 Group rebalances or coordinator lost",
     "advice": "the consumer group (or the group of the Connect workers) rebalanced while its members worked, or its "
               "coordinator moved: each rebalance pauses the processing and can fail the commits. Count them "
               "(playground connector history for Connect, playground streams status for Kafka Streams) and look at the "
               "members that join and leave, session.timeout.ms, heartbeat.interval.ms and max.poll.interval.ms"},
    # an external system or a cloud API over its rate limit
    # an HTTP sink (or any REST client of a connector) that gets 5xx: "Status code : 504, Reason Phrase : Gateway Timeout"
    {"name": "http_server_error", "severity": "medium", "category": "Network Issues",
     "pattern": r"Status code\s*:?\s*5\d\d\b|http (?:status|code|error)[ :=]*5\d\d\b|\b50[234] (?:Bad Gateway|Service Unavailable"
                r"|Gateway Timeout)\b",
     "title": "🌩️ HTTP 5xx from the external system",
     "advice": "the endpoint (or a gateway, load balancer or proxy in front of it) answered 500, 502, 503 or 504: look at its "
               "side for the same times. A 504 or a timeout does not say whether the request was processed: the retries "
               "of the connector (retry.backoff.ms, max.retries) can send it twice to an endpoint that is not idempotent"},
    # a Kafka client delayed by a client quota of the brokers (produce / fetch byte rate, request percentage): the
    # NetworkClient of the client logs it at WARN, nothing fails, the client is only slow (a sink lag that grows)
    {"name": "kafka_quota_throttled", "severity": "medium", "category": "Kafka Issues",
     "pattern": r"Connection to node -?\d+ (?:\([^)]{0,200}\) )?is throttled for \d+ ms",
     "title": "🚥 Throttled by a broker quota",
     "advice": "the brokers delay this client: it is over a client quota (producer_byte_rate, consumer_byte_rate or "
               "request_percentage, on its client.id, its user or the defaults of all of them). Nothing fails, the "
               "client is only slower (records take longer to send, the lag of a consumer or a sink grows). See the "
               "quotas with playground quota get (kafka-configs --describe --entity-type clients / users), and the "
               "metrics produce-throttle-time-avg / fetch-throttle-time-avg of the client"},
    {"name": "throttled", "severity": "medium", "category": "Network Issues",
     "pattern": r"ThrottlingException|Rate exceeded|429 Too Many Requests|TooManyRequests|http (?:status|code|error)[ :=]*429"
                r"|Status code\s*:?\s*429|es_rejected_execution_exception|\bSlowDown\b|RequestLimitExceeded"
                r"|REQUEST_LIMIT_EXCEEDED",
     "title": "🚦 Throttled by the external system",
     "advice": "the external system or the cloud API refused requests over its rate limit (HTTP 429, AWS "
               "ThrottlingException / SlowDown, Elasticsearch es_rejected_execution, Salesforce REQUEST_LIMIT_EXCEEDED): "
               "the connector retries. Lower tasks.max or the batch size, raise the retry backoff of the connector, or ask "
               "for a higher quota"},
    # a task or connector still running after task.shutdown.graceful.timeout.ms (rebalance, restart, config update)
    {"name": "graceful_stop_failed", "severity": "medium", "category": "Connect Issues",
     "pattern": r"Graceful stop of (?:task|connector) .{0,160} failed|Failed to stop (?:task|connector) .{0,120} in time",
     "title": "🛑 Task or connector did not stop in time",
     "advice": "a task or a connector did not stop within task.shutdown.graceful.timeout.ms (5 s by default): it may still "
               "run in the background (a duplicate task, connections or locks held). A thread dump shows where it is "
               "blocked: playground debug thread-dump, then playground analyze thread-dump. A sink task that is cancelled "
               "this way skips its final offset commit (WorkerSinkTask): its replacement starts again from the last "
               "committed offset and sends again what the old task wrote since then (duplicates at the destination). "
               "The usual trigger is a long put() (slow endpoint, one request per record, max.poll.records 500) while a "
               "config update or a restart stops the task; a config change made while the connector is PAUSED only "
               "restarts the task right after resume. Stop the connector (PUT /connectors/<name>/stop) once the paused "
               "task has committed, change the config, then resume it"},
    # a sink that gets records with a null value (tombstones): skipped with behavior.on.null.values=ignore (the ERROR
    # comes from errors.log.enable / report.null.values.to.dlq), the task killed with fail
    {"name": "null_value_record", "severity": "medium", "category": "Connect Issues",
     "pattern": r"Skipping null value record|Null valued records are not writeable",
     "title": "🫥 Null value (tombstone) records skipped by the sink",
     "advice": "the sink received records with a null value (tombstones, a deleted key): behavior.on.null.values=ignore "
               "skips them (the ERROR line of each one comes from errors.log.enable / report.null.values.to.dlq: "
               "report.null.values.to.dlq=false stops it), fail kills the task. A consumer lag that never goes to 0 "
               "behind trailing tombstones is a bug of the storage sinks fixed in a later version (🩹 below when the "
               "plugin is known)"},
    # the JDBC sink did not find the table (or a column) and may not create it
    {"name": "jdbc_table_missing", "severity": "high", "category": "Connect Issues",
     "pattern": r"TableAlterOrCreateException|is missing and auto-creation is disabled|auto-evolution is disabled",
     "title": "🗄️ JDBC sink: table or column missing (auto.create / auto.evolve off)",
     "advice": "the JDBC sink did not find the table (or a column of the record) and auto.create / auto.evolve is false: "
               "create the table or the column, or set auto.create=true / auto.evolve=true; check table.name.format, "
               "the case and quoting of the name (quote.sql.identifiers) and that the database user sees that schema"},
    # the JDBC source found no table to read: DatabaseMetaData.getTables(catalog.pattern, schema.pattern, "%", table.types)
    # returned none whose name is in table.whitelist / matches table.include.list, and its task is killed ("not assigned a
    # table nor a query"). The name the driver returns can differ from the one configured: the SQL name of an IBM i view
    # whose system name was given, a case, a schema written with "/" or a type that is not in table.types
    {"name": "jdbc_source_no_tables", "severity": "high", "category": "Connect Issues",
     "pattern": r"not assigned a table nor a query to execute|No tables were found so there's no work to be done"
                r"|there are no matching tables to read data",
     "title": "🗂️ JDBC source: no table matches the table filters",
     "advice": "the JDBC source found no table to read: the driver lists the tables of schema.pattern / catalog.pattern of the "
               "types of table.types (TABLE by default: VIEW for a view) that the database user can see, and table.whitelist "
               "must equal a returned name exactly (the bare name or schema.table, with its case; table.include.list: a regex "
               "on the fully qualified name). Check those names as the connector user in the database catalog. For one table "
               "or view, query mode skips this lookup: query=SELECT * FROM <schema>.<table> (no WHERE: the connector appends "
               "it in incrementing / timestamp mode), the topic is then topic.prefix itself"},
    # debug traces of a plugin logged at ERROR ("ERROR DEBUG_ADD_RECORD: …"): a modified or debug build, not failures
    {"name": "debug_traces_at_error", "severity": "low", "category": "Application Errors",
     "pattern": r"\bERROR\b[^\n]{0,200}?\sDEBUG_[A-Z0-9]{2,}\w*(?:\[\d+\])?:",
     "title": "🪵 Debug traces logged at ERROR",
     "advice": "these lines are debug traces (DEBUG_… messages, usually not in the upstream code: a modified or debug "
               "build of the plugin) logged at ERROR: not failures, but they flood the logs, hide the real errors and "
               "shorten the window the rotated files keep. Ask which build of the plugin runs, and to remove the traces "
               "or log them at DEBUG"},
    # CreateTopics / AlterConfigs refused by a policy of the cluster (create.topic.policy.class.name, Confluent Cloud limits)
    {"name": "policy_violation", "severity": "medium", "category": "Kafka Issues",
     "pattern": r"PolicyViolationException|POLICY_VIOLATION",
     "title": "🚧 Request refused by a broker policy",
     "advice": "a topic creation or a config change broke a policy of the cluster (partitions, retention, cleanup.policy, "
               "replication factor, Confluent Cloud limits): the exception names the setting. Use an allowed value "
               "(topic.creation.* of a source connector, the internal topics of Connect)"},
    # requests sent to a broker that no longer leads the partition
    {"name": "not_leader", "severity": "low", "category": "Kafka Issues",
     "pattern": r"NotLeaderOrFollowerException|NOT_LEADER_OR_FOLLOWER|NotLeaderForPartitionException|NOT_LEADER_FOR_PARTITION",
     "title": "👑 Partition leadership changed",
     "advice": "the client sent a request to a broker that no longer leads the partition: expected during a broker "
               "restart, a rolling upgrade or a reassignment, the client retries. Many of them over a long period point "
               "at brokers restarting or leaders moving: playground broker health, playground topic describe"},
    # the same leadership change seen by a producer on kafka-clients 2.5 or older: the error was renamed
    # NOT_LEADER_OR_FOLLOWER in 2.6, and acks defaults to 1 up to 2.8 (all since 3.0, KIP-679). A record matches both this
    # cause and 👑 Partition leadership changed: this one adds the durability risk of the old default
    {"name": "old_producer_acks_default", "severity": "medium", "category": "Kafka Issues",
     "pattern": r"\[Producer clientId=[^\]\n]*\][^\n]*?\bError: NOT_LEADER_FOR_PARTITION\b",
     "title": "📼 Producer on kafka-clients 2.5 or older (acks=1 by default)",
     "advice": "the error name NOT_LEADER_FOR_PARTITION in a producer log means kafka-clients 2.5 or older (renamed "
               "NOT_LEADER_OR_FOLLOWER in 2.6), where acks defaults to 1 (all since 3.0). With acks=1, records the old "
               "leader acknowledged before its followers copied them are removed when it rejoins as a follower: the "
               "producer callback reported success but the records are not in the topic. When records are missing "
               "around a leader change, check the acks and enable.idempotence of the producer, and the "
               "min.insync.replicas and unclean.leader.election.enable of the topic (playground topic describe), and "
               "ask for the broker logs of the leader change. Kafka Connect source tasks are not concerned: the worker "
               "sets acks=all for them"},
    # IBM i (AS400) with the IBM Toolbox for Java (jt400) JDBC driver. With secure=true, jt400 20.0.8 and later first ask the
    # server mapper (as-svrmap, TCP 449) for the port of the TLS host connection server (as-hostcnn-s, 9480, IBM i 7.6),
    # whatever port the URL gives: a refused 449 or an IBM i without that server falls back to the database port, but a
    # 449 (or 9480) silently dropped by a firewall times out ("Connect timed out" at PortMapper.getSocketConnection
    # under AS400ImplRemote.hostcnnConnect) and the database port is never tried. Before connection_refused
    {"name": "jt400_port_mapper_unreachable", "severity": "high", "category": "Network Issues",
     "pattern": r"com\.ibm\.as400\.access\.(?:PortMapper\.getSocketConnection|AS400ImplRemote\.hostcnnConnect)",
     "title": "🖥️ IBM i (jt400): server mapper port 449 unreachable",
     "advice": "the jt400 driver could not reach the IBM i server mapper (TCP 449): with secure=true, jt400 20.0.8 and later "
               "contact it before the database port of the URL, to look up the TLS host connection server (as-hostcnn-s, "
               "9480, IBM i 7.6). Allow TCP 449 (and 9480 on IBM i 7.6 with the host connection server) from the Connect "
               "workers to the IBM i: they go in no connector setting. A refused 449 falls back to the database port, a "
               "dropped one times out. jt400 20.0.7 and earlier do not do this lookup"},
    # jt400 that loses the connection during its first exchange (random seed): a plain connection to the TLS database port
    # (9471) without secure=true, or a TLS one (secure=true) to the plain port 8471
    {"name": "jt400_connection_dropped", "severity": "high", "category": "Network Issues",
     "pattern": r"com\.ibm\.as400\.access\.(?:ConnectionDroppedException|AS400XChgRandSeedReplyDS)",
     "title": "🖥️ IBM i (jt400): connection dropped at the first exchange",
     "advice": "the IBM i (or a firewall, proxy or load balancer in between) closed the connection during the first exchange "
               "of jt400: most often the TLS / plain port does not match secure= in the URL (9471 is the TLS database "
               "port and needs secure=true, 8471 the plain one; the IBM i administrator can have changed them). Check the "
               "port and secure=, then that the IBM i certificate CA is in the truststore of the Connect worker JVM"},
    {"name": "connection_refused", "severity": "high", "category": "Network Issues",
     "pattern": r"connection refused|Connection reset by peer|NoRouteToHostException|No route to host|Broken pipe"
                r"|ECONNREFUSED|ECONNRESET|EHOSTUNREACH|(?<!\d)\d{1,5}/\d{1,5} brokers are down|ALL_BROKERS_DOWN"
                r"|connect timed out|Connection to node -?\d+ .{0,200} could not be established|Communications link failure",
     "title": "🔌 Connection failure",
     "advice": "the host is down or unreachable, or nothing listens on the port: check the host, port and network "
               "(playground debug tcp-dump shows what goes over the wire)"},
    {"name": "timeout", "severity": "medium", "category": "Network Issues",
     "pattern": r"\btimed out\b|deadline exceeded|i/o timeout|TimeoutException",
     "title": "⏱️ Timeouts",
     "advice": "the other side is slow or unreachable: look at the first occurrence, and at what happened just before"},
    {"name": "volume_mount", "severity": "high", "category": "Volume Issues",
     "pattern": r"failed to mount|MountVolume\.SetUp failed|Unable to attach or mount volumes",
     "title": "🧷 Volume mount failure",
     "advice": "Kubernetes cannot attach or mount a volume of the pod: look at the events of the pod and of its "
               "PersistentVolumeClaim"},
    {"name": "operator_error", "severity": "medium", "category": "Operator Issues",
     "pattern": r"reconcile error|Failed to reconcile|Reconciler error|operator error", "hint": False},
    {"name": "schema_registry_error", "severity": "medium", "category": "Schema Registry Issues",
     "pattern": r"SchemaRegistryException|(?<!security\.auth\.client\.rest\.exceptions\.)RestClientException",
     "title": "📐 Schema Registry error",
     "advice": "a call to the Schema Registry failed: check its url and credentials in the converter or client "
               "(playground schema describe --subject <s> for the subject, playground schema history for its changes)"},
    {"name": "ksqldb_error", "severity": "medium", "category": "KsqlDB Issues",
     "pattern": r"\bKsqlException\b|KSQL_PARSING_EXCEPTION|KsqlStatementException", "hint": False},
    {"name": "connect_error", "severity": "medium", "category": "Connect Issues",
     "pattern": r"\bConnectException\b|\bRetriableException\b|connector .{0,40}is in FAILED state|WorkerSinkTask"
                r"|WorkerSourceTask",
     "hint": False},
    {"name": "controlcenter_error", "severity": "medium", "category": "Control Center Issues",
     "pattern": r"ControlCenter.{0,40}Exception|c3 .{0,40}failed to", "hint": False},
    {"name": "rest_proxy_error", "severity": "medium", "category": "REST Proxy Issues",
     "pattern": r"kafka-rest.{0,80}exception|kafkarest.{0,80}exception|REST API.{0,40}failed", "hint": False},
    {"name": "finalizer_stuck", "severity": "medium", "category": "Finalizer Issues",
     "pattern": r"finalizer.{0,80}blocking|deletion.{0,40}blocked", "hint": False},
    {"name": "reconcile_blocked", "severity": "low", "category": "Reconciliation Blocked",
     "pattern": r"block-reconcile|reconciliation.{0,40}blocked", "hint": False},
    {"name": "kafka_error", "severity": "medium", "category": "Kafka Issues",
     "pattern": r"org\.apache\.kafka\.\S+Exception|\bKafkaException\b", "hint": False},
    {"name": "java_error", "severity": "medium", "category": "Application Errors",
     "pattern": r"java\.lang\.NullPointerException|java\.io\.IOException|java\.lang\.IllegalStateException"
                r"|java\.lang\.IllegalArgumentException",
     "hint": False},
]

_SEVERITY_RANK = {"critical": 0, "high": 1, "medium": 2, "low": 3}

# order of the known causes in the log report (its verdict and findings follow it), the other titles come after, in
# declaration order
HINT_ORDER = [
    "💥 OutOfMemoryError", "🗃️ Offsets topic holds records that are not Connect offsets", "🪞 Secret registry: duplicate URLs, Connect does not start", "🧩 Worker refuses to start: plugins without a ServiceLoader manifest (plugin.discovery=hybrid_fail)", "🚫 Connect worker failed to start",
    "🪪 Data folder of another node (node.id / broker.id mismatch)", "👯 Two brokers with the same node.id / broker.id",
    "🆔 Cluster id mismatch", "🧱 KRaft storage not formatted", "🗳️ KRaft quorum not configured",
    "📣 Advertised listener already used by another broker", "🦓 ZooKeeper configuration invalid", "🚪 Port already in use",
    "📝 Broker could not register with the KRaft controllers", "🦓 ZooKeeper unreachable",
    KILLED_TASK_TITLE, "📤 Source connector failed on a record (no dead letter queue)", "🧷 Config provider placeholder not resolved", "🧯 errors.tolerance exceeded", "🧩 Plugin not found", "📦 Class loading error",
    "🧬 Not enough replicas",
    "📒 LDAP refused the credentials (error 49)", "📒 LDAP server behind MDS unavailable", "🔑 Authentication failure", "🪪 MDS / RBAC token error", "🎟️ OAuth token cannot be obtained or validated", "🎫 Kerberos ticket cache past its renewable lifetime", "🎫 Kerberos keytab out of date (key changed on the KDC)", "🎫 Kerberos re-login failing", "🎫 Keytab gives no key for the principal", "🎫 Kerberos ticket not found or not valid", "☁️ Cloud credentials or permission refused", "🧾 Transactional id not authorized", "🔰 Schema Registry refused the client", "🚫 Authorization failure",
    "🗝️ Empty or unreadable truststore", "🕰️ Certificate outside its validity period", "🔐 TLS handshake failure", "🧲 Unknown magic byte",
    "🔎 Schema id not in the subject the converter looks in", "🔍 Schema id not found", "🛡️ Incompatible schema refused", "📛 Subject not found",
    "🪄 Transformation (SMT) failed", "🕳️ Null value for a required field", "🔀 Serialization or conversion error", "🛂 Wrong security.protocol or SASL mechanism", "🪓 Connection terminated during authentication", "🌐 Host name not resolved (DNS)",
    "🔌 Connection failure", "🗄️ JDBC sink: table or column missing (auto.create / auto.evolve off)",
    "⚙️ Invalid client configuration", "⌛ Records not delivered in time", "🗺️ Topic not found in the metadata", "🐢 Consumer left its group: max.poll.interval.ms exceeded", "🔁 Group rebalances or coordinator lost", "📥 Producer buffer full",
    "🤺 Producer fenced (transactions, exactly-once)", "⏳ Source offsets not committed in time", "🚦 Throttled by the external system", "🌩️ HTTP 5xx from the external system",
    "⏭️ Records failed in a stage (errors.log.enable)",
    "🫥 Null value (tombstone) records skipped by the sink",
    "🛑 Task or connector did not stop in time", "⏱️ Timeouts", "📏 Record too large", "🧹 Clients aborted while a task stopped",
    "❓ Unknown topic or partition", "⏮️ Offset out of range", "🚧 Request refused by a broker policy", "👑 Partition leadership changed",
    "📼 Producer on kafka-clients 2.5 or older (acks=1 by default)",
    "🪵 Debug traces logged at ERROR",
]


# a host of Confluent Cloud (pkc-xxxxx.<region>.<cloud>.confluent.cloud, psrc-…, the Cloud API)
CCLOUD_PATTERN = r"\.confluent\.cloud\b"


# what to read about a known cause, by title: its docs.confluent.io page ("docs"). Its Confluent support
# knowledge-base articles (for signed-in users) are not in this public repository: they come from the private
# kb-links.json (kb_links()), with their variants ("pattern"), fallbacks and Confluent Cloud flags, merged by links()
LINKS = {
    # the minimum patch version of each Confluent Platform release line that accepts the new Enterprise license key
    "📜 License cannot be verified": {"docs": "https://docs.confluent.io/platform/current/installation/license.html"
                                              "#enterprise-license-for-cmcpcc-subscription"},
    "🧲 Unknown magic byte": {"docs": "https://docs.confluent.io/platform/current/schema-registry/fundamentals/serdes-develop/index.html"},
    "🕳️ Null value for a required field": {"docs": "https://docs.confluent.io/platform/current/schema-registry/connect.html#json-schema"},
    "📼 Producer on kafka-clients 2.5 or older (acks=1 by default)": {
        "docs": "https://docs.confluent.io/platform/current/installation/configuration/producer-configs.html#acks"},
}


MAX_KB_ARTICLES = 3


def _select(entries, texts, ccloud=False):
    """The entries whose pattern matches one of `texts` (the variants), then those without a pattern, except the
    "fallback" ones when a variant matched (a general article too far from the variants: Confluent Cloud only…), and
    the "ccloud" ones when the input (True) or the records of the cause ("records") do not point at Confluent Cloud"""
    variants, general = [], []
    for entry in entries:
        need = entry.get("ccloud")
        if need == "records" and not any(re.search(CCLOUD_PATTERN, t, re.IGNORECASE) for t in texts):
            continue
        if need and need != "records" and not ccloud:
            continue
        pattern = entry.get("pattern")
        if not pattern:
            general.append(entry)
        elif any(re.search(pattern, t, re.IGNORECASE) for t in texts):
            variants.append(entry)
    return variants + [e for e in general if not (variants and e.get("fallback"))]


# 📚 the knowledge base by error message (kb_index.json): the support.confluent.io articles that explain one precise
# log message, each with the signature of that message (a regex, its longest literal run used as a quick filter) and,
# when the title names a product (HTTP Sink, JDBC…), a context regex the records must match too. Articles for signed-in
# users: a catalog kept in the private reproduction-models repository, never here ($PLAYGROUND_KB_INDEX_FILE gives
# another file). Without it (a fork, CI), no article is looked up. An article of the curated links (KB_LINKS) keeps its
# own rule there and is never looked up
_PRIVATE_LOG_ANALYSIS = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "..", "reproduction-models",
                                     "_miscellaneous", "log-analysis")
_KB_INDEX = os.path.join(_PRIVATE_LOG_ANALYSIS, "kb_index.json")
_kb_index = None


def _literal(pattern):
    """the longest literal run of a signature of kb_index.json, lowercased"""
    parts = re.split(r"\.\{0,160\}", pattern)
    return max((re.sub(r"\\(.)", r"\1", p.replace(r"\s+", " ")) for p in parts), key=len, default="").strip().lower()


# a signature of one or two words names a class: kept only when it is a precise Kafka / Confluent exception or error
# (NotLeaderForPartitionException, UnknownProducerIdException…), never a generic one that appears in any stack trace (a
# NullPointerException is not the NullPointerException of one ksqlDB query) nor a bare class name (KafkaConfigBackingStore)
_GENERIC_EXCEPTIONS = {
    "nullpointerexception", "concurrentmodificationexception", "classnotfoundexception", "illegalstateexception",
    "illegalargumentexception", "ioexception", "timeoutexception", "runtimeexception", "exception", "throwable",
    "sockettimeoutexception", "connectexception", "interruptedexception", "unsupportedoperationexception",
    "noclassdeffounderror", "linkageerror", "classcastexception", "arrayindexoutofboundsexception", "numberformatexception",
    "sqlexception", "wakeupexception", "kafkaexception", "dataexception", "retriableexception", "serializationexception",
    "executionexception", "completionexception", "invocationtargetexception", "nosuchmethoderror", "error"}


def _specific_signature(literal):
    """a signature worth linking an article for: a message of 3 words or more, or a precise exception / error name"""
    if literal.count(" ") >= 2:
        return True
    name = literal.strip().rstrip(":").split(" ")[0].rsplit(".", 1)[-1]
    return (name.endswith(("exception", "error")) and name not in _GENERIC_EXCEPTIONS
            and not literal.startswith(("java.", "javax.", "jdk.", "sun.")))


def _load_kb_index():
    global _kb_index
    if _kb_index is None:
        _kb_index = []
        path = os.environ.get("PLAYGROUND_KB_INDEX_FILE") or _KB_INDEX
        articles = []
        if os.path.isfile(path):
            try:
                with open(path, encoding="utf-8") as f:
                    articles = json.load(f).get("articles") or []
            except (OSError, ValueError, AttributeError) as ex:
                print(f"warning: cannot read the knowledge-base index {path}: {ex}", file=sys.stderr)
        for a in articles:
            try:
                pats = [(_literal(x), re.compile(x, re.IGNORECASE)) for x in a.get("patterns") or []]
                ctx = re.compile(a["context"], re.IGNORECASE) if a.get("context") else None
            except re.error:
                continue
            pats = [(lit, rx) for lit, rx in pats if len(lit) >= 8 and _specific_signature(lit)]
            if pats and str(a.get("url", "")).startswith("https://"):
                _kb_index.append((pats, ctx, {"title": a.get("title") or a["url"], "url": a["url"]}))
    return _kb_index


def article_id(url):
    """the id of a support.confluent.io article, or the url"""
    m = re.search(r"/articles/(\d+)", url or "")
    return m.group(1) if m else url


def kb_for_texts(texts, exclude=(), limit=MAX_KB_ARTICLES):
    """the articles of the knowledge-base index that quote an error of `texts` (records): [{"title", "url"}], the most
    specific signature first, an article naming a product only when the records mention it too, never an article of
    the curated links (it keeps its own rule) nor one of `exclude`"""
    texts = [t[:8000] for t in list(texts)[:200] if t]
    if not texts:
        return []
    lows = [re.sub(r"\s+", " ", t).lower() for t in texts]
    joined = "\n".join(lows)
    skip = {article_id(u) for u in exclude} | {article_id(e.get("kb")) for v in kb_links().values() for e in v if e.get("kb")}
    hits = []
    for pats, ctx, art in _load_kb_index():
        if article_id(art["url"]) in skip:
            continue
        for lit, rx in pats:
            if lit in joined and any(lit in low and rx.search(t) for t, low in zip(texts, lows)):
                if ctx is None or any(ctx.search(t) for t in texts):
                    hits.append((len(lit), art))
                break
    hits.sort(key=lambda h: -h[0])
    out, seen = [], set()
    for _, art in hits:
        if art["url"] not in seen:
            seen.add(art["url"])
            out.append(dict(art))
    return out[:limit]


# 📚 the curated articles of each known cause (kb-links.json, private, next to kb_index.json; $PLAYGROUND_KB_LINKS_FILE
# gives another file): {"links": {"<known cause title>": [{"kb": url, "kb_title": "...", "pattern": "optional regex of a
# variant", "fallback": true, "ccloud": true | "records"}]}}, the same keys as the docs entries of LINKS below. Articles
# for signed-in users: never in this public repository. Without the file, the known causes keep their docs pages only
_KB_LINKS = os.path.join(_PRIVATE_LOG_ANALYSIS, "kb-links.json")
_kb_links = None


def kb_links():
    """{known cause title: [entries with "kb"]} of the private kb-links.json, {} without it"""
    global _kb_links
    if _kb_links is None:
        _kb_links = {}
        path = os.environ.get("PLAYGROUND_KB_LINKS_FILE") or _KB_LINKS
        if os.path.isfile(path):
            try:
                with open(path, encoding="utf-8") as f:
                    data = json.load(f)
                for title, items in (data.get("links") or {}).items():
                    items = items if isinstance(items, list) else [items]
                    _kb_links[title] = [x for x in items if isinstance(x, dict) and str(x.get("kb", "")).startswith("https://")]
            except (OSError, ValueError, AttributeError) as ex:
                print(f"warning: cannot read the knowledge-base links {path}: {ex}", file=sys.stderr)
    return _kb_links


def links(title, texts=(), ccloud=False):
    """What to read about the known cause `title`, whose records are `texts`: {"kb", "kb_title" (the first article),
    "kb_articles": [{"title", "url"}], "docs"} (the keys it has), or {}. ccloud: the input points at Confluent Cloud
    (the articles marked "ccloud" are shown)"""
    value = LINKS.get(title)
    entries = ((value if isinstance(value, list) else [value]) if value else []) + kb_links().get(title, [])
    texts = list(texts)[:500]
    out = {}
    # the articles of the known cause first (written for it, with their context), then the ones whose exact message is
    # in the records (📚 kb_errors.json) in the room left
    articles = [{"title": e.get("kb_title") or "knowledge base article", "url": e["kb"]}
                for e in _select(entries, texts, ccloud) if e.get("kb")]
    seen = {a["url"] for a in articles}
    articles = (articles + [a for a in kb_for_texts(texts) if a["url"] not in seen])[:MAX_KB_ARTICLES]
    if articles:
        out.update(kb=articles[0]["url"], kb_title=articles[0]["title"], kb_articles=articles)
    docs = [e["docs"] for e in entries if e.get("docs")]
    if docs:
        out["docs"] = docs[0]
    return out


# the internal runbooks of Confluent support (GTS Confluence pages, support.confluent.io articles restricted to
# "Confluent - Internal") of the known causes, kept in the private reproduction-models repository, never here:
#     {"links": {"<known cause title>": [{"title": "...", "url": "https://...", "pattern": "optional regex"}]}}
# $PLAYGROUND_LOG_RUNBOOKS_FILE gives another file. Shown with a 🔒 in the text summary, the HTML report and --json
# (known_causes[].internal_links), never in the summary for a ticket (it can leave Confluent)
_PRIVATE_RUNBOOKS = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "..", "reproduction-models",
                                 "_miscellaneous", "log-analysis", "runbooks-internal.json")
_internal = None


def _load_internal():
    global _internal
    if _internal is None:
        _internal = {}
        path = os.environ.get("PLAYGROUND_LOG_RUNBOOKS_FILE") or _PRIVATE_RUNBOOKS
        if os.path.isfile(path):
            try:
                with open(path, encoding="utf-8") as f:
                    data = json.load(f)
                for title, items in (data.get("links") or {}).items():
                    if isinstance(items, list):
                        _internal[title] = [dict({"title": str(l.get("title") or l["url"]), "url": str(l["url"])},
                                                 **({"pattern": str(l["pattern"])} if l.get("pattern") else {}))
                                            for l in items if isinstance(l, dict) and str(l.get("url", "")).startswith("https://")]
            except (OSError, ValueError, AttributeError) as e:
                print(f"warning: cannot read the internal runbooks {path}: {e}", file=sys.stderr)
    return _internal


def internal_links(title, texts=()):
    """Internal runbooks of the known cause `title`, whose records are `texts`: [{"title", "url"}], [] without the
    private file. A runbook with a "pattern" only when a record matches it, as the KB articles"""
    texts = list(texts)[:500]
    return [{"title": l["title"], "url": l["url"]} for l in _select(_load_internal().get(title) or [], texts)]


def hints():
    """Known causes of the log report: (case-insensitive regex, SEVERITY, title, advice), one per title (the patterns of
    the entries sharing a title are joined, the highest severity wins), in the order of their first entry"""
    by_title = {}
    for c in KNOWN_CAUSES:
        if c.get("hint", True) is False:
            continue
        h = by_title.setdefault(c["title"], {"patterns": [], "severity": c["severity"], "advice": c["advice"]})
        h["patterns"].append(c["pattern"])
        if _SEVERITY_RANK[c["severity"]] < _SEVERITY_RANK[h["severity"]]:
            h["severity"] = c["severity"]
    titles = [t for t in HINT_ORDER if t in by_title] + [t for t in by_title if t not in HINT_ORDER]
    return [("(?i)" + "|".join(f"(?:{p})" for p in by_title[t]["patterns"]), by_title[t]["severity"].upper(), t,
             by_title[t]["advice"]) for t in titles]


def error_patterns():
    """Patterns of the CFK analyzer: {name: {pattern, severity, category}}, in declaration order"""
    return {c["name"]: {"pattern": c["pattern"], "severity": c["severity"], "category": c["category"]}
            for c in KNOWN_CAUSES}


# 🙈 records that say nothing about a problem, whatever the deployment: left out of the log report (counted, and listed
# in a 🙈 Known harmless section), unless --include-harmless. Keep it short and specific: a record hidden here is never
# seen by the reader, so no WARN that is a real misconfiguration in production (replication factor 1, a deprecated key)
HARMLESS = [
    # (the CFK JSON log lines have no logger after the message)
    (r"Unable to submit events without credentials(?: \(io\.confluent\.telemetry|\s*$|\s*\n)",
     "telemetry events to Confluent without a Confluent Cloud API key: telemetry is not set up"),
    (r"No client metrics available in request, skipping export", "telemetry: no client metrics to export yet"),
    (r"Ignoring redefinition of existing telemetry label", "telemetry: a label defined twice"),
    (r"no telemetry exporters are enabled", "telemetry is not set up"),
    (r"A provider [\w.$]+ registered in SERVER runtime does not implement any provider interfaces applicable in the SERVER runtime",
     "Jersey: a REST resource registered as a provider at startup"),
    # a dedicated KRaft controller: Self-Balancing runs on the brokers ("DataBalancer is disabled -- ignoring" on the same node)
    (r"Bootstrap server endpoint was not provided in engine initialization context",
     "Self-Balancing started on a KRaft controller node, which has no client listener (the balancer runs on the brokers)"),
    (r"but DataBalancer is disabled -- ignoring", "Self-Balancing is disabled on this node"),
    (r"Topic View deletion guard disabled because endpointUrl is: null", "topic view deletion guard not configured"),
    (r"REST security extensions are not configured", "REST security plugins not installed (RBAC is not used)"),
    (r"Auto topic creation failed for _confluent-command with error 'TOPIC_ALREADY_EXISTS'",
     "an internal topic created by another component first, at startup"),
    (r"Processing exception handler is not enabled for the GlobalThread",
     "Kafka Streams recommendation logged by every Streams application of 4.1+ (Control Center included)"),
    # found in 3 to 5 unrelated support bundles each, never a cause
    (r"Renouncing the leadership due to a metadata log event",
     "a KRaft controller hands over the leadership (a controller change, in 🔄 Restarts and rebalances)"),
    (r"Performing controller activation\. Loaded ZK migration state of NONE", "a KRaft controller becomes active (no ZooKeeper migration)"),
    (r"Catching up to assignment's config offset", "a Connect worker reads the configs of its new assignment after a rebalance"),
    (r"Jolokia Access Control is not enabled", "the Jolokia agent of the image without an access policy"),
    (r"\bEmpty contextPath\b", "Jetty: a REST handler mounted at the root"),
    (r"Ignoring notification of change event DEAD_BROKER .{0,80}while DataBalancer is not started",
     "Self-Balancing not started yet on this node"),
    (r"No value specified for metadata\.encoder\.secret", "no secret to encode sensitive dynamic broker configs (not used)"),
    (r"Not initializing since the Jaas config file is not provided", "no JAAS file for this component (not using JAAS)"),
    (r"Switching to END_SESSION because sequences have incremented due to a log switch",
     "Oracle CDC: a redo log switch, the session moves on (normal)"),
    # a connector with its own principal (consumer.override.sasl.jaas.config): the license broker detector runs with it
    # and is not allowed to read the internal topic, then the license is registered anyway ("Successfully registered
    # license for Confluent Platform" right after)
    # the reporter of a connector (HTTP sink result / error topics) without CreateTopics: it falls back to broker auto
    # topic creation, then uses the topic when it exists ("Using topic (name=..." right after)
    (r"Not authorized to create topics, ?so falling back to broker auto topic creation",
     "the reporter of the connector may not create its topic and relies on an existing one (or broker auto topic creation)"),
    (r"Error while detecting broker type from topic __internal_confluent_only_broker_info: Not authorized",
     "the license broker detector of a connector with its own principal cannot read __internal_confluent_only_broker_info: the license is registered anyway"),
]
_HARMLESS_RX = [(re.compile(p), reason) for p, reason in HARMLESS]


def harmless(text):
    """the reason why the record `text` is known harmless, else None"""
    for rx, reason in _HARMLESS_RX:
        if rx.search(text):
            return reason
    return None
