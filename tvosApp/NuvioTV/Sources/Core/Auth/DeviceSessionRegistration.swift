import Foundation
import UIKit

/// Reports the signed-in session to the backend's device list
/// (`register_current_session`), so this Apple TV shows up on the web
/// "Devices" page with its name, app version and tvOS version.
///
/// Best effort only: the session id comes from the access token, failures are
/// logged and ignored. Older backends reject the client name "Tivio TV"
/// (SQLSTATE 22023), which must never affect the sign-in itself.
enum DeviceSessionRegistration {
    static let clientName = "Tivio TV"

    struct Parameters: Equatable {
        var clientVersion: String
        var platform: String
        var deviceName: String
    }

    @MainActor
    static func currentParameters() -> Parameters {
        Parameters(
            clientVersion: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "",
            platform: "tvOS \(UIDevice.current.systemVersion)",
            deviceName: UIDevice.current.name
        )
    }

    static func makeRequest(
        configuration: ServerConfiguration,
        accessToken: String,
        parameters: Parameters
    ) -> URLRequest? {
        let baseURL = configuration.normalizedBackendURL
        guard !baseURL.isEmpty, !configuration.publishableKey.isEmpty, !accessToken.isEmpty,
              let url = URL(string: baseURL + "/rest/v1/rpc/register_current_session") else {
            return nil
        }
        let body: [String: String] = [
            "p_client_name": clientName,
            "p_client_version": parameters.clientVersion,
            "p_platform": parameters.platform,
            "p_device_name": parameters.deviceName
        ]
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 30
        request.setValue(configuration.publishableKey, forHTTPHeaderField: "apikey")
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpBody = try? JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
        return request
    }

    static func register(
        session: AuthSession,
        configuration: ServerConfiguration,
        parameters: Parameters
    ) async {
        guard let request = makeRequest(
            configuration: configuration,
            accessToken: session.accessToken,
            parameters: parameters
        ) else { return }
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse else { return }
            if !(200..<300).contains(http.statusCode) {
                let detail = String(decoding: data.prefix(300), as: UTF8.self)
                print("Device registration skipped (\(http.statusCode)): \(detail)")
            }
        } catch {
            print("Device registration skipped: \(error.localizedDescription)")
        }
    }
}
