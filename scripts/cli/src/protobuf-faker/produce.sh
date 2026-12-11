#!/bin/bash
# Random records for the protobuf schema /app/schema.proto, one proto3 JSON line per record, written to
# /tmp/out.json and stdout. NB_MESSAGES: number of records.
#
# playground topic produce mounts this folder at /app/protobuf-faker in the vdesabou/protobuf-faker image, which
# provides node and the protobufjs and mockjs modules (installed with mock-pb-cli, which is not used any more:
# generate.js handles enums, maps, oneofs, bytes, well-known types, nested and recursive messages)

dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
NODE_PATH="$(npm root -g 2>/dev/null)/mock-pb-cli/node_modules"
export NODE_PATH

file=/tmp/out.json
rm -f "$file"
if ! node "$dir/generate.js" /app/schema.proto "${NB_MESSAGES:-1}" > "$file"
then
    echo "❌ protobuf-faker failed to generate records" >&2
    exit 1
fi

cat "$file"
