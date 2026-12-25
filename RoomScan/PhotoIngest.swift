import ImageIO
import UIKit
import RoomScanCore

enum PhotoIngest {
    struct Prepared {
        var jpeg: Data
        var image: UIImage
        var pixelWidth: Int
        var pixelHeight: Int
        var metadata: PhotoMetadata
    }

    static func prepare(_ data: Data, maxPixel: CGFloat = 2048) -> Prepared? {
        let metadata = PhotoEXIF.read(data)
        guard let image = UIImage(data: data) ?? imageIO(data) else { return nil }
        guard let rendered = jpeg(image, maxPixel: maxPixel) else { return nil }
        return Prepared(
            jpeg: rendered.data,
            image: rendered.image,
            pixelWidth: rendered.width,
            pixelHeight: rendered.height,
            metadata: metadata
        )
    }

    static func jpeg(_ image: UIImage, maxPixel: CGFloat) -> (data: Data, image: UIImage, width: Int, height: Int)? {
        let pixelWidth = max(image.size.width * image.scale, 1)
        let pixelHeight = max(image.size.height * image.scale, 1)
        let longest = max(pixelWidth, pixelHeight)
        let scale = longest > maxPixel ? maxPixel / longest : 1
        let width = max(Int((pixelWidth * scale).rounded()), 1)
        let height = max(Int((pixelHeight * scale).rounded()), 1)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: width, height: height), format: format)
        let rendered = renderer.image { _ in
            image.draw(in: CGRect(x: 0, y: 0, width: width, height: height))
        }
        guard let data = rendered.jpegData(compressionQuality: 0.86) else { return nil }
        return (data, rendered, width, height)
    }

    private static func imageIO(_ data: Data) -> UIImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            return nil
        }
        return UIImage(cgImage: cgImage)
    }
}
