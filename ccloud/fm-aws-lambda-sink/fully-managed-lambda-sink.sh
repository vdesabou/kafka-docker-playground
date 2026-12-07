#!/bin/bash
set -e

DIR="$( cd "$( dirname "${BASH_SOURCE[0]}" )" >/dev/null && pwd )"
source ${DIR}/../../scripts/utils.sh

# the connector authenticates with a Confluent Cloud provider integration (IAM role), or with static keys if set
export AWS_KEYS_NOT_IN_CONNECTOR=true
handle_aws_credentials

LAMBDA_ROLE_NAME=pg${USER}fmlambdabrole${GITHUB_RUN_NUMBER}${TAG_BASE}
LAMBDA_ROLE_NAME=${LAMBDA_ROLE_NAME//[-._]/}

LAMBDA_FUNCTION_NAME=pg${USER}fmlambdafn${GITHUB_RUN_NUMBER}${TAG_BASE}
LAMBDA_FUNCTION_NAME=${LAMBDA_FUNCTION_NAME//[-._]/}

set +e
log "Cleanup, this might fail..."
aws iam detach-role-policy --role-name $LAMBDA_ROLE_NAME --policy-arn arn:aws:iam::aws:policy/service-role/AWSLambdaBasicExecutionRole
aws iam delete-role --role-name $LAMBDA_ROLE_NAME
aws lambda delete-function --function-name $LAMBDA_FUNCTION_NAME
set -e
log "Creating AWS role $LAMBDA_ROLE_NAME"
LAMBDA_ROLE=$(aws iam create-role --role-name $LAMBDA_ROLE_NAME --assume-role-policy-document '{"Version": "2012-10-17","Statement": [{ "Effect": "Allow", "Principal": {"Service": "lambda.amazonaws.com"}, "Action": "sts:AssumeRole"}]}' --tags Key=cflt_managed_by,Value=user Key=cflt_managed_id,Value="$USER" --output text --query 'Role.Arn')
if [ "$LAMBDA_ROLE" = "" ]
then
     logerror "Cannot create Lambda role"
     exit 1
fi

log "Sleeping 30 seconds to let the role being propagated by AWS"
sleep 30

log "Creating AWS Lambda function"
# https://docs.aws.amazon.com/lambda/latest/dg/python-package-create.html
cd ../../ccloud/fm-aws-lambda-sink/my-add-function
rm -f add.zip
zip add.zip add.py
cp add.zip /tmp/
# IAM is eventually consistent: Lambda can refuse a role created seconds ago ("The role defined for the function cannot be assumed by Lambda")
for attempt in 1 2 3 4 5 6 7 8 9 10
do
     if create_output=$(aws lambda create-function --function-name "$LAMBDA_FUNCTION_NAME" --zip-file fileb:///tmp/add.zip --handler add.lambda_handler --runtime python3.12 --role "$LAMBDA_ROLE" --tags "cflt_managed_by=user,cflt_managed_id=$USER" 2>&1)
     then
          echo "$create_output"
          break
     fi
     if [[ "$create_output" != *"cannot be assumed by Lambda"* ]] || [ $attempt -eq 10 ]
     then
          logerror "$create_output"
          exit 1
     fi
     log "⏳ Lambda cannot assume role $LAMBDA_ROLE_NAME yet, retrying in 10 seconds (attempt $attempt/10)"
     sleep 10
done
cd -

log "Attaching AWSLambdaBasicExecutionRole policy to $LAMBDA_ROLE_NAME (to be able to see logs in Cloudwatch)"
aws iam attach-role-policy --role-name $LAMBDA_ROLE_NAME --policy-arn arn:aws:iam::aws:policy/service-role/AWSLambdaBasicExecutionRole

function cleanup_cloud_resources {
  set +e
  log "Cleanup role and function"
  check_if_continue_before_cleanup
  aws iam detach-role-policy --role-name $LAMBDA_ROLE_NAME --policy-arn arn:aws:iam::aws:policy/service-role/AWSLambdaBasicExecutionRole
  aws iam delete-role --role-name $LAMBDA_ROLE_NAME
  aws lambda delete-function --function-name $LAMBDA_FUNCTION_NAME
}
trap cleanup_cloud_resources EXIT

bootstrap_ccloud_environment "aws" "$AWS_REGION"
ccloud_aws_connector_auth

set +e
playground topic delete --topic add-topic
sleep 3
playground topic create --topic add-topic --nb-partitions 1
set -e

log "Sending messages to topic add-topic"
playground topic produce -t add-topic --nb-messages 10 << 'EOF'
{
  "type": "record",
  "name": "myrecord",
  "fields": [
    {
      "name": "a",
      "type": "int"
    },
    {
      "name": "b",
      "type": "int"
    }
  ]
}
EOF

connector_name="LambdaSink_$USER"
set +e
playground connector delete --connector $connector_name > /dev/null 2>&1
set -e

log "Creating fully managed connector"
playground connector create-or-update --connector $connector_name << EOF
{
  "connector.class": "LambdaSink",
  "name": "$connector_name",
  "kafka.auth.mode": "KAFKA_API_KEY",
  "kafka.api.key": "$CLOUD_KEY",
  "kafka.api.secret": "$CLOUD_SECRET",
  "topics" : "add-topic",
  "aws.lambda.configuration.mode": "single",
  "aws.lambda.function.name" : "$LAMBDA_FUNCTION_NAME",
  "aws.lambda.invocation.type" : "sync",
  "aws.lambda.region": "$AWS_REGION",
  $AWS_CONNECTOR_AUTH_CONFIG,
  "behavior.on.error": "fail",
  "input.data.format": "AVRO",
  "tasks.max" : "1"
}
EOF
wait_for_ccloud_connector_up $connector_name 180

sleep 10

connectorId=$(get_ccloud_connector_lcc $connector_name)

log "Verifying topic success-$connectorId"
playground topic consume --topic success-$connectorId --min-expected-messages 10 --timeout 60

playground topic consume --topic error-$connectorId --min-expected-messages 0

log "Do you want to delete the fully managed connector $connector_name ?"
check_if_continue
playground connector delete --connector $connector_name
