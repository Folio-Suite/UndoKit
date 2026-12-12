// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

import Foundation

extension HistorySession {
    func nativeStateChanged(
        issue: HistoryFailure?, requiresDraftDecision: Bool,
        hasLiveUndo: Bool = false, hasLiveRedo: Bool = false
    ) {
        nativeIssue = issue
        self.requiresDraftDecision = requiresDraftDecision
        liveUndo = hasLiveUndo
        liveRedo = hasLiveRedo
        refreshStatus()
    }

    func refreshStatus() {
        // Retiring ownership takes precedence over ordinary availability.
        // A recorded lifecycle failure exposes a blocked close for retry.
        let phase: HistorySessionPhase
        if closed {
            phase = .closed
        } else if closeRequested && issue == nil {
            phase = .closing
        } else if opening {
            phase = .opening
        } else if issue != nil || nativeIssue != nil {
            phase = .blocked
        } else if snapshot.isSuspended {
            phase = .suspended
        } else if snapshot.hasPending || engine?.transaction.reconciling == true {
            phase = .busy
        } else {
            phase = .ready
        }
        // Native actions must respect presentation gates even when an eligible
        // durable group remains in the engine snapshot.
        let ready = phase == .ready && !requiresDraftDecision
        let next = HistorySessionStatus(
            phase: phase,
            canUndo: ready && (snapshot.canUndo || liveUndo), canRedo: ready && (snapshot.canRedo || liveRedo),
            issue: nativeIssue ?? issue, requiresDraftDecision: requiresDraftDecision)
        let resolved = ready && nativeActionNameResolver != nil ? try? engine?.nativeActionNames { [self] payload in
            try nativeActionNameResolver?(payload)
        } : nil
        let names = HistoryNativeActionNames(
            undo: next.canUndo ? resolved?.names.undo ?? "" : "",
            redo: next.canRedo ? resolved?.names.redo ?? "" : "")
        guard next != status || names != nativeActionNames else { return }
        status = next
        nativeActionNames = names
        nativeCoordinator.publish(status: next)
        // Presentations can disconnect from their callbacks.
        for observer in Array(observers.values) { observer(next) }
        collection?.changed()
    }
}
