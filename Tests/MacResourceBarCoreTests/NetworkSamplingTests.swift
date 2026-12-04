import XCTest
import Darwin
@testable import MacResourceBarCore

final class NetworkSamplingTests: XCTestCase {
    func testRouteMessagesKeep64BitBytesAndRejectTruncation() throws {
        var message = if_msghdr2()
        message.ifm_msglen = UInt16(MemoryLayout<if_msghdr2>.size)
        message.ifm_type = UInt8(RTM_IFINFO2)
        message.ifm_index = 4
        message.ifm_flags = IFF_UP | IFF_RUNNING
        message.ifm_data.ifi_ibytes = 9_000_000_000
        message.ifm_data.ifi_obytes = 7_000_000_000
        let data = withUnsafeBytes(of: &message) { Data($0) }
        let parsed = try XCTUnwrap(NetworkTotalsMonitor.parseInterfaceMessages(data) { $0 == 4 ? "en0" : nil })
        XCTAssertEqual(parsed["en0"]?.inBytes, 9_000_000_000)
        XCTAssertEqual(parsed["en0"]?.outBytes, 7_000_000_000)
        XCTAssertNil(NetworkTotalsMonitor.parseInterfaceMessages(Data(data.dropLast())) { _ in "en0" })
        XCTAssertNil(NetworkTotalsMonitor.parseInterfaceMessages(Data([0, 0, 0, 0])) { _ in "en0" })
    }

    func testEqualInterfaceCountsCannotBridgeARouteChange() {
        let counters = NetworkTotalsMonitor.InterfaceCounters(index: 1, flags: 0, inBytes: 20, outBytes: 30)
        let before = NetworkTotalsMonitor.Counters(uptime: 1, interfaces: ["en0": counters])
        let after = NetworkTotalsMonitor.Counters(uptime: 2, interfaces: ["en1": counters])
        XCTAssertNil(NetworkTotalsMonitor.rates(previous: before, current: after, maximumAge: 8))
    }

    func testNetworkRatesCross4GiBAndDetectResetsBeforeSumming() throws {
        typealias C = NetworkTotalsMonitor.InterfaceCounters
        typealias S = NetworkTotalsMonitor.Counters
        let old = S(uptime: 10, interfaces: ["en0": C(index: 1, flags: 0, inBytes: 4_294_967_000, outBytes: 100)])
        let new = S(uptime: 12, interfaces: ["en0": C(index: 1, flags: 0, inBytes: 4_294_969_000, outBytes: 500)])
        let rates = try XCTUnwrap(NetworkTotalsMonitor.rates(previous: old, current: new, maximumAge: 15))
        XCTAssertEqual(rates.download, 1000)
        XCTAssertEqual(rates.upload, 200)
        let reset = S(uptime: 13, interfaces: ["en0": C(index: 1, flags: 0, inBytes: 20, outBytes: 500)])
        XCTAssertNil(NetworkTotalsMonitor.rates(previous: new, current: reset, maximumAge: 15))
        let replaced = S(uptime: 13, interfaces: ["en0": C(index: 9, flags: 0, inBytes: 8_000_000_000, outBytes: 700)])
        XCTAssertNil(NetworkTotalsMonitor.rates(previous: new, current: replaced, maximumAge: 15))
        let stale = S(uptime: 100, interfaces: new.interfaces)
        XCTAssertNil(NetworkTotalsMonitor.rates(previous: new, current: stale, maximumAge: 15))
        let disconnected = S(uptime: 13, interfaces: [:])
        XCTAssertNil(NetworkTotalsMonitor.rates(previous: new, current: disconnected, maximumAge: 15))
    }

    func testGrowthOnOneInterfaceCannotMaskResetOnAnother() throws {
        typealias Counters = NetworkTotalsMonitor.Counters
        func snapshot(_ time: Double, wired: UInt64, wireless: UInt64) -> Counters {
            Counters(uptime: time, interfaces: [
                "en0": .init(index: 1, flags: 0, inBytes: wired, outBytes: 10),
                "en1": .init(index: 2, flags: 0, inBytes: wireless, outBytes: 20)
            ])
        }
        let before = snapshot(10, wired: 500, wireless: 100)
        let reset = snapshot(12, wired: 0, wireless: 900)
        XCTAssertNil(NetworkTotalsMonitor.rates(previous: before, current: reset, maximumAge: 5))
        let next = snapshot(14, wired: 100, wireless: 1200)
        let rates = try XCTUnwrap(NetworkTotalsMonitor.rates(previous: reset, current: next, maximumAge: 5))
        XCTAssertEqual(rates.download, 200)
        XCTAssertEqual(rates.upload, 0)
    }

    func testNativeInterfaceReaderReturnsValidCounters() throws {
        let counters = try XCTUnwrap(NetworkTotalsMonitor.readInterfaceCounters())
        let loopback = try XCTUnwrap(counters["lo0"])
        let indexed = try XCTUnwrap(NetworkTotalsMonitor.readInterfaceCounters(index: UInt32(loopback.index)))
        XCTAssertEqual(Set(indexed.keys), ["lo0"])
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(indexed["lo0"]).inBytes, loopback.inBytes)
        XCTAssertFalse(counters.isEmpty)
        XCTAssertTrue(counters.values.allSatisfy { $0.index > 0 })
    }

    func testCSVHandlesCommasDotsEmptyFramesAndMalformedRows() {
        XCTAssertEqual(NetTopCSVRecord.parse(",bytes_in,bytes_out,"), .header)
        XCTAssertEqual(NetTopCSVRecord.parse("time,,bytes_in,bytes_out,\r"), .header)
        XCTAssertEqual(NetTopCSVRecord.parse("My,App.helper.42,4294968000,20,"),
                       .process(pid: 42, token: "My,App.helper.42", bytesIn: 4_294_968_000, bytesOut: 20))
        for line in ["", "bytes_in,wrong", "name,1,2", "bad.-1,1,2", "bad.42,NaN,2", "bad.42,-2,1", "bad.42,18446744073709551616,0"] {
            XCTAssertEqual(NetTopCSVRecord.parse(line), .ignored, line)
        }
    }

    func testNettopRatesRejectSameNamePIDReuseAndCounterReset() {
        typealias C = NetworkProcessMonitor.CumulativeProcessCounters
        typealias S = NetworkProcessMonitor.CumulativeSnapshot
        let identity = ProcessIdentity(pid: 42, startTimeMicroseconds: 1, executablePath: "/test")
        let old = S(timestamp: 10, countersByPID: [42: C(processToken: "test.42", bytesIn: 100, bytesOut: 50, identity: identity)])
        let new = S(timestamp: 12, countersByPID: [42: C(processToken: "test.42", bytesIn: 1100, bytesOut: 450, identity: identity)])
        let rates = NetworkProcessMonitor.rateSamples(previous: old, current: new)
        XCTAssertEqual(rates.first?.downloadBytesPerSecond, 500)
        XCTAssertEqual(rates.first?.uploadBytesPerSecond, 200)
        let replacement = ProcessIdentity(pid: 42, startTimeMicroseconds: 2, executablePath: "/test")
        let reused = S(timestamp: 13, countersByPID: [42: C(processToken: "test.42", bytesIn: 10000, bytesOut: 5000, identity: replacement)])
        XCTAssertTrue(NetworkProcessMonitor.rateSamples(previous: new, current: reused).isEmpty)
        let reset = S(timestamp: 13, countersByPID: [42: C(processToken: "test.42", bytesIn: 1, bytesOut: 2, identity: identity)])
        XCTAssertTrue(NetworkProcessMonitor.rateSamples(previous: new, current: reset).isEmpty)
        XCTAssertTrue(NetworkProcessMonitor.rateSamples(previous: new, current: S(timestamp: 100, countersByPID: new.countersByPID)).isEmpty)
    }

    func testNettopFailureIsReportedAndMonitorCanStop() {
        let reported = expectation(description: "nettop failure")
        reported.assertForOverFulfill = false
        let monitor = NetworkProcessMonitor(executableURL: URL(fileURLWithPath: "/usr/bin/false"))
        monitor.onStatusChange = { message in
            if message?.contains("exited with status") == true { reported.fulfill() }
        }
        monitor.start()
        wait(for: [reported], timeout: 4)
        monitor.stop()
    }

    func testMalformedFrameRequiresTwoNewSnapshotsBeforePublishing() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let executable = directory.appendingPathComponent("sampler")
        let counter = directory.appendingPathComponent("count")
        let script = """
        #!/bin/sh
        cd "$(dirname "$0")" || exit 1
        n=0
        if test -f count; then read n < count; fi
        n=$((n+1))
        echo "$n" > count
        if test "$n" = 2; then echo invalid; else echo ',bytes_in,bytes_out,'; fi
        """
        try script.write(to: executable, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
        let published = expectation(description: "First valid interval after restart")
        let monitor = NetworkProcessMonitor(executableURL: executable)
        defer { monitor.stop() }
        monitor.onUpdate = { _, _, _, _ in
            XCTAssertEqual(try? String(contentsOf: counter, encoding: .utf8), "4\n")
            published.fulfill()
        }
        monitor.start()
        wait(for: [published], timeout: 15)
    }
}
