import PlaybackPolicy
import XCTest
@testable import Playback

final class NativeSampleRatePolicyTests: XCTestCase {
    func testWiredAndUSBFollowTheNativeRate() {
        for output in [AudioRouting.Kind.wired, .usb] {
            for rate in [44_100.0, 48_000.0, 96_000.0, 192_000.0] {
                XCTAssertEqual(PreferredSampleRatePolicy.preferredSampleRate(outputs: [output], trackSampleRate: rate), rate)
            }
        }
    }

    func testOtherOrMixedRoutesAndInvalidRatesStayWithTheSystem() {
        let routes: [[AudioRouting.Kind]] = [[], [.phone], [.bluetooth], [.airPlay], [.hdmi], [.usb, .bluetooth]]
        for outputs in routes {
            XCTAssertNil(PreferredSampleRatePolicy.preferredSampleRate(outputs: outputs, trackSampleRate: 48_000))
        }
        let invalidRates: [Double?] = [nil, 0, .infinity, .nan]
        for rate in invalidRates {
            XCTAssertNil(PreferredSampleRatePolicy.preferredSampleRate(outputs: [.wired], trackSampleRate: rate))
        }
    }

    func testActiveActualRateMismatchRequiresRequestEvenIfPreferenceMatches() {
        XCTAssertTrue(PreferredSampleRatePolicy.needsRequest(target: 48_000, preferred: 48_000, actual: 44_100, isActive: true))
        XCTAssertFalse(PreferredSampleRatePolicy.needsRequest(target: 48_000, preferred: 48_000, actual: 44_100, isActive: false))
        XCTAssertFalse(PreferredSampleRatePolicy.needsRequest(target: 48_000, preferred: 48_000, actual: 48_000, isActive: true))
        XCTAssertTrue(PreferredSampleRatePolicy.needsRequest(target: 44_100, preferred: 48_000, actual: 48_000, isActive: false))
    }
}
