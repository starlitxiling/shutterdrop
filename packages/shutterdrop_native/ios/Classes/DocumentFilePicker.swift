import Foundation
import PhotosUI
import UIKit
import UniformTypeIdentifiers

final class DocumentFilePicker: NSObject, UIDocumentPickerDelegate, PHPickerViewControllerDelegate {
    private static let maxBinaryFileBytes = 8 * 1024 * 1024
    private static let maxLocalMediaBytes: Int64 = 512 * 1024 * 1024
    private static let stalePickedFileAgeSeconds: TimeInterval = 3600

    private enum PickerMode {
        case binary(((String, Data)?) -> Void)
        case localMedia(([String: Any]?) -> Void)
    }

    private var activeMode: PickerMode?

    func pickTextFile(completion: @escaping ([String: Any]?) -> Void) {
        pickBinaryFile { result in
            guard let (filename, data) = result else {
                completion(nil)
                return
            }
            let text = String(data: data, encoding: .utf8) ?? String(decoding: data, as: UTF8.self)
            completion([
                "filename": filename,
                "content": text,
            ])
        }
    }

    func pickBinaryFile(completion: @escaping ((String, Data)?) -> Void) {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.activeMode == nil else {
                completion(nil)
                return
            }
            self.activeMode = .binary(completion)
            self.presentDocumentPicker()
        }
    }

    func pickLocalMediaFile(preferGallery: Bool = true, completion: @escaping ([String: Any]?) -> Void) {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.activeMode == nil else {
                completion(nil)
                return
            }
            self.activeMode = .localMedia(completion)
            if preferGallery, #available(iOS 14.0, *) {
                self.presentPhotoPicker()
            } else {
                self.presentDocumentPicker()
            }
        }
    }

    @available(iOS 14.0, *)
    private func presentPhotoPicker() {
        var config = PHPickerConfiguration()
        config.selectionLimit = 1
        config.filter = .images
        config.preferredAssetRepresentationMode = .current
        let picker = PHPickerViewController(configuration: config)
        picker.delegate = self
        guard let presenter = Self.topViewController() else {
            cancelActiveMode()
            return
        }
        presenter.present(picker, animated: true)
    }

    private func presentDocumentPicker() {
        let picker: UIDocumentPickerViewController
        if #available(iOS 14.0, *) {
            picker = UIDocumentPickerViewController(forOpeningContentTypes: [.item], asCopy: true)
        } else {
            picker = UIDocumentPickerViewController(documentTypes: ["public.item"], in: .import)
        }
        picker.delegate = self
        picker.allowsMultipleSelection = false
        guard let presenter = Self.topViewController() else {
            cancelActiveMode()
            return
        }
        presenter.present(picker, animated: true)
    }

    // MARK: - PHPickerViewControllerDelegate

    @available(iOS 14.0, *)
    func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
        picker.dismiss(animated: true)
        guard let mode = activeMode else { return }
        activeMode = nil

        guard let first = results.first else {
            completeCancelled(mode)
            return
        }

        let provider = first.itemProvider
        let typeIdentifier: String
        if provider.hasItemConformingToTypeIdentifier(UTType.rawImage.identifier) {
            typeIdentifier = UTType.rawImage.identifier
        } else if provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) {
            typeIdentifier = UTType.image.identifier
        } else {
            typeIdentifier = provider.registeredTypeIdentifiers.first ?? UTType.item.identifier
        }

        switch mode {
        case .localMedia(let completion):
            provider.loadFileRepresentation(forTypeIdentifier: typeIdentifier) { url, error in
                guard error == nil, let sourceUrl = url else {
                    DispatchQueue.main.async {
                        completion(nil)
                    }
                    return
                }
                let payload = Self.copyPickedMediaToTemp(
                    from: sourceUrl,
                    suggestedName: provider.suggestedName
                )
                DispatchQueue.main.async {
                    completion(payload)
                }
            }
        case .binary(let completion):
            completion(nil)
        }
    }

    // MARK: - UIDocumentPickerDelegate

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        guard let mode = activeMode else { return }
        activeMode = nil

        guard let url = urls.first else {
            completeCancelled(mode)
            return
        }

        switch mode {
        case .binary(let completion):
            let secured = url.startAccessingSecurityScopedResource()
            defer {
                if secured {
                    url.stopAccessingSecurityScopedResource()
                }
            }
            guard let data = try? Data(contentsOf: url), data.count <= Self.maxBinaryFileBytes else {
                completion(nil)
                return
            }
            completion((url.lastPathComponent, data))

        case .localMedia(let completion):
            let secured = url.startAccessingSecurityScopedResource()
            DispatchQueue.global(qos: .userInitiated).async {
                defer {
                    if secured {
                        url.stopAccessingSecurityScopedResource()
                    }
                }
                let payload = Self.copyPickedMediaToTemp(from: url)
                DispatchQueue.main.async {
                    completion(payload)
                }
            }
        }
    }

    func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
        cancelActiveMode()
    }

    private func cancelActiveMode() {
        guard let mode = activeMode else { return }
        activeMode = nil
        completeCancelled(mode)
    }

    private func completeCancelled(_ mode: PickerMode) {
        switch mode {
        case .binary(let completion):
            completion(nil)
        case .localMedia(let completion):
            completion(nil)
        }
    }

    private static func pruneStalePickedFiles(in directory: URL) {
        let fileManager = FileManager.default
        guard let entries = try? fileManager.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else {
            return
        }
        let cutoff = Date().addingTimeInterval(-stalePickedFileAgeSeconds)
        for entry in entries {
            let values = try? entry.resourceValues(forKeys: [.contentModificationDateKey])
            if let modified = values?.contentModificationDate, modified < cutoff {
                try? fileManager.removeItem(at: entry)
            }
        }
    }

    private static func copyPickedMediaToTemp(
        from sourceUrl: URL,
        suggestedName: String? = nil
    ) -> [String: Any]? {
        let fileManager = FileManager.default
        if let values = try? sourceUrl.resourceValues(forKeys: [.fileSizeKey]),
           let sourceSize = values.fileSize,
           Int64(sourceSize) > maxLocalMediaBytes {
            return nil
        }

        let resolvedName: String
        let ext = sourceUrl.pathExtension
        if let suggested = suggestedName?.trimmingCharacters(in: .whitespacesAndNewlines),
           !suggested.isEmpty {
            if !suggested.contains("."), !ext.isEmpty {
                resolvedName = "\(suggested).\(ext)"
            } else {
                resolvedName = suggested
            }
        } else {
            resolvedName = sourceUrl.lastPathComponent
        }
        let filename = sanitizeFilename(resolvedName)
        let rawDir = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("picked_raw", isDirectory: true)
        do {
            try fileManager.createDirectory(at: rawDir, withIntermediateDirectories: true)
            pruneStalePickedFiles(in: rawDir)
            let uniqueName = "\(UUID().uuidString)_\(filename)"
            let destUrl = rawDir.appendingPathComponent(uniqueName, isDirectory: false)
            if fileManager.fileExists(atPath: destUrl.path) {
                try fileManager.removeItem(at: destUrl)
            }
            try fileManager.copyItem(at: sourceUrl, to: destUrl)
            let attrs = try fileManager.attributesOfItem(atPath: destUrl.path)
            let size = (attrs[.size] as? NSNumber)?.int64Value ?? 0
            if size <= 0 || size > maxLocalMediaBytes {
                try? fileManager.removeItem(at: destUrl)
                return nil
            }
            return [
                "filePath": destUrl.path,
                "filename": filename,
                "sizeBytes": size,
            ]
        } catch {
            return nil
        }
    }

    private static func sanitizeFilename(_ rawName: String) -> String {
        let trimmed = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "picked_media.bin" }
        let forbidden = CharacterSet(charactersIn: "/\\:*?\"<>|").union(.controlCharacters)
        let scalars = trimmed.unicodeScalars.map { forbidden.contains($0) ? "_" : String($0) }
        var cleaned = scalars.joined().trimmingCharacters(in: .whitespacesAndNewlines)
        while cleaned.hasPrefix(".") {
            cleaned.removeFirst()
        }
        return cleaned.isEmpty ? "picked_media.bin" : cleaned
    }

    private static func topViewController() -> UIViewController? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let keyWindow = scenes.flatMap { $0.windows }.first(where: { $0.isKeyWindow }) ?? scenes.first?.windows.first
        var current = keyWindow?.rootViewController
        while let presented = current?.presentedViewController {
            current = presented
        }
        return current
    }
}
