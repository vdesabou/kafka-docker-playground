#!/bin/bash
# playground debug kerberos: the live checks, run in a sidecar container (nicolaka/netshoot + MIT krb5) that shares
# the network namespace of the checked container. Prints one line per check:
#   RESULT|<entry index or global>|<ok|fail|warn|info>|<check>|<detail>|<fix>
# Inputs (environment):
#   KC_KRB5      krb5.conf copied from the container (/kc/krb5.conf)
#   KC_ENTRIES   one line per (principal, keytab): <index>|<principal>|<keytab copied in the sidecar, or empty>
#   KC_SERVICE   sasl.kerberos.service.name
#   KC_HOSTS     broker hosts, space separated
#   /kc/brokers/<broker>.keytab   keytabs of the local broker containers, to compare the kvno of their keys

export KRB5_CONFIG="$KC_KRB5"

result () {
    # entry status check detail fix (no | inside)
    printf 'RESULT|%s|%s|%s|%s|%s\n' "$1" "$2" "$3" "${4//|//}" "${5//|//}"
}

conf_value () {
    # first value of a key in [libdefaults]
    awk -v k="$1" '
        /^[[:space:]]*\[/ { s = $0; gsub(/[[:space:]]/, "", s); sub(/^\[/, "", s); sub(/\]$/, "", s); next }
        s == "libdefaults" { line = $0; sub(/#.*/, "", line); n = split(line, a, "="); if (n >= 2) { key = a[1]; gsub(/[[:space:]]/, "", key); if (key == k) { v = a[2]; gsub(/^[[:space:]]+|[[:space:]]+$/, "", v); print v; exit } } }
    ' "$KC_KRB5"
}

realm_kdcs () {
    # kdc entries of a realm in [realms]
    awk -v r="$1" '
        /^[[:space:]]*\[/ { s = $0; gsub(/[[:space:]]/, "", s); sub(/^\[/, "", s); sub(/\]$/, "", s); inr = 0; next }
        s == "realms" && !inr { line = $0; gsub(/[[:space:]]/, "", line); if (line == r "={") { inr = 1; next } }
        s == "realms" && inr && index($0, "}") { inr = 0; next }
        s == "realms" && inr { line = $0; sub(/#.*/, "", line); if (line ~ /^[[:space:]]*kdc[[:space:]]*=/) { sub(/^[^=]*=[[:space:]]*/, "", line); gsub(/[[:space:]]+$/, "", line); print line } }
    ' "$KC_KRB5"
}

host_realm () {
    # realm of a host: [domain_realm] exact name, then the longest .domain suffix, else default_realm
    local host="$1" default="$2"
    awk -v h="$host" -v d="$default" '
        /^[[:space:]]*\[/ { s = $0; gsub(/[[:space:]]/, "", s); sub(/^\[/, "", s); sub(/\]$/, "", s); next }
        s == "domain_realm" { line = $0; sub(/#.*/, "", line); n = split(line, a, "="); if (n < 2) next; k = a[1]; v = a[2]; gsub(/[[:space:]]/, "", k); gsub(/[[:space:]]/, "", v); if (tolower(k) == tolower(h)) exact = v; else if (substr(k, 1, 1) == "." && length(h) > length(k) && tolower(substr(h, length(h) - length(k) + 1)) == tolower(k) && length(k) > best) { best = length(k); suffix = v } }
        END { if (exact != "") print exact; else if (suffix != "") print suffix; else print d }
    ' "$KC_KRB5"
}

if [[ ! -s "$KC_KRB5" ]]
then
    result global fail "krb5.conf" "not found in the container" "mount a krb5.conf (default /etc/krb5.conf, or -Djava.security.krb5.conf)"
    exit 0
fi
default_realm=$(conf_value default_realm)
dns_lookup_kdc=$(conf_value dns_lookup_kdc)
udp_limit=$(conf_value udp_preference_limit)

# keys of the local broker keytabs: principal -> highest kvno
declare -A broker_kvno
for bk in /kc/brokers/*.keytab
do
    [[ -s "$bk" ]] || continue
    while read -r kvno _ _ principal _
    do
        [[ "$kvno" =~ ^[0-9]+$ ]] || continue
        if [[ -z "${broker_kvno[$principal]}" ]] || (( kvno > broker_kvno[$principal] ))
        then
            broker_kvno[$principal]=$kvno
        fi
    done < <(klist -kt "$bk" 2>/dev/null | awk 'NR > 3 { print $1, $2, $3, $4 }')
done

while IFS='|' read -r idx principal keytab
do
    [[ -z "$idx" ]] && continue
    realm="${principal##*@}"
    [[ "$principal" == *@* ]] || realm="$default_realm"

    # --- krb5.conf and KDC -------------------------------------------------------------------------------------------
    if [[ -z "$realm" ]]
    then
        result "$idx" fail "realm" "the principal has no realm and krb5.conf has no default_realm" "set default_realm in [libdefaults], or principal=\"user@REALM\""
        continue
    fi
    kdcs=$(realm_kdcs "$realm")
    if [[ -z "$kdcs" ]]
    then
        if [[ "$dns_lookup_kdc" == "true" ]]
        then
            result "$idx" info "KDC" "no kdc for $realm in [realms]: found through DNS SRV records (dns_lookup_kdc = true)" ""
        else
            result "$idx" fail "KDC" "no kdc for the realm $realm in [realms] of krb5.conf (realms are case sensitive)" "add $realm = { kdc = <host> } to [realms]"
        fi
    fi
    for kdc in $kdcs
    do
        kdc_host="${kdc%%:*}"
        kdc_port=88
        [[ "$kdc" == *:* ]] && kdc_port="${kdc##*:}"
        ip=$(getent hosts "$kdc_host" | awk '{ print $1; exit }')
        if [[ -z "$ip" ]]
        then
            result "$idx" fail "KDC $kdc" "the name $kdc_host does not resolve" "fix the DNS (or /etc/hosts) of the container, or put the KDC ip in krb5.conf"
            continue
        fi
        if nc -z -w 3 "$kdc_host" "$kdc_port" 2> /dev/null
        then
            result "$idx" ok "KDC $kdc" "$kdc_host ($ip) answers on TCP $kdc_port" ""
        else
            result "$idx" warn "KDC $kdc" "$kdc_host ($ip) does not answer on TCP $kdc_port (UDP is not checked)" "open TCP and UDP $kdc_port to the KDC; with UDP only, large tickets (Active Directory groups) need udp_preference_limit = 1"
        fi
    done
    if [[ -n "$udp_limit" ]]
    then
        result "$idx" info "krb5.conf" "udp_preference_limit = $udp_limit" ""
    fi

    # --- keytab ------------------------------------------------------------------------------------------------------
    if [[ -n "$keytab" ]]
    then
        if [[ ! -s "$keytab" ]]
        then
            result "$idx" fail "keytab" "not found or empty in the container" "check the keyTab path of the JAAS config and that the file is mounted"
            continue
        fi
        listing=$(klist -kte "$keytab" 2>&1)
        entries=$(echo "$listing" | awk 'NR > 3 && $1 ~ /^[0-9]+$/')
        if [[ -z "$entries" ]]
        then
            result "$idx" fail "keytab" "unreadable: $(echo "$listing" | tail -1)" "export the keytab again (kadmin ktadd, ktpass on Active Directory)"
            continue
        fi
        mine=$(echo "$entries" | awk -v p="$principal" '$4 == p')
        if [[ -z "$mine" ]]
        then
            others=$(echo "$entries" | awk '{ print $4 }' | sort -u | tr '\n' ' ')
            result "$idx" fail "keytab" "no key for $principal in the keytab (it holds: ${others% })" "fix principal= in the JAAS config, or export a keytab for $principal"
            continue
        else
            kvnos=$(echo "$mine" | awk '{ print $1 }' | sort -un | tr '\n' ' ')
            enctypes=$(echo "$mine" | sed -n 's/.*(\(.*\)).*/\1/p' | sort -u | tr '\n' ' ')
            result "$idx" ok "keytab" "$(echo "$mine" | wc -l | tr -d ' ') key(s) for $principal, kvno ${kvnos% }, ${enctypes% }" ""
            if ! echo "$enctypes" | grep -q 'aes'
            then
                result "$idx" warn "keytab" "no AES key (only ${enctypes% }): weak encryption types are disabled by default in recent JDKs and MIT Kerberos" "export the keytab with aes256-cts-hmac-sha1-96 / aes128 (ktpass /crypto AES256-SHA1 on Active Directory)"
            fi
        fi
    else
        result "$idx" info "keytab" "no keytab: the JVM uses its ticket cache, not checked here" ""
        continue
    fi

    # --- kinit -------------------------------------------------------------------------------------------------------
    export KRB5CCNAME="FILE:/tmp/cc-$idx"
    kinit_out=$(kinit -kt "$keytab" "$principal" 2>&1)
    if [[ $? -eq 0 ]]
    then
        tgt=$(klist 2>/dev/null | awk '/krbtgt\// { print "valid until " $3 " " $4; exit }')
        result "$idx" ok "kinit" "got a ticket for $principal from the KDC ($tgt)" ""
    else
        msg=$(echo "$kinit_out" | tail -1)
        fix="check the KDC logs for this principal"
        case "$msg" in
            *"Clock skew too great"*) fix="sync the clocks of the container and the KDC (NTP): Kerberos allows 5 minutes" ;;
            *"not found in Kerberos database"*) fix="the principal does not exist on the KDC: create it, or fix principal= (case sensitive, with the right realm)" ;;
            *"Preauthentication failed"*|*"Password incorrect"*|*"Decrypt integrity check failed"*) fix="the key in the keytab is not the current key of the principal (keys rotated, password reset, other kvno): export a new keytab" ;;
            *"Cannot contact any KDC"*|*"Cannot connect"*) fix="the KDC is not reachable from the container: network, firewall (TCP and UDP 88), kdc in krb5.conf" ;;
            *"Cannot find KDC for realm"*) fix="no kdc for this realm in krb5.conf [realms]" ;;
            *"Keytab contains no suitable keys"*|*"Key table entry not found"*) fix="no key of an allowed encryption type for this principal: check the enctypes of the keytab and permitted_enctypes" ;;
            *"KDC has no support for encryption type"*) fix="the KDC does not accept the encryption types of the keytab: export it with AES" ;;
            *"Client's credentials have been revoked"*) fix="the account is locked or disabled on the KDC (Active Directory)" ;;
            *"Client's entry in database has expired"*|*"Password has expired"*) fix="the principal or its password expired on the KDC" ;;
        esac
        result "$idx" fail "kinit" "$msg" "$fix"
        continue
    fi

    # --- service tickets ---------------------------------------------------------------------------------------------
    if [[ -z "$KC_SERVICE" ]]
    then
        continue
    fi
    for host in $KC_HOSTS
    do
        if [[ "$host" =~ ^[0-9.]+$ ]] || [[ "$host" == *:* ]]
        then
            result "$idx" warn "service ticket $host" "the broker is reached by its ip address: the client asks for $KC_SERVICE/$host, a principal that rarely exists" "use the broker host names in bootstrap.servers and advertised.listeners"
        fi
        ip=$(getent hosts "$host" | awk '{ print $1; exit }')
        if [[ -z "$ip" ]]
        then
            result "$idx" fail "service ticket $host" "the broker name $host does not resolve in the container" "fix the DNS of the container"
            continue
        fi
        srealm=$(host_realm "$host" "$default_realm")
        spn="$KC_SERVICE/$host@$srealm"
        kvno_out=$(kvno "$spn" 2>&1)
        if [[ $? -eq 0 ]]
        then
            got=$(echo "$kvno_out" | sed -n 's/.*kvno = \([0-9]*\).*/\1/p' | head -1)
            want="${broker_kvno[$spn]}"
            if [[ -n "$want" ]] && [[ -n "$got" ]] && [[ "$got" != "$want" ]]
            then
                result "$idx" fail "service ticket $host" "$spn: the KDC issues kvno $got, the keytab of the broker has kvno $want: the broker cannot decrypt the tickets (GSSException: Checksum failed / Specified version of key is not available)" "export the keytab of $spn again and restart the broker"
            else
                extra=""
                [[ -n "$want" ]] && extra=", same as the keytab of the broker"
                result "$idx" ok "service ticket $host" "$spn (kvno $got$extra)" ""
            fi
        else
            msg=$(echo "$kvno_out" | tail -1)
            fix="check the KDC logs"
            case "$msg" in
                *"not found in Kerberos database"*) fix="no principal $spn on the KDC: create it for the name the clients use (each advertised host name, not an alias, a load balancer or an ip), or fix sasl.kerberos.service.name" ;;
                *"Clock skew"*) fix="sync the clocks (NTP)" ;;
            esac
            result "$idx" fail "service ticket $host" "$spn: $msg" "$fix"
        fi
        ptr=$(dig +short -x "$ip" 2>/dev/null | head -1)
        if [[ -n "$ptr" ]] && [[ "${ptr%.}" != "$host" ]]
        then
            result "$idx" info "reverse DNS $host" "$ip resolves back to ${ptr%.}: harmless for a Java client (Kafka uses the name it connects to), it matters for tools that canonicalize (kvno, librdkafka with rdns = true)" ""
        fi
    done
done <<< "$KC_ENTRIES"
