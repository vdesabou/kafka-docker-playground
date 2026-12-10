FROM ubuntu:24.04

# kcat (librdkafka), curl, openssl and nc to test the endpoints, iptables to block the direct route,
# tcpdump to capture the traffic, dnsutils for dig/nslookup
RUN apt-get update \
    && DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
       kcat curl openssl netcat-openbsd iptables tcpdump dnsutils ca-certificates \
    && rm -rf /var/lib/apt/lists/*

CMD ["sleep", "infinity"]
