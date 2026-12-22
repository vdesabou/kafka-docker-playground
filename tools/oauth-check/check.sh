#!/bin/bash
# playground debug oauth: the network checks, run in a sidecar container (nicolaka/netshoot: curl, getent, nc) that
# shares the network namespace of the checked container. Prints one line per check:
#   RESULT|<entry index, broker or global>|<ok|fail|warn|info>|<check>|<detail>|<fix>
# and writes what the endpoints answered in /out (the token is judged by oauth_check.py render, never printed):
#   /out/token-<index>.code  HTTP status of the token request    /out/token-<index>.json  its body
#   /out/jwks.json           the JWKS
# Inputs (environment):
#   OC_ENTRIES   one line per client: <index>|<token endpoint url>|<client id>|<scope>  (secret in /oc/secret-<index>)
#   OC_JWKS      JWKS URL to fetch (the sidecar of the broker)

result () {
    printf 'RESULT|%s|%s|%s|%s|%s\n' "$1" "$2" "$3" "${4//|//}" "${5//|//}"
}

# DNS + TCP of the host of a URL; returns 1 when it is unreachable
reach () {
    local entry="$1" url="$2" what="$3" proto rest hostport host port ips
    proto="${url%%://*}"
    rest="${url#*://}"
    hostport="${rest%%/*}"
    hostport="${hostport##*@}"
    if [[ "$hostport" == \[* ]]
    then
        host="${hostport%%]*}"; host="${host#[}"
        port="${hostport##*]:}"; [[ "$port" == "$hostport" ]] && port=""
    elif [[ "$hostport" == *:* ]]
    then
        host="${hostport%%:*}"; port="${hostport##*:}"
    else
        host="$hostport"; port=""
    fi
    [[ -z "$port" ]] && { [[ "$proto" == "https" ]] && port=443 || port=80; }
    ips=$(getent hosts "$host" | awk '{print $1}' | sort -u | tr '\n' ' ')
    if [[ -z "$ips" ]] && [[ ! "$host" =~ ^[0-9.]+$ ]] && [[ "$host" != *:* ]]
    then
        result "$entry" fail "DNS" "$host ($what) does not resolve from this container" "check the host name of the URL, or the DNS / extra_hosts of the container"
        return 1
    fi
    result "$entry" ok "DNS" "$host → ${ips% }" ""
    if ! nc -z -w 5 "$host" "$port" > /dev/null 2>&1
    then
        result "$entry" fail "TCP" "$host:$port ($what) does not answer" "check firewalls / proxies between the container and the endpoint"
        return 1
    fi
    result "$entry" ok "TCP" "$host:$port answers" ""
    return 0
}

# curl with the CA store of the sidecar, then without verification when the certificate is not trusted (the JVM uses
# its own truststore: say it and go on)
fetch () {
    local entry="$1" what="$2" code rc
    shift 2
    code=$(curl -sS --max-time 15 -w '%{http_code}' "$@" 2> /tmp/curl.err)
    rc=$?
    if [[ $rc -eq 60 || $rc -eq 35 || $rc -eq 51 || $rc -eq 58 || $rc -eq 77 ]]
    then
        result "$entry" warn "TLS" "the certificate of the $what is not trusted by the CA store of the sidecar ($(tr -d '\n' < /tmp/curl.err | cut -c1-120)): the JVM must trust it" "make sure the truststore of the JVM (-Djavax.net.ssl.trustStore, or ssl.truststore.* of the OAuth settings) has the CA of the IdP"
        code=$(curl -k -sS --max-time 15 -w '%{http_code}' "$@" 2> /tmp/curl.err)
        rc=$?
    fi
    if [[ $rc -ne 0 ]]
    then
        result "$entry" fail "HTTP" "request to the $what failed: $(tr -d '\n' < /tmp/curl.err | cut -c1-160)" "check the URL, proxies (HTTPS_PROXY is not used by the Kafka client)"
        return 1
    fi
    printf '%s' "$code"
}

while IFS='|' read -r index url client_id scope
do
    [[ -n "$index" ]] || continue
    [[ -n "$url" ]] || continue
    reach "$index" "$url" "token endpoint" || continue
    secret=""
    [[ -f "/oc/secret-$index" ]] && secret=$(cat "/oc/secret-$index")
    if [[ -z "$secret" ]]
    then
        result "$index" warn "token request" "no client secret: token not requested" "give --client-secret"
        continue
    fi
    data=(--data-urlencode "grant_type=client_credentials")
    [[ -n "$scope" ]] && data+=(--data-urlencode "scope=$scope")
    if code=$(fetch "$index" "token endpoint" -o "/out/token-$index.json" -u "$client_id:$secret" "${data[@]}" "$url")
    then
        # fetch may print a TLS RESULT line before the code
        printf '%s\n' "$code" | grep '^RESULT|'
        printf '%s\n' "$code" | grep -v '^RESULT|' | tail -1 > "/out/token-$index.code"
    else
        printf '%s\n' "$code"
    fi
done <<< "$OC_ENTRIES"

if [[ -n "$OC_JWKS" ]]
then
    if reach broker "$OC_JWKS" "JWKS endpoint"
    then
        if code=$(fetch broker "JWKS endpoint" -o /out/jwks.json "$OC_JWKS")
        then
            printf '%s\n' "$code" | grep '^RESULT|'
            code=$(printf '%s\n' "$code" | grep -v '^RESULT|' | tail -1)
            if [[ "$code" != "200" ]]
            then
                rm -f /out/jwks.json
                result broker fail "JWKS" "HTTP $code from $OC_JWKS" "fix sasl.oauthbearer.jwks.endpoint.url of the broker"
            elif nb=$(jq -e '.keys | length' /out/jwks.json 2> /dev/null)
            then
                result broker ok "JWKS" "HTTP 200, $nb key(s): $(jq -r '[.keys[] | "\(.kid // "?") \(.alg // .kty)"] | join(", ")' /out/jwks.json)" ""
            else
                rm -f /out/jwks.json
                result broker fail "JWKS" "the answer of $OC_JWKS is not a JWKS (no keys)" "point sasl.oauthbearer.jwks.endpoint.url to the jwks_uri of the IdP (/.well-known/openid-configuration)"
            fi
        else
            printf '%s\n' "$code"
        fi
    fi
fi
exit 0
