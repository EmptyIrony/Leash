import SwiftUI
import UniformTypeIdentifiers
#if os(iOS)
import UIKit
#endif

extension View {
    /// Picks one or more files to attach in a composer.
    ///
    /// On iOS, presents `UIDocumentPickerViewController(forOpeningContentTypes: [.item], asCopy: true)` from an
    /// isolated sheet rather than SwiftUI's `.fileImporter` (`asCopy: false`), so re-signed apps receive copies inside
    /// their own container without needing an in-place security-scoped sandbox extension and never collide with
    /// sibling `.photosPicker` or `.sheet` modifiers. Temporary copies are deleted immediately after `onCompletion`
    /// finishes reading them into memory.
    ///
    /// On macOS, keeps SwiftUI's `.fileImporter` in place so local/mounted paths keep their original URLs.
    @ViewBuilder
    func attachmentFilePicker(
        isPresented: Binding<Bool>,
        onCompletion: @escaping (Result<[URL], Error>) -> Void
    ) -> some View {
        #if os(iOS)
        background {
            Color.clear
                .sheet(isPresented: isPresented) {
                    IOSDocumentPicker(isPresented: isPresented, onCompletion: onCompletion)
                        .ignoresSafeArea()
                }
        }
        #else
        fileImporter(
            isPresented: isPresented,
            allowedContentTypes: [.item],
            allowsMultipleSelection: true,
            onCompletion: onCompletion
        )
        #endif
    }
}

#if os(iOS)
private enum AttachmentPickerError: LocalizedError {
    case noFilesReturned

    var errorDescription: String? {
        String(localized: "Couldn't read the selected file.")
    }
}

private struct IOSDocumentPicker: UIViewControllerRepresentable {
    @Binding var isPresented: Bool
    var onCompletion: (Result<[URL], Error>) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(isPresented: $isPresented, onCompletion: onCompletion)
    }

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.item], asCopy: true)
        picker.allowsMultipleSelection = true
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ uiViewController: UIDocumentPickerViewController, context: Context) {
        context.coordinator.isPresented = $isPresented
        context.coordinator.onCompletion = onCompletion
    }

    @MainActor
    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        var isPresented: Binding<Bool>
        var onCompletion: (Result<[URL], Error>) -> Void
        private var finished = false

        init(isPresented: Binding<Bool>, onCompletion: @escaping (Result<[URL], Error>) -> Void) {
            self.isPresented = isPresented
            self.onCompletion = onCompletion
        }

        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            guard !finished else { return }
            finished = true
            isPresented.wrappedValue = false
            defer { PendingFile.removeTemporaryCopies(urls) }
            if urls.isEmpty {
                onCompletion(.failure(AttachmentPickerError.noFilesReturned))
            } else {
                onCompletion(.success(urls))
            }
        }

        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
            guard !finished else { return }
            finished = true
            isPresented.wrappedValue = false
        }
    }
}
#endif
