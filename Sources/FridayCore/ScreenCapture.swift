import Foundation
import AppKit
import Vision
import Combine

/// Screenshots and offline text recognition.
///
/// Capture goes through Apple's own `/usr/sbin/screencapture` rather than
/// ScreenCaptureKit. That is a deliberate choice for this machine: SCK is
/// GPU-assisted and unreliable on OpenCore-patched Intel graphics, while
/// `screencapture` is the same tool ⌘⇧4 uses — it gives the native selection
/// UI, honours the user's existing permission, and cannot be broken by a
/// graphics patch.
///
/// OCR runs through Vision entirely on-device. Nothing is uploaded.
@MainActor
public final class ScreenCapture: ObservableObject {
    @Published public private(set) var isCapturing = false
    @Published public private(set) var lastResult: String?
    @Published public private(set) var lastImage: URL?

    private let outputDirectory: URL

    public init() {
        outputDirectory = FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Friday/Captures", isDirectory: true)
        try? FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: true)
    }

    // MARK: Capture

    /// Select an area and save it, with the image also placed on the clipboard.
    public func captureArea() {
        run(arguments: ["-i", "-o"]) { [weak self] url in
            guard let self, let url else { return }
            self.lastImage = url
            self.copyImageToClipboard(url)
            self.lastResult = "Saved and copied — \(url.lastPathComponent)"
        }
    }

    /// Select a window and save it.
    public func captureWindow() {
        run(arguments: ["-i", "-w", "-o"]) { [weak self] url in
            guard let self, let url else { return }
            self.lastImage = url
            self.copyImageToClipboard(url)
            self.lastResult = "Saved and copied — \(url.lastPathComponent)"
        }
    }

    /// Select an area, read any text in it, and put that text on the clipboard.
    public func copyTextFromScreen() {
        run(arguments: ["-i", "-o"]) { [weak self] url in
            guard let self, let url else { return }
            Task { await self.recognise(url) }
        }
    }

    private func run(arguments: [String], completion: @escaping (URL?) -> Void) {
        guard !isCapturing else { return }
        isCapturing = true

        let destination = outputDirectory.appendingPathComponent("\(Self.timestamp()).png")

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        process.arguments = arguments + [destination.path]

        process.terminationHandler = { _ in
            Task { @MainActor [weak self] in
                self?.isCapturing = false
                // The file is absent when the user pressed Escape, which is a
                // cancellation rather than a failure.
                guard FileManager.default.fileExists(atPath: destination.path) else {
                    completion(nil)
                    return
                }
                completion(destination)
            }
        }

        do {
            try process.run()
        } catch {
            isCapturing = false
            lastResult = "Could not start screencapture: \(error.localizedDescription)"
            completion(nil)
        }
    }

    private static func timestamp() -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
        return "Capture \(formatter.string(from: Date()))"
    }

    private func copyImageToClipboard(_ url: URL) {
        guard let data = try? Data(contentsOf: url) else { return }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setData(data, forType: .png)
    }

    // MARK: OCR

    private func recognise(_ url: URL) async {
        guard let text = await Self.recogniseText(in: url) else {
            lastResult = "No text found in that area."
            return
        }

        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)

        let lines = text.split(separator: "\n").count
        lastResult = "Copied \(text.count) characters across \(lines) line\(lines == 1 ? "" : "s")."
        // The screenshot was only a means to the text.
        try? FileManager.default.removeItem(at: url)
    }

    /// Runs Vision's text recogniser over an image file, on-device.
    ///
    /// Explicitly nonisolated: as a static member of a `@MainActor` type it
    /// would otherwise inherit main-actor isolation, which deadlocks any
    /// caller that blocks the main thread waiting for it. It touches no
    /// actor state, so it has no business being isolated.
    public nonisolated static func recogniseText(in url: URL) async -> String? {
        guard let image = NSImage(contentsOf: url),
              let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil)
        else { return nil }

        return await withCheckedContinuation { continuation in
            let request = VNRecognizeTextRequest { request, _ in
                guard let observations = request.results as? [VNRecognizedTextObservation] else {
                    continuation.resume(returning: nil)
                    return
                }
                let lines = observations.compactMap { $0.topCandidates(1).first?.string }
                continuation.resume(returning: lines.isEmpty ? nil : lines.joined(separator: "\n"))
            }
            request.recognitionLevel = .accurate
            request.usesLanguageCorrection = true

            let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
            // Vision is CPU-bound here; keep it off the main thread.
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    try handler.perform([request])
                } catch {
                    continuation.resume(returning: nil)
                }
            }
        }
    }

    public func revealLastCapture() {
        guard let lastImage else { return }
        NSWorkspace.shared.activateFileViewerSelecting([lastImage])
    }
}
