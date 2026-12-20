<!--
SPDX-FileCopyrightText: 2026 the Folio Project
SPDX-License-Identifier: MIT
-->

# Credit AI agents as co-authors

Accepted on 2026-12-19. Co-authored with OpenAI Codex.

A maintainer can commit a change and a GitHub App can open the pull
request without either record identifying the agents that wrote it.

Every AI agent, including Codex, Claude and Gemini, must claim co-authorship
when its code, tests, documentation or design become part of an UndoKit
change. Reviewing a change, discussing options or running checks alone
does not earn credit as a co-author.

## Where to record credit

- **Commits** — After a blank line, add one `Co-authored-by` trailer per
  contributing agent using its own name and email address. Preserve other
  contributors' trailers and carry them all into a squash commit. If an
  agent has no known commit address, credit it by name in the pull request
  or file. For example, a commit co-authored by Codex includes this trailer.

  ```text
  Co-authored-by: Codex <noreply@openai.com>
  ```

- **Pull requests** — Name each contributing agent in the description and
  say what it contributed. Keep Pilcrow Pennyproof as the publisher for
  Codex pull requests.
- **Files** — Use a short byline when a document stands on its own or the
  file already credits contributors. For ordinary source files, the commit
  trailer is enough.

Keep credit separate from [copyright and license notices](../../CONTRIBUTING.md#licensing).
Preserve upstream attribution. Human contributors remain responsible for
[review and validation](../../CONTRIBUTING.md#ai-assisted-development).
