
# 👾 Content

> [!TIP]
> **[👾 Open the examples page](/examples.md)**: search and filter every example (connectors, fully managed, ksqlDB, Flink, secured environments, security, brokers, CFK, clients, no credentials needed, CI passing), then pick its environment, versions and options, and copy the `playground run` command. Locally: `playground find-example --browse`.

The examples are grouped by area, the same way as [🗺️ Start from your area](/areas.md): each area page lists the questions you get, the command or example that answers each one, and the deep dives to read.

| Area | Examples in this page |
| --- | --- |
| [🔗 Connect](/area-connect.md) | self-managed connectors, fully managed connectors, custom connectors and SMTs, the dead letter queue, Connect logs and monitoring |
| [🖥️ Brokers, clients and observability](/area-core-observability.md) | brokers, transactions, partition reassignment, Tiered Storage, Cluster Linking, Replicator, MirrorMaker 2, Control Center, logs and monitoring, Java clients |
| [🌊 Streams, schemas and non-Java clients](/area-streams-schema-registry.md) | Schema Registry and schema formats, ksqlDB, Flink, Kafka Streams, .NET / JavaScript / Python / Go / Rust / C clients, REST Proxy |
| [🛡️ Platform, security and Cloud infra](/area-platform-security.md) | secured environments (SASL, SSL, Kerberos, LDAP, RBAC, OAuth), CFK, audit logs, security plugins, secrets, Confluent Cloud networking |

Looking for Confluent Cloud or commercial features across all areas? See [☁️ Confluent Cloud](/content?id=☁%EF%B8%8F-confluent-cloud) and [💸 Confluent Commercial](/content?id=💸-confluent-commercial) at the end of the page.

## 🔗 Connect

📖 Questions, commands and deep dives of this area: [🔗 Connect](/area-connect.md).

### 🔗 Connectors

Onprem (self-managed) connector examples support both Docker Compose and CFK (Confluent for Kubernetes) environments.

🔐 Many of the examples below talk to a real SaaS (Salesforce, Snowflake, ServiceNow, Zendesk, …) and expect their credentials in environment variables. Store them once, outside the repository, with `playground secrets set <NAME>`, and check what a given example needs with `playground secrets check -f <example.sh>`. An exported environment variable always wins over the store, so an existing `source secret.properties` keeps working. See [playground secrets](/playground%20secrets).

* <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/activemq.png" width="15"> [ActiveMQ Sink](https://github.com/vdesabou/kafka-docker-playground/tree/master/connect/connect-active-mq-sink) (also with 🔑 mTLS) :connect/connect-active-mq-sink:
* <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/activemq.png" width="15"> [ActiveMQ Source](https://github.com/vdesabou/kafka-docker-playground/tree/master/connect/connect-active-mq-source) (also with 🔑  mTLS) :connect/connect-active-mq-source:
* <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/cloudwatch_logs.svg" width="15"> [Amazon CloudWatch Logs Source](https://github.com/vdesabou/kafka-docker-playground/tree/master/connect/connect-aws-cloudwatch-logs-source) :connect/connect-aws-cloudwatch-logs-source:
* <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/cloudwatch_logs.svg" width="15"> [Amazon CloudWatch Metrics Sink](https://github.com/vdesabou/kafka-docker-playground/tree/master/connect/connect-aws-cloudwatch-metrics-sink) :connect/connect-aws-cloudwatch-metrics-sink:
* <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/dynamodb.svg" width="15"> [Amazon DynamoDB Sink](https://github.com/vdesabou/kafka-docker-playground/tree/master/connect/connect-aws-dynamodb-sink) (also with 🌐 proxy) :connect/connect-aws-dynamodb-sink:
* <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/kinesis.svg" width="15"> [Amazon Kinesis Source](https://github.com/vdesabou/kafka-docker-playground/tree/master/connect/connect-aws-kinesis-source) (also with 🌐 proxy) :connect/connect-aws-kinesis-source:
* <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/aws_redshift.png" width="15"> [Amazon Redshift Sink](https://github.com/vdesabou/kafka-docker-playground/tree/master/connect/connect-aws-redshift-sink) &nbsp; &nbsp; &nbsp; :connect/connect-aws-redshift-sink:
* <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/s3.png" width="15"> [Amazon S3 Sink](https://github.com/vdesabou/kafka-docker-playground/tree/master/connect/connect-aws-s3-sink) (also with 🌐 proxy) :connect/connect-aws-s3-sink:
* <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/s3.png" width="15"> [Amazon S3 Source](https://github.com/vdesabou/kafka-docker-playground/tree/master/connect/connect-aws-s3-source) :connect/connect-aws-s3-source:
* <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/sqs.svg" width="15"> [Amazon SQS Source](https://github.com/vdesabou/kafka-docker-playground/tree/master/connect/connect-aws-sqs-source) (also with 🌐 proxy) :connect/connect-aws-sqs-source:
* <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/tabular.png" width="15"> [Apache Iceberg Sink](https://github.com/vdesabou/kafka-docker-playground/tree/master/connect/connect-iceberg-sink) :connect/connect-iceberg-sink:
* <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/kudu.png" width="15"> [Apache Kudu Source](https://github.com/vdesabou/kafka-docker-playground/tree/master/connect/connect-kudu-source)  ![not tested](https://img.shields.io/badge/CI-not%20tested!-violet)
* <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/kudu.png" width="15"> [Apache Kudu Sink](https://github.com/vdesabou/kafka-docker-playground/tree/master/connect/connect-kudu-sink) :connect/connect-kudu-sink:
* <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/lambda.svg" width="15"> [AWS Lambda Sink](https://github.com/vdesabou/kafka-docker-playground/tree/master/connect/connect-aws-lambda-sink) :connect/connect-aws-lambda-sink:
* <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/appdynamics.png" width="15"> [AppDynamics Metrics sink](https://github.com/vdesabou/kafka-docker-playground/tree/master/connect/connect-appdynamics-metrics-sink) :connect/connect-appdynamics-metrics-sink:
* <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/blob_storage.png" width="15"> [Azure Blob Storage Sink](https://github.com/vdesabou/kafka-docker-playground/tree/master/connect/connect-azure-blob-storage-sink) (also with 🌐 proxy) :connect/connect-azure-blob-storage-sink:
* <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/blob_storage.png" width="15"> [Azure Blob Storage Source](https://github.com/vdesabou/kafka-docker-playground/tree/master/connect/connect-azure-blob-storage-source) (also with 🌐 proxy) :connect/connect-azure-blob-storage-source:
* <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/cosmosdb.png" width="15"> [Azure Cosmos DB Sink](https://github.com/vdesabou/kafka-docker-playground/tree/master/connect/connect-azure-cosmosdb-sink) :connect/connect-azure-cosmosdb-sink:
* <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/cosmosdb.png" width="15"> [Azure Cosmos DB Source](https://github.com/vdesabou/kafka-docker-playground/tree/master/connect/connect-azure-cosmosdb-source) :connect/connect-azure-cosmosdb-source:
* <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/azure.png" width="15"> [Azure Data Explorer (Kusto) Sink](https://github.com/vdesabou/kafka-docker-playground/tree/master/connect/connect-azure-data-explorer-kusto-sink) :connect/connect-azure-data-explorer-kusto-sink:
* <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/data_lake_gen1.png" width="15"> [Azure Data Lake Storage Gen2 Sink](https://github.com/vdesabou/kafka-docker-playground/tree/master/connect/connect-azure-data-lake-storage-gen2-sink) :connect/connect-azure-data-lake-storage-gen2-sink:
* <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/event_hubs.png" width="15"> [Azure Event Hubs Source](https://github.com/vdesabou/kafka-docker-playground/tree/master/connect/connect-azure-event-hubs-source) :connect/connect-azure-event-hubs-source:
* <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/azure_functions.png" width="15"> [Azure Functions Sink](https://github.com/vdesabou/kafka-docker-playground/tree/master/connect/connect-azure-functions-sink) :connect/connect-azure-functions-sink:
* <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/search.png" width="15"> [Azure Cognitive Search Sink](https://github.com/vdesabou/kafka-docker-playground/tree/master/connect/connect-azure-cognitive-search-sink) (also with 🌐 proxy) :connect/connect-azure-cognitive-search-sink:
* <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/service_bus.png" width="15"> [Azure Service Bus Source](https://github.com/vdesabou/kafka-docker-playground/tree/master/connect/connect-azure-service-bus-source) :connect/connect-azure-service-bus-source:
* <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/sql_data_warehouse.png" width="15"> [Azure Synapse Analytics Sink](https://github.com/vdesabou/kafka-docker-playground/tree/master/connect/connect-azure-synapse-analytics-sink) :connect/connect-azure-synapse-analytics-sink:
* <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/cassandra.png" width="15"> [Cassandra Sink](https://github.com/vdesabou/kafka-docker-playground/tree/master/connect/connect-cassandra-sink) :connect/connect-cassandra-sink:
* <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/clickhouse.png" width="15"> [ClickHouse Sink](https://github.com/vdesabou/kafka-docker-playground/tree/master/connect/connect-clickhouse-sink) :connect/connect-clickhouse-sink:
* <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/couchbase.svg" width="15"> [Couchbase Sink](https://github.com/vdesabou/kafka-docker-playground/tree/master/connect/connect-couchbase-sink) :connect/connect-couchbase-sink:
* <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/couchbase.svg" width="15"> [Couchbase Source](https://github.com/vdesabou/kafka-docker-playground/tree/master/connect/connect-couchbase-source) :connect/connect-couchbase-source:
* <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/databricks.png" width="15"> [Databricks Delta Lake table Sink](https://github.com/vdesabou/kafka-docker-playground/tree/master/connect/connect-databricks-delta-lake-sink) :connect/connect-databricks-delta-lake-sink:
* <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/datagen.png" width="15"> [Datagen Source](https://github.com/vdesabou/kafka-docker-playground/tree/master/connect/connect-datagen-source) :connect/connect-datagen-source:
* <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/sql_server.png" width="15"> [Debezium CDC Microsoft SQL Server Source](https://github.com/vdesabou/kafka-docker-playground/tree/master/connect/connect-debezium-sqlserver-source) (also with 🔑 SSL) :connect/connect-debezium-sqlserver-source:
* <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/mariadb.svg" width="15"> [Debezium CDC MariaDB Source](https://github.com/vdesabou/kafka-docker-playground/tree/master/connect/connect-debezium-mariadb-source) :connect/connect-debezium-mariadb-source:
* <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/mysql.png" width="15"> [Debezium CDC MySQL Source](https://github.com/vdesabou/kafka-docker-playground/tree/master/connect/connect-debezium-mysql-source) :connect/connect-debezium-mysql-source:
* <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/oracle_12.jpg" width="15"> [Debezium CDC Oracle 19 Source](https://github.com/vdesabou/kafka-docker-playground/tree/master/connect/connect-debezium-oracle19-source) ![not tested](https://img.shields.io/badge/CI-not%20tested!-violet)
* <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/postgresql.png" width="15"> [Debezium CDC PostgreSQL Source](https://github.com/vdesabou/kafka-docker-playground/tree/master/connect/connect-debezium-postgresql-source) (also with 🔑 SSL and mTLS) :connect/connect-debezium-postgresql-source:
* <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/mongodb.png" width="15"> [Debezium CDC MongoDB Source](https://github.com/vdesabou/kafka-docker-playground/tree/master/connect/connect-debezium-mongodb-source) (also with 🔑 SSL) :connect/connect-debezium-mongodb-source:
* <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/timescaledb.png" width="15"> [Debezium CDC TimescaleDB Source](https://github.com/vdesabou/kafka-docker-playground/tree/master/connect/connect-debezium-timescaledb-source) :connect/connect-debezium-timescaledb-source:
* <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/data_diode.png" width="15"> [Data Diode Sink](https://github.com/vdesabou/kafka-docker-playground/tree/master/connect/connect-datadiode-source-sink) :connect/connect-datadiode-source-sink:
* <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/data_diode.png" width="15"> [Data Diode Source](https://github.com/vdesabou/kafka-docker-playground/tree/master/connect/connect-datadiode-source-sink) :connect/connect-datadiode-source-sink:
* <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/datadog.png" height="15"> [Datadog Metrics Sink](https://github.com/vdesabou/kafka-docker-playground/tree/master/connect/connect-datadog-metrics-sink) :connect/connect-datadog-metrics-sink:
* <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/datadog.png" height="15"> [Datadog Logs Sink](https://github.com/vdesabou/kafka-docker-playground/tree/master/connect/connect-datadog-logs-sink) ![not tested](https://img.shields.io/badge/CI-not%20tested!-violet)
* <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/elasticsearch.png" width="15"> [ElasticSearch Sink](https://github.com/vdesabou/kafka-docker-playground/tree/master/connect/connect-elasticsearch-sink) :connect/connect-elasticsearch-sink:
* <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/elasticsearch.png" width="15"> [HTTP Sink with ElasticSearch v9](https://github.com/vdesabou/kafka-docker-playground/tree/master/connect/connect-http-elasticsearchv9-sink) :connect/connect-http-elasticsearchv9-sink:
* <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/elasticsearch.png" width="15"> [ElasticSearch Sink with Elastic Cloud](https://github.com/vdesabou/kafka-docker-playground/tree/master/connect/connect-elasticsearch-cloud-sink) ![not tested](https://img.shields.io/badge/CI-not%20tested!-violet)
* <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/filepulse.png" width="15"> [FilePulse Source](https://github.com/vdesabou/kafka-docker-playground/tree/master/connect/connect-filepulse-source) ![owner](https://img.shields.io/badge/-streamthoughts-blue) :connect/connect-filepulse-source:
* <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/spool_dir.png" width="15"> [FileStream Source](https://github.com/vdesabou/kafka-docker-playground/tree/master/connect/connect-filestream-source)
* <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/spool_dir.png" width="15"> [FileStream Sink](https://github.com/vdesabou/kafka-docker-playground/tree/master/connect/connect-filestream-sink)
* <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/ftps.png" height="15"> [FTPS Sink](https://github.com/vdesabou/kafka-docker-playground/tree/master/connect/connect-ftps-sink) ![not tested](https://img.shields.io/badge/CI-not%20tested!-violet)
* <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/ftps.png" height="15"> [FTPS Source](https://github.com/vdesabou/kafka-docker-playground/tree/master/connect/connect-ftps-source) ![not tested](https://img.shields.io/badge/CI-not%20tested!-violet)
* <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/pivotal_gemfire.png" width="15"> [Gemfire Sink](https://github.com/vdesabou/kafka-docker-playground/tree/master/connect/connect-pivotal-gemfire-sink) :connect/connect-pivotal-gemfire-sink:
* <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/github.png" width="15"> [Github Source](https://github.com/vdesabou/kafka-docker-playground/tree/master/connect/connect-github-source) :connect/connect-github-source:
* <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/bigquery.png" width="15"> [Google BigQuery Sink](https://github.com/vdesabou/kafka-docker-playground/tree/master/connect/connect-gcp-bigquery-sink) :connect/connect-gcp-bigquery-sink:
* <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/gcp_bigtable.png" width="15"> [Google Cloud BigTable Sink](https://github.com/vdesabou/kafka-docker-playground/tree/master/connect/connect-gcp-bigtable-sink) (also with 🌐 proxy) :connect/connect-gcp-bigtable-sink:
* <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/cloud_functions.png" width="15"> [Google Cloud Functions Sink](https://github.com/vdesabou/kafka-docker-playground/tree/master/connect/connect-gcp-cloud-functions-sink) :connect/connect-gcp-cloud-functions-sink:
* <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/gcp_pubsub.png" width="15"> [Google Cloud Pub/Sub Source](https://github.com/vdesabou/kafka-docker-playground/tree/master/connect/connect-gcp-pubsub-source) (also with 🌐 proxy) :connect/connect-gcp-pubsub-source:
* <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/gcp_pubsub.png" width="15"> [Google Cloud Pub/Sub Group Kafka Source](https://github.com/vdesabou/kafka-docker-playground/tree/master/connect/connect-gcp-google-pubsub-source) ![owner](https://img.shields.io/badge/-google-blue) :connect/connect-gcp-google-pubsub-source:
* <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/gcp_pubsub.png" width="15"> [Google Cloud Pub/Sub Group Kafka Sink](https://github.com/vdesabou/kafka-docker-playground/tree/master/connect/connect-gcp-google-pubsub-sink) ![owner](https://img.shields.io/badge/-google-blue) :connect/connect-gcp-google-pubsub-sink:
* <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/spanner.png" width="15"> [Google Cloud Spanner Sink](https://github.com/vdesabou/kafka-docker-playground/tree/master/connect/connect-gcp-spanner-sink) (also with 🌐 proxy) :connect/connect-gcp-spanner-sink:
* <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/gcs.png" width="15"> [Google Cloud Storage Sink](https://github.com/vdesabou/kafka-docker-playground/tree/master/connect/connect-gcp-gcs-sink) :connect/connect-gcp-gcs-sink:
* <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/gcs.png" width="15"> [Google Cloud Storage Source](https://github.com/vdesabou/kafka-docker-playground/tree/master/connect/connect-gcp-gcs-source) :connect/connect-gcp-gcs-source:
* <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/firebase.svg" width="15"> [Google Firebase Realtime Database Sink](https://github.com/vdesabou/kafka-docker-playground/tree/master/connect/connect-gcp-firebase-sink) :connect/connect-gcp-firebase-sink:
* <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/firebase.svg" width="15"> [Google Firebase Realtime Database Source](https://github.com/vdesabou/kafka-docker-playground/tree/master/connect/connect-gcp-firebase-source) :connect/connect-gcp-firebase-source:
* <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/hbase.png" width="15"> [HBase Sink](https://github.com/vdesabou/kafka-docker-playground/tree/master/connect/connect-hbase-sink) :connect/connect-hbase-sink:
* <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/hdfs_2.svg" width="15"> [HDFS 2 Source](https://github.com/vdesabou/kafka-docker-playground/tree/master/connect/connect-hdfs2-source) :connect/connect-hdfs2-source:
* <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/hdfs_2.svg" width="15"> [HDFS 3 Source](https://github.com/vdesabou/kafka-docker-playground/tree/master/connect/connect-hdfs3-source) :connect/connect-hdfs3-source:
* <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/hdfs_2.svg" width="15"> [HDFS 2 Sink](https://github.com/vdesabou/kafka-docker-playground/tree/master/connect/connect-hdfs2-sink) :connect/connect-hdfs2-sink:
* <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/hdfs_2.svg" width="15"> [HDFS 3 Sink](https://github.com/vdesabou/kafka-docker-playground/tree/master/connect/connect-hdfs3-sink) :connect/connect-hdfs3-sink:
* <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/http.png" width="15"> [HTTP Sink](https://github.com/vdesabou/kafka-docker-playground/tree/master/connect/connect-http-sink) :connect/connect-http-sink:
* <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/ibm_mq.png" width="15"> [IBM MQ Sink](https://github.com/vdesabou/kafka-docker-playground/tree/master/connect/connect-ibm-mq-sink) (also with 🔑 SSL and mTLS) :connect/connect-ibm-mq-sink:
* <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/ibm_mq.png" width="15"> [IBM MQ Source](https://github.com/vdesabou/kafka-docker-playground/tree/master/connect/connect-ibm-mq-source) (also with 🔑 SSL and mTLS) :connect/connect-ibm-mq-source:
* <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/ibm_mq.png" width="15"> [IBM MQ Sink (IBM's own version)](https://github.com/vdesabou/kafka-docker-playground/tree/master/connect/connect-ibm-messaging-mq-sink) :connect/connect-ibm-messaging-mq-sink:
* <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/ibm_mq.png" width="15"> [IBM MQ Source (IBM's own version)](https://github.com/vdesabou/kafka-docker-playground/tree/master/connect/connect-ibm-messaging-mq-source) :connect/connect-ibm-messaging-mq-source:
* <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/influxdb.svg" width="15"> [InfluxDB Sink](https://github.com/vdesabou/kafka-docker-playground/tree/master/connect/connect-influxdb-sink) :connect/connect-influxdb-sink:
* <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/influxdb.svg" width="15"> [InfluxDB Source](https://github.com/vdesabou/kafka-docker-playground/tree/master/connect/connect-influxdb-source) :connect/connect-influxdb-source:
* <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/aws_redshift.png" width="15"> [JDBC Amazon Redshift Source](https://github.com/vdesabou/kafka-docker-playground/tree/master/connect/connect-jdbc-aws-redshift-source) &nbsp; &nbsp; &nbsp; :connect/connect-jdbc-aws-redshift-source:
* <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/aws_redshift.png" width="15"> [JDBC Amazon Redshift Sink](https://github.com/vdesabou/kafka-docker-playground/tree/master/connect/connect-jdbc-aws-redshift-sink) &nbsp; &nbsp; &nbsp; :connect/connect-jdbc-aws-redshift-sink:
* <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/sql_data_warehouse.png" width="15"> [JDBC Azure Synapse Analytics Source](https://github.com/vdesabou/kafka-docker-playground/tree/master/connect/connect-azure-synapse-analytics-sink) :connect/connect-jdbc-azure-synapse-analytics-source:
* <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/cockroachdb.png" width="15"> [JDBC CockroachDB Source](https://github.com/vdesabou/kafka-docker-playground/tree/master/connect/connect-jdbc-cockroachdb-source) :connect/connect-jdbc-cockroachdb-source:
* <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/ibmdb2.png" width="15"> [JDBC IBM DB2 Sink](https://github.com/vdesabou/kafka-docker-playground/tree/master/connect/connect-jdbc-ibmdb2-sink) (also with 🔑 SSL) :connect/connect-jdbc-ibmdb2-sink:
* <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/ibmdb2.png" width="15"> [JDBC IBM DB2 Source](https://github.com/vdesabou/kafka-docker-playground/tree/master/connect/connect-jdbc-ibmdb2-source) (also with 🔑 SSL) :connect/connect-jdbc-ibmdb2-source:
* <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/bigquery.png" width="15"> [JDBC Google BigQuery Source](https://github.com/vdesabou/kafka-docker-playground/tree/master/connect/connect-jdbc-gcp-bigquery-source) :connect/connect-jdbc-gcp-bigquery-source:
* <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/mysql.png" width="15"> [JDBC MySQL Sink](https://github.com/vdesabou/kafka-docker-playground/tree/master/connect/connect-jdbc-mysql-sink) (also with 🔑 SSL and mTLS) :connect/connect-jdbc-mysql-sink:
* <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/mysql.png" width="15"> [JDBC MySQL Source](https://github.com/vdesabou/kafka-docker-playground/tree/master/connect/connect-jdbc-mysql-source) (also with 🔑 SSL and mTLS) :connect/connect-jdbc-mysql-source:
* <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/oracle_12.jpg" width="15"> [JDBC Oracle 19c Sink](https://github.com/vdesabou/kafka-docker-playground/tree/master/connect/connect-jdbc-oracle19-sink) (also with 🔑 SSL and mTLS) :connect/connect-jdbc-oracle19-sink:
* <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/oracle_12.jpg" width="15"> [JDBC Oracle 21c Sink](https://github.com/vdesabou/kafka-docker-playground/tree/master/connect/connect-jdbc-oracle21-sink) (also with 🔑 SSL and mTLS) :connect/connect-jdbc-oracle21-sink:
* <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/postgresql.png" width="15"> [JDBC PostGreSQL Sink](https://github.com/vdesabou/kafka-docker-playground/tree/master/connect/connect-jdbc-postgresql-sink) (also with 🔑 SSL and mTLS) :connect/connect-jdbc-postgresql-sink:
* <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/sql_server.png" width="15"> [JDBC Microsoft SQL Server Sink](https://github.com/vdesabou/kafka-docker-playground/tree/master/connect/connect-jdbc-sqlserver-sink) (also with 🔑 SSL) :connect/connect-jdbc-sqlserver-sink:
* <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/oracle_12.jpg" width="15"> [JDBC Oracle 19c Source](https://github.com/vdesabou/kafka-docker-playground/tree/master/connect/connect-jdbc-oracle19-source) (also with 🔑 SSL, mTLS and 🔐 Kerberos) :connect/connect-jdbc-oracle19-source:
* <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/oracle_12.jpg" width="15"> [JDBC Oracle 21c Source](https://github.com/vdesabou/kafka-docker-playground/tree/master/connect/connect-jdbc-oracle21-source) (also with 🔑 SSL and mTLS) :connect/connect-jdbc-oracle21-source:
* <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/postgresql.png" width="15"> [JDBC PostGreSQL Source](https://github.com/vdesabou/kafka-docker-playground/tree/master/connect/connect-jdbc-postgresql-source) (also with 🔑 SSL and mTLS) :connect/connect-jdbc-postgresql-source:
* <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/sap-hana.png" width="15"> [JDBC SAP HANA Sink](https://github.com/vdesabou/kafka-docker-playground/tree/master/connect/connect-jdbc-sap-hana-sink) :connect/connect-jdbc-sap-hana-sink:
* <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/sap-hana.png" width="15"> [JDBC SAP HANA Source](https://github.com/vdesabou/kafka-docker-playground/tree/master/connect/connect-jdbc-sap-hana-source) :connect/connect-jdbc-sap-hana-source:
* <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/singlestore.png" width="15"> [JDBC Singlestore Source](https://github.com/vdesabou/kafka-docker-playground/tree/master/connect/connect-jdbc-singlestore-source) :connect/connect-jdbc-singlestore-source:
* <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/mariadb.svg" width="15"> [JDBC MariaDB Source](https://github.com/vdesabou/kafka-docker-playground/tree/master/connect/connect-jdbc-mariadb-source) :connect/connect-jdbc-mariadb-source:
* <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/mariadb.svg" width="15"> [JDBC MariaDB Sink](https://github.com/vdesabou/kafka-docker-playground/tree/master/connect/connect-jdbc-mariadb-sink) :connect/connect-jdbc-mariadb-sink:
* <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/sql_server.png" width="15"> [JDBC Microsoft SQL Server Source](https://github.com/vdesabou/kafka-docker-playground/tree/master/connect/connect-jdbc-sqlserver-source) (also with 🔑 SSL) :connect/connect-jdbc-sqlserver-source:
* <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/snowflake.png" height="15">  [JDBC Snowflake Sink](https://github.com/vdesabou/kafka-docker-playground/tree/master/connect/connect-jdbc-snowflake-sink) :connect/connect-jdbc-snowflake-sink:
* <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/snowflake.png" height="15">  [JDBC Snowflake Source](https://github.com/vdesabou/kafka-docker-playground/tree/master/connect/connect-jdbc-snowflake-source) ![not tested](https://img.shields.io/badge/CI-not%20tested!-violet)
* <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/sybase.png" width="15"> [JDBC Sybase Sink](https://github.com/vdesabou/kafka-docker-playground/tree/master/connect/connect-jdbc-sybase-sink) :connect/connect-jdbc-sybase-sink:
* <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/sybase.png" width="15"> [JDBC Sybase Source](https://github.com/vdesabou/kafka-docker-playground/tree/master/connect/connect-jdbc-sybase-source) :connect/connect-jdbc-sybase-source:
* <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/vertica.png" width="15"> [JDBC Vertica Sink](https://github.com/vdesabou/kafka-docker-playground/tree/master/connect/connect-jdbc-vertica-sink) :connect/connect-jdbc-vertica-sink:
* <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/jira.png" width="15"> [JIRA Source](https://github.com/vdesabou/kafka-docker-playground/tree/master/connect/connect-jira-source) :connect/connect-jira-source:
* <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/activemq.png" width="15"> [JMS ActiveMQ Source](https://github.com/vdesabou/kafka-docker-playground/tree/master/connect/connect-jms-active-mq-source) :connect/connect-jms-active-mq-source:
* <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/activemq.png" width="15"> [JMS ActiveMQ Sink](https://github.com/vdesabou/kafka-docker-playground/tree/master/connect/connect-jms-active-mq-sink) :connect/connect-jms-active-mq-sink:
* <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/lensesio.png" width="15"> [Lenses JMS ActiveMQ Source](https://github.com/vdesabou/kafka-docker-playground/tree/master/connect/connect-lenses-active-mq-source) :connect/connect-lenses-active-mq-source:
* <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/solace.png" width="15"> [JMS Solace Sink](https://github.com/vdesabou/kafka-docker-playground/tree/master/connect/connect-jms-solace-sink) :connect/connect-jms-solace-sink:
* <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/solace.png" width="15"> [JMS Solace Source](https://github.com/vdesabou/kafka-docker-playground/tree/master/connect/connect-jms-solace-source) :connect/connect-jms-solace-source:
* <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/tibco_ems.png" width="15"> [JMS TIBCO EMS Sink](https://github.com/vdesabou/kafka-docker-playground/tree/master/connect/connect-jms-tibco-sink) :connect/connect-jms-tibco-sink:
* <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/tibco_ems.png" width="15"> [JMS TIBCO EMS Source](https://github.com/vdesabou/kafka-docker-playground/tree/master/connect/connect-jms-tibco-source) :connect/connect-jms-tibco-source:
* <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/weblogic.png" width="15"> [JMS Oracle Weblogic Sink](https://github.com/vdesabou/kafka-docker-playground/tree/master/connect/connect-jms-weblogic-sink) :connect/connect-jms-weblogic-sink:
* <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/weblogic.png" width="15"> [JMS Oracle Weblogic Source](https://github.com/vdesabou/kafka-docker-playground/tree/master/connect/connect-jms-weblogic-source) :connect/connect-jms-weblogic-source:
* <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/oracle_12.jpg" width="15"> [JMS Oracle 19c AQ Sink](https://github.com/vdesabou/kafka-docker-playground/tree/master/connect/connect-jms-oracle19-sink) :connect/connect-jms-oracle19-sink:
* <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/oracle_12.jpg" width="15"> [JMS Oracle 19c AQ Source](https://github.com/vdesabou/kafka-docker-playground/tree/master/connect/connect-jms-oracle19-source) :connect/connect-jms-oracle19-source:
* <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/oracle_12.jpg" width="15"> [JMS Oracle 21c AQ Sink](https://github.com/vdesabou/kafka-docker-playground/tree/master/connect/connect-jms-oracle21-sink) :connect/connect-jms-oracle21-sink:
* <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/oracle_12.jpg" width="15"> [JMS Oracle 21c AQ Source](https://github.com/vdesabou/kafka-docker-playground/tree/master/connect/connect-jms-oracle21-source) :connect/connect-jms-oracle21-source:
* <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/mapr.png" height="15"> [Mapr Sink](https://github.com/vdesabou/kafka-docker-playground/tree/master/connect/connect-mapr-sink) ![not tested](https://img.shields.io/badge/CI-not%20tested!-violet)
* <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/minio.png" height="15"> [Minio Sink](https://github.com/vdesabou/kafka-docker-playground/tree/master/connect/connect-minio-s3-sink) :connect/connect-minio-s3-sink:
* <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/mongodb.png" width="15"> [MongoDB Sink](https://github.com/vdesabou/kafka-docker-playground/tree/master/connect/connect-mongodb-sink) (also with 🔑 SSL) :connect/connect-mongodb-sink:
* <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/mongodb.png" width="15"> [MongoDB Source](https://github.com/vdesabou/kafka-docker-playground/tree/master/connect/connect-mongodb-source) (also with 🔑 SSL) :connect/connect-mongodb-source:
* <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/mqtt.png" width="15"> [MQTT Sink](https://github.com/vdesabou/kafka-docker-playground/tree/master/connect/connect-mqtt-sink) :connect/connect-mqtt-sink:
* <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/mqtt.png" width="15"> [MQTT Source](https://github.com/vdesabou/kafka-docker-playground/tree/master/connect/connect-mqtt-source) :connect/connect-mqtt-source:
* <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/netezza.png" width="15"> [Netezza Sink](https://github.com/vdesabou/kafka-docker-playground/tree/master/connect/connect-netezza-sink) :connect/connect-netezza-sink:
* <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/omnisci.png" width="15"> [HEAVY-AI (Formerly OmniSci) Sink](https://github.com/vdesabou/kafka-docker-playground/tree/master/connect/connect-heavy-ai-sink) :connect/connect-heavy-ai-sink:
* <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/oracle_12.jpg" width="15"> [Oracle 19c CDC Source](https://github.com/vdesabou/kafka-docker-playground/tree/master/connect/connect-cdc-oracle19-source) (also with 🔑 SSL, mTLS and 🔐 Kerberos) :connect/connect-cdc-oracle19-source:
* <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/oracle_12.jpg" width="15"> [Oracle 19c XStream CDC Source](https://github.com/vdesabou/kafka-docker-playground/tree/master/connect/connect-cdc-xstream-oracle19-source) (also with 🔑 SSL) :connect/connect-cdc-xstream-oracle19-source:
* <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/oracle_12.jpg" width="15"> [Oracle 21c CDC Source](https://github.com/vdesabou/kafka-docker-playground/tree/master/connect/connect-cdc-oracle21-source) (also with 🔑 SSL and mTLS) :connect/connect-cdc-oracle21-source:
* <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/weblogic.png" width="15"> [Oracle Weblogic Source](https://github.com/vdesabou/kafka-docker-playground/tree/master/connect/connect-weblogic-source) ![not tested](https://img.shields.io/badge/CI-not%20tested!-violet)
* <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/pagerduty.png" width="15"> [PagerDuty Sink](https://github.com/vdesabou/kafka-docker-playground/tree/master/connect/connect-pagerduty-sink) (also with 🌐 proxy) :connect/connect-pagerduty-sink:
* <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/prometheus.png" height="15">  [Prometheus Sink](https://github.com/vdesabou/kafka-docker-playground/tree/master/connect/connect-prometheus-sink) :connect/connect-prometheus-sink:
* <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/rabbitmq.svg" width="15"> [RabbitMQ Sink](https://github.com/vdesabou/kafka-docker-playground/tree/master/connect/connect-rabbitmq-sink) (also with 🔑 SSL) :connect/connect-rabbitmq-sink:
* <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/rabbitmq.svg" width="15">  [RabbitMQ Source](https://github.com/vdesabou/kafka-docker-playground/tree/master/connect/connect-rabbitmq-source) (also with 🔑 SSL) :connect/connect-rabbitmq-source:
* <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/redis.png" width="15"> [Redis Sink](https://github.com/vdesabou/kafka-docker-playground/tree/master/connect/connect-redis-sink) :connect/connect-redis-sink:
* <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/sap-hana.png" width="15"> [SAP HANA Sink](https://github.com/vdesabou/kafka-docker-playground/tree/master/connect/connect-sap-hana-sink) :connect/connect-sap-hana-sink:
* <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/salesforce.png" height="15"> [SalesForce Bulk API Sink](https://github.com/vdesabou/kafka-docker-playground/tree/master/connect/connect-salesforce-bulkapi-sink) (also with 🌐 proxy) :connect/connect-salesforce-bulkapi-sink:
* <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/salesforce.png" height="15"> [SalesForce Bulk API Source](https://github.com/vdesabou/kafka-docker-playground/tree/master/connect/connect-salesforce-bulkapi-source) (also with 🌐 proxy) :connect/connect-salesforce-bulkapi-source:
* <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/salesforce.png" height="15"> [SalesForce CDC Source](https://github.com/vdesabou/kafka-docker-playground/tree/master/connect/connect-salesforce-cdc-source) (also with 🌐 proxy) :connect/connect-salesforce-cdc-source:
* <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/salesforce.png" height="15"> [SalesForce Platform Events Sink](https://github.com/vdesabou/kafka-docker-playground/tree/master/connect/connect-salesforce-platform-events-sink) (also with 🌐 proxy) :connect/connect-salesforce-platform-events-sink:
* <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/salesforce.png" height="15"> [SalesForce Platform Events Source](https://github.com/vdesabou/kafka-docker-playground/tree/master/connect/connect-salesforce-platform-events-source) (also with 🌐 proxy) :connect/connect-salesforce-platform-events-source:
* <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/salesforce.png" height="15"> [SalesForce PushTopics Source](https://github.com/vdesabou/kafka-docker-playground/tree/master/connect/connect-salesforce-pushtopics-source) (also with 🌐 proxy) :connect/connect-salesforce-pushtopics-source:
* <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/salesforce.png" height="15"> [SalesForce SObject Sink](https://github.com/vdesabou/kafka-docker-playground/tree/master/connect/connect-salesforce-sobject-sink) (also with 🌐 proxy) :connect/connect-salesforce-sobject-sink:
* <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/servicenow.png" width="15"> [ServiceNow Sink](https://github.com/vdesabou/kafka-docker-playground/tree/master/connect/connect-servicenow-sink) (also with 🌐 proxy) :connect/connect-servicenow-sink:
* <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/servicenow.png" width="15"> [ServiceNow Source](https://github.com/vdesabou/kafka-docker-playground/tree/master/connect/connect-servicenow-source) (also with 🌐 proxy) :connect/connect-servicenow-source:
* <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/sftp.png" width="15"> [SFTP Sink](https://github.com/vdesabou/kafka-docker-playground/tree/master/connect/connect-sftp-sink) (also with 🔑 Kerberos) :connect/connect-sftp-sink:
* <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/sftp.png" width="15"> [SFTP Source](https://github.com/vdesabou/kafka-docker-playground/tree/master/connect/connect-sftp-source) (also with 🔑 Kerberos) :connect/connect-sftp-source:
* <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/singlestore.png" width="15"> [Singlestore Sink](https://github.com/vdesabou/kafka-docker-playground/tree/master/connect/connect-singlestore-sink) :connect/connect-singlestore-sink:
* <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/snmp_trap.png" width="15"> [SNMP Trap Source](https://github.com/vdesabou/kafka-docker-playground/tree/master/connect/connect-snmp-source) :connect/connect-snmp-source:
* <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/snowflake.png" height="15">  [Snowflake Sink](https://github.com/vdesabou/kafka-docker-playground/tree/master/connect/connect-snowflake-sink) (also with 🌐 proxy) :connect/connect-snowflake-sink:
* <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/solace.png" width="15"> [Solace Sink](https://github.com/vdesabou/kafka-docker-playground/tree/master/connect/connect-solace-sink) :connect/connect-solace-sink:
* <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/solace.png" width="15"> [Solace Source](https://github.com/vdesabou/kafka-docker-playground/tree/master/connect/connect-solace-source) :connect/connect-solace-source:
* <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/splunk.png" width="15"> [Splunk Sink](https://github.com/vdesabou/kafka-docker-playground/tree/master/connect/connect-splunk-sink) :connect/connect-splunk-sink:
* <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/splunk.png" width="15"> [Splunk Source](https://github.com/vdesabou/kafka-docker-playground/tree/master/connect/connect-splunk-source) :connect/connect-splunk-source:
* <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/splunk.png" width="15"> [Splunk S2S Source](https://github.com/vdesabou/kafka-docker-playground/tree/master/connect/connect-splunk-s2s-source) :connect/connect-splunk-s2s-source:
* <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/spool_dir.png" width="15"> [Spool Dir Source](https://github.com/vdesabou/kafka-docker-playground/tree/master/connect/connect-spool-dir-source) :connect/connect-spool-dir-source:
* <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/syslog.png" width="15"> [Syslog Source](https://github.com/vdesabou/kafka-docker-playground/tree/master/connect/connect-syslog-source) :connect/connect-syslog-source:
* <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/tibco_ems.png" width="15"> [TIBCO EMS Sink](https://github.com/vdesabou/kafka-docker-playground/tree/master/connect/connect-tibco-sink) :connect/connect-tibco-sink:
* <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/tibco_ems.png" width="15"> [TIBCO EMS Source](https://github.com/vdesabou/kafka-docker-playground/tree/master/connect/connect-tibco-source) :connect/connect-tibco-source:
* <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/vertica.png" width="15"> [Vertica Sink](https://github.com/vdesabou/kafka-docker-playground/tree/master/connect/connect-vertica-sink) :connect/connect-vertica-sink:
* <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/zendesk.png" width="15"> [Zendesk Source](https://github.com/vdesabou/kafka-docker-playground/tree/master/connect/connect-zendesk-source) :connect/connect-zendesk-source:

\* You can change default connector version by setting `CONNECTOR_TAG` environment variable before starting a test, get more details [here](https://kafka-docker-playground.io/#/how-to-use?id=🔗-for-connectors)

🚨 Unavailable examples are:

  - [Teradata Sink and Source](https://docs.confluent.io/kafka-connectors/teradata/current/index.html) as there is no Teradata database docker image: [Confluent's own setup page](https://docs.confluent.io/kafka-connectors/teradata/current/tde_setup.html) documents a [Teradata Vantage Express VM](https://downloads.teradata.com/download/database/teradata-express-for-vmware-player) (VMware, VirtualBox or UTM, Teradata login required, 4GB+ of memory), which cannot run in docker compose nor on CI runners

#### 🔂 Standalone connector examples

* <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/sql_server.png" width="15"> Self Managed example with [Debezium CDC Microsoft SQL Server Source](https://github.com/vdesabou/kafka-docker-playground/blob/master/connect/connect-debezium-sqlserver-source/debezium-sqlserver-source-standalone-worker.sh)

#### ➕ Other connector examples

- 👬 [Separate principals](https://docs.confluent.io/current/connect/security.html#separate-principals) when using connectors: [example with SFTP source](https://github.com/vdesabou/kafka-docker-playground/tree/master/other/connect-override-policy-sftp-source) :other/connect-override-policy-sftp-source:
- 🏦 [Connect Centralized License](https://github.com/vdesabou/kafka-docker-playground/tree/master/ccloud/connect-centralized-license)
- 🍥 [SMT tests covering all Confluent Platform-supported transforms](https://github.com/vdesabou/kafka-docker-playground/tree/master/connect/connect-testing-smt)
- 🧪 [Test a transform chain step by step with playground connector smt test](https://github.com/vdesabou/kafka-docker-playground/tree/master/connect/connect-testing-smt-filestream-sink)
- 🔤 [DNS faults: an HTTP sink whose server no longer resolves](https://github.com/vdesabou/kafka-docker-playground/tree/master/other/dns-faults) (`UnknownHostException`: the task fails, a restart is needed) with `playground debug dns` :other/dns-faults:
- 📬 [How to process DLQ records with a sink connector](https://github.com/vdesabou/kafka-docker-playground/tree/master/other/reprocess-dlq-messages-with-sink-connector), or replay them with `playground topic dlq replay` :other/reprocess-dlq-messages-with-sink-connector:
- 📃 [How to write connect logs to a kafka topic](https://github.com/vdesabou/kafka-docker-playground/tree/master/other/write-logs-to-topic) with the log4j2 Kafka appender (CP 8+) or KafkaLog4jAppender (CP 7) :other/write-logs-to-topic:
- 🕵️‍♀️ [Kafka Connect Sink Monitoring Demo](https://github.com/vdesabou/kafka-docker-playground/tree/master/other/monitoring-sink-latency) Showcase different Kafka Connect Sink troubleshooting scenarios ![not tested](https://img.shields.io/badge/CI-not%20tested!-violet)
- 💱 [Kafka Connect JSONata Transform](https://github.com/vdesabou/kafka-docker-playground/tree/master/other/kafka-connect-jsonata) :other/kafka-connect-jsonata:
- 👽 [KIP-1054: Support external schemas in JSONConverter](https://github.com/vdesabou/kafka-docker-playground/tree/master/connect/connect-external-schemas-in-json-converter)  ![not tested](https://img.shields.io/badge/CI-not%20tested!-violet)
- 👊 [Integrate syslogs to detect SSH failure connections](https://github.com/vdesabou/kafka-docker-playground/tree/master/other/syslog-logstash-ksqldb) using Syslog source connector, LogStash and ksqlDB :other/syslog-logstash-ksqldb:
- 🧬 [Confluent Cloud example of connector getting data from Audit Log cluster](https://github.com/vdesabou/kafka-docker-playground/tree/master/ccloud/audit-log-connector/) :ccloud/audit-log-connector:

### 🤖 Fully-Managed Connectors

  - <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/activemq.png" width="15"> [ActiveMQ Source](https://github.com/vdesabou/kafka-docker-playground/tree/master/ccloud/fm-active-mq-source) :ccloud/fm-active-mq-source:
  - <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/cloudwatch_logs.svg" width="15"> [Amazon CloudWatch Logs Source](https://github.com/vdesabou/kafka-docker-playground/tree/master/ccloud/fm-aws-cloudwatch-logs-source) :ccloud/fm-aws-cloudwatch-logs-source:
  - <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/cloudwatch_logs.svg" width="15"> [Amazon CloudWatch Metrics Sink](https://github.com/vdesabou/kafka-docker-playground/tree/master/ccloud/fm-aws-cloudwatch-metrics-sink) :ccloud/fm-aws-cloudwatch-metrics-sink:
  - <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/dynamodb.svg" width="15"> [Amazon DynamoDB CDC Source](https://github.com/vdesabou/kafka-docker-playground/tree/master/ccloud/fm-aws-dynamodb-cdc-source) :ccloud/fm-aws-dynamodb-cdc-source:
  - <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/dynamodb.svg" width="15"> [Amazon DynamoDB Sink](https://github.com/vdesabou/kafka-docker-playground/tree/master/ccloud/fm-aws-dynamodb-sink) :ccloud/fm-aws-dynamodb-sink:
  - <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/kinesis.svg" width="15"> [Amazon Kinesis Source](https://github.com/vdesabou/kafka-docker-playground/tree/master/ccloud/fm-aws-kinesis-source) :ccloud/fm-aws-kinesis-source:
  - <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/lambda.svg" width="15"> [AWS Lambda Sink](https://github.com/vdesabou/kafka-docker-playground/tree/master/ccloud/fm-aws-lambda-sink) :ccloud/fm-aws-lambda-sink:
  - <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/aws_redshift.png" width="15"> [Amazon Redshift Sink](https://github.com/vdesabou/kafka-docker-playground/tree/master/ccloud/fm-aws-redshift-sink) :ccloud/fm-aws-redshift-sink:
  - <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/s3.png" width="15"> [Amazon S3 Sink](https://github.com/vdesabou/kafka-docker-playground/tree/master/ccloud/fm-aws-s3-sink) :ccloud/fm-aws-s3-sink:
  - <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/s3.png" width="15"> [Amazon S3 Source](https://github.com/vdesabou/kafka-docker-playground/tree/master/ccloud/fm-aws-s3-source) :ccloud/fm-aws-s3-source:
  - <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/sqs.svg" width="15"> [Amazon SQS Source](https://github.com/vdesabou/kafka-docker-playground/tree/master/ccloud/fm-aws-sqs-source) :ccloud/fm-aws-sqs-source:
  * <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/blob_storage.png" width="15"> [Azure Blob Storage Source](https://github.com/vdesabou/kafka-docker-playground/tree/master/ccloud/fm-azure-blob-storage-source) :ccloud/fm-azure-blob-storage-source:
  - <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/blob_storage.png" width="15"> [Azure Blob Storage Sink](https://github.com/vdesabou/kafka-docker-playground/tree/master/ccloud/fm-azure-blob-storage-sink) :ccloud/fm-azure-blob-storage-sink:
  - <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/search.png" width="15"> [Azure Cognitive Search Sink](https://github.com/vdesabou/kafka-docker-playground/tree/master/ccloud/fm-azure-cognitive-search-sink) :ccloud/fm-azure-cognitive-search-sink:
  - <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/cosmosdb.png" width="15"> [Azure Cosmos DB Sink](https://github.com/vdesabou/kafka-docker-playground/tree/master/ccloud/fm-azure-cosmosdb-sink) :ccloud/fm-azure-cosmosdb-sink:
  - <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/cosmosdb.png" width="15"> [Azure Cosmos DB V2 Sink](https://github.com/vdesabou/kafka-docker-playground/tree/master/ccloud/fm-azure-cosmosdb-v2-sink) :ccloud/fm-azure-cosmosdb-v2-sink:
  - <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/cosmosdb.png" width="15"> [Azure Cosmos DB Source](https://github.com/vdesabou/kafka-docker-playground/tree/master/ccloud/fm-azure-cosmosdb-source) :ccloud/fm-azure-cosmosdb-source:
  - <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/cosmosdb.png" width="15"> [Azure Cosmos DB V2 Source](https://github.com/vdesabou/kafka-docker-playground/tree/master/ccloud/fm-azure-cosmosdb-v2-source) :ccloud/fm-azure-cosmosdb-v2-source:
  - <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/azure.png" width="15"> [Azure Data Explorer (Kusto) Database Sink](https://github.com/vdesabou/kafka-docker-playground/tree/master/ccloud/fm-azure-data-explorer-kusto-sink) :ccloud/fm-azure-data-explorer-kusto-sink:
  - <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/data_lake_gen1.png" width="15"> [Azure Data Lake Storage Gen2 Sink](https://github.com/vdesabou/kafka-docker-playground/tree/master/ccloud/fm-azure-data-lake-storage-gen2-sink) :ccloud/fm-azure-data-lake-storage-gen2-sink:
  - <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/event_hubs.png" width="15"> [Azure Event Hubs Source](https://github.com/vdesabou/kafka-docker-playground/tree/master/ccloud/fm-azure-event-hubs-source) :ccloud/fm-azure-event-hubs-source:
  - <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/azure_functions.png" width="15"> [Azure Functions Sink](https://github.com/vdesabou/kafka-docker-playground/tree/master/ccloud/fm-azure-functions-sink) :ccloud/fm-azure-functions-sink:
  - <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/azure_loganalytics.png" width="15"> [Azure Log Analytics Sink](https://github.com/vdesabou/kafka-docker-playground/tree/master/ccloud/fm-azure-log-analytics-sink) :ccloud/fm-azure-log-analytics-sink:
  - <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/azure_loganalytics.png" width="15"> [Azure Log Analytics V2 Sink](https://github.com/vdesabou/kafka-docker-playground/tree/master/ccloud/fm-azure-log-analytics-v2-sink) :ccloud/fm-azure-log-analytics-v2-sink:
  - <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/service_bus.png" width="15"> [Azure Service Bus Source](https://github.com/vdesabou/kafka-docker-playground/tree/master/ccloud/fm-azure-service-bus-source) :ccloud/fm-azure-service-bus-source:
  - <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/sql_data_warehouse.png" width="15"> [Azure Synapse Analytics Sink](https://github.com/vdesabou/kafka-docker-playground/tree/master/ccloud/fm-azure-synapse-analytics-sink) :ccloud/fm-azure-synapse-analytics-sink:
  - <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/chromadb.png" width="15"> [ChromaDB Sink](https://github.com/vdesabou/kafka-docker-playground/tree/master/ccloud/fm-chromadb-sink) :ccloud/fm-chromadb-sink:
  - <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/clickhouse.png" width="15"> [ClickHouse Sink](https://github.com/vdesabou/kafka-docker-playground/tree/master/ccloud/fm-clickhouse-sink) :ccloud/fm-clickhouse-sink:
  - <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/couchbase.svg" width="15"> [Couchbase Sink](https://github.com/vdesabou/kafka-docker-playground/tree/master/ccloud/fm-couchbase-sink) :ccloud/fm-couchbase-sink:
  - <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/couchbase.svg" width="15"> [Couchbase Source](https://github.com/vdesabou/kafka-docker-playground/tree/master/ccloud/fm-couchbase-source) :ccloud/fm-couchbase-source:
  - <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/databricks.png" width="15"> [Databricks Delta Lake table Sink](https://github.com/vdesabou/kafka-docker-playground/tree/master/ccloud/fm-databricks-delta-lake-sink) :ccloud/fm-databricks-delta-lake-sink:
  - <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/datagen.png" width="15"> [Datagen Source](https://github.com/vdesabou/kafka-docker-playground/tree/master/ccloud/fm-datagen-source) :ccloud/fm-datagen-source:
  - <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/cassandra.png" width="15"> [DataStax Sink](https://github.com/vdesabou/kafka-docker-playground/tree/master/ccloud/fm-datastax-sink) :ccloud/fm-datastax-sink:
  - <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/datadog.png" height="15"> [Datadog Metrics Sink](https://github.com/vdesabou/kafka-docker-playground/tree/master/ccloud/fm-datadog-metrics-sink) :ccloud/fm-datadog-metrics-sink:
  - <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/sql_server.png" width="15"> [Debezium CDC Microsoft SQL Server V2 Source](https://github.com/vdesabou/kafka-docker-playground/tree/master/ccloud/fm-debezium-sqlserver-v2-source) (also with 🔑 SSL) :ccloud/fm-debezium-sqlserver-v2-source:
  - <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/mariadb.svg" width="15"> [Debezium CDC MariaDB Source](https://github.com/vdesabou/kafka-docker-playground/tree/master/ccloud/fm-debezium-mariadb-source) :ccloud/fm-debezium-mariadb-source:
  - <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/mongodb.png" width="15"> [Debezium CDC MongoDB Source](https://github.com/vdesabou/kafka-docker-playground/tree/master/ccloud/fm-debezium-mongodb-source) (also with 🔑 SSL) :ccloud/fm-debezium-mongodb-source:
  - <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/mysql.png" width="15"> [Debezium CDC MySQL V2 Source](https://github.com/vdesabou/kafka-docker-playground/tree/master/ccloud/fm-debezium-mysql-v2-source) :ccloud/fm-debezium-mysql-v2-source:
  - <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/postgresql.png" width="15"> [Debezium CDC PostgreSQL V2 Source](https://github.com/vdesabou/kafka-docker-playground/tree/master/ccloud/fm-debezium-postgresql-v2-source) :ccloud/fm-debezium-postgresql-v2-source:
  - <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/spanner.png" width="15"> [Debezium CDC Google Cloud Spanner Source](https://github.com/vdesabou/kafka-docker-playground/tree/master/ccloud/fm-debezium-gcp-spanner-source) :ccloud/fm-debezium-gcp-spanner-source:
  - <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/elasticsearch.png" width="15"> [ElasticSearch Sink](https://github.com/vdesabou/kafka-docker-playground/tree/master/ccloud/fm-elasticsearch-sink) :ccloud/fm-elasticsearch-sink:
  - <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/elasticsearch.png" width="15"> [ElasticSearch V2 Sink](https://github.com/vdesabou/kafka-docker-playground/tree/master/ccloud/fm-elasticsearch-v2-sink) :ccloud/fm-elasticsearch-v2-sink:
  - <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/github.png" width="15"> [Github Source](https://github.com/vdesabou/kafka-docker-playground/tree/master/ccloud/fm-github-source) :ccloud/fm-github-source:
  - <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/bigquery.png" width="15"> [Google BigQuery Source (JDBC)](https://github.com/vdesabou/kafka-docker-playground/tree/master/ccloud/fm-gcp-bigquery-source) :ccloud/fm-gcp-bigquery-source:
  - <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/bigquery.png" width="15"> [Google BigQuery V2 Sink](https://github.com/vdesabou/kafka-docker-playground/tree/master/ccloud/fm-gcp-bigquery-v2-sink) :ccloud/fm-gcp-bigquery-v2-sink:
  - <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/gcp_bigtable.png" width="15"> [Google Cloud BigTable Sink](https://github.com/vdesabou/kafka-docker-playground/tree/master/ccloud/fm-gcp-bigtable-sink) :ccloud/fm-gcp-bigtable-sink:
  - <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/firestore.png" width="15"> [Google Cloud Firestore Sink](https://github.com/vdesabou/kafka-docker-playground/tree/master/ccloud/fm-gcp-firestore-sink) :ccloud/fm-gcp-firestore-sink:
  - <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/cloud_functions.png" width="15"> [Google Cloud Functions Gen 2 Sink](https://github.com/vdesabou/kafka-docker-playground/tree/master/ccloud/fm-gcp-cloud-functions-gen2-sink) :ccloud/fm-gcp-cloud-functions-gen2-sink:
  - <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/spanner.png" width="15"> [Google Cloud Spanner Sink](https://github.com/vdesabou/kafka-docker-playground/tree/master/ccloud/fm-gcp-spanner-sink) :ccloud/fm-gcp-spanner-sink:
  - <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/gcs.png" width="15"> [Google Cloud Storage Sink](https://github.com/vdesabou/kafka-docker-playground/tree/master/ccloud/fm-gcp-gcs-sink) :ccloud/fm-gcp-gcs-sink:
  - <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/gcs.png" width="15"> [Google Cloud Storage Source](https://github.com/vdesabou/kafka-docker-playground/tree/master/ccloud/fm-gcp-gcs-source) :ccloud/fm-gcp-gcs-source:
  - <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/gcp_pubsub.png" width="15"> [Google Cloud Pub/Sub Source](https://github.com/vdesabou/kafka-docker-playground/tree/master/ccloud/fm-gcp-pubsub-source) :ccloud/fm-gcp-pubsub-source:
  - <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/http.png" width="15"> [HTTP Sink](https://github.com/vdesabou/kafka-docker-playground/tree/master/ccloud/fm-http-sink) :ccloud/fm-http-sink:
  - <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/http.png" width="15"> [HTTP V2 Sink](https://github.com/vdesabou/kafka-docker-playground/tree/master/ccloud/fm-http-v2-sink) :ccloud/fm-http-v2-sink:
  - <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/http.png" width="15"> [HTTP Source](https://github.com/vdesabou/kafka-docker-playground/tree/master/ccloud/fm-http-source) :ccloud/fm-http-source:
  - <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/http.png" width="15"> [HTTP V2 Source](https://github.com/vdesabou/kafka-docker-playground/tree/master/ccloud/fm-http-v2-source) :ccloud/fm-http-v2-source:
  - <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/ibm_mq.png" width="15"> [IBM MQ Source](https://github.com/vdesabou/kafka-docker-playground/tree/master/ccloud/fm-ibm-mq-source) (also with 🔑 SSL) :ccloud/fm-ibm-mq-source:
  - <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/ibm_mq.png" width="15"> [IBM MQ Sink](https://github.com/vdesabou/kafka-docker-playground/tree/master/ccloud/fm-ibm-mq-sink) (also with 🔑 SSL) :ccloud/fm-ibm-mq-sink:
  - <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/influxdb.svg" width="15"> [InfluxDB 2 Source](https://github.com/vdesabou/kafka-docker-playground/tree/master/ccloud/fm-influxdb2-source) :ccloud/fm-influxdb2-source:
  - <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/influxdb.svg" width="15"> [InfluxDB 2 Sink](https://github.com/vdesabou/kafka-docker-playground/tree/master/ccloud/fm-influxdb2-sink) :ccloud/fm-influxdb2-sink:
  - <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/influxdb.svg" width="15"> [InfluxDB 3 Sink](https://github.com/vdesabou/kafka-docker-playground/tree/master/ccloud/fm-influxdb3-sink) :ccloud/fm-influxdb3-sink:
  - <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/ibmdb2.png" width="15"> [JDBC IBM DB2 Source](https://github.com/vdesabou/kafka-docker-playground/tree/master/ccloud/fm-jdbc-ibmdb2-source) (also with 🔑 SSL) :ccloud/fm-jdbc-ibmdb2-source:
  - <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/sql_server.png" width="15"> [JDBC Microsoft SQL Server Sink](https://github.com/vdesabou/kafka-docker-playground/tree/master/ccloud/fm-jdbc-sqlserver-sink) :ccloud/fm-jdbc-sqlserver-sink:
  - <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/sql_server.png" width="15"> [JDBC Microsoft SQL Server Source](https://github.com/vdesabou/kafka-docker-playground/tree/master/ccloud/fm-jdbc-sqlserver-source) :ccloud/fm-jdbc-sqlserver-source:
  - <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/mysql.png" width="15"> [JDBC MySQL Source](https://github.com/vdesabou/kafka-docker-playground/tree/master/ccloud/fm-jdbc-mysql-source) (also with 🔑 SSL) :ccloud/fm-jdbc-mysql-source:
  - <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/mysql.png" width="15"> [JDBC MySQL Sink](https://github.com/vdesabou/kafka-docker-playground/tree/master/ccloud/fm-jdbc-mysql-sink) :ccloud/fm-jdbc-mysql-sink: 
  - <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/oracle_12.jpg" width="15"> [JDBC Oracle 19c Sink](https://github.com/vdesabou/kafka-docker-playground/tree/master/ccloud/fm-jdbc-oracle19-sink) :ccloud/fm-jdbc-oracle19-sink:
  - <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/oracle_12.jpg" width="15"> [JDBC Oracle 19c Source](https://github.com/vdesabou/kafka-docker-playground/tree/master/ccloud/fm-jdbc-oracle19-source) :ccloud/fm-jdbc-oracle19-source:
  - <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/postgresql.png" width="15"> [JDBC PostGreSQL Sink](https://github.com/vdesabou/kafka-docker-playground/tree/master/ccloud/fm-jdbc-postgresql-sink) (also with 🔑 SSL) :ccloud/fm-jdbc-postgresql-sink:
  - <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/postgresql.png" width="15"> [JDBC PostGreSQL Source](https://github.com/vdesabou/kafka-docker-playground/tree/master/ccloud/fm-jdbc-postgresql-source) (also with 🔑 SSL) :ccloud/fm-jdbc-postgresql-source:
  - <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/jira.png" width="15"> [JIRA Source](https://github.com/vdesabou/kafka-docker-playground/tree/master/ccloud/fm-jira-source) :ccloud/fm-jira-source:
  - <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/marketo.png" width="15"> [Marketo Sink](https://github.com/vdesabou/kafka-docker-playground/tree/master/ccloud/fm-marketo-sink) :ccloud/fm-marketo-sink:
  - <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/azure.png" width="15"> [Microsoft Dynamics 365 CRM Source](https://github.com/vdesabou/kafka-docker-playground/tree/master/ccloud/fm-microsoft-dynamics-365-crm-source) :ccloud/fm-microsoft-dynamics-365-crm-source:
  - <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/mongodb.png" width="15"> [MongoDB Atlas Sink](https://github.com/vdesabou/kafka-docker-playground/tree/master/ccloud/fm-mongodb-atlas-sink) :ccloud/fm-mongodb-atlas-sink:
  - <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/mongodb.png" width="15"> [MongoDB Atlas Source](https://github.com/vdesabou/kafka-docker-playground/tree/master/ccloud/fm-mongodb-atlas-source) :ccloud/fm-mongodb-atlas-source:
  - <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/mongodb.png" width="15"> [MongoDB Sink](https://github.com/vdesabou/kafka-docker-playground/tree/master/ccloud/fm-mongodb-sink) :ccloud/fm-mongodb-sink:
  - <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/mongodb.png" width="15"> [MongoDB Source](https://github.com/vdesabou/kafka-docker-playground/tree/master/ccloud/fm-mongodb-source) :ccloud/fm-mongodb-source:
  - <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/mqtt.png" width="15"> [MQTT Source](https://github.com/vdesabou/kafka-docker-playground/tree/master/ccloud/fm-mqtt-source) :ccloud/fm-mqtt-source:
  - <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/mqtt.png" width="15"> [MQTT Sink](https://github.com/vdesabou/kafka-docker-playground/tree/master/ccloud/fm-mqtt-sink) :ccloud/fm-mqtt-sink:
  - <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/neo4j.png" width="15"> [Neo4J Sink](https://github.com/vdesabou/kafka-docker-playground/tree/master/ccloud/fm-neo4j-sink) :ccloud/fm-neo4j-sink:
  - <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/newrelic.png" width="15"> [New Relic Metrics Sink](https://github.com/vdesabou/kafka-docker-playground/tree/master/ccloud/fm-new-relic-metrics-sink) :ccloud/fm-new-relic-metrics-sink:
  - <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/rabbitmq.svg" width="15">  [RabbitMQ Source](https://github.com/vdesabou/kafka-docker-playground/tree/master/ccloud/fm-rabbitmq-source) (also with 🔑 SSL) :ccloud/fm-rabbitmq-source:
  - <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/rabbitmq.svg" width="15">  [RabbitMQ Sink](https://github.com/vdesabou/kafka-docker-playground/tree/master/ccloud/fm-rabbitmq-sink) (also with 🔑 SSL) :ccloud/fm-rabbitmq-sink:
  - <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/redis.png" width="15"> [Redis Sink](https://github.com/vdesabou/kafka-docker-playground/tree/master/ccloud/fm-redis-sink) :ccloud/fm-redis-sink:
  - <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/redis.png" width="15"> [Redis Kafka Sink](https://github.com/vdesabou/kafka-docker-playground/tree/master/ccloud/fm-redis-kafka-sink) :ccloud/fm-redis-kafka-sink:
  - <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/redis.png" width="15"> [Redis Kafka Source](https://github.com/vdesabou/kafka-docker-playground/tree/master/ccloud/fm-redis-kafka-source) :ccloud/fm-redis-kafka-source:
  - <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/opensearch.png" width="15"> [OpenSearch Sink](https://github.com/vdesabou/kafka-docker-playground/tree/master/ccloud/fm-opensearch-sink) :ccloud/fm-opensearch-sink:
  - <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/oracle_12.jpg" width="15"> [Oracle 19c CDC Source](https://github.com/vdesabou/kafka-docker-playground/tree/master/ccloud/fm-cdc-oracle19-source) (also with 🔑 SSL) :ccloud/fm-cdc-oracle19-source:
  - <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/oracle_12.jpg" width="15"> [Oracle 19c XStream CDC Source](https://github.com/vdesabou/kafka-docker-playground/tree/master/ccloud/fm-cdc-xstream-oracle19-source) :ccloud/fm-cdc-xstream-oracle19-source:
  - <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/salesforce.png" height="15"> [SalesForce Bulk API Source](https://github.com/vdesabou/kafka-docker-playground/tree/master/ccloud/fm-salesforce-bulkapi-source) :ccloud/fm-salesforce-bulkapi-source:
  - <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/salesforce.png" height="15"> [SalesForce Bulk API 2.0 Source](https://github.com/vdesabou/kafka-docker-playground/tree/master/ccloud/fm-salesforce-bulkapi-2-0-source) :ccloud/fm-salesforce-bulkapi-2-0-source:
  - <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/salesforce.png" height="15"> [SalesForce Bulk API 2.0 Sink](https://github.com/vdesabou/kafka-docker-playground/tree/master/ccloud/fm-salesforce-bulkapi-2-0-sink) :ccloud/fm-salesforce-bulkapi-2-0-sink:
  - <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/salesforce.png" height="15"> [SalesForce CDC Source](https://github.com/vdesabou/kafka-docker-playground/tree/master/ccloud/fm-salesforce-cdc-source) :ccloud/fm-salesforce-cdc-source:
  - <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/salesforce.png" height="15"> [Salesforce Platform Event Sink](https://github.com/vdesabou/kafka-docker-playground/tree/master/ccloud/fm-salesforce-platform-events-sink) :ccloud/fm-salesforce-platform-events-sink:
  - <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/salesforce.png" height="15"> [Salesforce Platform Event Source](https://github.com/vdesabou/kafka-docker-playground/tree/master/ccloud/fm-salesforce-platform-events-source) :ccloud/fm-salesforce-platform-events-source:
  - <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/salesforce.png" height="15"> [SalesForce SObject Sink](https://github.com/vdesabou/kafka-docker-playground/tree/master/ccloud/fm-salesforce-sobject-sink) :ccloud/fm-salesforce-sobject-sink:
  - <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/salesforce.png" height="15"> [SalesForce PushTopics Source](https://github.com/vdesabou/kafka-docker-playground/tree/master/ccloud/fm-salesforce-pushtopics-source) :ccloud/fm-salesforce-pushtopics-source:
  - <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/salesforce.png" height="15"> [SalesForce V2 Source](https://github.com/vdesabou/kafka-docker-playground/tree/master/ccloud/fm-salesforce-v2-source) :ccloud/fm-salesforce-v2-source:
  - <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/servicenow.png" width="15"> [ServiceNow Source](https://github.com/vdesabou/kafka-docker-playground/tree/master/ccloud/fm-servicenow-source) :ccloud/fm-servicenow-source:
  - <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/servicenow.png" width="15"> [ServiceNow Source V2](https://github.com/vdesabou/kafka-docker-playground/tree/master/ccloud/fm-servicenow-v2-source) :ccloud/fm-servicenow-v2-source:
  - <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/servicenow.png" width="15"> [ServiceNow Sink](https://github.com/vdesabou/kafka-docker-playground/tree/master/ccloud/fm-servicenow-sink) :ccloud/fm-servicenow-sink:
  - <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/sftp.png" width="15"> [SFTP Source](https://github.com/vdesabou/kafka-docker-playground/tree/master/ccloud/fm-sftp-source) :ccloud/fm-sftp-source:
  - <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/sftp.png" width="15"> [SFTP Sink](https://github.com/vdesabou/kafka-docker-playground/tree/master/ccloud/fm-sftp-sink) :ccloud/fm-sftp-sink:
  - <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/solace.png" width="15"> [Solace Sink](https://github.com/vdesabou/kafka-docker-playground/tree/master/ccloud/fm-solace-sink) :ccloud/fm-solace-sink:
  - <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/solace.png" width="15"> [Solace Source](https://github.com/vdesabou/kafka-docker-playground/tree/master/ccloud/fm-solace-source) :ccloud/fm-solace-source:
  - <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/splunk.png" width="15"> [Splunk Sink](https://github.com/vdesabou/kafka-docker-playground/tree/master/ccloud/fm-splunk-sink) :ccloud/fm-splunk-sink:
  - <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/snowflake.png" width="15"> [Snowflake Sink](https://github.com/vdesabou/kafka-docker-playground/tree/master/ccloud/fm-snowflake-sink) :ccloud/fm-snowflake-sink:
  - <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/snowflake.png" width="15"> [Snowflake Source](https://github.com/vdesabou/kafka-docker-playground/tree/master/ccloud/fm-snowflake-source) :ccloud/fm-snowflake-source:
  - <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/stripe.png" width="15"> [Stripe Source](https://github.com/vdesabou/kafka-docker-playground/tree/master/ccloud/fm-stripe-source) :ccloud/fm-stripe-source:
  - <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/http.png" width="15"> [Webhook Source](https://github.com/vdesabou/kafka-docker-playground/tree/master/ccloud/fm-webhook-source) :ccloud/fm-webhook-source:
  - <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/zendesk.png" width="15"> [Zendesk Source](https://github.com/vdesabou/kafka-docker-playground/tree/master/ccloud/fm-zendesk-source) :ccloud/fm-zendesk-source:

🚨 Unavailable examples are:

  - [AlloyDB Sink](https://docs.confluent.io/cloud/current/connectors/cc-alloydb-sink.html) as it requires VM to deploy a proxy
  - [Google Cloud Dataproc Sink](https://docs.confluent.io/cloud/current/connectors/cc-gcp-dataproc-sink.html) as it [reached end of life on March 31, 2026](https://docs.confluent.io/cloud/current/connectors/cc-gcp-dataproc-sink.html)
  - [Pinecone Sink](https://docs.confluent.io/cloud/current/connectors/cc-pinecone-sink.html) as it is a custom connector (Preview), not a Fully Managed connector
  - [Amazon DocumentDB Sink](https://docs.confluent.io/cloud/current/connectors/cc-amazon-document-db-sink/cc-document-db-sink.html) as Amazon DocumentDB [does not allow external network connections from the internet](https://docs.confluent.io/cloud/current/connectors/cc-amazon-document-db-sink/cc-document-db-sink.html#private-networking-setup)

#### 🛃 Custom Connectors

  - <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/s3.png" width="15"> [Amazon S3 Sink](https://github.com/vdesabou/kafka-docker-playground/tree/master/ccloud/custom-connector-connect-aws-s3-sink) :ccloud/custom-connector-connect-aws-s3-sink:
  - <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/tabular.png" width="15"> [Apache Iceberg Sink](https://github.com/vdesabou/kafka-docker-playground/tree/master/ccloud/custom-connector-connect-iceberg-sink) :ccloud/custom-connector-connect-iceberg-sink:

#### 🚇 Custom SMT

  - <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/http.png" width="15"> [HTTP V2 Sink](https://github.com/vdesabou/kafka-docker-playground/tree/master/ccloud/fm-custom-smt-http-v2-sink) :ccloud/fm-custom-smt-http-v2-sink:
  - <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/mysql.png" width="15"> [JDBC MySQL Sink](https://github.com/vdesabou/kafka-docker-playground/tree/master/ccloud/fm-custom-smt-jdbc-mysql-sink) :ccloud/fm-custom-smt-jdbc-mysql-sink: 

#### 💫 Self-Managed Connectors with Confluent Cloud

💫 Any connector example can be run as *self-managed* by using `--environment ccloud` option when running it with [playground run](/playground%20run) command ! This is also the case for any other [environment](/content?id=%f0%9f%94%90-environments)

#### 🧩 Kafka Connector Migration Utility

Test Self-Managed connector mugration to Fully Managed using [playground connector connect-migration-utility](https://kafka-docker-playground.io/#/playground%20connector%20connect-migration-utility) CLI

* <img src="https://github.com/vdesabou/kafka-docker-playground/raw/master/images/icons/cloudwatch_logs.svg" width="15"> [Amazon CloudWatch Metrics Sink](https://github.com/vdesabou/kafka-docker-playground/tree/master/ccloud/connect-migration-utility) :ccloud/connect-migration-utility:

## 🖥️ Brokers, clients and observability

📖 Questions, commands and deep dives of this area: [🖥️ Brokers, clients and observability](/area-core-observability.md).

### 🩺 Brokers

- 🩺 [Broker health, failures, rolling restart and transactions](https://github.com/vdesabou/kafka-docker-playground/tree/master/other/broker-health-and-transactions) with `playground broker health`, `stop`, `start`, `rolling-restart`, `metrics` and `transactions`, on 3 brokers :other/broker-health-and-transactions:
- 🏋️ [Resource faults: a connect worker OOM killed, a broker with a full log dir](https://github.com/vdesabou/kafka-docker-playground/tree/master/other/resource-faults) with `playground debug resources` (cpu and memory limits on the fly, `--fill-disk`) :other/resource-faults:
- 🅰️ [cp-ansible day-2 operations](https://github.com/vdesabou/kafka-docker-playground/tree/master/other/cp-ansible-day2): a rolling upgrade (and the `parallel` mistake), PLAINTEXT to SASL_SSL without downtime (and the forgotten client), 1 to 3 brokers, static to dynamic KRaft quorum then controllers added, SASL_SSL to RBAC with LDAP, on a cluster deployed by cp-ansible with a producer and a sink connector running through each change :other/cp-ansible-day2:
- ☸️ [CFK day-2 operations](https://github.com/vdesabou/kafka-docker-playground/tree/master/other/cfk-day2): a rolling upgrade of Confluent Platform (and the configOverrides merge patch mistake), a CFK operator upgrade without blocking reconciliation then with the documented procedure, ZooKeeper to KRaft with the `KRaftMigrationJob` (and the locked CRs), PLAINTEXT to SASL_SSL (the three silent mistakes), 1 to 3 brokers then a refused shrink, on a cluster deployed by Confluent for Kubernetes with a producer and a sink connector running through each change :other/cfk-day2:
- 🚚 [ZooKeeper to KRaft migration](https://github.com/vdesabou/kafka-docker-playground/tree/master/other/zookeeper-to-kraft-migration): a self-managed CP 7.9 cluster migrated phase by phase (cluster id, controller in migration mode, brokers in migration mode, dual-write, brokers then controller in KRaft mode, ZooKeeper stopped), and no record lost :other/zookeeper-to-kraft-migration:
- ⚖️ [Auto Data Balancer](https://github.com/vdesabou/kafka-docker-playground/tree/master/other/auto-data-balancer): `confluent-rebalancer execute`, `status` and `finish` move a topic onto a broker added to the cluster, under a replication throttle, on 3 brokers :other/auto-data-balancer:
- 📬 [Queues for Kafka (share groups, KIP-932)](https://github.com/vdesabou/kafka-docker-playground/tree/master/other/queues-for-kafka): 3 share consumers on a single partition, redelivery up to `share.delivery.count.limit`, and the dead-letter queue of a share group (CP 8.4) :other/queues-for-kafka:
- 🌍 [Multi-Region Clusters](https://github.com/vdesabou/kafka-docker-playground/tree/master/other/multi-region-clusters): replica placement with observers (`playground topic create --replica-placement`), automatic observer promotion (`under-min-isr`) versus `leader-is-observer` and `NotEnoughReplicasException`, the loss of a region and the failover to the observer with an unclean leader election, on 3 brokers in 2 racks :other/multi-region-clusters:
- 🔀 [Partition reassignment and leader election](https://github.com/vdesabou/kafka-docker-playground/tree/master/other/topic-reassign-and-leader-election) with `playground topic reassign` and `playground topic elect-leader`, on 3 brokers :other/topic-reassign-and-leader-election:
- 👻 Testing [KIP-108](https://cwiki.apache.org/confluence/display/KAFKA/KIP-108%3A+Create+Topic+Policy) [Create Topic Policy](https://github.com/vdesabou/kafka-docker-playground/tree/master/other/create-topic-policy) :other/create-topic-policy:
- 💾 [Tiered storage with AWS S3](https://github.com/vdesabou/kafka-docker-playground/tree/master/other/tiered-storage-with-aws) :other/tiered-storage-with-aws:
- 💾 [Tiered storage with MinIO](https://github.com/vdesabou/kafka-docker-playground/tree/master/other/tiered-storage-with-minio): segments uploaded to an S3 compatible bucket (`playground storage wait-for-objects`), deleted from the broker disk after `confluent.tier.local.hotset.ms`, and read back from the bucket by a consumer, without a cloud account :other/tiered-storage-with-minio:
- 💬 [MQTT Proxy](https://github.com/vdesabou/kafka-docker-playground/tree/master/other/mqtt-proxy) ![not tested](https://img.shields.io/badge/CI-not%20tested!-violet)

### 🌍 Multi-Data-Center deployments

Using Multi-Data-Center setup with 🇺🇸 and 🇪🇺 clusters

- 🔗 [Confluent Replicator as connector](https://github.com/vdesabou/kafka-docker-playground/tree/master/multi-data-center/replicator-connect) :multi-data-center/replicator-connect:
  - With [PLAINTEXT](https://github.com/vdesabou/kafka-docker-playground/tree/master/environment/mdc-plaintext)
  - With [SASL_PLAIN](https://github.com/vdesabou/kafka-docker-playground/tree/master/environment/mdc-sasl-plain)
  - With [Kerberos](https://github.com/vdesabou/kafka-docker-playground/tree/master/environment/mdc-kerberos)
- 🖇️ [Confluent Replicator as executable](https://github.com/vdesabou/kafka-docker-playground/tree/master/multi-data-center/replicator-executable) :multi-data-center/replicator-executable:
  - With [PLAINTEXT](https://github.com/vdesabou/kafka-docker-playground/tree/master/environment/mdc-plaintext)
  - With [SASL_PLAIN](https://github.com/vdesabou/kafka-docker-playground/tree/master/environment/mdc-sasl-plain)
  - With [Kerberos](https://github.com/vdesabou/kafka-docker-playground/tree/master/environment/mdc-kerberos)
- 🌎️ [Apache Mirror Maker 2](https://github.com/vdesabou/kafka-docker-playground/tree/master/multi-data-center/mirrormaker2) :multi-data-center/mirrormaker2:
  - With [PLAINTEXT](https://github.com/vdesabou/kafka-docker-playground/tree/master/environment/mdc-plaintext)
- ♻️ [Cluster Linking](https://github.com/vdesabou/kafka-docker-playground/tree/master/multi-data-center/cluster-linking) :multi-data-center/cluster-linking:
- 🔗 [Schema Linking](https://github.com/vdesabou/kafka-docker-playground/tree/master/multi-data-center/schema-linking) :multi-data-center/schema-linking:

With Confluent Cloud:

- ♻️ Confluent Replicator [OnPrem to Confluent Cloud examples](https://github.com/vdesabou/kafka-docker-playground/tree/master/ccloud/replicator) (strings, Avro, Schema Registry with basic auth) :ccloud/replicator:
- 🌎️ [Apache Mirror Maker 2](https://github.com/vdesabou/kafka-docker-playground/tree/master/ccloud/mirrormaker2) :ccloud/mirrormaker2:

Monitoring: 📊 `--enable-jmx-grafana` works with the `mdc-plaintext` examples above: Kafka cluster, Kafka Connect cluster (Replicator, MirrorMaker 2 connectors), Cluster Linking and Kafka Lag Exporter dashboards, for each cluster

### 💻 Control Center

- [Control Center in "Read-Only" mode](https://github.com/vdesabou/kafka-docker-playground/tree/master/other/control-center-readonly-mode/) ![not tested](https://img.shields.io/badge/CI-not%20tested!-violet)
- [Configuring Control Center with LDAP authentication](https://github.com/vdesabou/kafka-docker-playground/tree/master/other/control-center-ldap-auth) ![not tested](https://img.shields.io/badge/CI-not%20tested!-violet)

### 📉 Logs and monitoring

- 📃 [How to write logs to files when using docker-compose](https://github.com/vdesabou/kafka-docker-playground/tree/master/other/write-logs-to-files) :other/write-logs-to-files:
- 📢 [Publish logs to kafka with Elastic Filebeat](https://github.com/vdesabou/kafka-docker-playground/tree/master/other/filebeat-to-kafka) :other/filebeat-to-kafka:

### ☕ Java clients

- ☕ Java producer and consumer, with Confluent Platform and Confluent Cloud: see the Java row of the [🧑‍💻 Clients](/content?id=%F0%9F%A7%91%F0%9F%92%BB-clients) table

## 🌊 Streams, schemas and non-Java clients

📖 Questions, commands and deep dives of this area: [🌊 Streams, schemas and non-Java clients](/area-streams-schema-registry.md).

### 🔰 Schema Registry

- [Explicit Topic-Subject Associations](https://github.com/vdesabou/kafka-docker-playground/tree/master/schema-registry/explicit-topic-subject-associations): native (STRONG) and shared (WEAK) schemas linked to topics with `confluent.value.association` (CP 8.4+) :schema-registry/explicit-topic-subject-associations:
- [How to use Data Contracts](https://github.com/vdesabou/kafka-docker-playground/tree/master/schema-registry/data-contracts): CEL rules, metadata, migration rules (`UPGRADE` / `DOWNGRADE` across `application.major.version` compatibility groups) and client-side field level encryption with a local KMS :schema-registry/data-contracts:
- [kafka-avro-console-producer recipes](https://github.com/vdesabou/kafka-docker-playground/tree/master/schema-registry/kafka-avro-console-producer): an optional field (Avro union), a String key with an Avro value :schema-registry/kafka-avro-console-producer:
- [Multiple Event Types in the Same Topic](https://github.com/vdesabou/kafka-docker-playground/tree/master/schema-registry/multiple-event-types-in-topic) ![not tested](https://img.shields.io/badge/CI-not%20tested!-violet)
- 🕹 [AVRO examples](https://github.com/vdesabou/kafka-docker-playground/tree/master/other/schema-format-avro) including a JAVA producer :other/schema-format-avro:
- 🧩 [Protobuf examples](https://github.com/vdesabou/kafka-docker-playground/tree/master/other/schema-format-protobuf) including a JAVA producer :other/schema-format-protobuf:
- 🎱 [JSON Schema examples](https://github.com/vdesabou/kafka-docker-playground/tree/master/other/schema-format-json-schema) including a JAVA producer :other/schema-format-json-schema:
- 🚏 [How to use kafka-avro-console-producer and kafka-avro-console-consumer when Schema Registry is behind a proxy](https://github.com/vdesabou/kafka-docker-playground/tree/master/other/http-proxy-schema-registry) :other/http-proxy-schema-registry:
- 🪦 [Recovery from schema hard deletion](https://github.com/vdesabou/kafka-docker-playground/tree/master/other/recover-from-schema-hard-deletion) :other/recover-from-schema-hard-deletion:
- 🛂 [Schema Validation on Confluent Server](https://github.com/vdesabou/kafka-docker-playground/tree/master/other/broker-schema-validation) Schema Validation on Confluent Server :other/broker-schema-validation:
- 🔗 [Schema Linking](https://github.com/vdesabou/kafka-docker-playground/tree/master/multi-data-center/schema-linking) :multi-data-center/schema-linking:
- 🧢 [RBAC with SR Basic Auth and ACLs](https://github.com/vdesabou/kafka-docker-playground/tree/master/other/rbac-with-sr-basic-auth-acl) :other/rbac-with-sr-basic-auth-acl:
- 🤿 [Anonymous SR-example with RBAC](https://github.com/vdesabou/kafka-docker-playground/tree/master/other/rbac-with-anonymous-sr) :other/rbac-with-anonymous-sr:

### 🎏 KSQL

All the examples below run their statements with `playground ksqldb sql`, and wait for their queries with `playground ksqldb wait`.

- [Quickstart example](https://github.com/vdesabou/kafka-docker-playground/tree/master/ksqldb/quickstart-example) :ksqldb/quickstart-example:
- [Simple examples using a vanilla Java producer/consumer (JSON, Avro, Proto, JSON_SR)](https://github.com/vdesabou/kafka-docker-playground/tree/master/ksqldb/simple-example-vanilla-producer) :ksqldb/simple-example-vanilla-producer:
- [How to join a stream and a stream](https://github.com/vdesabou/kafka-docker-playground/tree/master/ksqldb/stream-stream-join) :ksqldb/stream-stream-join:
- [How to join a stream and a table](https://github.com/vdesabou/kafka-docker-playground/tree/master/ksqldb/stream-table-join#how-to-join-a-stream-and-a-lookup-table) :ksqldb/stream-table-join:
- [How to join a table and a table](https://github.com/vdesabou/kafka-docker-playground/tree/master/ksqldb/table-table-join) :ksqldb/table-table-join:
- [Stream-Table join failure due to timestamp](https://github.com/vdesabou/kafka-docker-playground/tree/master/ksqldb/stream-table-join-timestamp-based-join-failure) :ksqldb/stream-table-join-timestamp-based-join-failure:
- [Foreign-key table-table joins](https://github.com/vdesabou/kafka-docker-playground/tree/master/ksqldb/foreign-key-table-table-join) :ksqldb/foreign-key-table-table-join:
- [How to perform a Many to Many join](https://github.com/vdesabou/kafka-docker-playground/tree/master/ksqldb/many-many-join) :ksqldb/many-many-join:
- [ksqlDB Schema Inference with ID](https://github.com/vdesabou/kafka-docker-playground/tree/master/ksqldb/schema-inference-with-id) :ksqldb/schema-inference-with-id:
- [how ksqlDB handles schema evolution](https://github.com/vdesabou/kafka-docker-playground/tree/master/ksqldb/schema-evolution) :ksqldb/schema-evolution:
- [How to create tumbling windows](https://github.com/vdesabou/kafka-docker-playground/tree/master/ksqldb/tumbling-windows) :ksqldb/tumbling-windows:
- [How to create session windows](https://github.com/vdesabou/kafka-docker-playground/tree/master/ksqldb/session-windows) :ksqldb/session-windows:
- [How to create hopping windows](https://github.com/vdesabou/kafka-docker-playground/tree/master/ksqldb/hopping-windows) :ksqldb/hopping-windows:
- [KsqlDB UDF Logging examples](https://github.com/vdesabou/kafka-docker-playground/tree/master/ksqldb/udf-logging) :ksqldb/udf-logging:
- [How to rekey a stream with a value](https://github.com/vdesabou/kafka-docker-playground/tree/master/ksqldb/rekey-stream-with-value) :ksqldb/rekey-stream-with-value:
- [How to aggregate the last 3 transactions for each unique customer id](https://github.com/vdesabou/kafka-docker-playground/tree/master/ksqldb/aggregate-last-events-by-customer) :ksqldb/aggregate-last-events-by-customer:
- [Working with a nested Json](https://github.com/vdesabou/kafka-docker-playground/tree/master/ksqldb/nested-json) :ksqldb/nested-json:
- [How to handle NULL value with COALESCE](https://github.com/vdesabou/kafka-docker-playground/tree/master/ksqldb/handle-null-value-coalesce) :ksqldb/handle-null-value-coalesce:
- [How to handle empty array or null value within EXPLODE function using CASE](https://github.com/vdesabou/kafka-docker-playground/tree/master/ksqldb/handle-empty-array-explode) :ksqldb/handle-empty-array-explode:
- [How to find the records that ksqlDB could not deserialize (processing log)](https://github.com/vdesabou/kafka-docker-playground/tree/master/ksqldb/manage-deserialization-errors) :ksqldb/manage-deserialization-errors:
- [Materialized view/cache example](https://github.com/vdesabou/kafka-docker-playground/tree/master/ksqldb/materialized-view) :ksqldb/materialized-view:
- [Select Query from Materialized table by composite Primary key](https://github.com/vdesabou/kafka-docker-playground/tree/master/ksqldb/composite-pkey-materialized-table) :ksqldb/composite-pkey-materialized-table:
- [Why tombstone is not propagated to table derived from CTAS in ksqlDB](https://github.com/vdesabou/kafka-docker-playground/tree/master/ksqldb/tombstone-propagated-table) :ksqldb/tombstone-propagated-table:
- [How to use Protobuf without Schema Registry](https://github.com/vdesabou/kafka-docker-playground/tree/master/ksqldb/protobuf-without-schema-registry) :ksqldb/protobuf-without-schema-registry:
- [How to join multiple streams or tables together](https://github.com/vdesabou/kafka-docker-playground/tree/master/ksqldb/multi-join) :ksqldb/multi-join:
- [JSON_SR: required fields, default values and null](https://github.com/vdesabou/kafka-docker-playground/tree/master/ksqldb/json-schema-required-default-value) :ksqldb/json-schema-required-default-value:
- [Benchmark ksqlDB queries](https://github.com/vdesabou/kafka-docker-playground/tree/master/ksqldb/benchmarking-scenarios): throughput of 5 queries (joins, aggregations) on orders, shipments, products and customers :ksqldb/benchmarking-scenarios:

### 🐿️ Flink

- [Flink SQL with Kafka](https://github.com/vdesabou/kafka-docker-playground/tree/master/flink/flink-sql-kafka): streaming and batch Flink SQL on Kafka topics with `playground flink sql|list-jobs|cancel` :flink/flink-sql-kafka:
- [Flink SQL on Confluent Cloud](https://github.com/vdesabou/kafka-docker-playground/tree/master/ccloud/flink-sql-kafka): a compute pool and Flink SQL statements on Confluent Cloud topics with `playground flink sql|list-jobs|cancel --environment ccloud` :ccloud/flink-sql-kafka:

### 🧑‍💻 Clients

A producer and a consumer for each [Confluent client](https://docs.confluent.io/kafka-clients/overview.html), the same way in every language: one program, `produce|consume|produce-avro|consume-avro <topic> <config file> [n]`, against a local cluster (`other/`) or Confluent Cloud (`ccloud/`, same image).

| Client | Library | Confluent Platform | Confluent Cloud | Avro + Schema Registry |
| --- | --- | --- | --- | --- |
| 🐍 Python | [`confluent-kafka`](https://pypi.org/project/confluent-kafka/) ([docs](https://docs.confluent.io/kafka-clients/python/current/overview.html)) | [other/client-python](https://github.com/vdesabou/kafka-docker-playground/tree/master/other/client-python) :other/client-python: | [ccloud/client-python](https://github.com/vdesabou/kafka-docker-playground/tree/master/ccloud/client-python) :ccloud/client-python: | ✅ |
| 🗯 Go | [`confluent-kafka-go`](https://github.com/confluentinc/confluent-kafka-go) ([docs](https://docs.confluent.io/kafka-clients/go/current/overview.html)) | [other/client-go](https://github.com/vdesabou/kafka-docker-playground/tree/master/other/client-go) :other/client-go: | [ccloud/client-go](https://github.com/vdesabou/kafka-docker-playground/tree/master/ccloud/client-go) :ccloud/client-go: | ✅ |
| 💠 .NET | [`Confluent.Kafka`](https://www.nuget.org/packages/Confluent.Kafka) ([docs](https://docs.confluent.io/kafka-clients/dotnet/current/overview.html)) | [other/client-dotnet](https://github.com/vdesabou/kafka-docker-playground/tree/master/other/client-dotnet) :other/client-dotnet: | [ccloud/client-dotnet](https://github.com/vdesabou/kafka-docker-playground/tree/master/ccloud/client-dotnet) :ccloud/client-dotnet: | ✅ |
| 🟨 JavaScript | [`@confluentinc/kafka-javascript`](https://www.npmjs.com/package/@confluentinc/kafka-javascript) ([docs](https://docs.confluent.io/kafka-clients/javascript/current/overview.html)) | [other/client-javascript](https://github.com/vdesabou/kafka-docker-playground/tree/master/other/client-javascript) :other/client-javascript: | [ccloud/client-javascript](https://github.com/vdesabou/kafka-docker-playground/tree/master/ccloud/client-javascript) :ccloud/client-javascript: | ✅ |
| ⚙️ C/C++ | [librdkafka](https://github.com/confluentinc/librdkafka) ([docs](https://docs.confluent.io/kafka-clients/librdkafka/current/overview.html)) | [other/client-c](https://github.com/vdesabou/kafka-docker-playground/tree/master/other/client-c) :other/client-c: | [ccloud/client-c](https://github.com/vdesabou/kafka-docker-playground/tree/master/ccloud/client-c) :ccloud/client-c: | ❌ (no Schema Registry serializer in librdkafka) |
| 🦀 Rust | [`confluent-kafka`](https://crates.io/crates/confluent-kafka) (native, no librdkafka) ([docs](https://docs.confluent.io/kafka-clients/rust/current/overview.html)) | [other/client-rust](https://github.com/vdesabou/kafka-docker-playground/tree/master/other/client-rust) :other/client-rust: | [ccloud/client-rust](https://github.com/vdesabou/kafka-docker-playground/tree/master/ccloud/client-rust) :ccloud/client-rust: | ❌ |
| 🐚 KafkaJS (third-party) | [`kafkajs`](https://www.npmjs.com/package/kafkajs), no release since 2.2.4 ([docs](https://kafka.js.org/)) | [other/client-kafkajs](https://github.com/vdesabou/kafka-docker-playground/tree/master/other/client-kafkajs) :other/client-kafkajs: | [ccloud/client-kafkajs](https://github.com/vdesabou/kafka-docker-playground/tree/master/ccloud/client-kafkajs) :ccloud/client-kafkajs: | ✅ (`@kafkajs/confluent-schema-registry`) |
| ☕ Java | [`kafka-clients`](https://central.sonatype.com/artifact/org.apache.kafka/kafka-clients) + `kafka-avro-serializer` ([docs](https://docs.confluent.io/kafka-clients/java/current/overview.html)) | [other/client-java](https://github.com/vdesabou/kafka-docker-playground/tree/master/other/client-java) :other/client-java: | [ccloud/client-java](https://github.com/vdesabou/kafka-docker-playground/tree/master/ccloud/client-java) :ccloud/client-java: | ✅ |

🌊 Kafka Streams: [other/kafka-streams](https://github.com/vdesabou/kafka-docker-playground/tree/master/other/kafka-streams), one stateful application (3 instances, the customer's `StreamsConfig` in a properties file, the customer's version with `--client-version`) and 5 scenarios: count (rebalance, warm-up tasks, restore), windowed (grace period, suppress, out-of-order and late records), join (stream-table and foreign-key joins, co-partitioning), eos (exactly_once_v2, zombie fencing, read_committed) and serde-errors (Avro poison pill, deserialization and production exception handlers, schema evolution) :other/kafka-streams:

📦 Run the customer's client version with `playground run -f <example> --client-version <version>`, or `CLIENT_VERSION=<version>` (the client examples: see their README; Java and Kafka Streams: the Apache Kafka version, for example 3.7.1). 🔍 All client examples, JMS and console tools included: `playground find-example --category client`.

### 🧲 REST Proxy

- [Quickstart example](https://github.com/vdesabou/kafka-docker-playground/tree/master/rest-proxy/quickstart-example) :rest-proxy/quickstart-example:
- [How to reset an offset for a specific consumer group using the REST Proxy](https://github.com/vdesabou/kafka-docker-playground/tree/master/rest-proxy/reset-offset-consumer-group) :rest-proxy/reset-offset-consumer-group:

## 🛡️ Platform, security and Cloud infra

📖 Questions, commands and deep dives of this area: [🛡️ Platform, security and Cloud infra](/area-platform-security.md).

### 🔐 Environments

Using single cluster:

- [PLAINTEXT](https://github.com/vdesabou/kafka-docker-playground/tree/master/environment/plaintext): no security :environment/plaintext:
- [SASL/PLAIN](https://github.com/vdesabou/kafka-docker-playground/tree/master/environment/sasl-plain): no SSL encryption, SASL/PLAIN authentication :environment/sasl-plain:
- [SASL/SCRAM](https://github.com/vdesabou/kafka-docker-playground/tree/master/environment/sasl-scram) no SSL encryption, SASL/SCRAM-SHA-256 authentication :environment/sasl-scram:
- [SASL/OAUTHBEARER](https://github.com/vdesabou/kafka-docker-playground/tree/master/environment/sasl-oauthbearer) no SSL encryption, SASL/OAUTHBEARER (OAuth 2.0 / OIDC) authentication with Keycloak as identity provider :environment/sasl-oauthbearer:
- [SASL/SSL](https://github.com/vdesabou/kafka-docker-playground/tree/master/environment/sasl-ssl): SSL encryption, SASL/PLAIN authentication :environment/sasl-ssl:
- [2WAY/SSL](https://github.com/vdesabou/kafka-docker-playground/tree/master/environment/2way-ssl): SSL encryption, SSL authentication :environment/2way-ssl:
- [KERBEROS](https://github.com/vdesabou/kafka-docker-playground/tree/master/environment/kerberos): no SSL encryption, Kerberos GSSAPI authentication :environment/kerberos:
- [SSL/KERBEROS](https://github.com/vdesabou/kafka-docker-playground/tree/master/environment/ssl_kerberos) SSL encryption, Kerberos GSSAPI authentication :environment/ssl_kerberos:
- [LDAP Authentication with SASL/PLAIN](https://github.com/vdesabou/kafka-docker-playground/tree/master/environment/ldap-sasl-plain) no SSL encryption, SASL/PLAIN authentication using LDAP :environment/ldap-sasl-plain:
- [LDAP Authorizer with SASL/PLAIN](https://github.com/vdesabou/kafka-docker-playground/tree/master/environment/ldap-authorizer-sasl-plain) no SSL encryption, SASL/PLAIN authentication, LDAP Authorizer for ACL authorization :environment/ldap-authorizer-sasl-plain:
- [RBAC with SASL/PLAIN](https://github.com/vdesabou/kafka-docker-playground/tree/master/environment/rbac-sasl-plain) RBAC with no SSL encryption, SASL/PLAIN authentication :environment/rbac-sasl-plain:
- [RBAC with OAuth/OIDC](https://github.com/vdesabou/kafka-docker-playground/tree/master/environment/rbac-oauth) RBAC with no SSL encryption, SASL/OAUTHBEARER authentication, MDS with Keycloak as identity provider (no LDAP) :environment/rbac-oauth:

Using Confluent for Kubernetes (CFK) on k3d

- [CFK](https://github.com/vdesabou/kafka-docker-playground/tree/master/environment/cfk): no security
- [CFK with RBAC](https://github.com/vdesabou/kafka-docker-playground/tree/master/environment/cfk-rbac): RBAC with no SSL encryption, SASL/PLAIN authentication against LDAP, configured with CFK resources (`ConfluentRolebinding`, `KafkaRestClass`)

Using cp-ansible (Ansible playbooks)

- [cp-ansible](https://github.com/vdesabou/kafka-docker-playground/tree/master/environment/ansible): no security, Confluent Platform installed by the `confluent.platform.all` playbook in systemd containers, at the customer's cp-ansible and ansible-core versions (`playground start-environment --environment ansible`, or any connector example with `--environment ansible`)
- [cp-ansible with SASL_SSL](https://github.com/vdesabou/kafka-docker-playground/tree/master/environment/ansible-sasl-ssl): SSL encryption, SASL/PLAIN authentication, https REST APIs, certificates generated by cp-ansible (`--environment ansible-sasl-ssl`)

Using Multi-Data-Center setup with 🇺🇸 and 🇪🇺 clusters

- [PLAINTEXT](https://github.com/vdesabou/kafka-docker-playground/tree/master/environment/mdc-plaintext): no security :environment/mdc-plaintext:
- [SASL/PLAIN](https://github.com/vdesabou/kafka-docker-playground/tree/master/environment/mdc-sasl-plain): no SSL encryption, SASL/PLAIN authentication :environment/mdc-sasl-plain:
- [KERBEROS](https://github.com/vdesabou/kafka-docker-playground/tree/master/environment/mdc-kerberos): no SSL encryption, Kerberos GSSAPI authentication :environment/mdc-kerberos:

### 🔑 Security features

- 🗃️ [Audit Logs](https://github.com/vdesabou/kafka-docker-playground/tree/master/other/audit-logs) :other/audit-logs:
- 🚦 [MDS centralized ACLs with RBAC](https://github.com/vdesabou/kafka-docker-playground/tree/master/other/rbac-centralized-acls) centralized ACLs vs kafka-acls, DENY over a role binding, LDAP group ACLs :other/rbac-centralized-acls:
- 🏷️ [RBAC cluster registry](https://github.com/vdesabou/kafka-docker-playground/tree/master/other/rbac-cluster-registry): register the Kafka cluster by name in MDS (`playground rbac cluster-registry`), a role binding with `--cluster-name` instead of the cluster id, a user allowed through it and one denied, unregister :other/rbac-cluster-registry:
- 🪪 [mTLS: a certificate renewal breaks the ACLs](https://github.com/vdesabou/kafka-docker-playground/tree/master/other/mtls-principal-mapping) `ssl.principal.mapping.rules`, the principal of a renewed certificate falls back to the full DN :other/mtls-principal-mapping:
- 🎟️ [Delegation tokens](https://github.com/vdesabou/kafka-docker-playground/tree/master/other/delegation-tokens): create, describe, renew and expire a token with `playground broker delegation-token`, a producer and a consumer that log in with it (SASL/SCRAM, `tokenauth="true"`), refused once it expired, on the sasl-scram environment :other/delegation-tokens:
- 🎫 [Kerberos: the ticket expires, the client breaks at the next reconnect](https://github.com/vdesabou/kafka-docker-playground/tree/master/other/kerberos-ticket-expiry) 3 minute tickets: keytab vs ticket cache (`kinit -R`), a keytab out of date, `connections.max.reauth.ms` :other/kerberos-ticket-expiry:
- 🗝️ [Confluent Schema Registry Security Plugin](https://github.com/vdesabou/kafka-docker-playground/tree/master/other/schema-registry-security-plugin) with Confluent Platform :other/schema-registry-security-plugin:
- 🗝️ [Confluent Schema Registry Security Plugin](https://github.com/vdesabou/kafka-docker-playground/tree/master/ccloud/schema-registry-security-plugin) with Confluent Cloud :ccloud/schema-registry-security-plugin:
- 🔒️ [Confluent REST Proxy Security Plugin](https://github.com/vdesabou/kafka-docker-playground/tree/master/other/rest-proxy-security-plugin) with Confluent Platform, SASL/SSL and 2WAY/SSL Principal Propagation :other/rest-proxy-security-plugin:
- 🔑 [Confluent REST Proxy Security Plugin](https://github.com/vdesabou/kafka-docker-playground/tree/master/ccloud/rest-proxy-security-plugin) with Confluent Cloud, Principal Propagation :ccloud/rest-proxy-security-plugin:
- 🙊 [Secrets Management](https://github.com/vdesabou/kafka-docker-playground/tree/master/other/secrets-management) with Connect :other/secrets-management:
- ⛓ [Connect Secret Registry](https://github.com/vdesabou/kafka-docker-playground/tree/master/other/connect-secret-registry) :other/connect-secret-registry:
- 📶 [How to ensure high availability of LDAP using DNS SRV Records](https://github.com/vdesabou/kafka-docker-playground/tree/master/other/ldap-authorizer-with-ldap-failover) :other/ldap-authorizer-with-ldap-failover:
- 🗝️ [Redact Confluent Logs in Confluent Platform](https://github.com/vdesabou/kafka-docker-playground/tree/master/other/confluent-log-redactor-plugin) :other/confluent-log-redactor-plugin:

### 🌐 Confluent Cloud infra

- 🔰 [Confluent Cloud Networking](https://github.com/vdesabou/kafka-docker-playground/tree/master/ccloud/haproxy) using HAProxy ![not tested](https://img.shields.io/badge/CI-not%20tested!-violet)

## 👾 Other Playgrounds

- 🧠 [CLI examples](https://github.com/vdesabou/kafka-docker-playground/tree/master/other/cli) :other/cli:
- 🍪 [Deep dive labs](https://github.com/vdesabou/kafka-docker-playground/tree/master/other/deep-dive-labs): the hands-on labs of the [Deep dives](https://kafka-docker-playground.io/#/deep-dives), with assertions on the outputs the pages quote :other/deep-dive-labs:

## ☁️ Confluent Cloud

The Confluent Cloud examples are in the area they belong to:

- 🤖 [Fully-Managed Connectors](/content?id=🤖-fully-managed-connectors), [Custom Connectors](/content?id=🛃-custom-connectors), [Custom SMT](/content?id=🚇-custom-smt) and the [Kafka Connector Migration Utility](/content?id=🧩-kafka-connector-migration-utility)
- 💫 Any self-managed connector example runs against Confluent Cloud with `playground run -f <example> --environment ccloud`
- 🧑‍💻 A producer and a consumer for each client: the Confluent Cloud column of the [Clients](/content?id=%F0%9F%A7%91%F0%9F%92%BB-clients) table
- 🐿️ [Flink SQL on Confluent Cloud](/content?id=🐿️-flink)
- ♻️ Replicator, MirrorMaker 2 and Cluster Linking: [Multi-Data-Center deployments](/content?id=🌍-multi-data-center-deployments)
- 🔗 Schema migration with Schema Linking: [Schema Registry](/content?id=🔰-schema-registry)
- 🔑 Schema Registry and REST Proxy security plugins: [Security features](/content?id=🔑-security-features)
- 🔰 Networking with HAProxy: [Confluent Cloud infra](/content?id=🌐-confluent-cloud-infra)

## 💸 Confluent Commercial

The examples of Confluent commercial features are in the area they belong to:

- 💻 [Control Center](/content?id=💻-control-center)
- 💾 Tiered Storage: [Brokers](/content?id=🩺-brokers)
- ♻️ Cluster Linking, 🔗 Schema Linking, Replicator: [Multi-Data-Center deployments](/content?id=🌍-multi-data-center-deployments)
- 🛂 Schema Validation on Confluent Server: [Schema Registry](/content?id=🔰-schema-registry)
- 🗃️ Audit Logs, RBAC, centralized ACLs, Schema Registry and REST Proxy security plugins, 🙊 Secrets Management, ⛓ Connect Secret Registry, 🗝️ log redactor: [Security features](/content?id=🔑-security-features)
- 👴 JMS Client: [Java clients](/content?id=☕-java-clients)
