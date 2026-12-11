<!--
SPDX-FileCopyrightText: 2026 the Folio Project
SPDX-License-Identifier: MIT
-->

# History V2 on live iCloud Drive

A Mac running macOS 27.2.1 and a physical iPhone 16 Pro Max running iOS 27.2.1 completed two same-account iCloud Drive round trips on December 11, 2026. The Mac command and signed iPhone app used Release builds from Xcode 27.2 (27B52) and the Durable Notes sample’s JSON document, host receipts and SQLite history. The iPhone obtained access through the system Files picker. Its development connection carried the executable and diagnostic report. The document, database and handoff markers traveled through iCloud Drive.

| History at first Mac handoff | Mac closed and published (CST) | iPhone evidence retrieved (CST) | Mac verification finished (CST) |
| --- | --- | --- | --- |
| New V2 | 15:34:43 | 15:36:47 | 15:37:02 |
| Migrated 0.2.0 | 15:42:17 | 15:48:18 | 15:48:30 |

The Mac published two accepted edits. The iPhone verified both receipts and file hashes, undid the second edit, redid it, and submitted a two-field edit containing a fresh phone-generated value. A new Mac process opened the returned pair with five receipts and that independent value, undid and redid the phone edit, then closed and reopened the session with seven receipts. Each wait required the generated run identity and matching document and database hashes before opening. Both devices closed the writer before passing control.

| History | Handoff | File | Bytes | SHA-256 on both endpoints |
| --- | --- | --- | ---: | --- |
| New V2 | Mac → iPhone | Note.json | 1,152 | `2107038c156b216e178cad13909f2a5d03ce8d5514f88f93e4337c23af34599c` |
| New V2 | Mac → iPhone | History.sqlite | 131,072 | `a15308cb587634883f5140dc9d15892c9405f9db5620f408af01f95192f43fee` |
| New V2 | iPhone → Mac | Note.json | 2,560 | `a1eb96306a5f5d38e85a854b7021ca706cbbb6564e9a9bb342904fb1d9e624b1` |
| New V2 | iPhone → Mac | History.sqlite | 139,264 | `a47aaadc41f4adb85c91fc7614840d1c260aded59bb254b128050094dd7b9dca` |
| Migrated 0.2.0 | Mac → iPhone | Note.json | 1,100 | `3b0f1f6db9f59f39dbd77563ecfff50860f0c8a50cda141ec8b49ef3113c94f8` |
| Migrated 0.2.0 | Mac → iPhone | History.sqlite | 131,072 | `578338b73e68550064a73d12ea9878c9bba72e8c7bad8293400eed3004ecf211` |
| Migrated 0.2.0 | iPhone → Mac | Note.json | 2,560 | `171354fce7cba8c4aba3efb6cdc6220fae6b03b2aab271f1931b7f4ba86329f2` |
| Migrated 0.2.0 | iPhone → Mac | History.sqlite | 139,264 | `b7a7ccbf09374bdcebc8096b2907587f55aaff0009a9d195de9b3b272251fbf3` |

Each trial also transported a deliberately mismatched pair from divergent branches of one history. The host and history had equal receipt counts, the same working identity and the same generation. The iPhone and Mac each refused it with a suspended `identityConflict`. The document and main database retained the received hashes. The probe recorded zero unresolved provider versions at its observation points. Concurrent writers, a network outage, provider-generated conflict resolution, different iCloud accounts and wire transfer volume remain unqualified. The byte counts above describe the closed files.

## Candidate and migration identity

The first trial created V2 directly from a pre-commit working snapshot. Its framework source-tree SHA-256 was `c623dd33c3c832f008dc0ea06fb7efb02d3f4b3eed6ce73680406d1de3674e07`.

The second trial started with a document written by the published 0.2.0 Durable Notes sample and framework at `8d3ab774379413e9f330ce198aa27cb91eb4b74b`. The source V1 database SHA-256 was `422f38c60dab1c3d8c06b135e6283d8e9669dd3e3d5a4dd50e146bbc5b7281b7`. The production migration created a separate V2 database and retained the V1 SQLite family in its byte-verified retirement archive. The test also kept an independently verified original. The first outbound migrated Note.json in the table has the original 0.2.0 host bytes. Both endpoints used framework source-tree SHA-256 `120e20770c099f4e9c9bb609bffd4cb73e423913b9359a5051163b807ec86448` for the migrated round trip.

The migrated candidate’s compiled inputs exactly match production commit `dde937f68a86cd433a3d0f7cc32d9f510353f920`. One bundled documentation page changed wording before commit.

Each recorded build digest hashes a sorted-key Python JSON dictionary mapping the 103 copied framework files to their SHA-256 digests. Excluding five untracked Finder metadata files, the 98 tracked-input digests are `807e81411171f2579e5c2db4be72a224ef6ba16023bf19956e779c63883f1b62` for the new V2 trial and `2e602233d2ee59bd8ffe29a0289ad1f203ea72caa15a9939425292b8d274faab` for the migrated trial. All scratch qualification apps, their test runners and the two synthetic iCloud fixture directories were removed after verification.
