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
        capturedAtMillis: Int64? = nil,
        completion: @escaping (Bool) -> Void
    ) {
        let fileUrl = URL(fileURLWithPath: filePath)
        guard FileManager.default.fileExists(atPath: filePath) else {
            completion(false)
            return
        }

        let trimmedAlbum = albumName.trimmingCharacters(in: .whitespacesAndNewlines)
        let targetLevel: PHAccessLevel = trimmedAlbum.isEmpty ? .addOnly : .readWrite
        PHPhotoLibrary.requestAuthorization(for: targetLevel) { status in
            let canOrganizeAlbum = targetLevel == .readWrite &&
                (status == .authorized || status == .limited)
            if canOrganizeAlbum {
                self.performSave(
                    fileUrl: fileUrl,
                    filename: filename,
                    mimeType: mimeType,
                    albumName: trimmedAlbum,
                    capturedAtMillis: capturedAtMillis,
                    completion: completion
                )
                return
            }

            if targetLevel == .readWrite {
                // Fall back to add-only authorization so saving still succeeds
                // even when the user grants write-only Photos access.
                PHPhotoLibrary.requestAuthorization(for: .addOnly) { addStatus in
                    guard addStatus == .authorized || addStatus == .limited else {
                        completion(false)
                        return
                    }
                    self.performSave(
                        fileUrl: fileUrl,
                        filename: filename,
                        mimeType: mimeType,
                        albumName: nil,
                        capturedAtMillis: capturedAtMillis,
                        completion: completion
                    )
                }
                return
            }

            guard status == .authorized || status == .limited else {
                completion(false)
                return
            }
            self.performSave(
                fileUrl: fileUrl,
                filename: filename,
                mimeType: mimeType,
                albumName: nil,
                capturedAtMillis: capturedAtMillis,
                completion: completion
            )
        }
    }

    private func fetchAlbum(named title: String) -> PHAssetCollection? {
        let options = PHFetchOptions()
        options.predicate = NSPredicate(format: "title = %@", title)
        let collections = PHAssetCollection.fetchAssetCollections(
            with: .album,
            subtype: .albumRegular,
            options: options
        )
        return collections.firstObject
    }

    private func performSave(
        fileUrl: URL,
        filename: String,
        mimeType: String,
        albumName: String?,
        capturedAtMillis: Int64?,
        completion: @escaping (Bool) -> Void
    ) {
        let lower = filename.lowercased()
        let isVideo = mimeType.hasPrefix("video/") ||
            lower.hasSuffix(".mov") ||
            lower.hasSuffix(".mp4")

        let existingAlbum = albumName.flatMap { fetchAlbum(named: $0) }
        var createdAssetId: String?

        PHPhotoLibrary.shared().performChanges({
            let request = PHAssetCreationRequest.forAsset()
            if let ms = capturedAtMillis, ms > 0 {
                request.creationDate = Date(timeIntervalSince1970: Double(ms) / 1000.0)
            }
            let options = PHAssetResourceCreationOptions()
            options.originalFilename = filename
            request.addResource(
                with: isVideo ? .video : .photo,
                fileURL: fileUrl,
                options: options
            )
            guard let placeholder = request.placeholderForCreatedAsset else { return }
            createdAssetId = placeholder.localIdentifier
            if let album = existingAlbum {
                PHAssetCollectionChangeRequest(for: album)?.addAssets([placeholder] as NSArray)
            } else if let targetAlbum = albumName, !targetAlbum.isEmpty {
                let createAlbum = PHAssetCollectionChangeRequest.creationRequestForAssetCollection(
                    withTitle: targetAlbum
                )
                createAlbum.addAssets([placeholder] as NSArray)
            }
        }) { success, _ in
            completion(success && createdAssetId != nil)
        }
    }
}
