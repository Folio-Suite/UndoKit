// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

internal import UndoKitDraftJournals

extension HistoryPreparedEvidence.Payload {
    init(_ payload: HistoryPayload) {
        self.init(family: payload.family, version: payload.version, data: payload.data)
    }
    var value: HistoryPayload { HistoryPayload(family: family, version: version, data: data) }
}

extension HistoryPreparedEvidence.Member {
    init(_ member: HistoryMember) {
        self.init(id: member.id, payload: HistoryPreparedEvidence.Payload(member.payload))
    }
    var value: HistoryMember { HistoryMember(id: id, payload: payload.value) }
}

extension HistoryPreparedEvidence.Command {
    init(_ command: HistoryCommand) {
        self.init(
            id: command.id, fingerprint: command.fingerprint,
            members: command.members.map(HistoryPreparedEvidence.Member.init),
            restorationOrigin: command.restorationOrigin,
            presentation: command.presentation.map(HistoryPreparedEvidence.Payload.init),
            expectedGeneration: command.expectedGeneration)
    }
    var value: HistoryCommand {
        HistoryCommand(
            id: id, fingerprint: fingerprint, members: members.map(\.value),
            restorationOrigin: restorationOrigin, presentation: presentation?.value,
            expectedGeneration: expectedGeneration)
    }
}
