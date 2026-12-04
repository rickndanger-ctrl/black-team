import XCTest
@testable import BlackTeamKit

final class DictationTranscriptTests: XCTestCase {
    func testRefinementsOfOneStretchReplaceEachOther() {
        var t = DictationTranscript(existing: "  Dear Sam, ")
        t.heard("I want"); t.heard("I wanted to"); t.heard("I wanted to ask")
        XCTAssertEqual(t.text, "Dear Sam, I wanted to ask")
    }

    func testAPauseThatRestartsTheRecognizersTextKeepsWhatWasSaid() {
        var t = DictationTranscript()
        t.heard("Can you pick up the pies"); t.heard("Can you pick up the pies at four")
        // After a pause the recognizer starts again from nothing.
        t.heard("And")
        XCTAssertEqual(t.text, "Can you pick up the pies at four And")
        t.heard("And bring the invoice")
        XCTAssertEqual(t.text, "Can you pick up the pies at four And bring the invoice")
    }

    func testAnEndedStretchStaysInFrontOfTheNextOne() {
        var t = DictationTranscript(existing: "Note:")
        t.heard("first part"); t.endStretch()
        XCTAssertEqual(t.text, "Note: first part")
        t.endStretch()   // a pass that ended on silence adds nothing
        t.heard("second part that is longer than the first")
        XCTAssertEqual(t.text, "Note: first part second part that is longer than the first")
    }

    func testAShortCorrectionIsNotTakenForANewStretch() {
        var t = DictationTranscript()
        t.heard("Hello there"); t.heard("Hello")
        XCTAssertEqual(t.text, "Hello")
    }
}
