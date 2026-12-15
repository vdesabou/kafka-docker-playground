# tasks.max.enforce: a connector that generates more tasks than tasks.max

## Objective

Show [KIP-1004](https://cwiki.apache.org/confluence/display/KAFKA/KIP-1004%3A+Enforce+tasks.max+property+in+Kafka+Connect)
(Apache Kafka 3.8 / CP 7.8 and later): a connector that returns **more task configurations than `tasks.max`** is now
`FAILED` with a `TooManyTasksException`, instead of silently running the extra tasks.

The example uses a small source connector, `TooManyTasksConnector`, built by the script. It returns
`tasks.max + extra.tasks` task configurations, so the symptom is reproduced on demand with `extra.tasks`.

## How to run

```bash
playground run -f connect-tasks-max-enforce.sh
```

It takes about 2 minutes, and is skipped (`exit 111`) before CP 7.8.

## What the script does

Outputs of a run with CP 8.4.1:

1. `tasks.max=2`, the connector generates 4 task configs, `tasks.max.enforce` left to its default (`true`). The
   connector is `FAILED` and **no task is created**:

   ```text
   TooManyTasksException: The connector too-many-tasks has generated 4 tasks, which is greater than 2, the maximum number of tasks it is configured to create. This behavior is disallowed...
   ```

   ```text
   nb of tasks: 0 (the worker created none)
   ```

2. The escape hatch `tasks.max.enforce=false` (deprecated, to be removed in a future release). The 4 tasks run, and
   the worker logs a WARN instead:

   ```text
   WARN [too-many-tasks|worker] The connector too-many-tasks has generated 4 tasks, which is greater than 2...
   ```

   The records of the 4 tasks are in the topic (`task 0 record 1`, `task 3 record 1`…).

3. ⚠️ Setting `tasks.max.enforce` back to `true` while the 4 tasks run makes the **connector** `FAILED`, but its
   **4 tasks keep running**: the check happens when the connector generates its task configs, not on the tasks
   already assigned.

   ```text
   the connector is FAILED, but its 4 existing tasks keep running: the check is done when the connector generates its task configs
   ```

4. The fix: a connector that respects `tasks.max` (here `extra.tasks=0`) → 2 RUNNING tasks.

## Good to know for support cases

- **"Our connector stopped working after the upgrade to CP 7.8+"** with `TooManyTasksException` in
  `playground connector status`: the connector was already generating too many tasks before, the worker only logged a
  warning. Raise `tasks.max` to what the connector actually needs, or fix the connector; `tasks.max.enforce=false` is a
  temporary escape hatch, not a fix.
- **A `FAILED` connector with RUNNING tasks is normal here** (step 3), and a good illustration that the state of a
  connector and the state of its tasks are independent: `playground connector status` prints both.
- The check is in the framework, not in the plugin: it applies to any connector, self-managed or shipped by Confluent.
- The task configs are regenerated on a config change, a `restart` of the connector with `includeTasks`, or a
  rebalance — that is when the exception is raised.
