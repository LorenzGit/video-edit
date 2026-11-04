import SwiftUI
import AVFoundation
import AppKit

/// Stages edits locally so Apply creates one history entry and Cancel discards them.
struct ClipFramingEditor: View {
    @EnvironmentObject private var vm: EditorViewModel
    @Environment(\.dismiss) private var dismiss
    let clip: Chunk
    @State private var framing: ClipFraming
    @State private var mode = Mode.crop
    @State private var image: CGImage?
    @State private var loadError: String?
    @State private var preset = "Free"
    @State private var lockedRatio: Double?
    @State private var dragOrigin: ClipFraming?
    @State private var resizeOutputToCrop = true

    private enum Mode: String, CaseIterable { case crop = "Crop", resize = "Resize & position" }

    init(clip: Chunk) {
        self.clip = clip
        _framing = State(initialValue: clip.framing ?? ClipFraming())
    }

    private var source: EditorViewModel.Source? { vm.framingSource(for: clip.id) }
    private var canvas: VideoCrop {
        resizeOutputToCrop ? vm.canvasForClipCrop(framing, for: clip.id) : vm.resolvedVideoCrop
    }
    private var crop: VideoCrop {
        let size = source?.naturalSize ?? CGSize(width: 1920, height: 1080)
        let stored = framing.sourceCrop
        return VideoCrop(canvasWidth: size.width, canvasHeight: size.height,
                         x: stored?.x ?? 0, y: stored?.y ?? 0,
                         width: stored?.width ?? 1, height: stored?.height ?? 1).clamped
    }
    private var cropBinding: Binding<VideoCrop> {
        Binding(get: { crop }, set: { framing.sourceCrop = $0.clamped })
    }
    private var fittedSize: CGSize {
        let size = crop.rect.size
        let scale = min(canvas.canvasWidth / size.width, canvas.canvasHeight / size.height)
        return CGSize(width: size.width * scale, height: size.height * scale)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Crop & resize clip").font(.system(size: 19, weight: .semibold))
                    Text(source?.url.lastPathComponent ?? "Selected clip")
                        .font(.system(size: 12)).foregroundStyle(Theme.textSecondary).lineLimit(1)
                }
                Spacer()
                Text("Only this clip").font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Theme.accent).padding(.top, 4)
            }.padding(20)
            Divider()
            HStack(spacing: 0) {
                VStack(spacing: 12) {
                    Picker("Editing mode", selection: $mode) {
                        ForEach(Mode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }.pickerStyle(.segmented).labelsHidden().frame(width: 300)
                    preview
                    Text(mode == .crop
                         ? "Drag a corner to crop. Drag inside the frame to move it."
                         : "Drag the clip to position it in the output canvas.")
                        .font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
                        .multilineTextAlignment(.center)
                }.padding(20).frame(maxWidth: .infinity, maxHeight: .infinity)
                Divider()
                ScrollView {
                    VStack(alignment: .leading, spacing: 20) {
                        VStack(alignment: .leading, spacing: 6) {
                            Toggle("Use crop size for output", isOn: $resizeOutputToCrop)
                                .font(.system(size: 12)).accessibilityIdentifier("cropResizesOutput")
                            Text("Output canvas").font(.system(size: 12, weight: .semibold))
                            Text("\(Int(canvas.outputSize.width)) × \(Int(canvas.outputSize.height))")
                                .font(.system(size: 12, design: .monospaced))
                                .accessibilityIdentifier("clipOutputDimensions")
                            Text(resizeOutputToCrop
                                 ? "The crop sets the export frame size. Other clips fit this shared frame."
                                 : "The export frame keeps its current size. This crop fits inside it.")
                                .font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
                        }
                        Divider()
                        if mode == .crop { cropControls } else { resizeControls }
                    }.padding(20)
                }.frame(width: 262)
            }
            Divider()
            HStack {
                Button("Reset clip") {
                    framing = ClipFraming(); preset = "Free"; lockedRatio = nil
                }.buttonStyle(GhostButtonStyle()).accessibilityIdentifier("resetClipFraming")
                Spacer()
                Button("Cancel") { dismiss() }.buttonStyle(GhostButtonStyle()).keyboardShortcut(.cancelAction)
                Button("Apply") {
                    vm.setClipFraming(framing, for: clip.id, resizeOutputToCrop: resizeOutputToCrop)
                    dismiss()
                }.buttonStyle(PrimaryButtonStyle()).keyboardShortcut(.defaultAction)
                    .disabled(image == nil || source == nil)
            }.padding(16)
        }
        .frame(width: 840, height: 580)
        .background(Theme.bg).foregroundStyle(Theme.textPrimary)
        .preferredColorScheme(.dark).tint(Theme.accent)
        .task {
            guard let source else { loadError = "This clip is no longer available."; return }
            let generator = AVAssetImageGenerator(asset: source.asset)
            generator.maximumSize = .zero
            generator.appliesPreferredTrackTransform = false
            generator.requestedTimeToleranceBefore = .zero
            generator.requestedTimeToleranceAfter = .zero
            do {
                let result = try await generator.image(at: CMTime(seconds: vm.framingPreviewTime(for: clip.id), preferredTimescale: 600))
                if !Task.isCancelled { image = result.image }
            } catch { loadError = "Couldn't load this clip's preview. Close this panel and try again." }
        }
    }

    private var preview: some View {
        GeometryReader { geometry in
            let size = mode == .crop ? crop.canvasSize : canvas.outputSize
            let scale = min(max(1, geometry.size.width - 32) / size.width,
                            max(1, geometry.size.height - 32) / size.height)
            let display = CGSize(width: size.width * scale, height: size.height * scale)
            ZStack {
                Color.black
                if let image, let source {
                    let framingPreview = mode == .crop ? ClipFraming() : framing
                    let cropPreview = mode == .crop ? crop.fullCanvas : canvas
                    ClipFrameImage(image: image, encodedSize: source.encodedSize,
                                   transform: VideoGeometry.transform(encodedSize: source.encodedSize,
                                       preferred: source.preferredTransform, crop: cropPreview,
                                       framing: framingPreview, outputSize: cropPreview.outputSize),
                                   encodedCrop: VideoGeometry.encodedCrop(encodedSize: source.encodedSize,
                                       preferred: source.preferredTransform, framing: framingPreview),
                                   outputSize: cropPreview.outputSize)
                        .frame(width: display.width, height: display.height)
                    if mode == .crop {
                        ClipCropOverlay(crop: cropBinding, lockedRatio: lockedRatio)
                            .frame(width: display.width, height: display.height)
                    } else {
                        Rectangle().stroke(Theme.strokeHi, lineWidth: 1)
                            .frame(width: display.width, height: display.height)
                        Color.clear.contentShape(Rectangle())
                            .frame(width: display.width, height: display.height)
                            .gesture(DragGesture().onChanged { value in
                                if dragOrigin == nil { dragOrigin = framing }
                                guard var next = dragOrigin else { return }
                                next.offsetX += value.translation.width / (display.width / canvas.width)
                                next.offsetY += value.translation.height / (display.height / canvas.height)
                                framing = next.clamped
                            }.onEnded { _ in dragOrigin = nil })
                            .accessibilityLabel("Move clip in canvas")
                    }
                } else if let loadError {
                    Text(loadError).font(.callout).multilineTextAlignment(.center).padding(30)
                } else { ProgressView().controlSize(.small) }
            }.clipShape(RoundedRectangle(cornerRadius: 10))
        }
    }

    private var cropControls: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Source crop").font(.system(size: 14, weight: .semibold))
            Picker("Aspect ratio", selection: $preset) {
                ForEach(["Free", "Original", "1:1", "4:5", "9:16", "16:9"], id: \.self) { Text($0).tag($0) }
            }.onChange(of: preset) { _, name in
                switch name {
                case "Original": lockedRatio = crop.canvasWidth / crop.canvasHeight
                case "1:1": lockedRatio = 1
                case "4:5": lockedRatio = 4.0 / 5
                case "9:16": lockedRatio = 9.0 / 16
                case "16:9": lockedRatio = 16.0 / 9
                default: lockedRatio = nil
                }
                if let lockedRatio { framing.sourceCrop = crop.aspect(lockedRatio) }
            }
            Text("\(Int(crop.outputSize.width)) × \(Int(crop.outputSize.height)) px")
                .font(.system(size: 16, weight: .medium, design: .monospaced))
                .accessibilityIdentifier("clipCropDimensions")
            pixelField("Left", value: Binding(get: { crop.rect.minX }, set: {
                var next = crop; next.x = $0 / next.canvasWidth; framing.sourceCrop = next.clamped
            }))
            pixelField("Top", value: Binding(get: { crop.rect.minY }, set: {
                var next = crop; next.y = $0 / next.canvasHeight; framing.sourceCrop = next.clamped
            }))
            pixelField("Width", value: Binding(get: { crop.rect.width }, set: {
                resizeCrop(to: $0, isWidth: true)
            }))
            pixelField("Height", value: Binding(get: { crop.rect.height }, set: {
                resizeCrop(to: $0, isWidth: false)
            }))
            Button("Restore full source") { framing.sourceCrop = nil; preset = "Free"; lockedRatio = nil }
                .buttonStyle(GhostButtonStyle())
            Text("Switch to Resize & position to preview the result in your video.")
                .font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
        }
    }

    private var resizeControls: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Clip size").font(.system(size: 14, weight: .semibold))
            HStack(spacing: 8) {
                Button("Fit") { fitClip(fill: false) }
                Button("Fill") { fitClip(fill: true) }
                Spacer()
                Button("Center") { centerClip() }
            }.buttonStyle(GhostButtonStyle())
            pixelField("Width", value: Binding(get: { fittedSize.width * framing.zoom }, set: {
                framing.zoom = min(12, max(0.1, $0 / fittedSize.width))
            }))
            pixelField("Height", value: Binding(get: { fittedSize.height * framing.zoom }, set: {
                framing.zoom = min(12, max(0.1, $0 / fittedSize.height))
            }))
            Text("Aspect ratio stays locked. Size is measured before rotation.")
                .font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
            HStack {
                Text("Scale"); Spacer(); Text("\(Int((framing.zoom * 100).rounded()))%").monospacedDigit()
            }.font(.system(size: 12))
            Slider(value: $framing.zoom, in: 0.1...12).accessibilityLabel("Clip scale")
            Divider()
            Text("Position & rotation").font(.system(size: 14, weight: .semibold))
            pixelField("X offset", value: Binding(get: { framing.offsetX * canvas.canvasWidth }, set: {
                framing.offsetX = min(2, max(-2, $0 / canvas.canvasWidth))
            }))
            pixelField("Y offset", value: Binding(get: { framing.offsetY * canvas.canvasHeight }, set: {
                framing.offsetY = min(2, max(-2, $0 / canvas.canvasHeight))
            }))
            HStack {
                Text("Rotation"); Spacer(); Text("\(Int(framing.rotation.rounded()))°").monospacedDigit()
                Button { framing.rotation = (framing.rotation + 90).remainder(dividingBy: 360) } label: {
                    Image(systemName: "rotate.right")
                }.buttonStyle(IconButtonStyle()).accessibilityLabel("Rotate clip 90 degrees")
            }.font(.system(size: 12))
            Slider(value: $framing.rotation, in: -180...180).accessibilityLabel("Clip rotation")
        }
    }

    private func pixelField(_ label: String, value: Binding<Double>) -> some View {
        HStack {
            Text(label).font(.system(size: 12))
            Spacer()
            TextField(label, value: value, format: .number.precision(.fractionLength(0)))
                .textFieldStyle(.roundedBorder).multilineTextAlignment(.trailing)
                .font(.system(size: 12, design: .monospaced)).frame(width: 80)
                .accessibilityLabel("\(mode == .crop ? "Crop" : "Clip") \(label.lowercased())")
            Text("px").font(.system(size: 11)).foregroundStyle(Theme.textSecondary)
        }
    }

    private func centerClip() {
        framing.offsetX = (canvas.rect.midX - canvas.canvasWidth / 2) / canvas.canvasWidth
        framing.offsetY = (canvas.rect.midY - canvas.canvasHeight / 2) / canvas.canvasHeight
    }

    private func resizeCrop(to pixels: Double, isWidth: Bool) {
        guard pixels.isFinite else { return }
        var next = crop
        if let lockedRatio {
            let ratio = lockedRatio * next.canvasHeight / next.canvasWidth
            let requestedWidth = isWidth ? pixels / next.canvasWidth : pixels / next.canvasHeight * ratio
            next.width = min(1, ratio, max(0.1, 0.1 * ratio, requestedWidth))
            next.height = next.width / ratio
        } else if isWidth { next.width = min(1 - next.x, max(0.1, pixels / next.canvasWidth)) }
        else { next.height = min(1 - next.y, max(0.1, pixels / next.canvasHeight)) }
        framing.sourceCrop = next.clamped
    }

    private func fitClip(fill: Bool) {
        let radians = framing.rotation * .pi / 180
        let size = fittedSize
        let width = abs(cos(radians)) * size.width + abs(sin(radians)) * size.height
        let height = abs(sin(radians)) * size.width + abs(cos(radians)) * size.height
        if fill {
            let w = abs(cos(radians)) * canvas.rect.width + abs(sin(radians)) * canvas.rect.height
            let h = abs(sin(radians)) * canvas.rect.width + abs(cos(radians)) * canvas.rect.height
            framing.zoom = max(w / size.width, h / size.height)
        } else { framing.zoom = min(canvas.rect.width / width, canvas.rect.height / height) }
        centerClip()
        framing = framing.clamped
    }
}

private struct ClipCropOverlay: View {
    @Binding var crop: VideoCrop
    let lockedRatio: Double?
    @State private var origin: VideoCrop?

    var body: some View {
        GeometryReader { geometry in
            let size = geometry.size
            let rect = CGRect(x: crop.x * size.width, y: crop.y * size.height,
                              width: crop.width * size.width, height: crop.height * size.height)
            ZStack {
                Path { path in
                    path.addRect(CGRect(origin: .zero, size: size)); path.addRect(rect)
                }.fill(.black.opacity(0.6), style: FillStyle(eoFill: true)).allowsHitTesting(false)
                Rectangle().fill(.clear).contentShape(Rectangle())
                    .overlay(Rectangle().stroke(.white, lineWidth: 1))
                    .overlay {
                        Path { path in
                            for fraction in [1.0 / 3, 2.0 / 3] {
                                path.move(to: CGPoint(x: rect.width * fraction, y: 0))
                                path.addLine(to: CGPoint(x: rect.width * fraction, y: rect.height))
                                path.move(to: CGPoint(x: 0, y: rect.height * fraction))
                                path.addLine(to: CGPoint(x: rect.width, y: rect.height * fraction))
                            }
                        }.stroke(.white.opacity(0.3), lineWidth: 0.5).allowsHitTesting(false)
                    }
                    .frame(width: rect.width, height: rect.height).position(x: rect.midX, y: rect.midY)
                    .gesture(DragGesture().onChanged { value in
                        if origin == nil { origin = crop }
                        guard var next = origin else { return }
                        next.x += value.translation.width / size.width
                        next.y += value.translation.height / size.height
                        crop = next.clamped
                    }.onEnded { _ in origin = nil })
                    .accessibilityLabel("Move crop frame")
                ForEach(0..<4) { corner in
                    let right = corner == 1 || corner == 2
                    let bottom = corner >= 2
                    RoundedRectangle(cornerRadius: 2).fill(.white).frame(width: 10, height: 10)
                        .frame(width: 24, height: 24).contentShape(Rectangle())
                        .position(x: right ? rect.maxX : rect.minX, y: bottom ? rect.maxY : rect.minY)
                        .gesture(DragGesture(coordinateSpace: .named("clipCropCanvas")).onChanged { value in
                            if origin == nil { origin = crop }
                            guard let original = origin else { return }
                            let anchorX = right ? original.x : original.x + original.width
                            let anchorY = bottom ? original.y : original.y + original.height
                            let limitW = right ? 1 - anchorX : anchorX
                            let limitH = bottom ? 1 - anchorY : anchorY
                            let pointX = value.location.x / size.width
                            let pointY = value.location.y / size.height
                            var width = min(limitW, max(0.1, right ? pointX - anchorX : anchorX - pointX))
                            var height = min(limitH, max(0.1, bottom ? pointY - anchorY : anchorY - pointY))
                            if let lockedRatio {
                                let ratio = lockedRatio * crop.canvasHeight / crop.canvasWidth
                                width = min(limitW, limitH * ratio, max(0.1, 0.1 * ratio, min(width, height * ratio)))
                                height = width / ratio
                            }
                            var next = original
                            next.width = width; next.height = height
                            next.x = right ? anchorX : anchorX - width
                            next.y = bottom ? anchorY : anchorY - height
                            crop = next.clamped
                        }.onEnded { _ in origin = nil })
                        .accessibilityLabel("Crop corner \(corner + 1)")
                        .accessibilityIdentifier("clipCropCorner-\(corner)")
                }
            }.coordinateSpace(name: "clipCropCanvas")
        }
    }
}

/// Displays an encoded source frame using the same matrix and source mask as export.
private struct ClipFrameImage: NSViewRepresentable {
    let image: CGImage
    let encodedSize: CGSize
    let transform: CGAffineTransform
    let encodedCrop: CGRect
    let outputSize: CGSize

    func makeNSView(context: Context) -> Container { Container() }
    func updateNSView(_ view: Container, context: Context) {
        view.imageLayer.contents = image
        view.encodedSize = encodedSize; view.matrix = transform
        view.sourceCrop = encodedCrop; view.outputSize = outputSize
        view.needsLayout = true
    }

    final class Container: NSView {
        let imageLayer = CALayer()
        var encodedSize = CGSize(width: 1, height: 1)
        var outputSize = CGSize(width: 1, height: 1)
        var matrix = CGAffineTransform.identity
        var sourceCrop = CGRect.zero
        override var isFlipped: Bool { true }
        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            layer = CALayer()
            layer?.isGeometryFlipped = true
            layer?.masksToBounds = true
            layer?.addSublayer(imageLayer)
        }
        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
        override func layout() {
            super.layout()
            let scale = min(bounds.width / max(1, outputSize.width), bounds.height / max(1, outputSize.height))
            let transform = matrix.concatenating(CGAffineTransform(scaleX: scale, y: scale))
            CATransaction.begin(); CATransaction.setDisableActions(true)
            imageLayer.bounds = CGRect(origin: .zero, size: encodedSize)
            imageLayer.position = CGPoint(x: encodedSize.width / 2, y: encodedSize.height / 2).applying(transform)
            imageLayer.setAffineTransform(CGAffineTransform(a: transform.a, b: transform.b,
                                                          c: transform.c, d: transform.d, tx: 0, ty: 0))
            let mask = CAShapeLayer(); mask.path = CGPath(rect: sourceCrop, transform: nil)
            imageLayer.mask = mask
            CATransaction.commit()
        }
    }
}
