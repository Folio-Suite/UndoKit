<!--
SPDX-FileCopyrightText: 2026 the Folio Project
SPDX-License-Identifier: MIT
-->

# Onboarding validation for 1.0

On 2026-12-11 we checked [#85](https://github.com/Folio-Suite/UndoKit/issues/85)
against the [API freeze](api-baseline/README.md) with Xcode 27.2 (27B52).
The README now leads from installation through session ownership, receipts,
localized group names and interrupted work. The beta upgrade steps cover
reader retention and exhaustive switches. Supported histories start at 0.2.0.

- Ran `ruby scripts/check-documentation-examples.rb --configuration Debug`
  and repeated with `Release`. All nine Swift blocks passed in each run.
  The macOS walkthrough verified host state and receipts through Undo,
  Redo and reopen. UIKit and SwiftUI compiled against the iOS Simulator SDK.
- Typechecked the [Durable Notes resolver](../../Examples/DurableNotes/README.md#naming-accepted-groups)
  and shared typed integration blocks with Swift 6 in Debug and Release,
  using the walkthrough products and a main-actor AppKit wrapper.
  See the [naming review](2026-12-11-naming-and-localization.md).
- Reviewed wording against the glossary and support policy. The maintenance
  check passed. Both the website landing route and versioned 0.2.2 guide
  returned HTTP 200. The local DocC producer built with no article or symbol
  link diagnostics. Generated Core Data import and App Intents metadata
  warnings remain.

These checks cover development sources. Physical input, translated UI,
rendered layout and the signed release archive still need separate review.
Publication requires approval of the exact candidate at R1.
