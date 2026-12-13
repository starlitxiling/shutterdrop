import Darwin
import Flutter
import UIKit

public final class ShutterDropNativePlugin: NSObject, FlutterPlugin, FlutterStreamHandler {
    private var eventSink: FlutterEventSink?
    private lazy var usbBridge = ImageCaptureUsbBridge { [weak self] event in
        self?.emitEvent(event)
    }
    private lazy var wifiHelper = WifiHotspotHelper()
    private lazy var photoSaver = PhotoLibrarySaver()
    private lazy var shareSheet = NativeShareSheet()
    private lazy var documentPicker = DocumentFilePicker()
    private lazy var bleManager = GenericCoreBluetoothManager { [weak self] event in
        self?.emitEvent(event)
    }

    public static func register(with registrar: FlutterPluginRegistrar) {
        let methodChannel = FlutterMethodChannel(
            name: "dev.shutterdrop.app/camera",
            binaryMessenger: registrar.messenger()
        )
        let eventChannel = FlutterEventChannel(
            name: "dev.shutterdrop.app/events",
            binaryMessenger: registrar.messenger()
        )
        let instance = ShutterDropNativePlugin()
        registrar.addMethodCallDelegate(instance, channel: methodChannel)
        eventChannel.setStreamHandler(instance)
    }

    public func onListen(withArguments arguments: Any?, eventSink events: @escaping FlutterEventSink) -> FlutterError? {
        self.eventSink = events
        return nil
    }

    public func onCancel(withArguments arguments: Any?) -> FlutterError? {
        self.eventSink = nil
        return nil
    }

    private func emitEvent(_ payload: [String: Any]) {
        DispatchQueue.main.async { [weak self] in
            self?.eventSink?(payload)
        }
    }

    public func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
        let args = call.arguments as? [String: Any] ?? [:]

        switch call.method {
        case "getCapabilities":
            result([
                "platform": "ios",
                "supportsUsbHostPtp": true,
                "supportsWifiNetworkBinding": true,
                "supportsBleGatt": true,
                "supportsNativeGallerySave": true,
                "supportsNativeShare": true,
                "deviceName": UIDevice.current.name,
            ])

        case "listUsbCameras":
            result(usbBridge.listCameras())

        case "openUsbSession":
            let deviceId = args["deviceId"] as? String ?? ""
            usbBridge.openSession(deviceId: deviceId, completion: result)

        case "closeUsbSession":
            usbBridge.closeSession()
            result(nil)

        case "usbListStorages":
            result(usbBridge.listStorages())

        case "usbListMedia":
            let storageId = (args["storageId"] as? NSNumber)?.uint32Value ?? 0xFFFFFFFF
            let offset = args["offset"] as? Int ?? 0
            let limit = args["limit"] as? Int ?? 120
            result(usbBridge.listMedia(storageId: storageId, offset: offset, limit: limit))

        case "usbGetThumbnail":
            let handle = (args["handle"] as? NSNumber)?.intValue ?? 0
            usbBridge.fetchThumbnail(handle: handle) { data in
                result(data.map { FlutterStandardTypedData(bytes: $0) })
            }

        case "usbGetLargePreview":
            let handle = (args["handle"] as? NSNumber)?.intValue ?? 0
            usbBridge.fetchLargePreview(handle: handle) { data in
                result(data.map { FlutterStandardTypedData(bytes: $0) })
            }

        case "usbDownloadToFile":
            let handle = (args["handle"] as? NSNumber)?.intValue ?? 0
            let targetPath = args["targetPath"] as? String ?? ""
            usbBridge.downloadToFile(handle: handle, targetPath: targetPath, completion: result)

        case "bindToCameraWifi":
            let ssid = args["ssid"] as? String ?? ""
            let passphrase = args["passphrase"] as? String ?? ""
            wifiHelper.joinCameraWifi(ssid: ssid, passphrase: passphrase, completion: result)

        case "bindToCameraWifiDetailed":
            let ssid = args["ssid"] as? String ?? ""
            let passphrase = args["passphrase"] as? String ?? ""
            wifiHelper.joinCameraWifi(ssid: ssid, passphrase: passphrase) { bound in
                if bound {
                    var payload: [String: Any] = [
                        "bound": true,
                        "ssid": ssid,
                    ]
                    if let localIp = Self.findLocalIpv4Address() {
                        payload["localIp"] = localIp
                    }
                    result(payload)
                } else {
                    result(["bound": false])
                }
            }

        case "unbindCameraWifi":
            wifiHelper.leaveCameraWifi()
            result(nil)

        case "getLocalIpAddress":
            result(Self.findLocalIpv4Address())

        case "saveToGallery":
            let filePath = args["filePath"] as? String ?? ""
            let filename = args["filename"] as? String ?? ""
            let mimeType = args["mimeType"] as? String ?? "application/octet-stream"
            let albumName = args["albumName"] as? String ?? "ShutterDrop"
            let capturedAtMillis = (args["capturedAtMillis"] as? NSNumber)?.int64Value
            photoSaver.save(
                filePath: filePath,
                filename: filename,
                mimeType: mimeType,
                albumName: albumName,
                capturedAtMillis: capturedAtMillis,
                completion: result
            )

        case "shareFile":
            let filePath = args["filePath"] as? String ?? ""
            let text = args["text"] as? String
            shareSheet.shareFile(filePath: filePath, text: text, completion: result)

        case "bleStartScan":
            let serviceUuid = args["serviceUuid"] as? String
            bleManager.startScan(serviceUuid: serviceUuid)
            result(nil)

        case "bleStopScan":
            bleManager.stopScan()
            result(nil)

        case "bleConnect":
            let deviceId = args["deviceId"] as? String ?? ""
            let serviceUuid = args["serviceUuid"] as? String
            let deepSleepWakePulse = args["deepSleepWakePulse"] as? Bool ?? false
            bleManager.connect(
                deviceId: deviceId,
                serviceUuid: serviceUuid,
                deepSleepWakePulse: deepSleepWakePulse,
                completion: result
            )

        case "bleDisconnect":
            bleManager.disconnect()
            result(nil)

        case "bleWriteCharacteristic":
            let serviceUuid = args["serviceUuid"] as? String ?? ""
            let charUuid = args["characteristicUuid"] as? String ?? ""
            let typed = args["bytes"] as? FlutterStandardTypedData
            let data = typed?.data ?? Data()
            bleManager.writeCharacteristic(
                serviceUuid: serviceUuid,
                characteristicUuid: charUuid,
                data: data,
                completion: result
            )

        case "bleReadCharacteristic":
            let serviceUuid = args["serviceUuid"] as? String ?? ""
            let charUuid = args["characteristicUuid"] as? String ?? ""
            bleManager.readCharacteristic(serviceUuid: serviceUuid, characteristicUuid: charUuid) { data in
                result(data.map { FlutterStandardTypedData(bytes: $0) })
            }

        case "bleSetGpsSyncEnabled":
            let enabled = args["enabled"] as? Bool ?? false
            bleManager.setGpsSyncEnabled(enabled)
            result(nil)

        case "bleTriggerWifiWakeup":
            let charUuid = args["characteristicUuid"] as? String
            let typed = args["bytes"] as? FlutterStandardTypedData
            bleManager.triggerWifiWakeup(
                characteristicUuid: charUuid,
                data: typed?.data,
                completion: result
            )

        case "bleEnableSubscription":
            let charUuid = args["characteristicUuid"] as? String ?? ""
            let indication = args["indication"] as? Bool ?? false
            bleManager.enableSubscription(
                characteristicUuid: charUuid,
                indication: indication,
                completion: result
            )

        case "bleCreateBond":
            // CoreBluetooth manages pairing/bonding automatically on encrypted GATT access.
            result(false)

        case "bleHasClassicCameraBond":
            result(false)

        case "blePairClassicCamera":
            // iOS CoreBluetooth manages Classic/LE pairing automatically at OS level.
            result(false)

        case "pickTextFile":
            documentPicker.pickTextFile(completion: result)

        case "pickBinaryFile":
            documentPicker.pickBinaryFile { file in
                guard let (filename, data) = file else {
                    result(nil)
                    return
                }
                result([
                    "filename": filename,
                    "bytes": FlutterStandardTypedData(bytes: data),
                ])
            }

        case "pickLocalMediaFile":
            let preferGallery = args["preferGallery"] as? Bool ?? true
            documentPicker.pickLocalMediaFile(preferGallery: preferGallery, completion: result)

        case "getTempDirectory":
            result(NSTemporaryDirectory())

        case "getStringList":
            let key = args["key"] as? String ?? ""
            let list = UserDefaults.standard.stringArray(forKey: key) ?? []
            result(list)

        case "setStringList":
            let key = args["key"] as? String ?? ""
            let values = args["values"] as? [String] ?? []
            UserDefaults.standard.set(values, forKey: key)
            result(nil)

        case "requestNotificationPermission":
            result(true)

        case "getAutoSleepOnClose":
            let value = UserDefaults.standard.object(forKey: "auto_sleep_on_close") as? Bool ?? true
            result(value)

        case "setAutoSleepOnClose":
            let enabled = args["enabled"] as? Bool ?? true
            UserDefaults.standard.set(enabled, forKey: "auto_sleep_on_close")
            result(nil)

        case "updateForegroundService":
            result(true)

        case "stopForegroundService":
            result(nil)

        default:
            result(FlutterMethodNotImplemented)
        }
    }

    private static func findLocalIpv4Address() -> String? {
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let firstAddr = ifaddr else { return nil }
        defer { freeifaddrs(ifaddr) }

        var cursor: UnsafeMutablePointer<ifaddrs>? = firstAddr
        while let addr = cursor {
            let interface = addr.pointee
            let family = interface.ifa_addr.pointee.sa_family
            if family == UInt8(AF_INET) {
                let name = String(cString: interface.ifa_name)
                if name.hasPrefix("en") {
                    var hostname = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                    getnameinfo(
                        interface.ifa_addr,
                        socklen_t(interface.ifa_addr.pointee.sa_len),
                        &hostname,
                        socklen_t(hostname.count),
                        nil,
                        0,
                        NI_NUMERICHOST
                    )
                    return String(cString: hostname)
                }
            }
            cursor = interface.ifa_next
        }
        return nil
    }
}
