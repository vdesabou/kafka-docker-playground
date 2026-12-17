# The health endpoint of a Connect worker

## Objective

Show [KIP-1017](https://cwiki.apache.org/confluence/display/KAFKA/KIP-1017%3A+Health+check+endpoint+for+Kafka+Connect)
(Apache Kafka 3.9 / CP 7.9 and later): `GET /health` on a Connect worker, and why it answers a question that
`GET /connectors` cannot.

The endpoint is served by the **herder tick thread**, the thread that reads the config topic, runs the rebalances and
answers the connector endpoints. A worker whose tick thread is blocked keeps answering `GET /` and `GET /connectors`
from what it has in memory, and a liveness probe on those endpoints sees nothing wrong.

| State | HTTP | `status` | What it means |
| --- | --- | --- | --- |
| healthy | 200 | `healthy` | startup is done and the thread answers |
| starting | 503 | `starting` | startup is not finished: reading the internal topics, joining the group |
| unhealthy | 500 | `unhealthy` | startup is done, but the thread did not answer within the 10 seconds the endpoint waits |

The endpoint waits up to **10 seconds** (the other endpoints wait 90), so a probe should allow for that.

## How to run

```bash
playground run -f connect-worker-health.sh
```

It takes about 2min30, and is skipped (`exit 111`) before CP 7.9.

⚠️ The example overrides the `command` of the `connect` container to skip the `cub kafka-ready` preflight check of the
image (`configure` + `launch`, without `ensure`), so the worker starts even when Kafka is unreachable or very slow,
like a Connect pod on Kubernetes.

## What the script does

Outputs of a run with CP 8.4.1, through `playground connector worker-health`:

1. The worker is up, and a FileStream source runs:

   ```text
   🩺 Health of the Connect worker(s) (GET /health, KIP-1017)
   ✅ connect: 200 healthy - Worker has completed startup and is ready to handle requests.
   ```

2. The traffic between the brokers and the worker is cut
   (`playground debug block-traffic --container broker --destination connect --both-ways`). The worker stays up, but
   its tick thread blocks on Kafka, and the message says on what:

   ```text
   ❌ connect: 500 unhealthy - Worker was unable to handle this request and may be unable to handle other requests. The worker is currently ensuring membership in the cluster, which began at 2026-12-16T11:44:49.502Z.
   ```

   (other runs show `The worker is currently flushing updates to the status topic, which began at …`)

   ⚠️ Meanwhile `playground connector status` still answers, with the connector and its task `RUNNING`: the worker
   reports the last state it knows.

3. The worker is restarted on a **slow** link instead of a cut one
   (`playground debug degrade-traffic --container broker --destination connect --latency 1500ms`), which is what makes
   the `starting` state last long enough to be observed, and `playground container start --container connect
   --no-wait` returns as soon as the container is up instead of waiting for the REST API. The latency is applied
   again right after the start: with podman, a restarted container gets a new IP (the next free one, not its previous
   one), and a rule set before the restart still targets the old address:

   ```text
   ⏳ connect: 503 starting - Worker is still starting up. The worker is currently initializing and reading to the end of internal topics, which began at 2026-12-16T11:45:26.918Z.
   ```

   The connector endpoints fail for as long as that lasts (`playground connector status` shows the connector as not
   found).

   The whole startup of that run, polled every second:

   | Time after the start | Answer |
   | --- | --- |
   | +1s | no answer at all — the REST port is not bound yet |
   | +14s | `404` — Jetty listens, the REST resources are not registered yet |
   | +25s | `503 starting` — reading to the end of the internal topics |
   | +87s | `500 unhealthy` — ensuring membership in the cluster |
   | +93s | `200 healthy` |

   Without the added latency the same sequence takes 5 seconds (`000` → `404` at +4s → `200 healthy` at +5s). Two
   things are worth remembering from it: a **404 is not only an old worker**, it is also a worker that has just bound
   its port, and with the traffic fully **cut** (step 2) a restarted worker never binds its REST port at all — it needs
   the brokers first — so a dead port and `503 starting` are two different problems.

4. The link is normal again, `playground connector worker-health --wait-healthy` waits for the worker, the connector
   runs again and its 100 records are consumed from the topic.

## As a Kubernetes probe

```yaml
livenessProbe:
  httpGet:
    path: /health
    port: 8083
  periodSeconds: 30
  timeoutSeconds: 15        # the endpoint itself waits up to 10 seconds
  failureThreshold: 3       # do not restart a worker for one blocked tick
readinessProbe:
  httpGet:
    path: /health
    port: 8083
  periodSeconds: 10
  timeoutSeconds: 15
  failureThreshold: 1       # 503 starting keeps the pod out of the service
```

A liveness probe that restarts the pod on the first failure turns a broker outage into a restart loop of every worker:
leave it a few failures, and remember that `starting` and `unhealthy` are both answers, not a dead worker.

## Good to know for support cases

- **"The worker is up, the REST API answers, but nothing happens"**: `playground connector worker-health`. A 500
  `unhealthy` names the operation the tick thread is stuck in; the next step is `playground broker health` (the worker
  needs the brokers) and `playground debug thread-dump --container connect`.
- **A probe on `GET /` or `GET /connectors` proves nothing**: both are served without the herder, and `/connectors`
  answers from the in-memory snapshot of the config topic.
- **`starting` is normal while the worker reads its internal topics**, and that can take long on a big config topic or
  when a broker is down. The connector endpoints fail meanwhile, usually with
  `Cannot complete request momentarily due to no known leader URL`.
- Before CP 7.9 the endpoint does not exist (404): the closest check is `GET /connectors` plus the logs, or the JMX
  metrics of the worker. **A 404 that lasts a few seconds is not that case**: a worker that has just bound its REST
  port answers 404 until its resources are registered, so only a 404 that persists means "no KIP-1017".
- The playground itself waits on that endpoint: `playground container start` and
  `playground container wait-for-connect-rest-api-ready` ask `GET /health` first and only fall back to
  `GET /connectors` when the 404 lasts, which is how they tell a worker that is still starting from one that is
  stuck.
