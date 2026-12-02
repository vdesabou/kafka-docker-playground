# Academy: exercises on the sasl-scram environment

Reproduction models of the [🧑‍🎓 Playground Academy](https://kafka-docker-playground.io/#/academy) that need SASL/SCRAM
(`playground start-environment --environment sasl-scram`: SCRAM-SHA-256 on every listener):

| Model | Mistake | Exercise |
| --- | --- | --- |
| `sasl-scram-repro-000044-sink-refused-scram-credential-of-another-mechanism.sh` | a connector user created with a SCRAM-SHA-512 credential only, while the connector logs in with the SCRAM-SHA-256 of the worker | [the new user of the connector is refused, with the right password](https://kafka-docker-playground.io/#/academy?id=scram-the-new-user-of-the-connector-is-refused-with-the-right-password) |

The lab `other/deep-dive-labs/academy-security.sh` replays it and its fix every night.
