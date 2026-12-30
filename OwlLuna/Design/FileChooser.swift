import SwiftUI
import UniformTypeIdentifiers

extension View {
    /// Chooses one file, as `fileImporter` does. Use this instead of it: see `FileChooser`.
    func fileChooser(isPresented: Binding<Bool>, allowedContentTypes: [UTType], onCompletion: @escaping (Result<URL, any Error>) -> Void) -> some View {
        fileChooser(isPresented: isPresented, allowedContentTypes: allowedContentTypes, allowsMultipleSelection: false) { result in
            switch result {
            case .success(let files): if let file = files.first { onCompletion(.success(file)) }
            case .failure(let error): onCompletion(.failure(error))
            }
        }
    }

    func fileChooser(isPresented: Binding<Bool>, allowedContentTypes: [UTType], allowsMultipleSelection: Bool,
                     onCompletion: @escaping (Result<[URL], any Error>) -> Void) -> some View {
        modifier(FileChooser(isPresented: isPresented, types: allowedContentTypes, several: allowsMultipleSelection, identity: .current, onCompletion: onCompletion))
    }
}

/// The system's file chooser. It is SwiftUI's own, except in an app whose signature has another ID than the app: there
/// iPadOS lets nothing through that was chosen to be opened in place. That app says who it is by the ID in its signature
/// and asks for copies, which iPadOS puts in the app's own folder.
struct FileChooser: ViewModifier {
    @Binding var isPresented: Bool
    let types: [UTType]
    let several: Bool
    /// The same for as long as the app runs.
    let identity: SignedIdentity?
    let onCompletion: (Result<[URL], any Error>) -> Void

    @State private var choice = FileChoice()

    func body(content: Content) -> some View {
        if let identity {
            // On a view of its own: two sheets on one view don't both open.
            content.background {
                Color.clear.sheet(isPresented: $isPresented) { choice.closed() } content: {
                    CopyChooser(types: types, several: several, identity: identity, choice: choice) {
                        choice.begin(close: { isPresented = false }) { onCompletion(.success($0)) }
                    }
                    .ignoresSafeArea()
                    .presentationCornerRadius(Radius.sheet)
                }
            }
        } else {
            content.fileImporter(isPresented: $isPresented, allowedContentTypes: types, allowsMultipleSelection: several, onCompletion: onCompletion)
        }
    }
}

/// What was chosen, handed over once the chooser is out of the way, so that what comes next can show itself. Either can happen first.
@MainActor
final class FileChoice: NSObject, UIDocumentPickerDelegate {
    private var close: (() -> Void)?
    private var deliver: (([URL]) -> Void)?
    private var files: [URL]?
    private var isClosed = false
    /// Which opening of the chooser this is.
    private var round = 0
    /// How long the chooser has to close itself, as it does after a file or Cancel.
    var patience: Duration = .seconds(1)

    func begin(close: @escaping () -> Void, deliver: @escaping ([URL]) -> Void) {
        self.close = close
        self.deliver = deliver
        files = nil
        isClosed = false
        round += 1
    }

    func closed() {
        isClosed = true
        handOver()
    }

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        files = urls.map(Self.keep)
        handOver()
        seeOut(controller)
    }

    func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
        seeOut(controller)
    }

    /// The chooser closes itself, and the sheet with it. Asking for that as well could close what is under the sheet, Settings
    /// or the open notebook, so it is asked only of a chooser that is still there after a while.
    private func seeOut(_ chooser: UIViewController) {
        let round = round
        Task {
            try? await Task.sleep(for: patience)
            guard round == self.round, !isClosed else { return }
            var sheet = chooser
            while let parent = sheet.parent { sheet = parent }
            if sheet.presentingViewController == nil { closed() } else if !sheet.isBeingDismissed { close?() }
        }
    }

    private func handOver() {
        guard isClosed, let files, let deliver else { return }
        self.files = nil
        self.deliver = nil
        if !files.isEmpty { deliver(files) }
    }

    /// Moves a copy to a folder of its own, which goes with `ExportFolder.discardChosen` once the file is in, or else at the next launch.
    static func keep(_ file: URL) -> URL {
        guard let folder = try? ExportFolder.make(.chosen) else { return file }
        let kept = folder.appending(path: file.lastPathComponent)
        do {
            try FileManager.default.moveItem(at: file, to: kept)
            return kept
        } catch {
            try? FileManager.default.removeItem(at: folder)
            return file
        }
    }
}

private struct CopyChooser: UIViewControllerRepresentable {
    let types: [UTType]
    let several: Bool
    let identity: SignedIdentity
    let choice: FileChoice
    let begin: () -> Void

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        begin()
        return Self.make(types: types, several: several, identity: identity, delegate: choice)
    }

    static func make(types: [UTType], several: Bool, identity: SignedIdentity, delegate: any UIDocumentPickerDelegate) -> UIDocumentPickerViewController {
        ChooserIdentity.use(identity)
        let chooser = UIDocumentPickerViewController(forOpeningContentTypes: types, asCopy: true)
        chooser.allowsMultipleSelection = several
        chooser.delegate = delegate
        return chooser
    }

    func updateUIViewController(_ chooser: UIDocumentPickerViewController, context: Context) {}
}
