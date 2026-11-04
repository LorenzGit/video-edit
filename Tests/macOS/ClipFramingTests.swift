import XCTest
import AVFoundation
@testable import Reel

@MainActor
final class ClipFramingTests: XCTestCase {
    func testLegacyFramingDecodesWithoutSourceCrop() throws {
        let legacy = Data(#"{"zoom":1,"offsetX":0,"offsetY":0,"rotation":0}"#.utf8)
        XCTAssertNil(try JSONDecoder().decode(ClipFraming.self, from: legacy).sourceCrop)
    }

    func testClipCropMatchesExportForLandscapeAndPortraitSources() async throws {
        for preferred in [CGAffineTransform.identity, CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: 450, ty: 0)] {
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: folder) }
            let input = folder.appendingPathComponent("source.mp4")
            try await makeVideo(at: input, preferred: preferred)
            let editor = EditorViewModel()
            editor.openVideo(url: input)
            for _ in 0..<200 where !editor.hasContent { try await Task.sleep(nanoseconds: 20_000_000) }
            XCTAssertTrue(editor.hasContent)
            editor.seek(to: 1)
            editor.splitAtPlayhead()
            XCTAssertEqual(editor.chunks.count, 2)
            let id = editor.chunks[0].id
            let source = try XCTUnwrap(editor.framingSource(for: id))
            let full = editor.resolvedVideoCrop
            let crop = VideoCrop(canvasWidth: source.naturalSize.width, canvasHeight: source.naturalSize.height,
                                 x: 0.25, y: 0.1, width: 0.5, height: 0.8)
            let framing = ClipFraming(zoom: 0.65, offsetX: 0.08, offsetY: -0.05, rotation: 23, sourceCrop: crop)
            editor.setClipFraming(framing, for: id)
            XCTAssertNil(editor.chunks[1].framing)
            XCTAssertEqual(editor.resolvedVideoCrop.outputSize, full.outputSize)
            editor.undo()
            XCTAssertNil(editor.chunks[0].framing)
            editor.redo()
            XCTAssertEqual(editor.chunks[0].framing, framing)
            let item = try XCTUnwrap(editor.player.currentItem)
            let composition = try XCTUnwrap(item.videoComposition)
            let output = folder.appendingPathComponent("export.mp4")
            try await VideoExporter.export(asset: item.asset, videoComposition: composition, audioMix: item.audioMix,
                                           outputURL: output, codec: .h264, averageVideoBitRate: 5_000_000,
                                           averageAudioBitRate: 128_000, frameRate: 24, progress: { _ in })
            let result = AVAssetImageGenerator(asset: AVURLAsset(url: output))
            result.requestedTimeToleranceBefore = .zero; result.requestedTimeToleranceAfter = .zero
            let original = AVAssetImageGenerator(asset: AVURLAsset(url: input))
            let sourceImage = try await original.image(at: .zero).image
            for (time, frame) in [(0.5, framing), (1.5, ClipFraming())] {
                let image = try await result.image(at: CMTime(seconds: time, preferredTimescale: 600)).image
                XCTAssertEqual(CGSize(width: image.width, height: image.height), full.outputSize)
                let matrix = VideoGeometry.transform(encodedSize: source.encodedSize, preferred: preferred,
                                                     crop: full, framing: frame, outputSize: full.outputSize)
                let visible = VideoGeometry.encodedCrop(encodedSize: source.encodedSize, preferred: preferred, framing: frame)
                var errors: [Double] = []
                var visibleSamples = 0
                var maskedSamples = 0
                for y in stride(from: 11, to: image.height - 10, by: 23) {
                    for x in stride(from: 11, to: image.width - 10, by: 23) {
                        let point = CGPoint(x: x, y: y).applying(matrix.inverted())
                        // Avoid compression ringing and antialiasing right on a crop edge.
                        if abs(point.x - visible.minX) < 5 || abs(point.x - visible.maxX) < 5 ||
                            abs(point.y - visible.minY) < 5 || abs(point.y - visible.maxY) < 5 { continue }
                        let expected: [Double]
                        if visible.contains(point) {
                            expected = rgb(sourceImage, point: point); visibleSamples += 1
                        } else { expected = [0, 0, 0]; maskedSamples += 1 }
                        let actual = rgb(image, point: CGPoint(x: x, y: y))
                        errors.append(zip(expected, actual).map { abs($0 - $1) }.reduce(0, +) / 3)
                    }
                }
                XCTAssertGreaterThan(visibleSamples, 10)
                if time < 1 { XCTAssertGreaterThan(maskedSamples, 20) }
                XCTAssertLessThan(errors.reduce(0, +) / Double(errors.count), 0.025,
                                  "Source crop, orientation and resize must match exported pixels")
            }
            editor.selection = [id]
            editor.moveSelected(by: 1)
            XCTAssertEqual(editor.chunks[1].framing, framing)
            editor.seek(to: 1.5)
            editor.splitAtPlayhead()
            XCTAssertEqual(editor.chunks[1].framing, framing)
            XCTAssertEqual(editor.chunks[2].framing, framing)
            let encoded = try JSONEncoder().encode(editor.chunks)
            XCTAssertEqual(try JSONDecoder().decode([Chunk].self, from: encoded), editor.chunks)
            editor.clearAll()
        }
    }

    func testCropRemovesBakedSideBarsFromExportBadgeAndFilmstrip() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let input = folder.appendingPathComponent("letterboxed.mp4")
        try await makeVideo(at: input, preferred: .identity, blackBars: true)
        let editor = EditorViewModel()
        editor.openVideo(url: input)
        for _ in 0..<200 where !editor.hasContent { try await Task.sleep(nanoseconds: 20_000_000) }
        XCTAssertTrue(editor.hasContent)
        editor.seek(to: 1)
        editor.splitAtPlayhead()
        let id = editor.chunks[0].id
        let crop = VideoCrop(canvasWidth: 360, canvasHeight: 450,
                             x: 56.0 / 360, y: 50.0 / 450, width: 240.0 / 360, height: 400.0 / 450)
        let framing = ClipFraming(sourceCrop: crop)
        // Staging the crop reports its eventual export size without mutating the project.
        XCTAssertEqual(editor.canvasForClipCrop(framing, for: id).outputSize, CGSize(width: 240, height: 400))
        XCTAssertEqual(editor.resolvedVideoCrop.outputSize, CGSize(width: 360, height: 450))
        editor.setClipFraming(framing, for: id, resizeOutputToCrop: true)
        editor.selection = [id]
        XCTAssertEqual(editor.selectedClipSizeText, "240 × 400")
        XCTAssertEqual(editor.exportDimensions(for: .source), "240 × 400")
        XCTAssertNil(editor.chunks[1].framing, "A neighboring clip keeps its own source bounds")
        editor.undo()
        XCTAssertNil(editor.chunks[0].framing)
        XCTAssertEqual(editor.resolvedVideoCrop.outputSize, CGSize(width: 360, height: 450))
        editor.redo()
        let item = try XCTUnwrap(editor.player.currentItem)
        let composition = try XCTUnwrap(item.videoComposition)
        let output = folder.appendingPathComponent("cropped.mp4")
        try await VideoExporter.export(asset: item.asset, videoComposition: composition, audioMix: item.audioMix,
                                       outputURL: output, codec: .h264, averageVideoBitRate: 5_000_000,
                                       averageAudioBitRate: 128_000, frameRate: 24, progress: { _ in })
        let exported = try await AVAssetImageGenerator(asset: AVURLAsset(url: output))
            .image(at: CMTime(seconds: 0.5, preferredTimescale: 600)).image
        XCTAssertEqual(exported.width, 240)
        XCTAssertEqual(exported.height, 400)
        let sourceImage = try await AVAssetImageGenerator(asset: AVURLAsset(url: input)).image(at: .zero).image
        let thumbnail = try XCTUnwrap(ClipThumbnailRenderer.render(sourceImage,
            orientedSize: CGSize(width: 360, height: 450), canvas: editor.resolvedVideoCrop, framing: framing))
        XCTAssertEqual(Double(thumbnail.width) / Double(thumbnail.height), 0.6, accuracy: 0.0001)
        for y in [4, 80, 200, 395] {
            for x in [4, 60, 180, 235] {
                let expected = rgb(sourceImage, point: CGPoint(x: x + 56, y: y + 50))
                let actual = rgb(exported, point: CGPoint(x: x, y: y))
                let thumbPoint = CGPoint(x: Double(x) * Double(thumbnail.width) / 240,
                                         y: Double(y) * Double(thumbnail.height) / 400)
                let filmstrip = rgb(thumbnail, point: thumbPoint)
                XCTAssertGreaterThan(actual.max() ?? 0, 0.2, "The exported crop must have no baked black side bars")
                XCTAssertGreaterThan(filmstrip.max() ?? 0, 0.2, "The filmstrip must have no baked black side bars")
                XCTAssertLessThan(zip(expected, actual).map { abs($0 - $1) }.reduce(0, +) / 3, 0.035)
                XCTAssertLessThan(zip(expected, filmstrip).map { abs($0 - $1) }.reduce(0, +) / 3, 0.035)
            }
        }
        // Reapplying a crop from the previous app version must also resize an old canvas.
        editor.setVideoCrop(VideoCrop(canvasWidth: 360, canvasHeight: 450))
        editor.setClipFraming(framing, for: id, resizeOutputToCrop: true)
        XCTAssertEqual(editor.resolvedVideoCrop.outputSize, CGSize(width: 240, height: 400))
        editor.clearAll()
    }

    private func rgb(_ image: CGImage, point: CGPoint) -> [Double] {
        guard let pixel = image.cropping(to: CGRect(x: floor(point.x), y: floor(point.y), width: 1, height: 1)) else { return [0, 0, 0] }
        var bytes = [UInt8](repeating: 0, count: 4)
        let context = CGContext(data: &bytes, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.draw(pixel, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        return bytes.prefix(3).map { Double($0) / 255 }
    }

    private func makeVideo(at url: URL, preferred: CGAffineTransform, blackBars: Bool = false) async throws {
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 360, AVVideoHeightKey: 450
        ])
        input.transform = preferred
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: 360, kCVPixelBufferHeightKey as String: 450
        ])
        writer.add(input); writer.startWriting(); writer.startSession(atSourceTime: .zero)
        for frame in 0..<48 {
            while !input.isReadyForMoreMediaData { try await Task.sleep(nanoseconds: 1_000_000) }
            var buffer: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, adaptor.pixelBufferPool!, &buffer)
            let pixel = try XCTUnwrap(buffer)
            CVPixelBufferLockBaseAddress(pixel, [])
            let base = CVPixelBufferGetBaseAddress(pixel)!.assumingMemoryBound(to: UInt8.self)
            let row = CVPixelBufferGetBytesPerRow(pixel)
            for y in 0..<450 {
                for x in 0..<360 {
                    let offset = y * row + x * 4
                    base[offset] = UInt8(40 + y / 3)
                    base[offset + 1] = UInt8(40 + x / 2)
                    base[offset + 2] = UInt8(y < 100 ? 230 : 50)
                    if blackBars && (x < 56 || x >= 296 || y < 50) {
                        base[offset] = 0; base[offset + 1] = 0; base[offset + 2] = 0
                    }
                    base[offset + 3] = 255
                }
            }
            CVPixelBufferUnlockBaseAddress(pixel, [])
            XCTAssertTrue(adaptor.append(pixel, withPresentationTime: CMTime(value: Int64(frame), timescale: 24)))
        }
        input.markAsFinished(); await writer.finishWriting()
        XCTAssertEqual(writer.status, .completed)
    }
}
