import CoreLocation
import CoreWLAN
import Foundation

@MainActor final class WiFiService: NSObject, CLLocationManagerDelegate, ObservableObject {
    @Published private(set) var networks: [String: String] = [:]
    @Published private(set) var authorization: CLAuthorizationStatus = .notDetermined
    private let location = CLLocationManager()
    private let enabled: Bool

    init(enabled: Bool = true) {
        self.enabled = enabled
        super.init()
        if enabled {
            location.delegate = self
            authorization = location.authorizationStatus
        }
    }
    func requestAccess() {
        if authorization == .notDetermined { location.requestWhenInUseAuthorization() }
    }
    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let status = manager.authorizationStatus
        Task { @MainActor in
            self.authorization = status
            self.refresh()
        }
    }
    func refresh() {
        guard enabled else { return }
        guard authorization == .authorizedAlways || authorization == .authorized else {
            networks = [:]; return
        }
        var result: [String: String] = [:]
        for interface in CWWiFiClient.shared().interfaces() ?? [] {
            if let name = interface.interfaceName, let ssid = interface.ssid(), !ssid.isEmpty { result[name] = ssid }
        }
        networks = result
    }
}
