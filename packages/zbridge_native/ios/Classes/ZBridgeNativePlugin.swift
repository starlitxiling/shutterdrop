import Flutter
import UIKit

public final class ZBridgeNativePlugin: NSObject, FlutterPlugin, FlutterStreamHandler {
    private var eventSink: FlutterEventSink?
    private lazy var usbBridge = ImageCaptureUsbBridge { [weak self] event in
        self?.emitEvent(event)
    }
    private lazy var wifiHelper = WifiHotspotHelper()
    private lazy var photoSaver = PhotoLibrarySaver()
    private lazy var bleManager = NikonCoreBluetoothManager { [weak self] event in
        self?.emitEvent(event)
    }

    public static func register(with registrar: FlutterPluginRegistrar) {
        let methodChannel = FlutterMethodChannel(
            name: "dev.zbridge.app/camera",
            binaryMessenger: registrar.messenger()
        )
        let eventChannel = FlutterEventChannel(
            name: "dev.zbridge.app/events",
            binaryMessenger: registrar.messenger()
        )
        let instance = ZBridgeNativePlugin()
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
            ])

        case "listUsbCameras":
            result(usbBridge.listCameras())

        case "openUsbSession":
            let deviceId = args["deviceId"] as? String ?? ""
            usbBridge.openSession(deviceId: deviceId, completion: result)

        case "closeUsbSession":
            usbBridge.closeSession()
            result(nil)

        case "usbListMedia":
            let storageId = (args["storageId"] as? NSNumber)?.uint32Value ?? 0xFFFFFFFF
            let offset = args["offset"] as? Int ?? 0
            let limit = args["limit"] as? Int ?? 60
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

        case "unbindCameraWifi":
            wifiHelper.leaveCameraWifi()
            result(nil)

        case "saveToGallery":
            let filePath = args["filePath"] as? String ?? ""
            let filename = args["filename"] as? String ?? ""
            let mimeType = args["mimeType"] as? String ?? "application/octet-stream"
            let albumName = args["albumName"] as? String ?? "Z-Bridge"
            photoSaver.save(
                filePath: filePath,
                filename: filename,
                mimeType: mimeType,
                albumName: albumName,
                completion: result
            )

        case "bleStartScan":
            bleManager.startScan()
            result(nil)

        case "bleStopScan":
            bleManager.stopScan()
            result(nil)

        case "bleConnect":
            let deviceId = args["deviceId"] as? String ?? ""
            bleManager.connect(deviceId: deviceId, completion: result)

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
            bleManager.triggerWifiWakeup(completion: result)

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

        default:
            result(FlutterMethodNotImplemented)
        }
    }
}
