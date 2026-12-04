# Several versions of a connector plugin on one worker (KIP-891)

## Objective

Since CP 8.1 (Apache Kafka 4.1, [KIP-891](https://cwiki.apache.org/confluence/display/KAFKA/KIP-891%3A+Running+multiple+versions+of+Connector+plugins)), a worker can load several versions of the same plugin, and each connector picks its version with `connector.plugin.version` (`key.converter.plugin.version`, `value.converter.plugin.version` and `header.converter.plugin.version` do the same for the converters). One connector can be upgraded, or rolled back, without touching the others and without restarting the worker.

The example uses the [HTTP Sink](https://docs.confluent.io/kafka-connectors/http/current/overview.html) connector, posting to the simple `httpserver` of [connect-http-sink](../connect-http-sink/README.md).

## Prerequisites

CP 8.1 or later, and a `--connector-tag` higher than 1.7.12 if you set one: the script exits with code 111 otherwise. Not supported with the `cfk` environment (exits with code 111): CFK installs each plugin from one archive, so the older version, installed in a local folder, never reaches the connect pod.

## How to run

```bash
playground run -f http_plugin_versions.sh
```

## What the script does

1. Installs HTTP Sink 1.7.12 in `confluent-hub/confluentinc-kafka-connect-http/version-1.7.12` with `install_additional_connector_version`, next to the version of the example (latest, or `--connector-tag`). The plugin path entry is `/usr/share/confluent-hub-components/confluentinc-kafka-connect-http`, and each subfolder of a plugin path entry is a separate plugin location with its own class loader (`Loading plugin from: …/version-1.7.12` in the worker log). Two folders side by side under a `plugin.path` folder, the usual customer layout, work the same way.
2. `playground connector plugins` lists `io.confluent.connect.http.HttpSinkConnector` twice, `1.7.12` and `1.7.15`.
3. `http-sink-default` has no `connector.plugin.version`: it runs the latest version installed. `http-sink-pinned` has `"connector.plugin.version": "1.7.12"`. The status of a connector has the version of the connector and of each task (`"version":"1.7.12"`), shown by `playground connector status` as `🔢 plugin version: 1.7.12` (and `version` in `--json`).
4. A version that is not installed is refused by `playground connector validate` (and by a create or an update):

   ```text
   connector.plugin.version ->> Plugin io.confluent.connect.http.HttpSinkConnector not found that matches the version range [1.7.11,1.7.11], available versions: [1.7.12, 1.7.15]
   ```

5. A Maven version range, `[1.7.0,1.7.13)`, picks the highest installed version inside it (1.7.12).
6. `http-sink-pinned` is upgraded to the latest version with `playground connector set-plugin-version --connector http-sink-pinned --version 1.7.15` (with `--no-install`, it refuses 1.7.11, not installed): its tasks restart with the new version, `http-sink-default` is not touched, and the connector resumes from its committed offsets (15 responses for 15 records).

Layout of the versions on the worker (KIP-891, "Best Practices for Operators": each version of a plugin in its own
subfolder of a `plugin.path` entry, never two versions in one plugin folder):

| | `plugin.path` | Versions |
| --- | --- | --- |
| the playground | `/usr/share/confluent-hub-components/confluentinc-kafka-connect-http` (one entry per plugin of the example, the `CONNECT_PLUGIN_PATH` of its compose file) | `lib/` (the version of the example) and `version-1.7.12/`: two subfolders of the entry, so two plugin locations |
| a customer worker (usual layout) | `/usr/share/confluent-hub-components` | one folder per version at that level: `confluentinc-kafka-connect-http-1.7.12/`, `confluentinc-kafka-connect-http-1.7.15/` |

Don't copy the playground layout into a worker whose `plugin.path` is the parent folder: a `version-1.7.12/` folder
inside `confluentinc-kafka-connect-http/` is then part of the same plugin location as the other version (one class
loader with both versions: undefined behaviour).

## Good to know

- Any connector example can get other versions of its plugin the same way: `playground run -f connect/connect-http-sink/http_no_auth.sh --connector-extra-version 1.7.12` (comma-separated, `owner/name:version` for another plugin of the example), then `playground connector set-plugin-version --connector http-sink --version 1.7.12` (`--version latest` to go back). `set-plugin-version` also installs a version that is not there yet, then restarts connect (`--no-install` refuses instead). `playground connector versions` lists them.
- Every worker of the cluster must have the version installed: a task assigned to a worker that does not have it fails.
- `playground connector status` warns when the connector and its tasks run different versions (`🔢 plugin version: connector 1.7.15, but task(s) 0:1.7.12`), which happens while a version change is in progress, or when workers have different plugins installed.
- A plugin must report its version: datagen before 0.7.4 returns `null` from `version()`, and the SMTs of `confluentinc/connect-transforms` report none (`available versions: [undefined, undefined]` for `transforms.<alias>.plugin.version`), so their versions cannot be told apart.
