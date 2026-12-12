import AVFoundation
import SwiftUI
import UniformTypeIdentifiers

final class ActionViewController: UIViewController {
    private let editor = EditorViewModel()
    private let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent(UUID().uuidString, isDirectory: true)

    override func viewDidLoad() {
        super.viewDidLoad()
        preferredContentSize = CGSize(width: 720, height: 860)
        isModalInPresentation = true
        overrideUserInterfaceStyle = .dark
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)

        // Each invocation edits its own copy, independent of the app's current draft.
        editor.mobileStorageRoot = directory
        let items = extensionContext?.inputItems as? [NSExtensionItem] ?? []
        let provider = items.flatMap { $0.attachments ?? [] }.first {
            $0.hasItemConformingToTypeIdentifier(UTType.movie.identifier)
        }
        let content = ActionEditor(provider: provider) { [weak self] in
            self?.finish()
        }
        let host = UIHostingController(rootView: content.environmentObject(editor).tint(Theme.accent))
        addChild(host)
        host.view.frame = view.bounds
        host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(host.view)
        host.didMove(toParent: self)
    }

    private func finish() {
        editor.clearAll()
        try? FileManager.default.removeItem(at: directory)
        extensionContext?.completeRequest(returningItems: nil)
    }
}

private struct ActionEditor: View {
    let provider: NSItemProvider?
    let close: () -> Void
    @EnvironmentObject private var editor: EditorViewModel
    @StateObject private var loader = PhotoImportLoader()
    @State private var opened = false
    @State private var failure: String?

    var body: some View {
        if opened {
            MobileEditorView(closeAction: close)
        } else {
            VStack(spacing: 16) {
                if let failure {
                    Text("Couldn’t open video").font(.headline)
                    Text(failure).multilineTextAlignment(.center)
                    Button("Close", action: close)
                } else {
                    if loader.fractionCompleted > 0 {
                        ProgressView(value: loader.fractionCompleted).frame(width: 220)
                    } else { ProgressView() }
                    Text("Opening video…").font(.headline)
                    Button("Cancel") { loader.cancel() }
                        .disabled(!loader.isLoading)
                }
            }
            .padding()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Theme.backgroundGradient.ignoresSafeArea())
            .task { await openVideo() }
        }
    }

    private func openVideo() async {
        guard let provider else {
            failure = "Share one video from Photos or Files."
            return
        }
        do {
            let movie = try await loader.load(provider)
            defer { MovieImportStorage.discard(movie.url) }
            try Task.checkCancellation()
            await editor.importMobileFiles([movie.url], consumingStagedFiles: true)
            if editor.hasContent { opened = true }
            else { failure = editor.statusMessage ?? "This video couldn’t be read." }
        } catch is CancellationError {
            close()
        } catch {
            failure = error.localizedDescription
        }
    }
}
