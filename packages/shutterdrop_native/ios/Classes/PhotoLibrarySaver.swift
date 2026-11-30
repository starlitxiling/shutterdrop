import Foundation
import Photos

/// Saves transferred JPEG, PNG watermark composites, multi-brand RAWs, and video files
/// to Apple Photos (`ShutterDrop`).
final class PhotoLibrarySaver {
    func save(
        filePath: String,
        filename: String,
        mimeType: String,
        albumName: String,
        completion: @escaping (Bool) -> Void
    ) {
        let fileUrl = URL(fileURLWithPath: filePath)
        guard FileManager.default.fileExists(atPath: filePath) else {
            completion(false)
            return
        }

        PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
            guard status == .authorized || status == .limited else {
                completion(false)
                return
            }

            let lower = filename.lowercased()
            let isVideo = mimeType.hasPrefix("video/") ||
                lower.hasSuffix(".mov") ||
                lower.hasSuffix(".mp4")

            PHPhotoLibrary.shared().performChanges({
                let request = PHAssetCreationRequest.forAsset()
                let options = PHAssetResourceCreationOptions()
                options.originalFilename = filename
                request.addResource(
                    with: isVideo ? .video : .photo,
                    fileURL: fileUrl,
                    options: options
                )
            }) { success, _ in
                completion(success)
            }
        }
    }
}
