// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

import Foundation
import UndoKit
import XCTest

@MainActor func waitForHistoryTestSignal(
    _ signal: XCTestExpectation, file: StaticString = #filePath, line: UInt = #line
) async -> Bool {
    guard await XCTWaiter.fulfillment(of: [signal], timeout: 5) == .completed else {
        XCTFail("Timed out waiting for \(signal.description)", file: file, line: line)
        return false
    }
    return true
}

// Some state transitions have no callback. Bound the wait and let the caller release
// any paused host even when the transition fails to arrive.
@MainActor func waitForHistoryTestState(
    _ description: String, file: StaticString = #filePath, line: UInt = #line,
    until ready: () -> Bool
) async {
    let clock = ContinuousClock()
    let deadline = clock.now + .seconds(5)
    while !ready() {
        guard clock.now < deadline else {
            XCTFail("Timed out waiting for \(description)", file: file, line: line)
            return
        }
        await Task.yield()
    }
}

@MainActor struct ObservedHistoryTask<Outcome: Sendable> {
    let task: Task<Outcome, Never>
    private let completion: XCTestExpectation

    init(_ description: String, operation: @escaping @MainActor () async -> Outcome) {
        let completion = XCTestExpectation(description: description)
        self.completion = completion
        task = Task {
            let result = await operation()
            completion.fulfill()
            return result
        }
    }

    func result(file: StaticString = #filePath, line: UInt = #line) async -> Outcome? {
        guard await waitForHistoryTestSignal(completion, file: file, line: line) else {
            task.cancel()
            return nil
        }
        return await task.value
    }
}

@MainActor func admitWaitingCommand<Outcome: Equatable & Sendable>(
    capacity: (HistoryFailure) -> Outcome, submit: @escaping @MainActor () async -> Outcome,
    file: StaticString = #filePath, line: UInt = #line
) async -> ObservedHistoryTask<Outcome>? {
    // With an active delivery paused and one waiting slot, the capacity result
    // identifies which of the two submissions took that slot.
    let queueFull = XCTestExpectation(description: "Second candidate refused because the queue is full")
    let capacityResult = capacity(HistoryFailure(.capacity, stage: .admission, disposition: .usable))
    var refusedIndex: Int?
    let candidates = (0..<2).map { index in
        ObservedHistoryTask("Waiting Command completed") {
            let result = await submit()
            if result == capacityResult, refusedIndex == nil {
                refusedIndex = index
                queueFull.fulfill()
            }
            return result
        }
    }
    guard await waitForHistoryTestSignal(queueFull, file: file, line: line), let refusedIndex else {
        candidates.forEach { $0.task.cancel() }
        return nil
    }
    return candidates[1 - refusedIndex]
}
