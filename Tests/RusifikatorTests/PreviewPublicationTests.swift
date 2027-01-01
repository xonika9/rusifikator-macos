import Foundation
import XCTest
@testable import Rusifikator

@MainActor
final class PreviewPublicationTests: XCTestCase {
    func testInitialBurstPublishesOnlyLatestValue() async {
        var publications: [String] = []
        let publication = PreviewPublication { publications.append($0) }
        defer { publication.cancel() }
        for index in 0..<10_000 {
            publication.receive("fragment \(index)")
        }
        await waitUntilPublication { !publications.isEmpty }
        XCTAssertEqual(publications, ["fragment 9999"])
    }

    func testControlledClockCoalescesNextDeliveryAndRestartsAfterIdle() async {
        let clock = ManualNetworkClock()
        var values: [String] = []
        let publication = PreviewPublication(clock: clock) { values.append($0) }
        defer { publication.cancel() }
        publication.receive("first")
        await waitUntilPublication { values == ["first"] && clock.sleepingCount == 1 }
        publication.receive("second")
        publication.receive("latest")
        clock.advance(by: .milliseconds(99))
        XCTAssertEqual(values, ["first"])
        clock.advance(by: .milliseconds(1))
        await waitUntilPublication { values == ["first", "latest"] && clock.sleepingCount == 1 }
        clock.advance(by: .milliseconds(100))
        await waitUntilPublication { clock.sleepingCount == 0 }
        await Task { @MainActor in }.value
        publication.receive("restart")
        await waitUntilPublication { values == ["first", "latest", "restart"] && clock.sleepingCount == 1 }
        publication.receive("cancelled")
        publication.cancel()
        clock.advance(by: .milliseconds(100))
        await Task { @MainActor in }.value
        XCTAssertEqual(values, ["first", "latest", "restart"])
    }

    func testDeltaUpdatesAccumulateAndCoalesceOnControlledClock() async {
        let clock = ManualNetworkClock()
        var values: [String] = []
        let publication = PreviewPublication(clock: clock) { values.append($0) }
        defer { publication.cancel() }
        publication.receiveDelta("first")
        await waitUntilPublication { values == ["first"] && clock.sleepingCount == 1 }
        publication.receiveDelta(" ")
        publication.receiveDelta("latest")
        clock.advance(by: .milliseconds(99))
        XCTAssertEqual(values, ["first"])
        clock.advance(by: .milliseconds(1))
        await waitUntilPublication { values == ["first", "first latest"] && clock.sleepingCount == 1 }
        clock.advance(by: .milliseconds(100))
        await waitUntilPublication { clock.sleepingCount == 0 }
        await Task { @MainActor in }.value
        publication.receiveDelta("!")
        await waitUntilPublication { values == ["first", "first latest", "first latest!"] && clock.sleepingCount == 1 }
    }

    private func waitUntilPublication(
        _ condition: @MainActor () -> Bool,
        file: StaticString = #filePath,
        line: UInt = #line
    ) async {
        let reached = await waitUntil { condition() }
        XCTAssertTrue(reached, "Expected publication state before deadline", file: file, line: line)
    }
}
