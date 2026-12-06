import XCTest
@testable import BlackTeamKit

private let MiB = 1024 * 1024
private let page = 16384

/// What counting cached files changes for lending and the watchdog, on sample Macs of 8, 16 and 32 GB under load
/// (page counts in 16 KiB pages: free, inactive, speculative, purgeable, cached file pages).
final class CachedMemoryLendingTests: XCTestCase {
    private struct Sample { var gb: Int; var free: Int; var inactive: Int; var speculative: Int; var purgeable: Int; var external: Int }
    private let samples = [Sample(gb: 8, free: 20000, inactive: 90000, speculative: 5000, purgeable: 3000, external: 130000),
                           Sample(gb: 16, free: 40000, inactive: 120000, speculative: 8000, purgeable: 6000, external: 200000),
                           Sample(gb: 32, free: 60000, inactive: 250000, speculative: 10000, purgeable: 8000, external: 400000)]

    /// What the count was before: every purgeable page added on top, no cached files.
    private func before(_ s: Sample) -> Int { (s.free + s.inactive + s.speculative + s.purgeable) * page }
    private func after(_ s: Sample) -> Int {
        SystemInfo.makeMemory(total: s.gb * 1024 * MiB, pageSize: page, freePages: s.free, inactivePages: s.inactive, purgeablePages: s.purgeable,
                              speculativePages: s.speculative, externalPages: s.external, swapTotal: 0, swapUsed: 0).available
    }

    func testAvailableMemoryOnSampleMacsBeforeAndAfter() {
        XCTAssertEqual(samples.map { before($0) / MiB }, [1843, 2718, 5125])
        XCTAssertEqual(samples.map { after($0) / MiB }, [2390, 3843, 7312])
    }

    /// The app lends from the Mac's total (so a busy cache never shrinks the slider): the default and the largest share do not move.
    func testTheDefaultAndLargestLendDoNotDependOnTheCachedCount() {
        let limits = samples.map { SafeLendCalculator.calculate(totalBytes: $0.gb * 1024 * MiB, availableBytes: $0.gb * 1024 * MiB) }
        XCTAssertEqual(limits.map { $0.reserveBytes / MiB }, [4608, 5632, 6144])
        XCTAssertEqual(limits.map { $0.defaultBytes / MiB }, [2560, 7168, 17305])
        XCTAssertEqual(limits.map { $0.maximumBytes / MiB }, [3276, 10752, 24576])
    }

    /// Fed the measured available memory instead (what a caller lending from what is free would do): the reserve is kept, and
    /// nothing is lent where the Mac has less than its reserve to spare.
    func testLendingFromMeasuredAvailableKeepsTheReserve() {
        for s in samples {
            for available in [before(s), after(s)] {
                let limits = SafeLendCalculator.calculate(totalBytes: s.gb * 1024 * MiB, availableBytes: available)
                XCTAssertLessThanOrEqual(limits.maximumBytes, max(0, available - limits.reserveBytes))
                XCTAssertLessThanOrEqual(limits.defaultBytes, limits.maximumBytes)
            }
        }
        let big = samples[2]
        let limits = { (available: Int) in SafeLendCalculator.calculate(totalBytes: big.gb * 1024 * MiB, availableBytes: available) }
        XCTAssertEqual(limits(before(big)).maximumBytes, 0)
        XCTAssertEqual(limits(after(big)).maximumBytes / MiB, 1168)
        XCTAssertEqual(limits(after(big)).defaultBytes / MiB, 759)
    }

    /// The watchdog's emergency floor (1 GiB) and below-reserve warning read the same figure.
    func testTheWatchdogSeesCachedFilesAsAvailable() {
        let s = samples[1]
        func health(_ available: Int) -> GuestMemoryHealth {
            GuestMemoryWatchdog(memory: { (available, 0) }, onEmergencyReclaim: {}).evaluate(reserveFloor: 5632 * MiB, leasedBytes: 5120 * MiB)
        }
        // 2.7 GiB before and 3.8 GiB after: both above the 1 GiB floor and below the reserve, so a warning in both; never critical.
        XCTAssertEqual(health(before(s)), .warning("Available memory below reserve"))
        XCTAssertEqual(health(after(s)), .warning("Available memory below reserve"))
        // A Mac with almost nothing free and a small cache is still critical.
        let starved = SystemInfo.makeMemory(total: 16 * 1024 * MiB, pageSize: page, freePages: 2000, inactivePages: 3000, purgeablePages: 0,
                                            speculativePages: 0, externalPages: 2500, swapTotal: 0, swapUsed: 0).available
        XCTAssertLessThan(starved, 1024 * MiB)
        XCTAssertEqual(health(starved), .critical("Available memory below 1 GiB"))
    }
}
