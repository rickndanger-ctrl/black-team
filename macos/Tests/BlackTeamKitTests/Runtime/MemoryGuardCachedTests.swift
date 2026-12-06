import XCTest
@testable import BlackTeamKit

private let GB = 1 << 30   // the live figures, taken as GiB

/// The model-conflict check on a Mac with one 9B model (5.4 GB file, mapped by the graphics chip) already running, with the figures
/// read live on a 16 GB Mac: before counting cached files the system's available figure was 2.40 GB; after, 3.19 (0.79 of it cached
/// files beyond the inactive list); the running model's mapping holds 5.28 GB resident.
final class MemoryGuardCachedTests: XCTestCase {
    private func guardWith(free: Int, cachedFile: Int?, mapped: Int = (GB * 528 / 100), held: Int = GB * 54 / 10) -> MemoryGuard {
        MemoryGuard(
            processes: { AnySequence([ProcessEntry(pid: 777, argv: ["/opt/llama/llama-server", "--port", "18080", "-m", "/models/Nine Q4.gguf"])]) },
            executablePath: { $0 == 777 ? "/opt/llama/llama-server" : nil }, owner: { _ in 1000 }, user: { 1000 },
            memory: { MemoryFigures(total: 16 * 1024 * 1024 * 1024, free: free, cachedFile: cachedFile) },
            held: { $0 == 777 ? held : nil }, reusable: { $0 == 777 ? mapped : 0 },
            signal: { _, _ in }, alive: { _ in true })
    }

    private let smallModel = GB * 3 / 10    // with 2 GiB of headroom: 2.3 GiB, fits in 2.4
    private let bigModel = 5 * GB                  // does not fit beside the 9B

    func testAModelThatFitsBesideARunningOneIsNotAskedAboutOnAMac() {
        // Before counting cached files: nothing was subtracted on a Mac, 2.40 GB free.
        XCTAssertNil(guardWith(free: (GB * 240 / 100), cachedFile: nil, mapped: 0).conflict(modelName: "Small", modelBytes: smallModel))
        // After, without the fix, the whole 5.28 GB mapping came off 3.19 GB: nothing left, so the question wrongly came up.
        XCTAssertNotNil(guardWith(free: (GB * 319 / 100), cachedFile: nil).conflict(modelName: "Small", modelBytes: smallModel))
        // With the fix only the 0.79 GB the cached-file term added can come off: the same 2.40 GB as before.
        XCTAssertNil(guardWith(free: (GB * 319 / 100), cachedFile: (GB * 79 / 100)).conflict(modelName: "Small", modelBytes: smallModel))
    }

    func testAModelThatReallyDoesNotFitStillGetsTheQuestion() {
        let asked = guardWith(free: (GB * 319 / 100), cachedFile: (GB * 79 / 100)).conflict(modelName: "Big", modelBytes: bigModel)
        XCTAssertEqual(asked?.pid, 777)
    }

    func testTheFitFigureAgreesWithTheOneBeforeWithinWhatTheCacheAdded() {
        // The figure the check works from is free minus min(mapped, cached): 3.19 - 0.79 = 2.40 GB.
        func fit(_ free: Int, _ cached: Int?) -> Int {
            let mapped = (GB * 528 / 100)
            return max(0, free - (cached.map { min(mapped, $0) } ?? mapped))
        }
        XCTAssertLessThanOrEqual(abs(fit((GB * 319 / 100), (GB * 79 / 100)) - (GB * 240 / 100)), 2)
        XCTAssertLessThanOrEqual(abs(fit((GB * 319 / 100), (GB * 79 / 100)) - (GB * 240 / 100)), (GB * 79 / 100))
        // A small mapping comes off whole, never more than it holds.
        XCTAssertEqual(fit(3 * GB, 790_000_000 * 4), 3 * GB - min(5 * GB, 790_000_000 * 4))
    }

    func testLinuxStyleFiguresStillTakeOffEveryMappedFilePage() {
        // `cachedFile` nil: the figure counts all of the process's file pages (MemAvailable), so all of them come off.
        XCTAssertNotNil(guardWith(free: 13 << 30, cachedFile: nil, mapped: 12 << 30, held: 12 << 30).conflict(modelName: "Mine", modelBytes: 8 << 30))
        XCTAssertNil(guardWith(free: 13 << 30, cachedFile: nil, mapped: 0).conflict(modelName: "Mine", modelBytes: 8 << 30))
    }

    func testTheCachedTermIsWhatTheCountAdded() {
        XCTAssertEqual(SystemInfo.cachedPagesAdded(inactive: 2000, speculative: 200, purgeable: 0, external: 3000), 800)
        XCTAssertEqual(SystemInfo.cachedPagesAdded(inactive: 5000, speculative: 0, purgeable: 100, external: 3000), 0)
        #if canImport(Darwin)
        let read = SystemInfo.memoryInfoWithCached()
        XCTAssertGreaterThanOrEqual(read.cachedBytes, 0)
        XCTAssertLessThanOrEqual(read.cachedBytes, read.info.available)
        #endif
    }
}
