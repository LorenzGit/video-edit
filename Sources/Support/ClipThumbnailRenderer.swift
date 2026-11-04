import CoreGraphics

/// Cached source thumbnails are already oriented. Render them into the actual
/// output frame so the filmstrip reflects crop, scale, rotation and position.
enum ClipThumbnailRenderer {
    static func render(_ image: CGImage, orientedSize: CGSize, canvas: VideoCrop,
                       framing: ClipFraming, maximumSide: CGFloat = 320) -> CGImage? {
        let output = canvas.outputSize
        let scale = min(1, maximumSide / max(output.width, output.height))
        let width = max(1, Int((output.width * scale).rounded()))
        let height = max(1, Int((output.height * scale).rounded()))
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.setFillColor(CGColor(gray: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.interpolationQuality = .high
        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: 1, y: -1)
        context.concatenate(VideoGeometry.transform(encodedSize: orientedSize, preferred: .identity,
            crop: canvas, framing: framing, outputSize: CGSize(width: width, height: height)))
        context.clip(to: VideoGeometry.sourceRect(orientedSize: orientedSize, framing: framing))
        context.translateBy(x: 0, y: orientedSize.height)
        context.scaleBy(x: 1, y: -1)
        context.draw(image, in: CGRect(origin: .zero, size: orientedSize))
        return context.makeImage()
    }
}
