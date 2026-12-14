<!--
SPDX-FileCopyrightText: 2026 the Folio Project
SPDX-License-Identifier: MIT
-->

# Hand off and verify versioned documentation

Run these commands from reviewed `main` after [verified GitHub publication](publication.md)
and a successful run of the [public installation verifier](public-install.md).
Keep the verifier's original stdout JSON as `PUBLIC_INSTALL` and retain its
SHA-256 separately as `PUBLIC_INSTALL_SHA256`. It binds the installed version
and source, its five published digests, DocC samples and the GitHub Latest observed during
installation verification. Set `INTENDED_LATEST` from the approved publication
plan. For a backport use its retained previous Latest. The command stops if the
observation and plan disagree. Refresh the evidence and review the intended
selection again if another release ships during the handoff.

The UndoKit CLI prepares the handoff and reads the live site. The Folio Suite
website maintainer owns packaging, the website source change, and deployment.

## Send the handoff

```sh
ruby scripts/release/website-handoff.rb prepare \
  --intended-latest "$INTENDED_LATEST" \
  --public-install "$PUBLIC_INSTALL" --public-install-sha256 "$PUBLIC_INSTALL_SHA256"
```

The JSON reports GitHub publication and public installation separately from the
pending website check. Send its release URL, full source revision, numbered URL,
intended Latest version, and `workflowInputs` to the [website maintainer](https://github.com/Folio-Suite/www-folio/blob/main/docs/documentation.md).
`source_sha256` identifies the exact public documentation archive and
`release_sha256` identifies the public release manifest. Start **Package
documentation release** with `publish=false` and review the resulting website
bundle. Once the website maintainer approves publication, publish and pin the
immutable website bundle in `src/data/documentation.json`. Review the numbered
and Latest routes in the build, then deploy the reviewed `www-folio` revision.

For a discretionary 1.0.2 backport after 1.1.0, add the pinned 1.0.2 bundle and
retain 1.1.0 as GitHub Latest and website Latest. Keep the website change in its
own repository and link that review and deployment from the private release record.

## Verify the live deployment

```sh
ruby scripts/release/website-handoff.rb verify \
  --intended-latest "$INTENDED_LATEST" \
  --public-install "$PUBLIC_INSTALL" --public-install-sha256 "$PUBLIC_INSTALL_SHA256" \
  > "$WEBSITE_VERIFICATION"
```

Use a new output file for every attempt. Supply
`--previous-verification "$PREVIOUS_VERIFICATION"` and
`--previous-verification-sha256 "$PREVIOUS_VERIFICATION_SHA256"` when you have a
retained successful report for the last verified deployment. `prepare` can also
include that result. Retain the successful report and record its SHA-256
independently for a future attempt.

Exit 0 from `verify` records `websiteVerification: passed`. The public HTTPS
checks bind the numbered mount to its release source in the deployed registry,
open the landing page, installation guide and `HistorySession` symbol by direct
URL, and check the DocC renderer resources, topic data, links, and search assets.
The three topic JSON files, search index and navigator index on the numbered
site must match the bytes from the reviewed public documentation archive.
Latest must match the approved selection, the installation receipt and
a fresh GitHub Latest read at the end of verification. A changed selection
appears in `observedGitHubLatest` and blocks the audit entry.
Its sampled topic and search bytes must match that version's numbered mount,
including when the release being verified is an older backport.

Complete the browser check on both routes. Open the installation guide through
the landing page and read the package and XCFramework steps. Search for
`HistorySession`, open its result, and directly refresh the guide and symbol
URLs. For a backport, use the version selector to confirm the numbered release
is reachable and Latest returns to the supported version. Record the deployed
website commit, run URL, browser results and any gaps with the release evidence.
The HTTP check samples routes and resources. The browser check covers navigation,
the search UI and rendering.

## Recover a partial website update

Exit 1 with a JSON report leaves the website step pending and records any
available registry, numbered and Latest results in `websiteChecks` and
`websiteErrors`. `observedWebsiteLatest` names the deployed registry selection
when the registry was readable. `lastVerifiedDocumentationVersion` identifies
Latest verified during this check or in the supplied earlier successful report.
A `null` value means there is no verified Latest in the evidence provided. An
input validation failure exits 1 with a diagnostic before sending HTTP requests.

Keep the completed GitHub publication and installation evidence. Record which
part of the site is public, its observed Latest and the last verified Latest.
Inspect the website review, pinned bundle, and deployment run. If the site
advanced incorrectly, ask the website maintainer to review and deploy a lockfile
change to restore the last verified Latest. Resume from the already published
UndoKit documentation archive and manifest. Reuse the pinned website bundle when
its bytes are sound. A corrected website bundle gets a new immutable website
asset identity and a reviewed lockfile change. Repeat the live checks after
deployment against the existing UndoKit release and tag.

If a published UndoKit asset is defective or its identity differs from the
approved evidence, stop the handoff and escalate to the maintainer. Preserve the
original tag, bytes and numbered documentation as evidence. Follow the
[withdrawal and recovery procedure](../release-preparation.md#verify-the-public-release-and-handle-failures)
for an approved withdrawal notice and a newly qualified correction. Keep the
previous verified documentation available while resolving the release defect.

## Review the audit entry and close shipped work

On a successful live HTTP check, `verify` generates `auditEntry.body`, its
`sha256` and a `closureChecklist`. The proposed body uses only the public
release and documentation URLs, released source, five published file names and
hashes, and check results. Review it along with the browser record and public
qualification limits. Keep full reports, local paths, signing material, private
issue details, and real user data out of the entry. Confirm the current release
decision and obtain separate authorization for the exact public text and
destination before posting.

- For each bug, verify the shipped fix and its regression evidence on the
  released line. Link the release and close the confirmed shipped issue after
  resolving any outstanding release verification failures.
- Keep unfinished [forward-ports](forward-ports.md) open on their affected lines
  and preserve their recorded deadlines.
- Reconcile the milestone against the released version and outstanding
  obligations. Close it after required work is complete and the pending items
  are explicitly tracked on the appropriate release lines.

Run `ruby scripts/release/website-handoff_test.rb` for isolated HTTP and release
report fixtures. The tests exercise backport Latest, partial failure and retry,
coverage of the sampled DocC assets, and the public audit entry. Live checks use
public HTTPS reads against `foliosuite.dev` and `api.github.com`.
