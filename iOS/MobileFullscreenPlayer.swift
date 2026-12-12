import AVKit
import SwiftUI

/// Present AVKit itself so iOS owns the fullscreen controls, gestures and dismissal.
struct MobileFullscreenPlayer: UIViewControllerRepresentable {
    let editor: EditorViewModel
    @Binding var isPresented: Bool
    @Environment(\.scenePhase) private var scenePhase

    func makeCoordinator() -> Coordinator {
        Coordinator(editor: editor, isPresented: $isPresented)
    }

    func makeUIViewController(context: Context) -> UIViewController {
        UIViewController()
    }

    func updateUIViewController(_ presenter: UIViewController, context: Context) {
        guard isPresented else { return }
        let coordinator = context.coordinator
        if coordinator.player == nil {
            // A share extension can be visible without reporting an active SwiftUI scene.
            // Defer playback changes until the current view update finishes.
            DispatchQueue.main.async { coordinator.present(from: presenter) }
        } else if scenePhase == .background {
            coordinator.player?.pause()
        }
    }

    @MainActor
    final class Coordinator: NSObject, @preconcurrency AVPlayerViewControllerDelegate {
        let editor: EditorViewModel
        @Binding var isPresented: Bool
        private(set) var player: AVPlayer?
        private var framingObserver: Any?
        private var gravityObserver: NSKeyValueObservation?

        init(editor: EditorViewModel, isPresented: Binding<Bool>) {
            self.editor = editor
            _isPresented = isPresented
        }

        func present(from presenter: UIViewController) {
            guard isPresented, player == nil else { return }
            guard presenter.view.window != nil, let preview = editor.makeMobileFullscreenItem() else {
                isPresented = false
                editor.statusMessage = "Couldn’t open the fullscreen preview."
                return
            }
            let wasPlaying = editor.isPlaying
            if wasPlaying { editor.togglePlay() }
            let player = AVPlayer(playerItem: preview.item)
            self.player = player
            let time = CMTime(seconds: editor.currentTime, preferredTimescale: 600)
            player.seek(to: time, toleranceBefore: .zero, toleranceAfter: .zero)

            let controller = AVPlayerViewController()
            controller.delegate = self
            controller.player = player
            controller.modalPresentationStyle = .fullScreen
            controller.allowsPictureInPicturePlayback = false
            if preview.needsFraming {
                addFraming(to: controller, player: player)
            }
            presenter.present(controller, animated: true) {
                if wasPlaying { player.play() }
            }
        }

        // As in the editor, apply crop and per-clip transforms at display time.
        // AVKit keeps all controls and gestures above this noninteractive view.
        private func addFraming(to controller: AVPlayerViewController, player: AVPlayer) {
            controller.loadViewIfNeeded()
            guard let overlay = controller.contentOverlayView else { return }
            // AirPlay and Live Text would see the uncropped source.
            player.allowsExternalPlayback = false
            controller.allowsVideoFrameAnalysis = false
            overlay.backgroundColor = .black
            let frame = MobilePlayerView.Container(frame: overlay.bounds)
            frame.isUserInteractionEnabled = false
            frame.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            frame.playerLayer.player = player
            frame.geometry = editor.mobilePreviewGeometry
            overlay.addSubview(frame)
            gravityObserver = controller.observe(\.videoGravity, options: .new) { [weak frame] _, change in
                MainActor.assumeIsolated {
                    frame?.fillsScreen = change.newValue == .resizeAspectFill
                    frame?.setNeedsLayout()
                }
            }
            let interval = CMTime(value: 1, timescale: 60)
            framingObserver = player.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak editor, weak frame] time in
                MainActor.assumeIsolated {
                    guard let frame, let geometry = editor?.mobileGeometry(at: time.seconds),
                          geometry != frame.geometry else { return }
                    frame.geometry = geometry
                    frame.setNeedsLayout()
                }
            }
        }

        func playerViewController(_ playerViewController: AVPlayerViewController,
                                  willEndFullScreenPresentationWithAnimationCoordinator transition: UIViewControllerTransitionCoordinator) {
            guard let player else { return }
            let resume = player.rate > 0
            transition.animate(alongsideTransition: nil) { [weak self] context in
                guard let self, !context.isCancelled else { return }
                player.pause()
                if let observer = self.framingObserver { player.removeTimeObserver(observer) }
                self.framingObserver = nil
                self.gravityObserver = nil
                self.player = nil
                self.isPresented = false
                let time = player.currentTime().seconds
                guard time.isFinite else { return }
                self.editor.seek(to: time)
                if resume, time < self.editor.totalDuration - 0.05 { self.editor.togglePlay() }
            }
        }
    }
}
