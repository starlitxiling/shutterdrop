import Foundation
import ImageCaptureCore
import UIKit

/// Apple ImageCaptureCore adapter for multi-brand USB-C cameras (Hasselblad, Sony, Nikon, Canon, Fujifilm) on iOS 15+.
final class ImageCaptureUsbBridge: NSObject, ICDeviceBrowserDelegate, ICCameraDeviceDelegate {
    private let emitEvent: ([String: Any]) -> Void
    private let browser = ICDeviceBrowser()
    private var cameras: [String: ICCameraDevice] = [:]
    private var activeCamera: ICCameraDevice?
    private var mediaFilesByHandle: [Int: ICCameraFile] = [:]
    private var pendingOpenCompletion: ((Bool) -> Void)?
    private var pendingThumbCompletions: [Int: (Data?) -> Void] = [:]
    private var pendingLargeThumbCompletions: [Int: (Data?) -> Void] = [:]
    private var pendingDownloadCompletions: [Int: (String, (Bool) -> Void)] = [:]

    init(emitEvent: @escaping ([String: Any]) -> Void) {
        self.emitEvent = emitEvent
        super.init()
        browser.delegate = self
        let mask = ICDeviceTypeMask(rawValue: ICDeviceTypeMask.camera.rawValue)!
        browser.browsedDeviceTypeMask = mask
        browser.start()
    }

    deinit {
        browser.stop()
    }

    func listCameras() -> [[String: Any]] {
        cameras.values.map { device in
            let name = device.name ?? "USB Camera"
            let vid = Self.inferVendorId(fromName: name)
            return [
                "deviceId": device.uuidString ?? name,
                "vendorId": vid,
                "productId": 0,
                "productName": name,
                "manufacturerName": Self.inferManufacturer(fromName: name),
                "hasPermission": true,
            ]
        }
    }

    func listStorages() -> [[String: Any]] {
        let name = activeCamera?.name ?? "Camera Storage"
        return [
            [
                "storageId": 0x00010001,
                "label": name.lowercased().contains("x2d") || name.lowercased().contains("hasselblad")
                    ? "内置 SSD / CFexpress"
                    : "相机存储卡",
                "maxCapacityBytes": 0,
                "freeSpaceBytes": 0,
            ],
        ]
    }

    func openSession(deviceId: String, completion: @escaping (Bool) -> Void) {
        guard let camera = cameras[deviceId] ?? cameras.values.first else {
            completion(false)
            return
        }
        activeCamera = camera
        camera.delegate = self
        pendingOpenCompletion = completion
        camera.requestOpenSession()
    }

    func closeSession() {
        activeCamera?.requestCloseSession()
        activeCamera = nil
        mediaFilesByHandle.removeAll()
    }

    func listMedia(storageId: UInt32, offset: Int, limit: Int) -> [[String: Any]] {
        guard let files = activeCamera?.mediaFiles as? [ICCameraFile] else {
            return []
        }
        let ordered = Array(files.reversed())
        mediaFilesByHandle.removeAll()
        var entries: [[String: Any]] = []
        for (idx, file) in ordered.enumerated() {
            let handle = idx + 1
            mediaFilesByHandle[handle] = file
            if idx < offset || entries.count >= limit {
                continue
            }
            let name = file.name ?? "IMG_\(handle).JPG"
            let format = inferFormatCode(filename: name)
            entries.append([
                "handle": handle,
                "storageId": storageId == 0xFFFFFFFF ? 0x00010001 : Int(storageId),
                "filename": name,
                "formatCode": format,
                "sizeBytes": Int(file.fileSize),
                "width": Int(file.width),
                "height": Int(file.height),
                "captureTimestampMs": file.creationDate.map { Int($0.timeIntervalSince1970 * 1000) } as Any,
            ])
        }
        return entries
    }

    func fetchThumbnail(handle: Int, completion: @escaping (Data?) -> Void) {
        guard let file = mediaFilesByHandle[handle] else {
            completion(nil)
            return
        }
        pendingThumbCompletions[handle] = completion
        file.requestThumbnail()
    }

    func fetchLargePreview(handle: Int, completion: @escaping (Data?) -> Void) {
        guard let file = mediaFilesByHandle[handle] else {
            completion(nil)
            return
        }
        pendingLargeThumbCompletions[handle] = completion
        file.requestMetadata()
        file.requestThumbnail()
    }

    func downloadToFile(handle: Int, targetPath: String, completion: @escaping (Bool) -> Void) {
        guard let file = mediaFilesByHandle[handle], let camera = activeCamera else {
            completion(false)
            return
        }
        let targetUrl = URL(fileURLWithPath: targetPath)
        let folderUrl = targetUrl.deletingLastPathComponent()
        pendingDownloadCompletions[handle] = (targetPath, completion)

        let options: [ICDownloadOption: Any] = [
            .downloadsDirectoryURL: folderUrl,
            .saveAsFilename: targetUrl.lastPathComponent,
            .overwrite: true,
        ]
        camera.requestDownloadFile(
            file,
            options: options,
            downloadDelegate: self,
            didDownloadSelector: #selector(didDownloadFile(_:error:options:contextInfo:)),
            contextInfo: UnsafeMutableRawPointer(bitPattern: handle)
        )
    }

    @objc private func didDownloadFile(
        _ file: ICCameraFile,
        error: Error?,
        options: [String: Any],
        contextInfo: UnsafeMutableRawPointer?
    ) {
        guard let ptr = contextInfo else { return }
        let handle = Int(bitPattern: ptr)
        guard let entry = pendingDownloadCompletions.removeValue(forKey: handle) else { return }
        entry.1(error == nil)
    }

    private func inferFormatCode(filename: String) -> Int {
        let lower = filename.lowercased()
        if lower.hasSuffix(".3fr") || lower.hasSuffix(".fff") ||
            lower.hasSuffix(".arw") || lower.hasSuffix(".srf") || lower.hasSuffix(".sr2") ||
            lower.hasSuffix(".nef") || lower.hasSuffix(".nrw") || lower.hasSuffix(".cr2") ||
            lower.hasSuffix(".dng") {
            return 0x3800
        }
        if lower.hasSuffix(".cr3") { return 0xB108 }
        if lower.hasSuffix(".raf") { return 0xB101 }
        if lower.hasSuffix(".mov") { return 0x300D }
        if lower.hasSuffix(".mp4") { return 0xB982 }
        return 0x3801
    }

    private static func inferVendorId(fromName name: String) -> Int {
        let lower = name.lowercased()
        if lower.contains("hasselblad") || lower.contains("x2d") || lower.contains("907x") { return 0x1D5C }
        if lower.contains("sony") || lower.contains("ilce") || lower.contains("a7") { return 0x054C }
        if lower.contains("nikon") || lower.contains("z 5") || lower.contains("z5") { return 0x04B0 }
        if lower.contains("canon") || lower.contains("eos") { return 0x04A9 }
        if lower.contains("fuji") || lower.contains("x-t") || lower.contains("gfx") { return 0x04CB }
        return 0
    }

    private static func inferManufacturer(fromName name: String) -> String {
        switch inferVendorId(fromName: name) {
        case 0x1D5C: return "HASSELBLAD"
        case 0x054C: return "SONY"
        case 0x04B0: return "Nikon Corporation"
        case 0x04A9: return "Canon"
        case 0x04CB: return "FUJIFILM"
        default: return "Camera"
        }
    }

    // MARK: - ICDeviceBrowserDelegate

    func deviceBrowser(_ browser: ICDeviceBrowser, didAdd device: ICDevice, moreComing: Bool) {
        guard let cam = device as? ICCameraDevice else { return }
        let id = cam.uuidString ?? cam.name ?? UUID().uuidString
        cameras[id] = cam
        emitEvent([
            "type": "usb_attached",
            "deviceId": id,
            "productName": cam.name ?? "USB Camera",
        ])
    }

    func deviceBrowser(_ browser: ICDeviceBrowser, didRemove device: ICDevice, moreGoing: Bool) {
        let id = device.uuidString ?? device.name ?? ""
        cameras.removeValue(forKey: id)
        if activeCamera === device {
            activeCamera = nil
        }
        emitEvent([
            "type": "usb_detached",
            "deviceId": id,
        ])
    }

    // MARK: - ICCameraDeviceDelegate

    func device(_ device: ICDevice, didOpenSessionWithError error: Error?) {
        let cb = pendingOpenCompletion
        pendingOpenCompletion = nil
        cb?(error == nil)
    }

    func device(_ device: ICDevice, didCloseSessionWithError error: Error?) {}

    func didRemove(_ device: ICDevice) {}

    func cameraDevice(_ camera: ICCameraDevice, didAdd items: [ICCameraItem]) {}

    func cameraDevice(_ camera: ICCameraDevice, didRemove items: [ICCameraItem]) {}

    func cameraDevice(_ camera: ICCameraDevice, didReceiveThumbnail thumbnail: CGImage?, for item: ICCameraItem, error: Error?) {
        guard let handle = mediaFilesByHandle.first(where: { $0.value === item })?.key else { return }
        let data: Data?
        if let cg = thumbnail {
            let ui = UIImage(cgImage: cg)
            data = ui.jpegData(compressionQuality: 0.85)
        } else {
            data = nil
        }
        if let cb = pendingThumbCompletions.removeValue(forKey: handle) {
            cb(data)
        }
        if let cb = pendingLargeThumbCompletions.removeValue(forKey: handle) {
            cb(data)
        }
    }

    func cameraDevice(_ camera: ICCameraDevice, didReceiveMetadata metadata: [AnyHashable: Any]?, for item: ICCameraItem, error: Error?) {}

    func cameraDevice(_ camera: ICCameraDevice, didRenameItems items: [ICCameraItem]) {}

    func cameraDeviceDidChangeCapability(_ camera: ICCameraDevice) {}

    func cameraDevice(_ camera: ICCameraDevice, didReceivePTPEvent eventData: Data) {}

    func deviceDidBecomeReady(withCompleteContentCatalog device: ICCameraDevice) {}

    func cameraDeviceDidRemoveAccessRestriction(_ device: ICDevice) {}

    func cameraDeviceDidEnableAccessRestriction(_ device: ICDevice) {}
}
