# Connect plugin discovery: plugin.discovery and connect-plugin-path

## Objective

Show how a Connect worker finds its plugins at startup with
[KIP-898](https://cwiki.apache.org/confluence/display/KAFKA/KIP-898%3A+Modernize+Connect+plugin+discovery)
(`plugin.discovery`, Apache Kafka 3.6 / CP 7.6 and later), what each mode costs and misses, and how
`connect-plugin-path` (shipped in the Connect image) checks and fixes the plugins. See also the
[Apache Kafka documentation](https://kafka.apache.org/documentation/#connect_plugindiscovery).

| `plugin.discovery` | What the worker does at startup |
| --- | --- |
| `only_scan` | reflection scan of every jar of the plugin path (the behaviour before 3.6), no warning |
| `hybrid_warn` (**the default**) | the reflection scan, plus the ServiceLoader manifests; a WARN lists the plugins without a manifest |
| `hybrid_fail` | the same, but the worker **refuses to start** when a plugin has no manifest |
| `service_load` | only the ServiceLoader manifests (`META-INF/services/…`): fast, but a plugin without a manifest is **not loaded** |

## How to run

```bash
playground run -f connect-plugin-discovery.sh
```

It takes about 3 minutes. The plugin path of `connect` has 3 plugins of Confluent Hub
(`docker-compose.plaintext.yml`): datagen and spooldir (no manifest), JDBC (with manifests).

## What the script does

Outputs of a run with CP 8.4.1:

1. `hybrid_warn` (the default): the reflection scan is most of the startup of the worker, and the WARN lists the plugins
   that `service_load` would not see:

   ```text
   plugin.discovery=hybrid_warn
   ⏱️ ServiceLoaderScanner 359 ms ReflectionScanner 16631 ms
   WARN One or more plugins are missing ServiceLoader manifests may not be usable with plugin.discovery=service_load: [
      com.github.jcustenborder.kafka.connect.spooldir.SpoolDirCsvSourceConnector 0.0.0.0
      …
      io.confluent.kafka.connect.datagen.DatagenConnector 0.7.4
   ```

2. `connect-plugin-path list --worker-config /etc/kafka-connect/kafka-connect.properties` (in the `connect` container):
   `hasManifest` per plugin of the plugin path, and the count of plugins compatible with `service_load`:

   ```text
   pluginName                                           pluginVersion  pluginType  hasManifest
   io.confluent.kafka.connect.datagen.DatagenConnector  0.7.4          source      false
   io.confluent.connect.jdbc.JdbcSourceConnector        10.9.10        source      true
   io.confluent.connect.jdbc.JdbcSinkConnector          10.9.10        sink        true
   …
   Total plugins:      10
   Loadable plugins:   10
   Compatible plugins: 2
   ```

   A datagen connector `datagen-users` is created: it runs, the reflection scan found the plugin.

3. `plugin.discovery=service_load` (`playground container set-environment-variables --env "CONNECT_PLUGIN_DISCOVERY: service_load"`):
   no reflection scan any more (`⏱️ ServiceLoaderScanner 172 ms`), the REST API is up 3 seconds after the start of the
   container, and `playground connector plugins` lists only JDBC and the MirrorMaker 2 connectors. The **existing**
   connector fails, and a new one is refused:

   ```text
   datagen-users  ❌ FAILED   0:🛑 FAILED  connector: org.apache.kafka.connect.errors.ConnectException: Failed to find any class that implements Connector and which name matches io.confluent.kafka.connect.datagen.DatagenConnector, available connectors are: …
                                           tasks: org.apache.kafka.connect.errors.ConnectException: Failed to start task datagen-users-0 since it is not a recognizable type (source or sink)
   🧩 the worker does not know io.confluent.kafka.connect.datagen.DatagenConnector: plugin.discovery=service_load only loads the plugins that have a ServiceLoader manifest. …
   ```

   The last line is from `playground connector diagnose`, which reads the `plugin.discovery` of the worker.

   A converter of the classpath of the worker without a manifest is not affected: `io.confluent.connect.avro.AvroConverter`
   (no manifest in CP 8.4.1, like the JSON Schema and Protobuf converters) still works in a MirrorHeartbeatConnector, it
   is loaded by its class name; only the plugin listing misses it.

4. `connect-plugin-path sync-manifests --worker-config … --dry-run`, then without `--dry-run` (as root, `playground container
   exec --root`: on Linux the user of the image cannot write in the plugin folder): it adds a shim jar with the manifests
   to each plugin that needs it:

   ```text
   Sync	/usr/share/confluent-hub-components/confluentinc-kafka-connect-datagen/lib/connect-plugin-path-shim-1.0.0.jar Add 1 Remove 0
   Sync	/usr/share/confluent-hub-components/jcustenborder-kafka-connect-spooldir/lib/connect-plugin-path-shim-1.0.0.jar Add 7 Remove 0
   All loadable plugins have accurate ServiceLoader manifests.
   ```

   After a restart of the worker, still with `service_load`, datagen is found and `datagen-users` runs again.

   The plugin folder of the playground is the `confluent-hub` folder of your checkout (a bind mount): the shim jars stay
   there until the next `playground run` installs the plugins again.

## Good to know for support cases

- **"Plugin not found after an upgrade" or after a change of the worker config**: `plugin.discovery=service_load` (or a
  plugin that lost its manifest) gives `Failed to find any class that implements Connector`, the same error as a plugin
  that is not installed. `playground analyze logs` lists it under `🧩 Plugin not found`, and its advice names
  `service_load`. Check the `plugin.discovery = …` line of the worker config dump in the log.
- **`hybrid_fail`** stops the worker at startup (it restarts in a loop under Kubernetes or Docker), verified by hand with
  this example:

  ```text
  ERROR Stopping due to error (org.apache.kafka.connect.cli.AbstractConnectCli:114)
  org.apache.kafka.connect.errors.ConnectException: One or more plugins are missing ServiceLoader manifests may not be usable with plugin.discovery=service_load: [
  ```

  `playground analyze logs`: `🧩 Worker refuses to start: plugins without a ServiceLoader manifest (plugin.discovery=hybrid_fail)`.
- **Slow worker startup**: the `Scanning plugins with ReflectionScanner took N ms` line gives the cost of the scan. It
  grows with the number of jars of the plugin path: keep only the plugins you use, and move to `service_load` once
  `connect-plugin-path list` shows every plugin compatible.
- Run `sync-manifests` where the plugins are installed (the image build, the init container), not in a running pod: the
  files are lost with the container. It changes the plugin folders: `--dry-run` first.
- The WARN of `hybrid_warn` is harmless today (`🧩 Plugins without a ServiceLoader manifest` in `playground analyze logs`,
  LOW); `plugin.discovery=only_scan` silences it.
