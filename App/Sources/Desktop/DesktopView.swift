import SwiftUI
import SwiftData
import CoreImage
import CoreImage.CIFilterBuiltins
import FinanceCore

/// Settings → Open on Desktop (DESKTOP1). Off until Start; stops when this screen closes, the app
/// leaves the foreground, the iPhone locks, App Lock engages or after 10 minutes without use.
@MainActor
struct DesktopView: View {
    @ObservedObject var model: DesktopModel = .shared
    @Environment(\.modelContext) private var modelContext

    var body: some View {
        Form {
            switch model.phase {
            case .off: offSections
            case .starting:
                Section {
                    HStack(spacing: 12) {
                        ProgressView()
                        Text("Starting…")
                    }
                    .accessibilityIdentifier("desktop.starting")
                }
            case .running:
                if let running = model.running { runningSections(running) }
            }
        }
        .navigationTitle("Open on Desktop")
        .navigationBarTitleDisplayMode(.inline)
        .onDisappear { model.screenClosed() }
    }

    // MARK: Off

    @ViewBuilder private var offSections: some View {
        Section {
            Text("See your spending, budgets, accounts and net worth in a browser on your computer, and add "
                 + "transactions there. Your computer reads them straight from this iPhone over your Wi-Fi: "
                 + "nothing goes to the internet or any cloud.")
                .font(.subheadline)
            Button {
                model.start(container: modelContext.container)
            } label: {
                Label("Start", systemImage: "desktopcomputer")
                    .font(.headline)
                    .frame(maxWidth: .infinity, minHeight: 44)
            }
            .prominentButton()
            .disabled(model.appIsLocked)
            .accessibilityIdentifier("desktop.start")
            if let stop = model.lastStop {
                Label(stop.message, systemImage: stopSymbol(stop))
                    .font(.footnote)
                    .accessibilityIdentifier("desktop.lastStop")
            }
        } footer: {
            Text("Your computer must be on the same Wi-Fi. It stops when you leave this screen or the app, "
                 + "lock your iPhone, or after 10 minutes without use. One browser at a time; it can view your "
                 + "data and add transactions, but not change, delete or export anything.")
        }
    }

    private func stopSymbol(_ reason: DesktopLifecycle.StopReason) -> String {
        switch reason {
        case .tooManyAttempts, .failed, .wifiLost: return "exclamationmark.triangle"
        default: return "stop.circle"
        }
    }

    // MARK: Running

    @ViewBuilder private func runningSections(_ running: DesktopModel.Running) -> some View {
        Section {
            Text(running.address)
                .font(.title3.monospaced().weight(.semibold))
                .textSelection(.enabled)
                .accessibilityIdentifier("desktop.address")
            if let qr = DesktopQRCode.image(for: running.address) {
                Image(uiImage: qr)
                    .interpolation(.none)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: 180)
                    .frame(maxWidth: .infinity)
                    .accessibilityLabel("QR code of the address")
            }
        } header: {
            Text("1. On your computer, open")
        } footer: {
            Text("Type it in Safari, Chrome, Edge or Firefox on a computer on the same Wi-Fi.")
        }

        Section {
            LabeledContent("Starts with", value: running.fingerprintShort)
                .font(.body.monospaced())
                .accessibilityIdentifier("desktop.fingerprint")
            DisclosureGroup("Full fingerprint (SHA-256)") {
                Text(running.fingerprintFull)
                    .font(.caption.monospaced())
                    .textSelection(.enabled)
            }
        } header: {
            Text("2. Check the certificate")
        } footer: {
            Text("The browser warns that the connection isn't private, because this iPhone made its own certificate. "
                 + "Open the certificate's details: its SHA-256 fingerprint must start with the same characters. "
                 + "If it doesn't, don't continue. Then choose to visit the website anyway.")
        }

        if let client = running.client {
            Section {
                Label("Connected: \(client)", systemImage: "checkmark.circle")
                    .accessibilityIdentifier("desktop.connected")
                Button("Disconnect", role: .destructive) { model.disconnect() }
                    .accessibilityIdentifier("desktop.disconnect")
            } header: {
                Text("3. Paired")
            } footer: {
                Text("Disconnect signs the browser out at once.")
            }
        } else {
            Section {
                if let code = running.code {
                    TimelineView(.periodic(from: .now, by: 1)) { context in
                        let left = max(0, Int(code.expiresAt.timeIntervalSince(context.date).rounded(.up)))
                        VStack(alignment: .leading, spacing: 6) {
                            Text(DesktopAuth.grouped(code: code.digits))
                                .font(.largeTitle.monospacedDigit().weight(.bold))
                                .accessibilityLabel(code.digits.map(String.init).joined(separator: " "))
                                .accessibilityIdentifier("desktop.code")
                            Text(left > 0 ? "Works once, for \(left / 60):\(String(format: "%02d", left % 60))" : "Expired")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                    }
                } else {
                    Text("The code expired or was used.")
                        .foregroundStyle(.secondary)
                }
                Button("New Code") { model.newCode() }
                    .accessibilityIdentifier("desktop.newCode")
                if running.wrongAttempts > 0 {
                    Label("\(running.wrongAttempts) wrong \(running.wrongAttempts == 1 ? "code" : "codes") typed. "
                          + "After 5 it stops.", systemImage: "exclamationmark.triangle")
                        .font(.footnote)
                        .foregroundStyle(Theme.warning)
                }
            } header: {
                Text("3. Type this code in the browser")
            }
        }

        Section {
            Button(role: .destructive) {
                model.stop(.user)
            } label: {
                Label("Stop", systemImage: "stop.circle")
                    .frame(maxWidth: .infinity, minHeight: 44)
            }
            .accessibilityIdentifier("desktop.stop")
        } footer: {
            Text("Keep this screen open while you use it. It stops when you leave it, lock your iPhone, "
                 + "or after 10 minutes without use.")
        }
    }
}

/// The address as a QR code (CoreImage), for a computer or tablet with a camera.
enum DesktopQRCode {
    static func image(for text: String) -> UIImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage?.transformed(by: CGAffineTransform(scaleX: 8, y: 8)),
              let cg = CIContext().createCGImage(output, from: output.extent) else { return nil }
        return UIImage(cgImage: cg)
    }
}
