import XCTest
@testable import MacResourceBarCore

final class GPUUsageReaderTests: XCTestCase {
    func testUsesBusiestReportingDeviceAndIgnoresEngineCounters() {
        let reader = GPUUsageReader {
            [
                ["Device Utilization %": 15, "Renderer Utilization %": 99],
                ["Device Utilization %": 45.5],
                ["Device Utilization %": 12],
                ["Tiler Utilization %": 98],
                ["Device Utilization %": 101]
            ]
        }
        XCTAssertEqual(reader.read(), 45.5)
    }

    func testDistinguishesIdleFromMissingAndSamplesAgainAfterReconnection() {
        var devices: [NSDictionary] = [["Device Utilization %": 0]]
        let reader = GPUUsageReader { devices }
        XCTAssertEqual(reader.read(), 0)
        devices = []
        XCTAssertNil(reader.read())
        devices = [["Device Utilization %": 100]]
        XCTAssertEqual(reader.read(), 100)
    }

    func testRejectsMissingAndMalformedDeviceUtilization() {
        let invalid: [Any] = [true, false, "42", NSNull(), -1, 100.1, 101, Double.nan, Double.infinity]
        let reader = GPUUsageReader {
            [[:], ["Renderer Utilization %": 82, "Tiler Utilization %": 51]] +
                invalid.map { ["Device Utilization %": $0] as NSDictionary }
        }
        XCTAssertNil(reader.read())
        XCTAssertEqual(GPUUsageReader { [["Device Utilization %": 1]] }.read(), 1)
    }
}
