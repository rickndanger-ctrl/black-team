import XCTest
@testable import BlackTeamKit

/// Tests for LoopGuard resilience upgrades: 3x identical detection and ping-pong alternating detection.
final class LoopAndDisciplineTests: XCTestCase {

    // MARK: - 3x Identical Loop Detection

    func testThreeIdenticalCallsInRow_detectsLoop_andWarningNoteOnSecondError() {
        var sut = LoopGuard()

        // 1st call: not an error, no loop yet
        let r1 = sut.note(name: "read", arguments: "path", output: "result", isError: false)
        XCTAssertFalse(r1, "1st call should not trigger loop")
        XCTAssertNil(sut.warningNote, "1st call should not set warningNote")
        XCTAssertNil(sut.loopSummary, "1st call should not set loopSummary")

        // 2nd call: isError=true → should fire warningNote (count==2, 2nd identical failing call)
        let r2 = sut.note(name: "read", arguments: "path", output: "result", isError: true)
        XCTAssertFalse(r2, "2nd call should not yet trigger limit (need 3)")
        XCTAssertNotNil(sut.warningNote, "2nd call with isError=true should set warningNote")
        XCTAssertNil(sut.loopSummary, "2nd call should not yet set loopSummary")

        // 3rd call: isError=true → loop triggered, warningNote cleared on next note
        let r3 = sut.note(name: "read", arguments: "path", output: "result", isError: true)
        XCTAssertTrue(r3, "3rd call should trigger loop limit")
        XCTAssertNil(sut.warningNote, "3rd call should clear warningNote (count is now 3, not 2)")
        XCTAssertEqual(sut.loopSummary, "repeating the same read call three times in a row and getting the same result")
    }

    func testThreeIdenticalCalls_noWarningWithoutError() {
        var sut = LoopGuard()

        _ = sut.note(name: "read", arguments: "path", output: "result", isError: false)
        _ = sut.note(name: "read", arguments: "path", output: "result", isError: false)
        // 3rd call without error
        let r3 = sut.note(name: "read", arguments: "path", output: "result", isError: false)
        XCTAssertTrue(r3, "3rd call without error should still trigger loop")
        XCTAssertNil(sut.warningNote, "No error → warningNote should remain nil")
        XCTAssertEqual(sut.loopSummary, "repeating the same read call three times in a row and getting the same result")
    }

    // MARK: - Ping-Pong Alternating Detection

    func testPingPongSixStepCycle_detectsOnStep6() {
        var sut = LoopGuard()

        // A -> B -> A -> B -> A -> B (6 calls, alternating, all isError=false)
        let r1 = sut.note(name: "edit", arguments: "p1", output: "o1", isError: false)  // step 1
        XCTAssertFalse(r1, "Step 1 should not trigger loop")
        let r2 = sut.note(name: "read", arguments: "p2", output: "o2", isError: false)  // step 2
        XCTAssertFalse(r2, "Step 2 should not trigger loop")
        let r3 = sut.note(name: "edit", arguments: "p1", output: "o1", isError: false)  // step 3
        XCTAssertFalse(r3, "Step 3 should not trigger loop")
        let r4 = sut.note(name: "read", arguments: "p2", output: "o2", isError: false)  // step 4
        XCTAssertFalse(r4, "Step 4 should not trigger loop (need 6 for alternating limit)")
        let r5 = sut.note(name: "edit", arguments: "p1", output: "o1", isError: false)  // step 5
        XCTAssertFalse(r5, "Step 5 should not trigger loop")
        let r6 = sut.note(name: "read", arguments: "p2", output: "o2", isError: false)  // step 6
        XCTAssertTrue(r6, "Step 6 should detect alternating ping-pong loop A B A B A B")
        XCTAssertEqual(sut.loopSummary, "alternating between edit and read three times in a row with the same results")
    }

    func testPingPongWarningNoteOnStep4WithError() {
        var sut = LoopGuard()

        // A -> B -> A -> B (4 calls, at step 4 the last 4 form [X, Y, X, Y])
        _ = sut.note(name: "edit", arguments: "p1", output: "o1", isError: false)  // step 1
        _ = sut.note(name: "read", arguments: "p2", output: "o2", isError: false)  // step 2
        _ = sut.note(name: "edit", arguments: "p1", output: "o1", isError: false)  // step 3
        let r4 = sut.note(name: "read", arguments: "p2", output: "o2", isError: true)  // step 4

        XCTAssertFalse(r4)
        XCTAssertNotNil(sut.warningNote, "Step 4 with isError=true should set warningNote via last-4 pattern")
        XCTAssertNil(sut.loopSummary, "Step 4 should not yet set loopSummary (need 6 steps for alternating)")

        // After step 5-6, the full alternating should trigger
        _ = sut.note(name: "edit", arguments: "p1", output: "o1", isError: false)  // step 5
        _ = sut.note(name: "read", arguments: "p2", output: "o2", isError: false)  // step 6
        XCTAssertEqual(sut.loopSummary, "alternating between edit and read three times in a row with the same results")
    }

    func testPingPongWarningFiresWhenFirstCallInPairFailedAndSecondSucceeded() {
        var sut = LoopGuard()
        _ = sut.note(name: "edit", arguments: "p1", output: "not found", isError: true)
        _ = sut.note(name: "read", arguments: "p1", output: "lines 1-10", isError: false)
        _ = sut.note(name: "edit", arguments: "p1", output: "not found", isError: true)
        let r4 = sut.note(name: "read", arguments: "p1", output: "lines 1-10", isError: false)
        XCTAssertFalse(r4)
        XCTAssertNotNil(sut.warningNote, "edit(fail) -> read(ok) repeated twice must warn on step 4")
    }

    func testPingPong_noFalsePositive_onBrokenPattern() {
        var sut = LoopGuard()

        // A -> B -> A' -> C -> A -> B (non-alternating 6-call sequence due to broken pattern)
        _ = sut.note(name: "edit", arguments: "p1", output: "o1", isError: false)  // step 1
        _ = sut.note(name: "read", arguments: "p2", output: "o2", isError: false)  // step 2
        _ = sut.note(name: "edit", arguments: "p1", output: "o3", isError: false)  // step 3 - different output breaks pattern
        _ = sut.note(name: "read", arguments: "p2", output: "o2", isError: false)  // step 4
        _ = sut.note(name: "edit", arguments: "p1", output: "o1", isError: false)  // step 5
        _ = sut.note(name: "read", arguments: "p2", output: "o2", isError: false)  // step 6

        // Should NOT have alternating loopSummary because the pattern was broken at step 3
        XCTAssertNil(sut.loopSummary, "Broken pattern should not set loopSummary")
        // warningNote should be nil since no isError
        XCTAssertNil(sut.warningNote, "No errors → warningNote should be nil")
    }

    // MARK: - Non-Looping Sequences

    func testNonLoopingSequence_noFalseTrigger() {
        var sut = LoopGuard()

        // A -> B -> A -> C -> A -> B (should never false-trigger alternating or 3x identical)
        _ = sut.note(name: "edit", arguments: "p1", output: "o1", isError: false)  // step 1
        _ = sut.note(name: "read", arguments: "p2", output: "o2", isError: false)  // step 2
        _ = sut.note(name: "edit", arguments: "p1", output: "o3", isError: false)  // step 3 - different output
        _ = sut.note(name: "read", arguments: "p2", output: "o4", isError: false)  // step 4 - different output
        _ = sut.note(name: "edit", arguments: "p1", output: "o5", isError: false)  // step 5 - different output
        _ = sut.note(name: "read", arguments: "p2", output: "o6", isError: false)  // step 6 - different output

        // loopSummary should be nil since no loop was detected
        XCTAssertNil(sut.loopSummary, "Non-looping sequence should not set loopSummary")
        // warningNote should be nil since no isError
        XCTAssertNil(sut.warningNote, "No errors → warningNote should be nil")
    }

    // MARK: - Reset

    func testReset_clearsAllState() {
        var sut = LoopGuard()

        // Build up state: 3 identical calls to trigger loop detection
        _ = sut.note(name: "edit", arguments: "p1", output: "o1", isError: true)  // call 1
        _ = sut.note(name: "edit", arguments: "p1", output: "o1", isError: true)  // call 2 - warningNote set
        XCTAssertTrue(sut.note(name: "edit", arguments: "p1", output: "o1", isError: true))  // call 3 - loop triggered

        // After 3 identical erroring calls, loopSummary should be set
        XCTAssertNotNil(sut.loopSummary, "should have loopSummary after 3 identical erroring calls")
        // warningNote was set on call 2, but cleared on call 3 (count is now 3, not 2)
        // The important thing is reset clears everything

        // Reset
        sut.reset()

        // All state should be cleared
        XCTAssertEqual(sut.last, "", "last should be empty after reset")
        XCTAssertEqual(sut.count, 0, "count should be 0 after reset")
        XCTAssertEqual(sut.history.count, 0, "history should be empty after reset")
        XCTAssertNil(sut.loopSummary, "loopSummary should be nil after reset")
        XCTAssertNil(sut.warningNote, "warningNote should be nil after reset")
    }
}
