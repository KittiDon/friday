import SwiftUI
import FridayCore

struct CaptureSection: View {
    @ObservedObject var capture: ScreenCapture

    var body: some View {
        Card {
            SectionHeader(title: "Capture", trailing: capture.isCapturing ? "selecting…" : nil)
            buttons
            note
            if let result = capture.lastResult {
                Text(result)
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var buttons: some View {
        HStack(spacing: 6) {
            action("Area", "viewfinder") { capture.captureArea() }
            action("Window", "macwindow") { capture.captureWindow() }
            action("Copy text", "text.viewfinder") { capture.copyTextFromScreen() }
        }
    }

    private func action(_ title: String, _ symbol: String, run: @escaping () -> Void) -> some View {
        Button(action: run) {
            VStack(spacing: 3) {
                Image(systemName: symbol)
                    .font(.system(size: 13))
                Text(title)
                    .font(.system(size: 9))
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 7)
            .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 7))
        }
        .buttonStyle(.plain)
        .disabled(capture.isCapturing)
    }

    private var note: some View {
        Text("Text recognition runs on this Mac. Nothing is uploaded.")
            .font(.system(size: 10))
            .foregroundStyle(.tertiary)
            .fixedSize(horizontal: false, vertical: true)
    }
}
