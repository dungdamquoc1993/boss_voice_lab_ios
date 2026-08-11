import Foundation
import UIKit

enum ImageProcessor {
    static func jpegData(
        from source: Data,
        maximumDimension: CGFloat = 2_048,
        quality: CGFloat = 0.85
    ) throws -> Data {
        guard let image = UIImage(data: source) else {
            throw ProcessingError.invalidImage
        }
        let size = image.size
        let scale = min(1, maximumDimension / max(size.width, size.height))
        let outputSize = CGSize(
            width: max(1, size.width * scale),
            height: max(1, size.height * scale)
        )
        let renderer = UIGraphicsImageRenderer(size: outputSize)
        let normalized = renderer.image { _ in
            image.draw(in: CGRect(origin: .zero, size: outputSize))
        }
        guard let data = normalized.jpegData(compressionQuality: quality) else {
            throw ProcessingError.encodingFailed
        }
        return data
    }

    enum ProcessingError: LocalizedError {
        case invalidImage
        case encodingFailed

        var errorDescription: String? {
            switch self {
            case .invalidImage: "The selected file is not an image."
            case .encodingFailed: "The image could not be encoded."
            }
        }
    }
}
