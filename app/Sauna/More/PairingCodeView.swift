import CoreImage.CIFilterBuiltins
import SaunaKit
import SwiftUI
import UIKit

/// One-time pairing code for a new device: QR of `qrPayload`, the code as text and a live countdown.
struct PairingCodeView: View {
    let code: PairingCode
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            VStack(spacing: 24) {
                Text("Mit dem neuen Gerät scannen")
                    .font(.headline)
                if let image = Self.qrImage(code.qrPayload) {
                    Image(uiImage: image)
                        .interpolation(.none)
                        .resizable()
                        .scaledToFit()
                        .frame(maxWidth: 260)
                        .padding(16)
                        .background(.white, in: .rect(cornerRadius: 20))
                        .accessibilityLabel("Kopplungs-QR-Code")
                }
                Text(code.code)
                    .font(.system(.largeTitle, design: .monospaced).weight(.semibold))
                    .textSelection(.enabled)
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    let remaining = Int(code.expiresAt.timeIntervalSince(context.date).rounded(.up))
                    Text(remaining > 0 ? "Gültig noch \(remaining / 60):" + String(format: "%02d", remaining % 60) : "Abgelaufen")
                        .monospacedDigit()
                        .foregroundStyle(remaining > 0 ? Color.secondary : Color.red)
                }
            }
            .padding(24)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(ModeTheme(nil).background)
            .navigationTitle("Gerät hinzufügen")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Fertig") { dismiss() }
                }
            }
        }
    }

    /// Crisp QR code via CoreImage (scaled by whole pixels, no smoothing).
    static func qrImage(_ payload: String) -> UIImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(payload.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage?.transformed(by: CGAffineTransform(scaleX: 10, y: 10)),
              let cgImage = CIContext().createCGImage(output, from: output.extent)
        else { return nil }
        return UIImage(cgImage: cgImage)
    }
}

#Preview {
    PairingCodeView(code: PreviewData.pairingCode)
}
