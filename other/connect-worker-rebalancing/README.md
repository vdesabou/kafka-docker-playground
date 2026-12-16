# A Connect cluster of 3 workers: rebalancing when a worker stops or crashes

## Objective

Show what happens to the tasks of a distributed Connect cluster when a worker leaves the group, with
[incremental cooperative rebalancing](https://cwiki.apache.org/confluence/display/KAFKA/KIP-415%3A+Incremental+Cooperative+Rebalancing+in+Kafka+Connect)
(KIP-415, the default since Apache Kafka 2.3 / CP 5.3):

| The worker… | Its tasks |
| --- | --- |
| is a **follower**, crashes (SIGKILL, OOM killer, network partition) or stops cleanly (SIGTERM, a rolling restart), and comes back within `scheduled.rebalance.max.delay.ms` | run **nowhere** until the delay expires, then go back to it, even if it rejoined long before |
| is a follower, crashes or stops cleanly, and does not come back | run nowhere for `scheduled.rebalance.max.delay.ms` (5 minutes by default), then move to the other workers |
| is the **leader** and stops cleanly | move to the other workers at once (7 seconds in the run) |
| is the leader and crashes | move as soon as the group notices the departure (`session.timeout.ms`): no delay |

A clean shutdown commits the offsets of the tasks and leaves the group at once, a crash is noticed after
`session.timeout.ms` (10 seconds for Connect): for the tasks of a follower, the delay is the same.

It also shows two things that are easy to get wrong in a support case:

- **The status of a connector lies after a crash.** `GET /connectors/<name>/status` reads the status topic, where
  each worker writes the state of its own tasks. A crashed worker writes nothing, so its tasks stay `RUNNING` on it
  until another worker starts them. The JMX metric `connector-running-task-count` of each worker
  (`kafka.connect:type=connect-worker-metrics,connector=<name>`) is what the worker really runs.
  `playground connector status` checks both: 💀 on a task of a worker that is down, and a warning when a worker runs
  fewer tasks than the status says (`worker_down` and `running_tasks_per_worker` in `--json`).
- **Signed internal requests** ([KIP-507](https://cwiki.apache.org/confluence/display/KAFKA/KIP-507%3A+Securing+Internal+Connect+REST+Endpoints)):
  with `connect.protocol=sessioned` (the default since Apache Kafka 2.4), the leader distributes a session key through
  the config topic, and the internal REST requests between workers (a follower sending task configs to the leader) are
  signed with it. A request without a signature, with another key, or signed with an algorithm the worker does not
  accept, is refused. The key is a record of the config topic, rotated every `inter.worker.key.ttl.ms`.

## How to run

```bash
playground run -f connect-worker-rebalancing.sh
```

The script sets `ENABLE_CONNECT_NODES=true` itself (the same as `--enable-multiple-connect-workers`): 3 workers
`connect`, `connect2` and `connect3` in the group `connect-cluster`. It takes about 7 minutes.

## The worker configuration

`docker-compose.plaintext.yml` sets on the 3 workers:

| Setting | Value here | Default | Why |
| --- | --- | --- | --- |
| `scheduled.rebalance.max.delay.ms` | `120000` | `300000` (5 minutes) | shorter, to keep the example short |
| `task.shutdown.graceful.timeout.ms` | `10000` | `5000` | how long a worker waits for its tasks to stop on a shutdown or a revocation |
| `connect.protocol` | `sessioned` | `sessioned` | written out to show it: `eager` disables incremental cooperative rebalancing, `compatible` disables the signed requests |
| `inter.worker.key.ttl.ms` | `60000` | `3600000` (1 hour) | how often the leader rotates the session key: shorter, so the example sees it rotate |
| logger `org.apache.kafka.connect.runtime.distributed.IncrementalCooperativeAssignor` | `DEBUG` | `INFO` | the leader explains its decisions (lost tasks, delay) only at DEBUG |

## What the script does

The connector is a datagen source with `tasks.max=6`. The playground CLI talks to the REST API of `connect`
(`localhost:8083`), so the scenarios stop or crash `connect2` and `connect3` only: when `connect` is the leader, it is
restarted first, which moves the leadership to another worker.

1. Creates the connector and waits for 2 tasks on each worker.
2. 🔐 Checks that the group uses the sessioned protocol (`Joined group at generation 4 with protocol version 2`), and
   sends 3 requests to the internal endpoint `POST /connectors/<name>/tasks`: without a signature, with a signature
   made with another key, and with an algorithm the worker does not accept.

   ```text
   {"error_code":400,"message":"Internal request missing required signature"}
   {"error_code":403,"message":"Internal request contained invalid signature."}
   {"error_code":400,"message":"This worker does not support the 'HmacSHA1' key signing algorithm used by other workers. This worker is currently configured to use: [HmacSHA256]. Check that all workers' configuration files permit the same set of signature algorithms, and correct any misconfigured worker and restart it."}
   ```

   The last one is what a customer gets when one worker has another `inter.worker.signature.algorithm`, or an
   `inter.worker.verification.algorithms` that does not list the algorithm the others sign with (a FIPS change, a
   half-finished rolling update): the connector stays in place, but no new task configuration can be written.

   🔑 Then it reads the session key the workers sign with, in the config topic:

   ```text
   CreateTime:2026-12-16 15:28:29.606|Partition:0|Offset:0|Headers:NO_HEADERS|Key:session-key|Value:{"key":"FReglHjph9IYmXgddt7h6gekOB3idH0keXF0mjkj67s=","algorithm":"HmacSHA256","creation-timestamp":1797431309598}
   ⚠️ anybody who can read the config topic can sign internal requests: it needs its ACLs, like the offsets and status topics
   ```

3. Stops the leader cleanly with `playground container stop`: its tasks move at once, and a new leader is elected.

   ```text
   ✅ the 6 tasks run on the 2 other workers 7 seconds after the clean shutdown: connect=3 connect2=0 connect3=3
   👑 new leader: connect3
   ```

   Started again with `playground container start`, the worker joins as a follower, and two rebalances (revocation,
   then assignment) give it 2 tasks back (12 seconds).

4. Crashes a follower with `playground container kill`, and starts it again 25 seconds later. 20 seconds after the
   crash, the status still shows its tasks `RUNNING`, but they run nowhere:

   ```text
   datagen-rebalancing  ✅ RUNNING[connect 👑] 0:🟢 RUNNING[connect 👑],1:🟢 RUNNING[connect2 💀],2:🟢 RUNNING[connect3],3:🟢 RUNNING[connect 👑],4:🟢 RUNNING[connect2 💀],5:🟢 RUNNING[connect3]
   ⚠️ task(s) 1,4 shown RUNNING on connect2, but connect2 is down: they run nowhere
   🔎 tasks the workers really run (JMX connector-running-task-count): connect=2 connect2=down connect3=2
   ```

   The REST API answers `RUNNING` with `"worker_id": "connect2:8083"` for tasks 1 and 4: the 💀 and the warnings come
   from `playground connector status`, which sees that the container is down.

   The worker is back in the group, but it gets its tasks only when the delay expires. The status still says
   `RUNNING` on it, and `playground connector status` compares with its JMX metric:

   ```text
   📋 connect2 is back in the group, it gets its tasks back only when the delay expires: connect=2 connect2=0 connect3=2
   ⚠️ 2 task(s) (1,4) shown RUNNING on connect2, but connect2 runs 0 (JMX connector-running-task-count): a worker back in the group gets its tasks only when scheduled.rebalance.max.delay.ms expires
   🔎 tasks the workers really run (JMX connector-running-task-count): connect=2 connect2=0 connect3=2
   ✅ connect2 runs its 2 tasks again 135 seconds after the crash, the other workers never got them
   DEBUG [Worker clientId=connect-connect3:8083, groupId=connect-cluster] Delayed rebalance in progress. Task reassignment is postponed. New computed rebalance delay: 83978 (org.apache.kafka.connect.runtime.distributed.IncrementalCooperativeAssignor:680)
   DEBUG [Worker clientId=connect-connect3:8083, groupId=connect-cluster] Delayed rebalance expired. Reassigning lost tasks (org.apache.kafka.connect.runtime.distributed.IncrementalCooperativeAssignor:632)
   ```

   135 seconds = about 10 seconds for the group to notice the crash (`session.timeout.ms`, 10 seconds for Connect) +
   the 120 seconds of `scheduled.rebalance.max.delay.ms`. The delay is counted from the first rebalance without the
   worker, not reset when it comes back.

5. Stops the same follower cleanly (a rolling restart), without a restart: unlike the leader in step 3, its tasks wait
   for the delay too, then move. The leader cannot tell a clean shutdown from a crash; it only learns of it sooner.

   ```text
   ✅ the 6 tasks run on the 2 other workers 123 seconds after the clean shutdown: connect=3 connect2=0 connect3=3
   DEBUG [Worker clientId=connect-connect3:8083, groupId=connect-cluster] No single candidate worker was found to assign lost tasks. Treating lost tasks as new tasks (org.apache.kafka.connect.runtime.distributed.IncrementalCooperativeAssignor:664)
   ```

6. Crashes the leader: no delay. The new leader has no record of the previous assignments, so the tasks of the dead
   leader are not "lost" for it, only unassigned, and it gives them out at once.

   ```text
   ✅ the 6 tasks run on the 2 other workers 13 seconds after the crash of the leader: connect=3 connect2=3 connect3=0, new leader: connect2
   DEBUG [Worker clientId=connect-connect2:8083, groupId=connect-cluster] Clearing the view of previous assignments due to generation mismatch between previous generation ID -1 and last completed generation ID 14. This can happen if the leader fails to sync the assignment within a rebalancing round. ...
   ```

7. 🔑 Reads the session key again at the end of the run: the leader wrote a new one every
   `inter.worker.key.ttl.ms`, 8 of them in the 7 minutes of the example.

   ```text
   CreateTime:2026-12-16 15:35:29.616|Partition:0|Offset:29|Headers:NO_HEADERS|Key:session-key|Value:{"key":"O8bI1JwswxkNmJ1IkZY1b4Au7Ez9p2mCPXY8WHLxOC4=","algorithm":"HmacSHA256","creation-timestamp":1797431729615}
   📋 8 session keys written in connect-configs since the workers started
   ✅ the key changed: a worker that keeps an old key (a long GC pause, a clock far off) sees its internal requests refused until it reads the new one from the config topic
   ```

## Good to know for support cases

- "My tasks did not move for 5 minutes after a worker died": the expected behaviour of `scheduled.rebalance.max.delay.ms`.
  Lower it when the workers do not come back on their own (no restart policy), keep it when they do (Kubernetes): it
  avoids moving every task twice.
- "But it was a rolling restart, not a crash": the tasks of a follower wait for the delay after a clean shutdown too.
  Only the leader is different: the new leader has no view of the previous assignments.
- A worker stopped with less time than it needs to shut down (`docker stop --time`, a short Kubernetes
  `terminationGracePeriodSeconds`) is killed: no final offset commit (duplicates for a sink).
- While the delay runs, the status of the connector says `RUNNING` for tasks that run nowhere: check the
  `connector-running-task-count` (or `task-count`) JMX metric of each worker, or the logs of the leader
  (`playground connector status` does it for the playground workers).
- With `connect.protocol=eager` (or a worker on a version before 2.3 in the group), every rebalance stops all the
  tasks of the cluster ("stop the world").
- `playground connector display-leader-name` gives the leader, and `playground connector history --with-logs` puts the
  rebalances, the kills and the task states in one timeline.
- "`Internal request contained invalid signature`" in the logs of a worker: it read an older session key than the one
  the sender used. A worker that cannot read the config topic (ACLs), one back from a long GC pause, or one that
  never finished its startup, keeps an old key. `This worker does not support the '<algorithm>' key signing
  algorithm` is a different problem: a configuration mismatch between workers, not a stale key.
- `connect.protocol=compatible` (or `eager`) turns the signing off: the internal endpoints accept anything from
  whoever can reach the REST port of a worker. Keep `sessioned`, and put ACLs on the config topic, which holds the
  key in clear.
