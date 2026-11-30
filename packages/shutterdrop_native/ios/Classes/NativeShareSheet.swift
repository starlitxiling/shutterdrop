import UIKit

final class NativeShareSheet {
    func shareFile(filePath: String, text: String?, completion: @escaping (Bool) -> Void) {
        let url = URL(fileURLWithPath: filePath)
        guard FileManager.default.fileExists(atPath: filePath) else {
            completion(false)
            return
        }

        DispatchQueue.main.async {
            var items: [Any] = [url]
            if let text, !text.isEmpty {
                items.append(text)
            }
            let vc = UIActivityViewController(activityItems: items, applicationActivities: nil)
            guard let presenter = Self.topViewController() else {
                completion(false)
                return
            }
            if let popover = vc.popoverPresentationController {
                popover.sourceView = presenter.view
                popover.sourceRect = CGRect(
                    x: presenter.view.bounds.midX,
                    y: presenter.view.bounds.midY,
                    width: 1,
                    height: 1
                )
            }
            presenter.present(vc, animated: true) {
                completion(true)
            }
        }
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
