import Network
import XCTest
@testable import PaperboatClientKit

final class BonjourRecoveryTests: XCTestCase {
    private let disconnected = NWError.dns(DNSServiceErrorType(kDNSServiceErr_DefunctConnection))

    func testDefunctBrowserRestartsWithBoundedBackoff() {
        XCTAssertEqual(HostDirectory.retryDelay(for: .failed(disconnected), remaining: 2), 1)
        XCTAssertEqual(HostDirectory.retryDelay(for: .failed(disconnected), remaining: 1), 4)
        XCTAssertNil(HostDirectory.retryDelay(for: .failed(disconnected), remaining: 0))
    }

    func testWaitingBrowserCanRecoverAndPermissionDenialNeedsUserAction() {
        let denied = NWError.dns(DNSServiceErrorType(kDNSServiceErr_PolicyDenied))
        XCTAssertNil(HostDirectory.retryDelay(for: .waiting(disconnected), remaining: 2))
        XCTAssertNil(HostDirectory.retryDelay(for: .failed(denied), remaining: 2))
        XCTAssertNil(HostDirectory.retryDelay(for: .waiting(denied), remaining: 2))
        XCTAssertNil(HostDirectory.retryDelay(for: .cancelled, remaining: 2))
    }
}
