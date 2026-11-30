#!/bin/bash
set -e

DIR="$( cd "$( dirname "${BASH_SOURCE[0]}" )" >/dev/null && pwd )"
source ${DIR}/../../scripts/utils.sh

if ! version_gt $TAG_BASE "7.3.99"
then
    logwarn "migration rules (data contracts) need CP 7.4 or later"
    exit 111
fi

PLAYGROUND_ENVIRONMENT=${PLAYGROUND_ENVIRONMENT:-"plaintext"}
playground start-environment --environment "${PLAYGROUND_ENVIRONMENT}" --docker-compose-override-file "${PWD}/docker-compose.plaintext.yml"

TMP_DIR=$(mktemp -d)
trap 'rm -rf "$TMP_DIR"' EXIT

# number of records of file $1 that contain $2
function nb_records_with () {
    grep -c -- "$2" "$1" || true
}

playground topic create --topic customers --nb-partitions 1

log "Compatibility group: only the schemas with the same application.major.version are checked for compatibility"
playground schema set-compatibility --subject customers-value --compatibility BACKWARD --compatibility-group application.major.version

log "Version 1 of the data contract (field ssn), application.major.version=1"
playground schema register --subject customers-value --schema "@${DIR}/data/customer_v1.avsc" --metadata-property application.major.version=1
v1_id=$(playground schema get --subject customers-value --version latest --json | jq -r '.[0].id')

log "A producer of version 1 sends a record"
playground topic produce -t customers --nb-messages 1 --value "${DIR}/data/customer_v1.avsc" --value-schema-id "$v1_id" \
    --forced-value '{"id": 1, "ssn": "111-11-1111"}'

log "Version 2 renames ssn to socialSecurityNumber: an incompatible change, refused in the same major version"
set +e
playground schema register --subject customers-value --schema "@${DIR}/data/customer_v2.avsc" --metadata-property application.major.version=1 > "$TMP_DIR/register-v2-same-major.log" 2>&1
rc=$?
set -e
cat "$TMP_DIR/register-v2-same-major.log"
if [ $rc -eq 0 ]
then
    logerror "❌ version 2 should be refused as incompatible with application.major.version=1"
    exit 1
fi
log "✅ version 2 is refused in major version 1"

log "Version 2 as a new major version (application.major.version=2), with migration rules (data/customer_migration_ruleset.json): UPGRADE ssn → socialSecurityNumber, DOWNGRADE socialSecurityNumber → ssn"
playground schema register --subject customers-value --schema "@${DIR}/data/customer_v2.avsc" --metadata-property application.major.version=2 --rule-set "@${DIR}/data/customer_migration_ruleset.json"
v2_id=$(playground schema get --subject customers-value --version latest --json | jq -r '.[0].id')
playground schema describe --subject customers-value

log "A producer of version 2 sends a record"
playground topic produce -t customers --nb-messages 1 --value "${DIR}/data/customer_v2.avsc" --value-schema-id "$v2_id" \
    --forced-value '{"id": 2, "socialSecurityNumber": "222-22-2222"}'

log "A consumer that is not pinned to a major version reads each record with its writer schema: one ssn, one socialSecurityNumber"
playground topic consume --topic customers --min-expected-messages 2 --timeout 60 > "$TMP_DIR/consume-writer.log" 2>&1
cat "$TMP_DIR/consume-writer.log"

log "A consumer of version 1 (use.latest.with.metadata=application.major.version=1): the record of version 2 is downgraded"
playground topic consume --topic customers --min-expected-messages 2 --timeout 60 \
    --deserializer-property use.latest.with.metadata=application.major.version=1 > "$TMP_DIR/consume-v1.log" 2>&1
cat "$TMP_DIR/consume-v1.log"
if [ "$(nb_records_with "$TMP_DIR/consume-v1.log" '"ssn"')" -ne 2 ] || [ "$(nb_records_with "$TMP_DIR/consume-v1.log" 'socialSecurityNumber')" -ne 0 ]
then
    logerror "❌ the consumer of version 1 should see the 2 records with field ssn (the record of version 2 through the DOWNGRADE rule)"
    exit 1
fi
if ! grep -q '222-22-2222' "$TMP_DIR/consume-v1.log"
then
    logerror "❌ the record of version 2 lost its value in the DOWNGRADE rule"
    exit 1
fi
log "✅ the consumer of version 1 sees ssn in both records"

log "A consumer of version 2 (use.latest.with.metadata=application.major.version=2): the record of version 1 is upgraded"
playground topic consume --topic customers --min-expected-messages 2 --timeout 60 \
    --deserializer-property use.latest.with.metadata=application.major.version=2 > "$TMP_DIR/consume-v2.log" 2>&1
cat "$TMP_DIR/consume-v2.log"
if [ "$(nb_records_with "$TMP_DIR/consume-v2.log" 'socialSecurityNumber')" -ne 2 ] || [ "$(nb_records_with "$TMP_DIR/consume-v2.log" '"ssn"')" -ne 0 ]
then
    logerror "❌ the consumer of version 2 should see the 2 records with field socialSecurityNumber (the record of version 1 through the UPGRADE rule)"
    exit 1
fi
if ! grep -q '111-11-1111' "$TMP_DIR/consume-v2.log"
then
    logerror "❌ the record of version 1 lost its value in the UPGRADE rule"
    exit 1
fi
log "✅ the consumer of version 2 sees socialSecurityNumber in both records"
