<!--
SPDX-FileCopyrightText: 2026 the Folio Project
SPDX-License-Identifier: MIT
-->

# Clean run on December 17, 2026

Standard output from [the probe](run.sh). See the [investigation](README.md) for limits.

```text
Can a host-owned rich editor settle a formatting edit without losing meaning or live Redo?
session create ready revision 0 Rain bold=[0, 1] emphasis=[2]
baseline Rain bold=[0, 1] emphasis=[2] marked false undo false redo false registrations []
typing Rain! bold=[0, 1] emphasis=[2] marked false undo true redo false registrations ["selector/storage"]
format Rain! bold=[0, 1, 2, 3] emphasis=[2] marked false undo true redo false registrations ["selector/storage"]
undo format Rain! bold=[0, 1] emphasis=[2] marked false undo true redo true registrations ["selector/storage"]
undo typing Rain bold=[0, 1] emphasis=[2] marked false undo false redo true registrations ["selector/storage"]
redo typing Rain! bold=[0, 1] emphasis=[2] marked false undo true redo true registrations ["selector/storage"]
redo format Rain! bold=[0, 1, 2, 3] emphasis=[2] marked false undo true redo false registrations ["selector/storage"]
live restored true deliveries 0
unbound settle noChange revision 0 draft decision false
settle accepted revision 1 Rain! bold=[0, 1, 2, 3] emphasis=[2]
after refresh Rain! bold=[0, 1, 2, 3] emphasis=[2] marked false undo false redo false registrations []
durable undo accepted revision 2 Rain bold=[0, 1] emphasis=[2] baseline true
session existing ready revision 2 Rain bold=[0, 1] emphasis=[2]
durable redo accepted revision 3 Rain! bold=[0, 1, 2, 3] emphasis=[2] match true
stale edit rejected revision 3 Rain! bold=[0, 1, 2, 3] emphasis=[2]
restore mix accepted revision 4
style only Rain bold=[0, 1, 2, 3] emphasis=[2] marked false undo true redo false registrations ["selector/storage"]
text equal true rich equal false
obsolete revision, equal value rejected revision 4 live undo retained true
style only settlement accepted revision 5 Rain bold=[0, 1, 2, 3] emphasis=[2]
unbound draft before direct session Undo Rain? bold=[0, 1, 2, 3, 4] emphasis=[2] marked false undo true redo false registrations ["selector/storage"]
durable undo with unbound draft accepted restored mixed true host Rain bold=[0, 1] emphasis=[2] screen Rain? bold=[0, 1, 2, 3, 4] emphasis=[2] live undo true
before dropping unbound edit Rain bold=[0, 1, 2, 3] emphasis=[2] host Rain bold=[0, 1] emphasis=[2]
session existing ready revision 6 Rain bold=[0, 1] emphasis=[2]
after dropping unbound edit restored proposal false draft decision false
stock formatted Rain bold=[0, 1, 2, 3] emphasis=[2] live true canUndo true
stock live Undo Rain bold=[0, 1] emphasis=[2] canRedo true
stock live Redo Rain bold=[0, 1, 2, 3] emphasis=[2]
string mapper Rain Rain text equal true
stock settlement noChange writes 0 live false screen Rain bold=[0, 1, 2, 3] emphasis=[2] host Rain bold=[0, 1] emphasis=[2]
unrelated callback on editor retained true editing true
string mapper Rain Rain text equal true
second settlement noChange unrelated callback retained false
unexpected target Optional(UndoKit.HistoryFailureCause.hostProtocol) editing false
journal left before prepare Rain bold=[0, 1, 2, 3] emphasis=[2]
fresh process Rain bold=[0, 1] emphasis=[2] => Rain bold=[0, 1, 2, 3] emphasis=[2] revision 42 prepared false
characters 1024 proposed bytes 1063 file bytes 3165 median ms 0.292
characters 65536 proposed bytes 65575 file bytes 175197 median ms 1.101
characters 1048576 proposed bytes 1048615 file bytes 2796637 median ms 12.289
characters 8388608 proposed bytes 8388647 capacity, prior intact true
```
