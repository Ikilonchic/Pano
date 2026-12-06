import Photos

enum PhotoLibrarySaver {

    enum SaveError: LocalizedError {
        case accessDenied
        case failed

        var errorDescription: String? {
            switch self {
            case .accessDenied: return String(localized: "No permission to add photos. Turn it on in Settings.")
            case .failed: return String(localized: "Couldn't save to Photos.")
            }
        }
    }

    static func save(fileAt url: URL) async throws {
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else { throw SaveError.accessDenied }
        do {
            try await PHPhotoLibrary.shared().performChanges {
                PHAssetCreationRequest.forAsset().addResource(with: .photo, fileURL: url, options: nil)
            }
        } catch {
            throw SaveError.failed
        }
    }
}
