# Confluent Cloud Networking with HAProxy

## Objective

Reach a Confluent Cloud cluster and Schema Registry through an SNI proxy, from a client that has no direct route to them: the pattern used when the client sits in a network without a (transitive) route to a privately networked cluster, and a proxy in a network that has one forwards the traffic.

Two containers are started, `haproxy` and `haproxy-client`:

* In `haproxy-client`, `iptables` rejects all TCP `9092` and `443` traffic that does not go to HAProxy, and the Confluent Cloud names resolve to the HAProxy IP address.
* `haproxy` is a generic SNI passthrough ([`haproxy/haproxy.cfg`](haproxy/haproxy.cfg)): it reads the server name (SNI) of the TLS ClientHello, resolves that name with its own DNS and forwards the raw TCP stream to it, on the port the client connected to. TLS is not terminated (the client sees the Confluent Cloud certificate), there is no list of brokers to maintain, and only `*.confluent.cloud` names are forwarded.

```mermaid
flowchart LR
    subgraph c[haproxy-client]
        k[kcat / curl]
    end
    subgraph h[haproxy]
        p[SNI passthrough<br/>:9092 and :443]
    end
    subgraph cc[Confluent Cloud]
        b[bootstrap and brokers :9092<br/>Kafka REST :443]
        sr[Schema Registry :443]
    end
    k -- "*.confluent.cloud resolved to HAProxy" --> p
    p -- "SNI name, same port" --> b
    p --> sr
    k -. "direct route rejected by iptables" .-x cc
```

The cluster itself is a public one: `iptables` simulates the missing route, so the example runs with any Confluent Cloud cluster.

## Prerequisites

See [Confluent Cloud examples](https://kafka-docker-playground.io/#/how-to-use?id=%f0%9f%8c%a4%ef%b8%8f-confluent-cloud-examples).

## How to run

```bash
playground run -f start.sh
```

| Script | Description |
| --- | --- |
| `start.sh` | Starts `haproxy` and `haproxy-client`, blocks the direct route, then produces and consumes records, calls the Kafka REST API and Schema Registry through HAProxy |

## What the script does

1. Bootstraps the Confluent Cloud environment and recreates topic `haproxy_<TAG>` (deleted at the end, success or failure).
2. Starts `haproxy` (image `haproxy:3.2`) and `haproxy-client` (Ubuntu 24.04 with `kcat`, `curl`, `openssl`, `nc`, `iptables`, `tcpdump`).
3. Blocks the direct route in `haproxy-client`, and checks that `kcat -L` and `curl` on Schema Registry now fail:

   ```bash
   iptables -A OUTPUT -p tcp --dport 9092 ! -d <haproxy ip> -j REJECT --reject-with tcp-reset
   iptables -A OUTPUT -p tcp --dport 443 ! -d <haproxy ip> -j REJECT --reject-with tcp-reset
   ```

4. Resolves the bootstrap server and Schema Registry to HAProxy in `/etc/hosts`, gets the broker host names from the metadata (`kcat -L`, through HAProxy) and resolves them to HAProxy too. In a real network, this is a private DNS zone with a wildcard record (`*.<region>.<cloud>.confluent.cloud`) pointing to the proxy.
5. Checks TCP (`nc`) and TLS (`openssl s_client`, the certificate of Confluent Cloud is verified) through HAProxy, and that HAProxy refuses a TLS connection for `www.example.com`.
6. Produces 10 records with `kcat` and consumes them back, all through HAProxy (bootstrap server and every broker).
7. Calls the Kafka REST API of the cluster (`GET <rest endpoint>/kafka/v3/clusters/<cluster id>/topics/haproxy_<TAG>`, the REST endpoint and cluster id come from `confluent kafka cluster describe`) and Schema Registry (`/subjects`) through HAProxy.
8. Prints the connections logged by HAProxy.

## HAProxy configuration

```text
resolvers docker
    parse-resolv-conf

frontend sni_passthrough
    bind :9092
    bind :443
    tcp-request inspect-delay 5s
    tcp-request content reject unless { req.ssl_hello_type 1 }
    tcp-request content reject unless { req.ssl_sni -m end .confluent.cloud }
    tcp-request content do-resolve(txn.dstip,docker,ipv4) req.ssl_sni,lower
    tcp-request content reject unless { var(txn.dstip) -m found }
    tcp-request content set-dst var(txn.dstip)
    default_backend confluent_cloud

backend confluent_cloud
    server sni_target 0.0.0.0:0
```

`server ... 0.0.0.0:0` connects to the destination set by `set-dst`, on the port of the client connection, so the same frontend serves Kafka (`9092`) and the HTTPS endpoints (`443`). In a real network, the `resolvers` section points to a DNS server that returns the private addresses of the cluster.

## Expected results

Before the names resolve to HAProxy, the cluster is not reachable from `haproxy-client`:

```text
✅ kcat cannot reach pkc-xxxxx.eu-west-3.aws.confluent.cloud:9092 directly
✅ curl cannot reach https://psrc-xxxxx.eu-west-2.aws.confluent.cloud directly
```

Through HAProxy (the certificate is the Confluent Cloud one, TLS is not terminated by the proxy):

```text
✅ 12 brokers found in the metadata, resolving them to HAProxy too
Connection to pkc-xxxxx.eu-west-3.aws.confluent.cloud (192.168.144.3) 9092 port [tcp/*] succeeded!
subject=CN = *.global.glb.confluent.cloud
Verify return code: 0 (ok)
✅ TLS connection for www.example.com rejected by HAProxy
✅ consumed 10 records through HAProxy
topic haproxy_8.4.1: 1 partitions
✅ Schema Registry answered through HAProxy: 97 subjects
```

HAProxy logs one line per connection. `<NOSRV> PR` is a refused connection: the `www.example.com` test, and the `nc -zv` check, which opens a TCP connection without a TLS ClientHello:

```text
192.168.144.2:49790 [10/Dec/2026:16:27:03.637] sni_passthrough confluent_cloud/sni_target 5/31/351 8733 -- 1/1/0/0/0 0/0
192.168.144.2:49800 [10/Dec/2026:16:27:04.814] sni_passthrough sni_passthrough/<NOSRV> -1/-1/0 0 PR 2/2/0/0/0 0/0
192.168.144.2:49814 [10/Dec/2026:16:27:04.877] sni_passthrough confluent_cloud/sni_target 2/35/107 5821 -- 1/1/0/0/0 0/0
192.168.144.2:34714 [10/Dec/2026:16:27:05.109] sni_passthrough sni_passthrough/<NOSRV> -1/-1/2 0 PR 1/1/0/0/0 0/0
```

## Troubleshooting

To capture the traffic, run in the `haproxy-client` container:

```bash
tcpdump -w /tmp/tcpdump.pcap -i eth0 -s 0 port 9092 or port 443
```
