import XCTest
@testable import MemoryPressureDock

final class ProcessGroupingTests: XCTestCase {
    func testChromeHelperBelongsToOutermostApp() {
        let path = "/Applications/Google Chrome.app/Contents/Frameworks/Google Chrome Framework.framework/Versions/131.0/Helpers/Google Chrome Helper (Renderer).app/Contents/MacOS/Google Chrome Helper (Renderer)"
        XCTAssertEqual(ProcessSampler.outermostAppBundle(in: path), "/Applications/Google Chrome.app")
    }

    func testAppMainExecutable() {
        XCTAssertEqual(ProcessSampler.outermostAppBundle(in: "/Applications/Safari.app/Contents/MacOS/Safari"),
                       "/Applications/Safari.app")
    }

    func testCommandLineToolIsNotGrouped() {
        XCTAssertNil(ProcessSampler.outermostAppBundle(in: "/opt/homebrew/bin/node"))
        XCTAssertNil(ProcessSampler.outermostAppBundle(in: "/System/Library/Frameworks/WebKit.framework/Versions/A/XPCServices/com.apple.WebKit.WebContent.xpc/Contents/MacOS/com.apple.WebKit.WebContent"))
    }

    func testChildProcessBelongsToAncestorApp() {
        let paths: [pid_t: String] = [
            10: "/Applications/verTerm.app/Contents/MacOS/bun",
            11: "/bin/zsh",
            12: "/opt/homebrew/bin/node",
            20: "/opt/homebrew/bin/node",
        ]
        let parents: [pid_t: pid_t] = [10: 1, 11: 10, 12: 11, 20: 1]
        XCTAssertEqual(ProcessSampler.owningAppBundle(of: 12, paths: paths, parents: parents), "/Applications/verTerm.app")
        XCTAssertEqual(ProcessSampler.owningAppBundle(of: 10, paths: paths, parents: parents), "/Applications/verTerm.app")
        XCTAssertNil(ProcessSampler.owningAppBundle(of: 20, paths: paths, parents: parents))
    }

    /// ターミナルとシェルの間には、root権限の`login`が入る。そこで親をたどれなくなると、
    /// ターミナルで動かしたものがアプリにまとまらない。root権限の代表として、launchd（PID 1）で確かめる
    func testParentOfProcessOwnedByAnotherUserIsReadable() {
        XCTAssertEqual(ProcessSampler.parentPID(of: 1), 0)
        XCTAssertEqual(ProcessSampler.parentPID(of: getpid()), getppid())
    }

    func testParentCycleDoesNotLoop() {
        let paths: [pid_t: String] = [5: "/bin/a", 6: "/bin/b"]
        XCTAssertNil(ProcessSampler.owningAppBundle(of: 5, paths: paths, parents: [5: 6, 6: 5]))
    }

    func testSampleReturnsAtMostThreeSortedEntries() {
        let sampler = ProcessSampler()
        let first = sampler.sample(limit: 3)
        XCTAssertFalse(first.cpuAvailable)
        XCTAssertLessThanOrEqual(first.topMemory.count, 3)
        XCTAssertGreaterThan(first.readableCount, 0)
        XCTAssertEqual(first.topMemory.map(\.bytes), first.topMemory.map(\.bytes).sorted(by: >))

        Thread.sleep(forTimeInterval: 0.5)
        let second = sampler.sample(limit: 3)
        XCTAssertTrue(second.cpuAvailable)
        XCTAssertLessThanOrEqual(second.topCPU.count, 3)
        XCTAssertEqual(second.topCPU.map(\.cpuPercent), second.topCPU.map(\.cpuPercent).sorted(by: >))
    }

    func testResetMakesTheNextSampleStartOver() {
        let sampler = ProcessSampler()
        _ = sampler.sample(limit: 3)
        sampler.reset()
        XCTAssertFalse(sampler.sample(limit: 3).cpuAvailable)
        Thread.sleep(forTimeInterval: 0.3)
        XCTAssertTrue(sampler.sample(limit: 3).cpuAvailable)
    }

    func testCPUSamplerReturnsPercentOnSecondSample() {
        let sampler = CPUSampler()
        XCTAssertNil(sampler.sample())
        Thread.sleep(forTimeInterval: 0.3)
        let usage = sampler.sample()
        XCTAssertNotNil(usage)
        if let usage { XCTAssertTrue((0...100).contains(usage)) }
    }
}

final class SystemReadingTests: XCTestCase {
    func testPressureLevelIsReadable() {
        XCTAssertNotEqual(MemoryPressureMonitor.readCurrent(), .unknown)
    }

    func testMemorySnapshot() {
        let snap = MemoryStats.read()
        XCTAssertNotNil(snap.total)
        XCTAssertNotNil(snap.used)
        XCTAssertNotNil(snap.swapUsed)
        if let used = snap.used, let total = snap.total { XCTAssertLessThanOrEqual(used, total) }
    }

    func testInterfaceCountersIncludeLoopback() {
        let counters = InterfaceCounters.read()
        XCTAssertNotNil(counters?["lo0"])
    }

    func testThroughputNeedsTwoSamples() {
        let sampler = ThroughputSampler()
        guard case .measuring = sampler.sample(interface: "lo0") else { return XCTFail("first sample should be measuring") }
        Thread.sleep(forTimeInterval: 0.3)
        guard case .rate(let r) = sampler.sample(interface: "lo0") else { return XCTFail("second sample should be a rate") }
        XCTAssertGreaterThanOrEqual(r.down, 0)
    }
}

final class SpeedTestParsingTests: XCTestCase {
    func testParsesThroughput() {
        let json = #"{"base_rtt":13.4,"dl_throughput":87642376,"ul_throughput":114280944,"test_endpoint":"jptyo5-edge.aaplimg.com"}"#
        let outcome = SpeedTest.parse(Data(json.utf8), exitCode: 0)
        XCTAssertEqual(outcome, .success(.init(downBitsPerSecond: 87642376, upBitsPerSecond: 114280944,
                                               baseRTTMilliseconds: 13.4, endpoint: "jptyo5-edge.aaplimg.com")))
    }

    func testOfflineErrorIsFailure() {
        let json = #"{"error_code":-1009,"error_domain":"NSURLErrorDomain"}"#
        XCTAssertEqual(SpeedTest.parse(Data(json.utf8), exitCode: 1), .failure("インターネットに接続されていません"))
    }

    func testBrokenOutputIsFailure() {
        guard case .failure = SpeedTest.parse(Data("oops".utf8), exitCode: 1) else { return XCTFail() }
    }

    func testFormatsMbps() {
        XCTAssertEqual(Format.bitsPerSecond(87_642_376), "87.6 Mbps")
        XCTAssertEqual(Format.bitsPerSecond(114_280_944), "114 Mbps")
    }
}
