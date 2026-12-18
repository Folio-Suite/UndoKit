<!--
SPDX-FileCopyrightText: 2026 the Folio Project
SPDX-License-Identifier: MIT
-->

# Native trace for UndoKit #200

[Method and findings](README.md) · [Source at 59c954e](https://github.com/Folio-Suite/UndoKit/commit/59c954ed56567034087afcbfbe6d9dea1bc7e6b3)

## Clean build

This is the standard output of the macOS probe. Each double-equals heading starts a new process.
The saved copy from `live` is the first `reopen`. The original store from `style` is the second.
Each `retry` reopens the store from the preceding interruption.

- `b` and `e` give UTF-16 offsets for Bold and semantic emphasis. Long strings show their UTF-8 byte count.
- `U` and `R` show available live Undo and Redo. `live` is A’s transaction. `decision` is the session’s recovery prompt.
- `effects` counts persisted host changes. `groups` counts returned history entries, including durable inverse actions.
- `journal` gives file bytes. `prepared` identifies a prepared Command. `calls` lists handler calls since launch.

```text

== live ==
AppKit view manager false window routes true
AppKit view manager false window routes true
open | A Rain/b[0, 1]/e[2] -- marked false | B Rain/b[0, 1]/e[2] | host Rain/b[0, 1]/e[2] flag false effects 0 groups 0 | ready live false decision false journal 0 prepared - calls []
type | A Rain!/b[0, 1]/e[2] U- marked false | B Rain/b[0, 1]/e[2] | host Rain/b[0, 1]/e[2] flag false effects 0 groups 0 | ready live true decision false journal 514 prepared - calls []
format | A Rain!/b[0, 1, 2, 3]/e[2] U- marked false | B Rain/b[0, 1]/e[2] | host Rain/b[0, 1]/e[2] flag false effects 0 groups 0 | ready live true decision false journal 518 prepared - calls []
live undo | A Rain!/b[0, 1]/e[2] UR marked false | B Rain/b[0, 1]/e[2] | host Rain/b[0, 1]/e[2] flag false effects 0 groups 0 | ready live true decision false journal 514 prepared - calls []
live undo | A Rain/b[0, 1]/e[2] -R marked false | B Rain/b[0, 1]/e[2] | host Rain/b[0, 1]/e[2] flag false effects 0 groups 0 | ready live true decision false journal 0 prepared - calls []
live redo | A Rain!/b[0, 1]/e[2] UR marked false | B Rain/b[0, 1]/e[2] | host Rain/b[0, 1]/e[2] flag false effects 0 groups 0 | ready live true decision false journal 514 prepared - calls []
live redo | A Rain!/b[0, 1, 2, 3]/e[2] U- marked false | B Rain/b[0, 1]/e[2] | host Rain/b[0, 1]/e[2] flag false effects 0 groups 0 | ready live true decision false journal 518 prepared - calls []
B Save refused busy host copied false history copied false
commit accepted | A Rain!/b[0, 1, 2, 3]/e[2] -- marked false | B Rain!/b[0, 1, 2, 3]/e[2] | host Rain!/b[0, 1, 2, 3]/e[2] flag false effects 1 groups 1 | ready live false decision false journal 0 prepared - calls ["replace"]
B Save published at 1
close closed

== reopen ==
AppKit view manager false window routes true
AppKit view manager false window routes true
open | A Rain!/b[0, 1, 2, 3]/e[2] -- marked false | B Rain!/b[0, 1, 2, 3]/e[2] | host Rain!/b[0, 1, 2, 3]/e[2] flag false effects 1 groups 1 | ready live false decision false journal 0 prepared - calls []
B durable undo accepted | A Rain/b[0, 1]/e[2] -- marked false | B Rain/b[0, 1]/e[2] | host Rain/b[0, 1]/e[2] flag false effects 2 groups 2 | ready live false decision false journal 0 prepared - calls ["undo"]
B durable redo accepted | A Rain!/b[0, 1, 2, 3]/e[2] -- marked false | B Rain!/b[0, 1, 2, 3]/e[2] | host Rain!/b[0, 1, 2, 3]/e[2] flag false effects 3 groups 3 | ready live false decision false journal 0 prepared - calls ["undo", "redo"]
close closed

== style ==
AppKit view manager false window routes true
AppKit view manager false window routes true
open | A Rain/b[0, 1]/e[2] -- marked false | B Rain/b[0, 1]/e[2] | host Rain/b[0, 1]/e[2] flag false effects 0 groups 0 | ready live false decision false journal 0 prepared - calls []
style alone | A Rain/b[0, 1, 2, 3]/e[2] U- marked false | B Rain/b[0, 1]/e[2] | host Rain/b[0, 1]/e[2] flag false effects 0 groups 0 | ready live true decision false journal 518 prepared - calls []
B settle accepted | A Rain/b[0, 1, 2, 3]/e[2] -- marked false | B Rain/b[0, 1, 2, 3]/e[2] | host Rain/b[0, 1, 2, 3]/e[2] flag false effects 1 groups 1 | ready live false decision false journal 0 prepared - calls ["replace"]
B Save published at 1
close closed

== reopen ==
AppKit view manager false window routes true
AppKit view manager false window routes true
open | A Rain/b[0, 1, 2, 3]/e[2] -- marked false | B Rain/b[0, 1, 2, 3]/e[2] | host Rain/b[0, 1, 2, 3]/e[2] flag false effects 1 groups 1 | ready live false decision false journal 0 prepared - calls []
B durable undo accepted | A Rain/b[0, 1]/e[2] -- marked false | B Rain/b[0, 1]/e[2] | host Rain/b[0, 1]/e[2] flag false effects 2 groups 2 | ready live false decision false journal 0 prepared - calls ["undo"]
B durable redo accepted | A Rain/b[0, 1, 2, 3]/e[2] -- marked false | B Rain/b[0, 1, 2, 3]/e[2] | host Rain/b[0, 1, 2, 3]/e[2] flag false effects 3 groups 3 | ready live false decision false journal 0 prepared - calls ["undo", "redo"]
close closed

== composeUndo ==
AppKit view manager false window routes true
AppKit view manager false window routes true
open | A Rain/b[0, 1]/e[2] -- marked false | B Rain/b[0, 1]/e[2] | host Rain/b[0, 1]/e[2] flag false effects 0 groups 0 | ready live false decision false journal 0 prepared - calls []
seed older group accepted | A Rain/b[0, 1]/e[2] -- marked false | B Rain/b[0, 1]/e[2] | host Rain/b[0, 1]/e[2] flag true effects 1 groups 1 | ready live false decision false journal 0 prepared - calls ["flag"]
marked | A Rainka/b[0, 1]/e[2] -- marked true | B Rain/b[0, 1]/e[2] | host Rain/b[0, 1]/e[2] flag true effects 1 groups 1 | ready live true decision false journal 513 prepared - calls ["flag"]
composition waiters 1
B request during composition | A Rainka/b[0, 1]/e[2] -- marked true | B Rain/b[0, 1]/e[2] | host Rain/b[0, 1]/e[2] flag true effects 1 groups 1 | busy live true decision false journal 513 prepared - calls ["flag"]
B Save refused busy host copied false history copied false
mutation refused before editing
B attempted edit | A Rainka/b[0, 1]/e[2] -- marked true | B Rain/b[0, 1]/e[2] | host Rain/b[0, 1]/e[2] flag true effects 1 groups 1 | busy live true decision false journal 513 prepared - calls ["flag"]
finish marking | A Rainか/b[0, 1]/e[2] U- marked false | B Rain/b[0, 1]/e[2] | host Rain/b[0, 1]/e[2] flag true effects 1 groups 1 | busy live true decision false journal 518 prepared - calls ["flag"]
B follower accepted | A Rain/b[0, 1]/e[2] -- marked false | B Rain/b[0, 1]/e[2] | host Rain/b[0, 1]/e[2] flag true effects 3 groups 3 | ready live false decision false journal 0 prepared - calls ["flag", "replace", "undo"]
B Save published at 3
close closed

== composeCommand ==
AppKit view manager false window routes true
AppKit view manager false window routes true
open | A Rain/b[0, 1]/e[2] -- marked false | B Rain/b[0, 1]/e[2] | host Rain/b[0, 1]/e[2] flag false effects 0 groups 0 | ready live false decision false journal 0 prepared - calls []
seed older group accepted | A Rain/b[0, 1]/e[2] -- marked false | B Rain/b[0, 1]/e[2] | host Rain/b[0, 1]/e[2] flag true effects 1 groups 1 | ready live false decision false journal 0 prepared - calls ["flag"]
marked | A Rainka/b[0, 1]/e[2] -- marked true | B Rain/b[0, 1]/e[2] | host Rain/b[0, 1]/e[2] flag true effects 1 groups 1 | ready live true decision false journal 513 prepared - calls ["flag"]
composition waiters 1
B request during composition | A Rainka/b[0, 1]/e[2] -- marked true | B Rain/b[0, 1]/e[2] | host Rain/b[0, 1]/e[2] flag true effects 1 groups 1 | busy live true decision false journal 513 prepared - calls ["flag"]
B Save refused busy host copied false history copied false
mutation refused before editing
B attempted edit | A Rainka/b[0, 1]/e[2] -- marked true | B Rain/b[0, 1]/e[2] | host Rain/b[0, 1]/e[2] flag true effects 1 groups 1 | busy live true decision false journal 513 prepared - calls ["flag"]
finish marking | A Rainか/b[0, 1]/e[2] U- marked false | B Rain/b[0, 1]/e[2] | host Rain/b[0, 1]/e[2] flag true effects 1 groups 1 | busy live true decision false journal 518 prepared - calls ["flag"]
B follower accepted | A Rainか/b[0, 1]/e[2] -- marked false | B Rainか/b[0, 1]/e[2] | host Rainか/b[0, 1]/e[2] flag false effects 3 groups 3 | ready live false decision false journal 0 prepared - calls ["flag", "replace", "flag"]
B Save published at 3
close closed

== refuseUndo ==
AppKit view manager false window routes true
AppKit view manager false window routes true
open | A Rain/b[0, 1]/e[2] -- marked false | B Rain/b[0, 1]/e[2] | host Rain/b[0, 1]/e[2] flag false effects 0 groups 0 | ready live false decision false journal 0 prepared - calls []
seed older group accepted | A Rain/b[0, 1]/e[2] -- marked false | B Rain/b[0, 1]/e[2] | host Rain/b[0, 1]/e[2] flag true effects 1 groups 1 | ready live false decision false journal 0 prepared - calls ["flag"]
marked | A Rainka/b[0, 1]/e[2] -- marked true | B Rain/b[0, 1]/e[2] | host Rain/b[0, 1]/e[2] flag true effects 1 groups 1 | ready live true decision false journal 513 prepared - calls ["flag"]
composition waiters 1
B request during composition | A Rainka/b[0, 1]/e[2] -- marked true | B Rain/b[0, 1]/e[2] | host Rain/b[0, 1]/e[2] flag true effects 1 groups 1 | busy live true decision false journal 513 prepared - calls ["flag"]
B Save refused busy host copied false history copied false
mutation refused before editing
B attempted edit | A Rainka/b[0, 1]/e[2] -- marked true | B Rain/b[0, 1]/e[2] | host Rain/b[0, 1]/e[2] flag true effects 1 groups 1 | busy live true decision false journal 513 prepared - calls ["flag"]
finish marking | A Rainか/b[0, 1]/e[2] U- marked false | B Rain/b[0, 1]/e[2] | host Rain/b[0, 1]/e[2] flag true effects 1 groups 1 | busy live true decision false journal 518 prepared - calls ["flag"]
B follower unexecuted/prerequisiteRejected | A Rainか/b[0, 1]/e[2] U- marked false | B Rain/b[0, 1]/e[2] | host Rain/b[0, 1]/e[2] flag true effects 1 groups 1 | ready live true decision true journal 1264 prepared D1888139-556F-4E16-9FE9-A8F89761C419 calls ["flag", "refuse"]
B Save refused busy host copied false history copied false
B Save refused busy host copied false history copied false
B Undo unexecuted/prerequisiteRejected | A Rainか/b[0, 1]/e[2] U- marked false | B Rain/b[0, 1]/e[2] | host Rain/b[0, 1]/e[2] flag true effects 1 groups 1 | ready live true decision true journal 1264 prepared C66EE8EF-2B3D-4C1D-A340-32111418D454 calls ["flag", "refuse", "refuse"]
B flag unexecuted/busy | A Rainか/b[0, 1]/e[2] U- marked false | B Rain/b[0, 1]/e[2] | host Rain/b[0, 1]/e[2] flag true effects 1 groups 1 | ready live true decision true journal 1264 prepared C66EE8EF-2B3D-4C1D-A340-32111418D454 calls ["flag", "refuse", "refuse"]
explicit discard noChange | A Rain/b[0, 1]/e[2] -- marked false | B Rain/b[0, 1]/e[2] | host Rain/b[0, 1]/e[2] flag true effects 1 groups 1 | ready live false decision false journal 0 prepared - calls ["flag", "refuse", "refuse"]
close closed

== refuseCommand ==
AppKit view manager false window routes true
AppKit view manager false window routes true
open | A Rain/b[0, 1]/e[2] -- marked false | B Rain/b[0, 1]/e[2] | host Rain/b[0, 1]/e[2] flag false effects 0 groups 0 | ready live false decision false journal 0 prepared - calls []
seed older group accepted | A Rain/b[0, 1]/e[2] -- marked false | B Rain/b[0, 1]/e[2] | host Rain/b[0, 1]/e[2] flag true effects 1 groups 1 | ready live false decision false journal 0 prepared - calls ["flag"]
marked | A Rainka/b[0, 1]/e[2] -- marked true | B Rain/b[0, 1]/e[2] | host Rain/b[0, 1]/e[2] flag true effects 1 groups 1 | ready live true decision false journal 513 prepared - calls ["flag"]
composition waiters 1
B request during composition | A Rainka/b[0, 1]/e[2] -- marked true | B Rain/b[0, 1]/e[2] | host Rain/b[0, 1]/e[2] flag true effects 1 groups 1 | busy live true decision false journal 513 prepared - calls ["flag"]
B Save refused busy host copied false history copied false
mutation refused before editing
B attempted edit | A Rainka/b[0, 1]/e[2] -- marked true | B Rain/b[0, 1]/e[2] | host Rain/b[0, 1]/e[2] flag true effects 1 groups 1 | busy live true decision false journal 513 prepared - calls ["flag"]
finish marking | A Rainか/b[0, 1]/e[2] U- marked false | B Rain/b[0, 1]/e[2] | host Rain/b[0, 1]/e[2] flag true effects 1 groups 1 | busy live true decision false journal 518 prepared - calls ["flag"]
B follower unexecuted/prerequisiteRejected | A Rainか/b[0, 1]/e[2] U- marked false | B Rain/b[0, 1]/e[2] | host Rain/b[0, 1]/e[2] flag true effects 1 groups 1 | ready live true decision true journal 1264 prepared 668C10B2-E4DF-4CAF-ACFA-0CF1F5FF9C98 calls ["flag", "refuse"]
B Save refused busy host copied false history copied false
B Save refused busy host copied false history copied false
B Undo unexecuted/prerequisiteRejected | A Rainか/b[0, 1]/e[2] U- marked false | B Rain/b[0, 1]/e[2] | host Rain/b[0, 1]/e[2] flag true effects 1 groups 1 | ready live true decision true journal 1264 prepared ECCDE896-CA5C-4D26-88E0-0877D38B1B90 calls ["flag", "refuse", "refuse"]
B flag unexecuted/busy | A Rainか/b[0, 1]/e[2] U- marked false | B Rain/b[0, 1]/e[2] | host Rain/b[0, 1]/e[2] flag true effects 1 groups 1 | ready live true decision true journal 1264 prepared ECCDE896-CA5C-4D26-88E0-0877D38B1B90 calls ["flag", "refuse", "refuse"]
explicit discard noChange | A Rain/b[0, 1]/e[2] -- marked false | B Rain/b[0, 1]/e[2] | host Rain/b[0, 1]/e[2] flag true effects 1 groups 1 | ready live false decision false journal 0 prepared - calls ["flag", "refuse", "refuse"]
close closed

== stale ==
AppKit view manager false window routes true
AppKit view manager false window routes true
open | A Rain/b[0, 1]/e[2] -- marked false | B Rain/b[0, 1]/e[2] | host Rain/b[0, 1]/e[2] flag false effects 0 groups 0 | ready live false decision false journal 0 prepared - calls []
draft | A Rain/b[0, 1, 2, 3]/e[2] U- marked false | B Rain/b[0, 1]/e[2] | host Rain/b[0, 1]/e[2] flag false effects 0 groups 0 | ready live true decision false journal 518 prepared - calls []
host advanced revision without text change | A Rain/b[0, 1, 2, 3]/e[2] U- marked false | B Rain/b[0, 1]/e[2] | host Rain/b[0, 1]/e[2] flag false effects 0 groups 0 | ready live true decision false journal 518 prepared - calls []
B Save refused busy host copied false history copied false
B Undo unexecuted/identityConflict | A Rain/b[0, 1, 2, 3]/e[2] U- marked false | B Rain/b[0, 1]/e[2] | host Rain/b[0, 1]/e[2] flag false effects 0 groups 0 | blocked/identityConflict live true decision false journal 518 prepared - calls []
B flag unexecuted/identityConflict | A Rain/b[0, 1, 2, 3]/e[2] U- marked false | B Rain/b[0, 1]/e[2] | host Rain/b[0, 1]/e[2] flag false effects 0 groups 0 | blocked/identityConflict live true decision false journal 518 prepared - calls []
discard noChange | A Rain/b[0, 1]/e[2] -- marked false | B Rain/b[0, 1]/e[2] | host Rain/b[0, 1]/e[2] flag false effects 0 groups 0 | ready live false decision false journal 0 prepared - calls []
close closed

== before ==
AppKit view manager false window routes true
AppKit view manager false window routes true
open | A Rain/b[0, 1]/e[2] -- marked false | B Rain/b[0, 1]/e[2] | host Rain/b[0, 1]/e[2] flag false effects 0 groups 0 | ready live false decision false journal 0 prepared - calls []
draft persisted | A Rain/b[0, 1, 2, 3]/e[2] U- marked false | B Rain/b[0, 1]/e[2] | host Rain/b[0, 1]/e[2] flag false effects 0 groups 0 | ready live true decision false journal 518 prepared - calls []
stop before preparation

== retry ==
AppKit view manager false window routes true
AppKit view manager false window routes true
open | A Rain/b[0, 1, 2, 3]/e[2] -- marked false | B Rain/b[0, 1]/e[2] | host Rain/b[0, 1]/e[2] flag false effects 0 groups 0 | ready live true decision true journal 518 prepared - calls []
B Save refused busy host copied false history copied false
B Undo unexecuted/busy | A Rain/b[0, 1, 2, 3]/e[2] -- marked false | B Rain/b[0, 1]/e[2] | host Rain/b[0, 1]/e[2] flag false effects 0 groups 0 | ready live true decision true journal 518 prepared - calls []
B flag unexecuted/busy | A Rain/b[0, 1, 2, 3]/e[2] -- marked false | B Rain/b[0, 1]/e[2] | host Rain/b[0, 1]/e[2] flag false effects 0 groups 0 | ready live true decision true journal 518 prepared - calls []
retry accepted | A Rain/b[0, 1, 2, 3]/e[2] -- marked false | B Rain/b[0, 1, 2, 3]/e[2] | host Rain/b[0, 1, 2, 3]/e[2] flag false effects 1 groups 1 | ready live false decision false journal 0 prepared - calls ["replace"]
host file unchanged by recovery false
B Save published at 1
close closed

== after ==
AppKit view manager false window routes true
AppKit view manager false window routes true
open | A Rain/b[0, 1]/e[2] -- marked false | B Rain/b[0, 1]/e[2] | host Rain/b[0, 1]/e[2] flag false effects 0 groups 0 | ready live false decision false journal 0 prepared - calls []
draft persisted | A Rain/b[0, 1, 2, 3]/e[2] U- marked false | B Rain/b[0, 1]/e[2] | host Rain/b[0, 1]/e[2] flag false effects 0 groups 0 | ready live true decision false journal 518 prepared - calls []
stop after atomic host write, before reply | receipt B9E64AC5-BA3A-4A96-96E8-1218BC1BDFC4 effects 1

== retry ==
AppKit view manager false window routes true
AppKit view manager false window routes true
open | A Rain/b[0, 1, 2, 3]/e[2] -- marked false | B Rain/b[0, 1]/e[2] | host Rain/b[0, 1, 2, 3]/e[2] flag false effects 1 groups 1 | ready live true decision true journal 1265 prepared B9E64AC5-BA3A-4A96-96E8-1218BC1BDFC4 calls ["receipt"]
prepared B9E64AC5-BA3A-4A96-96E8-1218BC1BDFC4 matches host receipt true
B Save refused busy host copied false history copied false
B Undo unexecuted/busy | A Rain/b[0, 1, 2, 3]/e[2] -- marked false | B Rain/b[0, 1]/e[2] | host Rain/b[0, 1, 2, 3]/e[2] flag false effects 1 groups 1 | ready live true decision true journal 1265 prepared B9E64AC5-BA3A-4A96-96E8-1218BC1BDFC4 calls ["receipt"]
B flag unexecuted/busy | A Rain/b[0, 1, 2, 3]/e[2] -- marked false | B Rain/b[0, 1]/e[2] | host Rain/b[0, 1, 2, 3]/e[2] flag false effects 1 groups 1 | ready live true decision true journal 1265 prepared B9E64AC5-BA3A-4A96-96E8-1218BC1BDFC4 calls ["receipt"]
retry accepted | A Rain/b[0, 1, 2, 3]/e[2] -- marked false | B Rain/b[0, 1, 2, 3]/e[2] | host Rain/b[0, 1, 2, 3]/e[2] flag false effects 1 groups 1 | ready live false decision false journal 0 prepared - calls ["receipt"]
host file unchanged by recovery true
B Save published at 1
close closed

== unknown ==
AppKit view manager false window routes true
AppKit view manager false window routes true
open | A Rain/b[0, 1]/e[2] -- marked false | B Rain/b[0, 1]/e[2] | host Rain/b[0, 1]/e[2] flag false effects 0 groups 0 | ready live false decision false journal 0 prepared - calls []
draft | A Rain/b[0, 1, 2, 3]/e[2] U- marked false | B Rain/b[0, 1]/e[2] | host Rain/b[0, 1]/e[2] flag false effects 0 groups 0 | ready live true decision false journal 518 prepared - calls []
unrelated callback targeting A | A Rain/b[0, 1, 2, 3]/e[2] U- marked false | B Rain/b[0, 1]/e[2] | host Rain/b[0, 1]/e[2] flag false effects 0 groups 0 | blocked/hostProtocol live true decision false journal 518 prepared - calls []
B Save refused busy host copied false history copied false
B Undo unexecuted/hostProtocol | A Rain/b[0, 1, 2, 3]/e[2] U- marked false | B Rain/b[0, 1]/e[2] | host Rain/b[0, 1]/e[2] flag false effects 0 groups 0 | blocked/hostProtocol live true decision false journal 518 prepared - calls []
B flag unexecuted/hostProtocol | A Rain/b[0, 1, 2, 3]/e[2] U- marked false | B Rain/b[0, 1]/e[2] | host Rain/b[0, 1]/e[2] flag false effects 0 groups 0 | blocked/hostProtocol live true decision false journal 518 prepared - calls []
detach A | A Rain/b[0, 1, 2, 3]/e[2] -- marked false | B Rain/b[0, 1]/e[2] | host Rain/b[0, 1]/e[2] flag false effects 0 groups 0 | blocked/hostProtocol live false decision true journal 518 prepared - calls []
editor and foreign callbacks retained true true
retained after host certification false false
explicit discard noChange | A Rain/b[0, 1, 2, 3]/e[2] -- marked false | B Rain/b[0, 1]/e[2] | host Rain/b[0, 1]/e[2] flag false effects 0 groups 0 | ready live false decision false journal 0 prepared - calls []
close closed

== oversize ==
AppKit view manager false window routes true
AppKit view manager false window routes true
open | A Rain/b[0, 1]/e[2] -- marked false | B Rain/b[0, 1]/e[2] | host Rain/b[0, 1]/e[2] flag false effects 0 groups 0 | ready live false decision false journal 0 prepared - calls []
at cap 4096 | A 4057B/b[0, 1]/e[2] U- marked false | B Rain/b[0, 1]/e[2] | host Rain/b[0, 1]/e[2] flag false effects 0 groups 0 | ready live true decision false journal 5918 prepared - calls []
next capture 4097 | A 4058B/b[0, 1]/e[2] U- marked false | B Rain/b[0, 1]/e[2] | host Rain/b[0, 1]/e[2] flag false effects 0 groups 0 | blocked/capacity live true decision false journal 5918 prepared - calls []
prior journal intact true
B Save refused busy host copied false history copied false
B Undo unexecuted/capacity | A 4058B/b[0, 1]/e[2] U- marked false | B Rain/b[0, 1]/e[2] | host Rain/b[0, 1]/e[2] flag false effects 0 groups 0 | blocked/capacity live true decision false journal 5918 prepared - calls []
B flag unexecuted/capacity | A 4058B/b[0, 1]/e[2] U- marked false | B Rain/b[0, 1]/e[2] | host Rain/b[0, 1]/e[2] flag false effects 0 groups 0 | blocked/capacity live true decision false journal 5918 prepared - calls []
still intact true
explicit discard noChange | A Rain/b[0, 1]/e[2] -- marked false | B Rain/b[0, 1]/e[2] | host Rain/b[0, 1]/e[2] flag false effects 0 groups 0 | ready live false decision false journal 0 prepared - calls []
close closed

== writeFailure ==
AppKit view manager false window routes true
AppKit view manager false window routes true
open | A Rain/b[0, 1]/e[2] -- marked false | B Rain/b[0, 1]/e[2] | host Rain/b[0, 1]/e[2] flag false effects 0 groups 0 | ready live false decision false journal 0 prepared - calls []
at cap 4096 | A 4057B/b[0, 1]/e[2] U- marked false | B Rain/b[0, 1]/e[2] | host Rain/b[0, 1]/e[2] flag false effects 0 groups 0 | ready live true decision false journal 5918 prepared - calls []
next capture 41 | A Drip/b[0]/e[2] U- marked false | B Rain/b[0, 1]/e[2] | host Rain/b[0, 1]/e[2] flag false effects 0 groups 0 | blocked/storage live true decision false journal 5918 prepared - calls []
prior journal intact true
B Save refused busy host copied false history copied false
B Undo unexecuted/storage | A Drip/b[0]/e[2] U- marked false | B Rain/b[0, 1]/e[2] | host Rain/b[0, 1]/e[2] flag false effects 0 groups 0 | blocked/storage live true decision false journal 5918 prepared - calls []
B flag unexecuted/storage | A Drip/b[0]/e[2] U- marked false | B Rain/b[0, 1]/e[2] | host Rain/b[0, 1]/e[2] flag false effects 0 groups 0 | blocked/storage live true decision false journal 5918 prepared - calls []
still intact true
explicit discard noChange | A Rain/b[0, 1]/e[2] -- marked false | B Rain/b[0, 1]/e[2] | host Rain/b[0, 1]/e[2] flag false effects 0 groups 0 | ready live false decision false journal 0 prepared - calls []
close closed

== measure ==
AppKit view manager false window routes true
AppKit view manager false window routes true
capture paragraph book 8192 UTF16 read 1024 base bytes 1064 proposal bytes 1066 journal bytes 3238 state ready median ms 0.270 samples ["0.858", "0.412", "0.287", "0.270", "0.245", "0.245", "0.251"]
close closed
AppKit view manager false window routes true
AppKit view manager false window routes true
capture whole book 8192 UTF16 read 8192 base bytes 8248 proposal bytes 8253 journal bytes 22402 state ready median ms 0.504 samples ["0.855", "0.563", "0.504", "0.467", "0.614", "0.495", "0.466"]
close closed
AppKit view manager false window routes true
AppKit view manager false window routes true
capture paragraph book 131072 UTF16 read 1024 base bytes 1064 proposal bytes 1066 journal bytes 3238 state ready median ms 0.310 samples ["0.613", "0.312", "0.269", "0.310", "0.341", "0.306", "0.266"]
close closed
AppKit view manager false window routes true
AppKit view manager false window routes true
capture whole book 131072 UTF16 read 131072 base bytes 131248 proposal bytes 131253 journal bytes 350402 state ready median ms 4.241 samples ["4.398", "4.265", "4.121", "4.159", "4.153", "4.298", "4.241"]
close closed
AppKit view manager false window routes true
AppKit view manager false window routes true
capture paragraph book 1048576 UTF16 read 1024 base bytes 1064 proposal bytes 1066 journal bytes 3238 state ready median ms 0.283 samples ["0.612", "0.546", "0.305", "0.283", "0.257", "0.260", "0.274"]
close closed
AppKit view manager false window routes true
AppKit view manager false window routes true
capture whole book 1048576 UTF16 read 1048576 base bytes 1049648 proposal bytes 1049653 journal bytes 2799470 state ready median ms 31.017 samples ["32.131", "32.778", "31.723", "30.754", "29.168", "30.678", "31.017"]
close closed
AppKit view manager false window routes true
AppKit view manager false window routes true
capture paragraph book 4194304 UTF16 read 1024 base bytes 1064 proposal bytes 1066 journal bytes 3238 state ready median ms 0.245 samples ["0.554", "0.301", "0.267", "0.245", "0.225", "0.230", "0.220"]
close closed
AppKit view manager false window routes true
AppKit view manager false window routes true
capture whole book 4194304 UTF16 read 4194304 base bytes 4198448 proposal bytes 4198453 journal bytes 11196270 state ready median ms 116.700 samples ["117.731", "116.768", "117.312", "115.524", "115.478", "116.255", "116.700"]
close closed
```

## Repeat run

All lines matched after removing generated UUIDs and capture times. The timing samples from the second run follow.

```text
capture paragraph book 8192 UTF16 read 1024 base bytes 1064 proposal bytes 1066 journal bytes 3238 state ready median ms 0.416 samples ["0.765", "0.416", "0.362", "0.396", "0.614", "0.423", "0.318"]
capture whole book 8192 UTF16 read 8192 base bytes 8248 proposal bytes 8253 journal bytes 22402 state ready median ms 1.222 samples ["1.489", "1.064", "1.222", "1.232", "1.385", "1.188", "1.134"]
capture paragraph book 131072 UTF16 read 1024 base bytes 1064 proposal bytes 1066 journal bytes 3238 state ready median ms 0.584 samples ["1.006", "0.712", "0.584", "0.651", "0.438", "0.574", "0.464"]
capture whole book 131072 UTF16 read 131072 base bytes 131248 proposal bytes 131253 journal bytes 350402 state ready median ms 16.486 samples ["5.199", "4.896", "37.495", "62.989", "16.486", "26.144", "8.541"]
capture paragraph book 1048576 UTF16 read 1024 base bytes 1064 proposal bytes 1066 journal bytes 3238 state ready median ms 1.248 samples ["12.351", "1.248", "0.626", "0.636", "1.265", "4.135", "1.104"]
capture whole book 1048576 UTF16 read 1048576 base bytes 1049648 proposal bytes 1049653 journal bytes 2799470 state ready median ms 66.619 samples ["88.691", "65.569", "124.305", "77.964", "66.619", "50.339", "59.496"]
capture paragraph book 4194304 UTF16 read 1024 base bytes 1064 proposal bytes 1066 journal bytes 3238 state ready median ms 0.263 samples ["0.638", "0.391", "0.284", "0.260", "0.255", "0.263", "0.252"]
capture whole book 4194304 UTF16 read 4194304 base bytes 4198448 proposal bytes 4198453 journal bytes 11196270 state ready median ms 131.772 samples ["137.550", "134.426", "131.772", "128.920", "142.368", "130.278", "125.679"]
```
