# Academy: Connect worker rebalancing exercises

Reproduction models of the Connect cluster exercises of the [🧑‍🎓 Playground Academy](https://kafka-docker-playground.io/#/academy).
They start 3 Connect workers in one group (`connect`, `connect2`, `connect3`, as `--enable-multiple-connect-workers`),
like [other/connect-worker-rebalancing](../../other/connect-worker-rebalancing/README.md), and plant one problem:

| Model | Problem | Exercise |
| --- | --- | --- |
| `connect-worker-rebalancing-repro-000049-tasks-stopped-after-worker-crash.sh` | `connect2` (a follower) is killed, then started again 20 seconds later: its 2 tasks run nowhere until `scheduled.rebalance.max.delay.ms` (2 minutes here) expires, while the status says `RUNNING` | [a worker crashed, and 2 tasks stopped for 5 minutes](https://kafka-docker-playground.io/#/academy?id=connect-a-worker-crashed-and-2-tasks-stopped-for-5-minutes) |

```bash
playground run -f academy/other-connect-worker-rebalancing/connect-worker-rebalancing-repro-000049-tasks-stopped-after-worker-crash.sh
```
