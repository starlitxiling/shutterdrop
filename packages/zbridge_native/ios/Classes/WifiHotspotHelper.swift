import Foundation
import NetworkExtension

/// Joins the Nikon Z5 camera Wi-Fi Access Point via iOS `NEHotspotConfigurationManager`.
final class WifiHotspotHelper {
    private var activeSsid: String?

    func joinCameraWifi(ssid: String, passphrase: String, completion: @escaping (Bool) -> Void) {
        guard !ssid.isEmpty else {
            completion(false)
            return
        }
        let config: NEHotspotConfiguration
        if passphrase.isEmpty {
            config = NEHotspotConfiguration(ssid: ssid)
        } else {
            config = NEHotspotConfiguration(ssid: ssid, passphrase: passphrase, isWEP: false)
        }
        config.joinOnce = true

        NEHotspotConfigurationManager.shared.apply(config) { [weak self] error in
            if error == nil {
                self?.activeSsid = ssid
                completion(true)
            } else {
                completion(false)
            }
        }
    }

    func leaveCameraWifi() {
        guard let ssid = activeSsid else { return }
        NEHotspotConfigurationManager.shared.removeConfiguration(forSSID: ssid)
        activeSsid = nil
    }
}
