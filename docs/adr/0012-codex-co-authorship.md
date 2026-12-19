<!--
SPDX-FileCopyrightText: 2026 the Folio Project
SPDX-License-Identifier: MIT
-->

# Credit Codex as a co-author

Accepted on 2026-12-19. Co-authored with OpenAI Codex.

A maintainer can commit a change and Pilcrow Pennyproof can open the pull
request without either record showing what Codex wrote.

Codex must claim co-authorship when its code, tests, documentation or
design become part of an UndoKit change. Reviewing a change, discussing
options or running checks alone does not earn credit as a co-author.

## Where to record credit

- **Commits** — Add the following trailer after a blank line at the end of
  each commit Codex co-authored. Preserve other contributors' trailers and
  carry the credit into a squash commit.

  ```text
  Co-authored-by: Codex <noreply@openai.com>
  ```

- **Pull requests** — Keep Pilcrow Pennyproof as the publisher for Codex
  PRs. Name Codex in the description and say what it contributed. For
  example, “OpenAI Codex co-authored the decision and updated the agent
  guidance.”
- **Files** — Use a short byline when a document stands on its own or the
  file already credits contributors. For ordinary source files, the commit
  trailer is enough.

Keep credit separate from [copyright and license notices](../../CONTRIBUTING.md#licensing).
Preserve upstream attribution. Human contributors remain responsible for
[review and validation](../../CONTRIBUTING.md#ai-assisted-development).
