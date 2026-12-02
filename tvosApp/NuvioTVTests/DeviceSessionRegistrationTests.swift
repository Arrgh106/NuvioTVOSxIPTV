import XCTest
@testable import NuvioTV

final class DeviceSessionRegistrationTests: XCTestCase {
    private let configuration = ServerConfiguration(
        backendURL: "https://backend.example.test/",
        publishableKey: "publishable-key",
        capabilities: ServerCapabilities(),
        discoveryURL: nil
    )

    private let parameters = DeviceSessionRegistration.Parameters(
        clientVersion: "1.2.3",
        platform: "tvOS 26.1",
        deviceName: "Wohnzimmer"
    )

    func testRequestTargetsRegisterCurrentSessionWithUserToken() throws {
        let request = try XCTUnwrap(DeviceSessionRegistration.makeRequest(
            configuration: configuration,
            accessToken: "user-access-token",
            parameters: parameters
        ))

        XCTAssertEqual(request.url?.absoluteString, "https://backend.example.test/rest/v1/rpc/register_current_session")
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.value(forHTTPHeaderField: "apikey"), "publishable-key")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer user-access-token")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/json")

        let body = try XCTUnwrap(request.httpBody)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: String])
        XCTAssertEqual(json, [
            "p_client_name": "Tivio TV",
            "p_client_version": "1.2.3",
            "p_platform": "tvOS 26.1",
            "p_device_name": "Wohnzimmer"
        ])
    }

    func testRequestIsSkippedWithoutBackendOrToken() {
        var unconfigured = configuration
        unconfigured.publishableKey = ""
        XCTAssertNil(DeviceSessionRegistration.makeRequest(
            configuration: unconfigured,
            accessToken: "user-access-token",
            parameters: parameters
        ))
        XCTAssertNil(DeviceSessionRegistration.makeRequest(
            configuration: configuration,
            accessToken: "",
            parameters: parameters
        ))
    }
}
