import XCTest
@testable import BlackTeamKit

// Working from an Obsidian board: the note format (kept byte for byte), claims with leases, compare-and-set against other writers, atomic
// writes, the stages written back with artifacts and Log lines, gates answered in Black Team or in the note, and the rule that nothing is ever
// merged. Everything uses temporary folders and temporary git repositories, and the scripted models of OrgTests. The real vault is never touched.

final class OrgBoardNoteTests: XCTestCase {
    static let sample = """
    ---
    id: T-7
    title: Add dark mode
    status: ready
    stage: intake
    priority: p1
    owner:
    claimed:
    lease_until:
    role:
    branch:
    pr:
    created: 2026-10-01T09:00:00Z
    updated: 2026-10-01
    labels: [ui, theme]
    reviewers:
      - hermes
      - codex
    custom_field: "keep: me"
    ---
    ## Context
    The app only has a light theme.

    ## Acceptance criteria
    - A toggle in Settings
    - Remembered after restart

    ## Plan

    ## Design notes (from Codex)
    Keep the contrast above 4.5.

    ## Log
    - 2026-10-01T09:00 hermes: created
    - 2026-10-02T10:00 codex: looked at it

    """

    func testReadsTheFieldsAndSections() {
        let n = BoardNote(Self.sample)
        XCTAssertTrue(n.valid)
        XCTAssertEqual(n.id, "T-7"); XCTAssertEqual(n.title, "Add dark mode"); XCTAssertEqual(n.status, "ready"); XCTAssertEqual(n.stage, "intake")
        XCTAssertEqual(n.priority, "p1"); XCTAssertEqual(n.rank, 1); XCTAssertEqual(n.owner, "")
        XCTAssertNotNil(n.created)
        XCTAssertEqual(n.section("Context"), "The app only has a light theme.")
        XCTAssertEqual(n.section("Acceptance criteria"), "- A toggle in Settings\n- Remembered after restart")
        XCTAssertEqual(n.section("Design notes (from Codex)"), "Keep the contrast above 4.5.")
        XCTAssertEqual(n.log, ["- 2026-10-01T09:00 hermes: created", "- 2026-10-02T10:00 codex: looked at it"])
        XCTAssertTrue(n.free(at: Date()))
    }

    func testEditingChangesOnlyTheLinesItMeansToAndKeepsEverythingElseByteForByte() {
        let moment = Date(timeIntervalSince1970: 1_790_000_000)
        var n = BoardNote(Self.sample)
        n.set("owner", "black-team-local@box"); n.set("status", "in-progress"); n.set("lease_until", BoardTime.stamp(moment)); n.set("branch", "org/T-7-add-dark-mode")
        n.log(moment, who: "black-team-local@box", "Claimed it")
        let before = Self.sample.components(separatedBy: "\n"), after = n.text.components(separatedBy: "\n")
        XCTAssertEqual(after.count, before.count + 1, "only one line (the Log line) was added")
        let changed = zip(before, after).enumerated().filter { $0.element.0 != $0.element.1 && $0.offset < 20 }.map(\.offset)
        // owner, status, lease_until and branch were rewritten in place; nothing else moved.
        XCTAssertEqual(changed.count, 4, "\(changed)")
        for line in ["labels: [ui, theme]", "reviewers:", "  - hermes", "  - codex", "custom_field: \"keep: me\"", "## Design notes (from Codex)", "Keep the contrast above 4.5.",
                     "- 2026-10-01T09:00 hermes: created", "- 2026-10-02T10:00 codex: looked at it", "updated: 2026-10-01", "The app only has a light theme."] {
            XCTAssertTrue(after.contains(line), "kept: \(line)")
        }
        XCTAssertEqual(n.owner, "black-team-local@box"); XCTAssertEqual(n.status, "in-progress"); XCTAssertEqual(n.branch, "org/T-7-add-dark-mode")
        XCTAssertEqual(n.log.last?.hasSuffix("black-team-local@box: Claimed it"), true)
        XCTAssertTrue(n.text.hasSuffix("looked at it\n- " + BoardTime.log(moment) + " black-team-local@box: Claimed it\n"), "the new line follows the last Log line, before the closing blank line")
        XCTAssertFalse(n.free(at: moment.addingTimeInterval(-60)), "a live lease belongs to its owner")
        XCTAssertTrue(n.free(at: moment.addingTimeInterval(60)), "an expired lease is free")
        // Clearing writes an empty value and leaves the key where it was.
        n.set("owner", ""); n.set("lease_until", "")
        XCTAssertEqual(n.owner, ""); XCTAssertTrue(n.text.contains("\nowner:\n"))
    }

    func testMissingFieldsAreAddedAboveTheClosingBarAndAMissingLogIsMade() {
        var n = BoardNote("---\nid: T-3\ntitle: Small\n---\nJust a body.\n")
        XCTAssertTrue(n.valid)
        XCTAssertEqual(n.status, ""); XCTAssertEqual(n.rank, 9); XCTAssertNil(n.leaseUntil)
        XCTAssertTrue(n.free(at: Date()), "no owner means free")
        n.set("status", "in-progress")
        n.log(Date(), who: "me", "Hello\nthere")
        XCTAssertEqual(n.text.components(separatedBy: "\n").prefix(5).joined(separator: "|"), "---|id: T-3|title: Small|status: in-progress|---")
        XCTAssertTrue(n.text.contains("Just a body.\n\n## Log\n- "), n.text)
        XCTAssertTrue(n.text.hasSuffix("me: Hello there\n"), n.text)
    }

    func testNotesWithoutUsableFrontMatterAreNotValidAndAnOwnerWithoutALeaseHoldsIt() {
        XCTAssertFalse(BoardNote("# Just a page\nno front matter\n").valid)
        XCTAssertFalse(BoardNote("---\ntitle: No id\n---\n").valid)
        XCTAssertFalse(BoardNote("---\nid: has space\n---\n").valid)
        XCTAssertFalse(BoardNote("---\nid: T-1\nnever closed\n").valid)
        XCTAssertFalse(BoardNote("---\nid: ../../etc\n---\n").valid)
        let held = BoardNote("---\nid: T-1\nowner: rick\n---\n")
        XCTAssertFalse(held.free(at: Date()), "an owner with no lease holds it")
    }

    func testWindowsLineEndingsAreKept() {
        var n = BoardNote("---\r\nid: T-1\r\nstatus: ready\r\n---\r\n## Log\r\n- 2026-10-01T09:00 a: x\r\n")
        XCTAssertTrue(n.valid); XCTAssertEqual(n.status, "ready")
        n.set("status", "in-progress"); n.set("owner", "me")
        n.log(Date(), who: "me", "ok")
        XCTAssertFalse(n.text.replacingOccurrences(of: "\r\n", with: "").contains("\n"), "every line still ends with \\r\\n")
        XCTAssertEqual(n.status, "in-progress"); XCTAssertEqual(n.owner, "me")
    }

    func testTimesAreReadWithOrWithoutAZone() {
        XCTAssertEqual(BoardTime.parse("2026-10-13T20:00:00Z")?.timeIntervalSince1970, 1_791_921_600)
        XCTAssertEqual(BoardTime.parse("2026-10-13T22:00:00+02:00")?.timeIntervalSince1970, 1_791_921_600)
        XCTAssertNotNil(BoardTime.parse("2026-10-13T22:10")); XCTAssertNotNil(BoardTime.parse("2026-10-13")); XCTAssertNil(BoardTime.parse("soon")); XCTAssertNil(BoardTime.parse(""))
    }
}

extension BoardNote {
    var branch: String { field("branch") }
}

