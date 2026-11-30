import Foundation
import UIKit
import UniformTypeIdentifiers

final class DocumentFilePicker: NSObject, UIDocumentPickerDelegate {
    private var binaryCompletion: (((String, Data)?) -> Void)?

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
            guard let self else {
                completion(nil)
                return
            }
            self.binaryCompletion = completion
            let picker: UIDocumentPickerViewController
            if #available(iOS 14.0, *) {
                picker = UIDocumentPickerViewController(forOpeningContentTypes: [.item], asCopy: true)
            } else {
                picker = UIDocumentPickerViewController(documentTypes: ["public.item"], in: .import)
            }
            picker.delegate = self
            picker.allowsMultipleSelection = false
            guard let presenter = Self.topViewController() else {
                self.finish(with: nil)
                return
            }
            presenter.present(picker, animated: true)
        }
    }

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        guard let url = urls.first else {
            finish(with: nil)
            return
        }
        let secured = url.startAccessingSecurityScopedResource()
        defer {
            if secured {
                url.stopAccessingSecurityScopedResource()
            }
        }
        guard let data = try? Data(contentsOf: url), data.count <= 8 * 1024 * 1024 else {
            finish(with: nil)
            return
        }
        finish(with: (url.lastPathComponent, data))
    }

    func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
        finish(with: nil)
    }

    private func finish(with result: (String, Data)?) {
        let cb = binaryCompletion
        binaryCompletion = nil
        cb?(result)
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
