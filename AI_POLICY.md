# AI policy

kafka-docker-playground accepts code written with the help of AI coding assistants. This page says how that
code gets into the repository, for maintainers and contributors alike.

## Human review of all code

- **A human reviews and validates every change before it reaches `master`.** That covers code written by a
  person, by an AI assistant, or by both.
- **Every change goes through a pull request**, merged by a maintainer. The only exception is the CI, which
  commits generated files (connector configs, docs) as `github-actions[bot]`.
- **Merging a pull request means the maintainer who merged it has reviewed and validated the change.**

## Disclosing AI-assisted code

- Mark AI-assisted commits with a `Co-Authored-By` trailer that names the tool, for example:

  ```text
  Co-Authored-By: Claude <noreply@anthropic.com>
  ```

  This trailer is the project's way of identifying AI-assisted code. Inline begin/end comments are not
  required.
- If most of a pull request was generated with AI, say so in its description.

## What contributors are responsible for

You stay responsible for everything you submit, whatever tool wrote it. Before you open a pull request:

- **Read and understand the code.** Don't submit code you can't explain. Run the example or the command you
  changed when you can.
- **Use an AI tool whose terms allow its output to be published as open source** under this project's
  [MIT license](LICENSE).
- **Respect third-party licenses.** If your tool says that generated code matches existing code (for example a
  public code match), comply with that code's license (notice, attribution), and submit it only if that license
  is compatible with MIT. Otherwise rewrite or drop it.
- **Contributors working for IBM (including Confluent)** also follow IBM's AI Code Policy for open source
  projects. That includes using an AI tool whose functionality to filter or flag output similar to its training
  code is turned on.
- **Never give an AI tool, or commit, data you are not allowed to share:** customer data, credentials, secrets,
  or proprietary code.

## Maintainers

Maintainers may reject a contribution when they believe it doesn't follow this policy, as they would for any
other problem in a pull request.

See also [CONTRIBUTING.md](CONTRIBUTING.md).
