import Photos
import UIKit
import os

/// Monitors the Photos library for new receipt images.
actor PhotosService {

    // MARK: - Authorization

    func requestAccess() async -> Bool {
        let status = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        return status == .authorized || status == .limited
    }

    // MARK: - Fetch Recent Photos

    /// Fetches recent photos that might be receipts (based on screenshot detection or recent captures).
    func fetchRecentPhotos(limit: Int = 10) -> [PHAsset] {
        let options = PHFetchOptions()
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        options.fetchLimit = limit

        let result = PHAsset.fetchAssets(with: .image, options: options)
        var assets: [PHAsset] = []
        result.enumerateObjects { asset, _, _ in
            assets.append(asset)
        }
        return assets
    }

    /// Loads a UIImage from a PHAsset for receipt analysis.
    /// Dispatches to a non-cooperative thread to avoid blocking the Swift concurrency thread pool.
    func loadImage(from asset: PHAsset) async -> UIImage? {
        await withCheckedContinuation { continuation in
            // Dispatch to a regular GCD queue so the synchronous fetch doesn't
            // starve the Swift cooperative thread pool.
            DispatchQueue.global(qos: .userInitiated).async {
                let options = PHImageRequestOptions()
                options.deliveryMode = .highQualityFormat
                options.isSynchronous = true
                options.isNetworkAccessAllowed = true

                PHImageManager.default().requestImage(
                    for: asset,
                    targetSize: CGSize(width: 1024, height: 1024),
                    contentMode: .aspectFit,
                    options: options
                ) { image, _ in
                    continuation.resume(returning: image)
                }
            }
        }
    }
}
