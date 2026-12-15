# Exactly-once source connectors, and the offsets topic of a connector

## Objective

Show [KIP-618](https://cwiki.apache.org/confluence/display/KAFKA/KIP-618%3A+Exactly-Once+Support+for+Source+Connectors)
(Apache Kafka 3.3 / CP 7.3 and later): a source connector whose records and offsets are written in **one transaction**,
the connector properties that go with it, and the **offsets topic of a connector** (`offsets.storage.topic`) — including
what happens when that topic is changed on a running connector.

| Where | Setting | What it does |
| --- | --- | --- |
| worker | `exactly.once.source.support` | `disabled` (default), `preparing` (step of a rolling upgrade), `enabled` |
| connector | `exactly.once.support` | `requested` (default, no check) or `required` (refused at creation if the connector does not implement the API) |
| connector | `transaction.boundary` | `poll` (default, one transaction per `poll()`), `interval` (+ `transaction.boundary.interval.ms`), `connector` (the connector defines them) |
| connector | `offsets.storage.topic` | the connector writes its offsets in **its own** topic instead of the one of the worker |

## How to run

```bash
playground run -f connect-exactly-once-source.sh
```

It takes about 2 minutes. The connector is the built-in FileStream source (it supports exactly-once) reading a file of
500 lines written in the `connect` container.

## What the script does

Outputs of a run with CP 8.4.1:

1. The worker runs with `exactly.once.source.support=enabled` (`docker-compose.plaintext.yml`); its group is
   `connect-cluster` and its own offsets topic `connect-offsets`.

2. A FileStream source with `exactly.once.support=required`, `transaction.boundary=interval` (one transaction every
   10 seconds) and `offsets.storage.topic=filestream-eos-offsets`. The 500 lines are read, and
   [playground broker transactions list](/playground%20broker%20transactions%20list) shows the transactional id of
   the task, `<worker group.id>-<connector>-<task>`:

   ```text
   TRANSACTIONAL_ID                  COORDINATOR  PRODUCER_ID  STATE
   connect-cluster-connect-cluster   1            16           CompleteCommit
   connect-cluster-filestream-eos-0  1            17           CompleteCommit
   ```

   The offsets are written **to the topic of the connector and to the one of the worker**: the connector topic is the
   primary store, the worker topic the secondary one.

   ```text
   Key:["filestream-eos",{"filename":"/tmp/lines.txt"}]|Value:{"position":4392}
   ```

3. Preflight validation, at creation. A connector that does not implement the exactly-once API is refused with
   `exactly.once.support=required`:

   ```text
   The connector does not implement the API required for preflight validation of exactly-once source support. Please consult the documentation for the connector to determine whether it supports exactly-once semantics, and then consider reconfiguring the connector to use the value "requested" for this property (which will disable this preflight check and allow the connector to be created).
   ```

   The same for a boundary the connector does not define itself (`transaction.boundary=connector` on FileStream):

   ```text
   The connector does not support connector-defined transaction boundaries with the given configuration. Please reconfigure it to use a different transaction boundary definition.
   ```

   With `exactly.once.support=requested` (the default), neither check runs: the connector is created, without the
   guarantee.

4. ⚠️ **Changing `offsets.storage.topic` on a running connector makes it read its source from the beginning again.**
   The new topic is empty, and the offsets of the worker topic are not used instead: the 500 lines are in the topic
   twice (1000 records), while `playground connector offsets get` still answers the position it had.

   The script asserts this. It is the change of topic that does it: another config change, with the same offsets
   topic, re-reads nothing.

5. What to do instead, so the connector keeps its position (verified by hand, not scripted: `connector offsets alter`
   opens the offsets in an editor):

   ```bash
   playground connector offsets get --connector filestream-eos      # note the position
   playground connector delete --connector filestream-eos
   playground connector create-or-update --connector filestream-eos --initial-state STOPPED << 'EOF'
   { ... "offsets.storage.topic": "filestream-eos-offsets-v3" }
   EOF
   playground connector offsets alter --connector filestream-eos    # write {"offsets":[{"partition":{"filename":"/tmp/lines.txt"},"offset":{"position":4392}}]}
   playground connector resume --connector filestream-eos
   ```

   ```text
   "message": "The offsets for this connector have been altered successfully"
   "position": 4392
   ```

   More on offsets: [deep-dive-offsets-and-lag](https://kafka-docker-playground.io/#/deep-dive-offsets-and-lag).

## Good to know for support cases

- **"We moved the connector to its own offsets topic and it reprocessed everything"**: expected, see step 4. Migrate the
  offsets first (step 5), or keep the topic of the worker.
- **A connector-specific offsets topic does not isolate the connector from the worker topic**: the worker topic stays
  the secondary store, and both are written. It is useful to give a connector its own ACLs, retention or cluster, not to
  "reset" a connector.
- **`exactly.once.support=required` is a creation-time check**, done by the connector plugin itself. A plugin that does
  not implement the preflight API is refused even when it does support exactly-once: check its documentation, then use
  `requested`.
- **`transaction.boundary=poll` (the default) means one transaction per `poll()`**: many small transactions, and the
  consumers in `read_committed` see the records only once each transaction commits. `interval` makes them bigger and
  rarer, with more latency before the records become visible.
- A sink reading what an exactly-once source writes must use `isolation.level=read_committed`
  (`playground topic consume --isolation-level read_committed`) to skip the aborted transactions.
- Enabling it on an existing cluster is a **two-step rolling upgrade**: every worker to
  `exactly.once.source.support=preparing` first, then all of them to `enabled`.
