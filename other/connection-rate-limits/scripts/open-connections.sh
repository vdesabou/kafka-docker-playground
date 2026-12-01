#!/bin/bash
# open $1 TCP connections to $2 (host:port, default broker:9092) from this container and report, for each one, "open"
# when the broker kept it or "closed" when the broker closed it (refused by max.connections.per.ip, or throttled then
# closed by a connection creation rate quota). Last line: "summary open=<n> closed=<n> seconds=<elapsed>"
#   $3 hold: keep the open connections that many seconds at the end (default 0: close them)
#   $4 mode: "sequential" (default): open one, check it (2 s), then the next one: a slow rate, one connection every
#            2 seconds or so; "burst": open them all at once, then check them all, 3 seconds later
nb="${1:-5}"
target="${2:-broker:9092}"
hold="${3:-0}"
mode="${4:-sequential}"
host="${target%:*}"
port="${target#*:}"
open=0
closed=0
start=$(date +%s)
fds=()

# the broker sends nothing on a new connection: a read that ends with EOF (1) means it closed the connection, a read
# that times out (> 128) means the connection is still open. $1: fd, $2: connection number, $3: read timeout
function check () {
    local cfd="$1"
    read -r -t "$3" -u "$cfd" _
    if [ $? -gt 128 ]
    then
        echo "connection $2: open"
        open=$((open + 1))
        fds+=("$cfd")
    else
        echo "connection $2: closed"
        closed=$((closed + 1))
        exec {cfd}>&- 2>/dev/null
    fi
}

if [ "$mode" == "burst" ]
then
    burst_fds=()
    for i in $(seq 1 "$nb")
    do
        exec {fd}<>"/dev/tcp/$host/$port" && burst_fds+=("$fd") || burst_fds+=("")
    done
    sleep 3
    for i in $(seq 1 "$nb")
    do
        fd="${burst_fds[$((i - 1))]}"
        if [ -z "$fd" ]
        then
            echo "connection $i: closed (connect failed)"
            closed=$((closed + 1))
        else
            check "$fd" "$i" 1
        fi
    done
else
    for i in $(seq 1 "$nb")
    do
        if ! exec {fd}<>"/dev/tcp/$host/$port"
        then
            echo "connection $i: closed (connect failed)"
            closed=$((closed + 1))
            continue
        fi
        check "$fd" "$i" 2
    done
fi
echo "summary open=$open closed=$closed seconds=$(( $(date +%s) - start ))"
if [ "$hold" -gt 0 ]
then
    sleep "$hold"
fi
for fd in "${fds[@]}"
do
    exec {fd}>&- 2>/dev/null
done
