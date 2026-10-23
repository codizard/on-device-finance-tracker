import SwiftUI
import SwiftData
import PhotosUI
import UIKit
import FinanceCore

/// The killer flow: Capture → Confirm → Done. Always shown by `TransactionEntryView` inside its own
/// sheet (its receipt row, or `startsWithScan` for the Dashboard's "Scan Receipt"), which owns the
/// form filling.
///
/// 1. Capture: camera (opened automatically when available) or a Photos library pick.
/// 2. "Reading receipt…": on-device OCR (`OCRService`) → `ReceiptParser` guess → merchant history
///    (`MerchantSuggester.lastChoice`) for the account and `CategorySuggester` (history, else a
///    keyword guess) for the category; the image is saved via `ReceiptStore` with the OCR text.
/// 3. Hands back an `EntryPrefill` (with `receipt` set) through `onCaptured` and calls `onClose`; the form
///    applies it (`ReceiptAutofill`). If OCR found nothing the prefill carries just the receipt.
///
/// File ownership: once the prefill is handed to `onCaptured`, the receiver owns the saved image and
/// deletes it if the transaction is not saved.
/// Shown INSIDE the entry form's sheet (one window, user feedback): `onClose` returns to the form (the
/// entry view also blocks a swipe-down while it shows, so a photo being read can't be orphaned).
/// Owns its NavigationStack.
@MainActor
struct ReceiptCaptureView: View {
    private enum Phase {
        case choose
        case reading(UIImage)
        case failed(String)
    }

    @ScaledMetric(relativeTo: .largeTitle) private var heroIconSize: CGFloat = 64

    @Query private var transactions: [TransactionRecord]
    @Query private var accounts: [AccountRecord]
    @Query private var categories: [CategoryRecord]

    private let onCaptured: (EntryPrefill) -> Void
    private let onClose: () -> Void

    @State private var phase: Phase = .choose
    @State private var isShowingCamera = false
    @State private var didAutoOpenCamera = false
    @State private var photoItem: PhotosPickerItem?

    init(onCaptured: @escaping (EntryPrefill) -> Void, onClose: @escaping () -> Void) {
        self.onCaptured = onCaptured
        self.onClose = onClose
    }

    private func close() { onClose() }

    private var isReading: Bool {
        if case .reading = phase { return true }
        return false
    }

    var body: some View {
        NavigationStack {
            captureContent
                .navigationTitle("Scan Receipt")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") { close() }
                            .disabled(isReading)
                    }
                }
        }
        .fullScreenCover(isPresented: $isShowingCamera) {
            CameraPicker(
                onImage: { image in
                    isShowingCamera = false
                    process(image)
                },
                onCancel: { isShowingCamera = false }
            )
            .ignoresSafeArea()
        }
        .onChange(of: photoItem) { _, item in
            guard let item else { return }
            photoItem = nil
            loadPhoto(item)
        }
        .task {
            // Fast path: straight to the camera. Delay until the sheet has finished presenting.
            // Real camera only: with a test fixture the UI test taps "Take Photo" itself.
            guard !didAutoOpenCamera, CameraPicker.isCameraAvailable, !LaunchOptions.hasReceiptFixture else { return }
            didAutoOpenCamera = true
            try? await Task.sleep(nanoseconds: 450_000_000)
            if case .choose = phase { takePhoto() }
        }
    }

    // MARK: Content

    @ViewBuilder
    private var captureContent: some View {
        switch phase {
        case .reading(let image):
            VStack(spacing: 20) {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                    .overlay(Color.black.opacity(0.15).clipShape(RoundedRectangle(cornerRadius: 12)))
                    .frame(maxHeight: 420)
                    .accessibilityLabel("Receipt photo")
                ProgressView("Reading receipt…")
                    .controlSize(.large)
            }
            .padding()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .failed(let message):
            VStack(spacing: 16) {
                Spacer()
                ContentUnavailableView(
                    "Couldn't Use This Photo",
                    systemImage: "exclamationmark.triangle",
                    description: Text(message)
                )
                Button("Try Again") { phase = .choose }
                    .prominentButton()
                Spacer()
            }
            .padding()
        case .choose:
            chooser
        }
    }

    private var chooser: some View {
        VStack(spacing: 16) {
            Spacer()
            Image(systemName: "doc.viewfinder")
                .font(.system(size: heroIconSize))
                .foregroundStyle(.tint)
                .accessibilityHidden(true)
            Text("Scan a Receipt")
                .font(.title2.bold())
            Text("The amount, merchant and date are read on this iPhone. Nothing is uploaded.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Spacer()
            if canTakePhoto {
                Button {
                    takePhoto()
                } label: {
                    Label("Take Photo", systemImage: "camera")
                        .frame(maxWidth: .infinity)
                }
                .prominentButton()
                .controlSize(.large)
            }
            PhotosPicker(selection: $photoItem, matching: .images) {
                Label("Choose from Library", systemImage: "photo.on.rectangle")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .controlSize(.large)
        }
        .padding()
    }

    // MARK: Flow

    /// A camera, or (DEBUG test runs) a fixture photo standing in for one.
    private var canTakePhoto: Bool {
        CameraPicker.isCameraAvailable || LaunchOptions.hasReceiptFixture
    }

    private func takePhoto() {
        if let fixture = LaunchOptions.nextReceiptImage() {
            process(fixture)
        } else {
            isShowingCamera = true
        }
    }

    private func loadPhoto(_ item: PhotosPickerItem) {
        Task {
            do {
                if let data = try await item.loadTransferable(type: Data.self), let image = UIImage(data: data) {
                    process(image)
                } else {
                    phase = .failed("That photo couldn't be loaded.")
                }
            } catch {
                phase = .failed("That photo couldn't be loaded: \(error.localizedDescription)")
            }
        }
    }

    private func process(_ image: UIImage) {
        phase = .reading(image)
        Task { await read(image) }
    }

    private func read(_ image: UIImage) async {
        // OCR failure is not fatal: the entry still opens with just the receipt.
        let lines = (try? await OCRService.recognizeText(in: image)) ?? []

        var attachment: ReceiptAttachment
        do {
            attachment = try await Task.detached(priority: .userInitiated) {
                try ReceiptStore.save(image)
            }.value
        } catch {
            phase = .failed("The receipt image couldn't be saved: \(error.localizedDescription)")
            return
        }
        attachment.ocrText = lines.isEmpty ? nil : lines.joined(separator: "\n")

        onCaptured(makePrefill(lines: lines, receipt: attachment))
        close()
    }

    private func makePrefill(lines: [String], receipt: ReceiptAttachment) -> EntryPrefill {
        var prefill = EntryPrefill(receipt: receipt)
        guard !lines.isEmpty else { return prefill }

        let guess = ReceiptParser.parse(lines: lines, calendar: .current, locale: .current)
        if let amount = guess.amount, amount > 0 {
            prefill.amount = amount
        }
        // Ignore misreads that land in the future (allow a day for time zones).
        if let date = guess.date, date <= Date().addingTimeInterval(86_400) {
            prefill.date = date
        }
        let history = transactions.toDomain()
        if let merchant = guess.merchant {
            prefill.merchant = merchant
            if let choice = MerchantSuggester.lastChoice(for: merchant, transactions: history) {
                // Use the spelling already in history so the merchant groups with past entries.
                prefill.merchant = choice.merchant
                if let id = choice.accountId, accounts.contains(where: { $0.id == id && !$0.isArchived }) {
                    prefill.accountId = id
                }
            }
        }
        // History first, else a keyword guess from the merchant and the receipt text (receipts are
        // expenses). The same rule as typing a merchant in the form.
        if let suggestion = CategorySuggester.suggest(merchant: prefill.merchant ?? "", text: lines, type: .expense,
                                                      history: history, categories: categories.toDomain()) {
            prefill.categoryId = suggestion.categoryId
            prefill.categoryIsGuess = suggestion.isGuess
        }
        return prefill
    }
}

#Preview {
    ReceiptCaptureView(onCaptured: { _ in }, onClose: {})
        .modelContainer(PersistenceController.preview)
}
