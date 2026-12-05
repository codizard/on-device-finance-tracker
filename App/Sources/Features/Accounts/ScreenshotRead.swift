import SwiftUI
import PhotosUI
import UIKit
import FinanceCore

/// "Read from a screenshot" (Accounts & net worth A4, ACC-29…32, ACC-34; §5.6). A Photos pick (images
/// only, no library permission needed) → on-device OCR → `BalanceScreenReader` → the host sheet fills
/// its fields as guesses. ACC-GR-12: the image is never stored or passed on — it lives only inside
/// `BalanceScreenshotService.read` (no file write, no pasteboard, no export or share, no OCR text
/// kept); this view keeps only the picker's selection (cleared at once) and whether it is reading.
@MainActor
struct ScreenshotReadRow: View {
    /// `balances` / `values` / `account`: ids `<prefix>.readScreenshot`.
    let idPrefix: String
    /// nil = the image couldn't be read.
    let onRead: (BalanceScreenReader.Reading?) -> Void
    /// Called when the user starts a pick (the host hides the keyboard).
    var onStart: () -> Void = {}

    @State private var item: PhotosPickerItem?
    @State private var isReading = false

    var body: some View {
        Group {
            if isReading {
                HStack(spacing: 8) {
                    ProgressView()
                    Text("Reading…")
                        .foregroundStyle(.secondary)
                }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("\(idPrefix).screenshotReading")
            } else if LaunchOptions.hasBalanceScreenshotFixture {
                // DEBUG test runs: the fixture image stands in for a Photos pick (real OCR runs on it).
                Button {
                    onStart()
                    if let image = LaunchOptions.nextBalanceScreenshot() { read(image) }
                } label: {
                    label
                }
                .accessibilityIdentifier("\(idPrefix).readScreenshot")
            } else {
                PhotosPicker(selection: $item, matching: .images) {
                    Label("Read from a screenshot", systemImage: "text.viewfinder")
                }
                .accessibilityIdentifier("\(idPrefix).readScreenshot")
            }
        }
        .onChange(of: item) { _, picked in
            guard let picked else { return }
            item = nil
            onStart()
            load(picked)
        }
    }

    private var label: some View {
        Label("Read from a screenshot", systemImage: "text.viewfinder")
    }

    private func load(_ picked: PhotosPickerItem) {
        isReading = true
        Task {
            // In memory only (`Data`, never a file URL); released when this task ends.
            let data = try? await picked.loadTransferable(type: Data.self)
            let reading = await BalanceScreenshotService.read(data: data)
            isReading = false
            onRead(reading)
        }
    }

    private func read(_ image: UIImage) {
        isReading = true
        Task {
            let reading = await BalanceScreenshotService.read(image)
            isReading = false
            onRead(reading)
        }
    }
}

/// What the last read left on a sheet: the banner, or the "couldn't find" line, the chips (one
/// account) or the "Also on the screenshot" list (several), and which field holds which filled text
/// (a field counts as "from a screenshot" only while its text is still the filled one).
struct ScreenshotFill: Equatable {
    var banner: String?
    var message: String?
    var chips: [BalanceScreenReader.Candidate] = []
    var others: [BalanceScreenReader.Candidate] = []
    /// Row → the text the screenshot put in its field.
    var filled: [UUID: String] = [:]
    /// The date came from the screenshot (a guess too).
    var dateFilled = false

    func isFromScreenshot(_ id: UUID, text: String?) -> Bool {
        guard let filledText = filled[id] else { return false }
        return filledText == (text ?? "")
    }

    /// A new read starts over (fields keep their text; filled marks stay for untouched fields).
    mutating func startOver() {
        banner = nil
        message = nil
        chips = []
        others = []
    }

    /// The field text of a candidate for an account of `type` (the field's own terms), nil if none.
    /// As read, with cents ("4512.20", "10250.00"), so it is easy to check against the screen.
    static func fieldText(_ candidate: BalanceScreenReader.Candidate, type: AccountType) -> String? {
        guard let value = BalanceScreenReader.fieldValue(candidate, type: type) else { return nil }
        return value.formatted(.number.grouping(.never).precision(.fractionLength(2)).locale(.current))
    }

    /// "Available balance $4,512.20" (chips) / "CHASE SAVINGS (...5678) · Available balance $10,250.00".
    static func text(_ candidate: BalanceScreenReader.Candidate, currencyCode: String, withTitle: Bool) -> String {
        let amount = Money.format(candidate.amount, currencyCode: currencyCode)
        let core = "\(candidate.label.text) \(amount)"
        guard withTitle, let title = candidate.accountTitle, !title.isEmpty else { return core }
        return "\(title) · \(core)"
    }
}

/// The banner / message / chips / "Also on the screenshot" rows under the read row.
@MainActor
struct ScreenshotFillRows: View {
    let fill: ScreenshotFill
    let idPrefix: String
    let currencyCode: String
    /// Chips: fill this candidate into the one row (a tap is the user's choice).
    var onChip: (BalanceScreenReader.Candidate) -> Void = { _ in }
    /// "Also on the screenshot": the accounts each candidate may go to.
    var choices: (BalanceScreenReader.Candidate) -> [(id: UUID, name: String)] = { _ in [] }
    var onChoose: (BalanceScreenReader.Candidate, UUID) -> Void = { _, _ in }

    var body: some View {
        if let banner = fill.banner {
            Label {
                Text(banner)
            } icon: {
                Image(systemName: "sparkles").foregroundStyle(Theme.info)
            }
            .font(.footnote)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("\(idPrefix).screenshotBanner")
        }
        if let message = fill.message {
            Label(message, systemImage: "exclamationmark.circle")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("\(idPrefix).screenshotMessage")
        }
        if !fill.chips.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Text("On the screenshot — tap the right one:")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                ForEach(Array(fill.chips.enumerated()), id: \.element.id) { index, candidate in
                    Button {
                        onChip(candidate)
                    } label: {
                        Text(ScreenshotFill.text(candidate, currencyCode: currencyCode, withTitle: true))
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .buttonStyle(.bordered)
                    .accessibilityHint("Fills the field")
                    .accessibilityIdentifier("\(idPrefix).screenshotChip.\(index)")
                }
            }
        }
        if !fill.others.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Text("Also on the screenshot")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .accessibilityAddTraits(.isHeader)
                ForEach(Array(fill.others.enumerated()), id: \.element.id) { index, candidate in
                    let options = choices(candidate)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(ScreenshotFill.text(candidate, currencyCode: currencyCode, withTitle: true))
                            .font(.footnote)
                            .fixedSize(horizontal: false, vertical: true)
                        if !options.isEmpty {
                            Menu {
                                ForEach(options, id: \.id) { option in
                                    Button(option.name) { onChoose(candidate, option.id) }
                                }
                            } label: {
                                Label("Choose account", systemImage: "arrow.turn.down.right")
                                    .font(.footnote)
                            }
                            .accessibilityLabel("Choose account for \(ScreenshotFill.text(candidate, currencyCode: currencyCode, withTitle: true))")
                            .accessibilityIdentifier("\(idPrefix).screenshotChoose.\(index)")
                        }
                    }
                }
            }
        }
    }
}

/// The sparkle beside a field the screenshot filled (ACC-32).
struct ScreenshotSparkle: View {
    let id: String

    var body: some View {
        Image(systemName: "sparkles")
            .foregroundStyle(Theme.info)
            .accessibilityLabel("Filled from the screenshot")
            .accessibilityIdentifier(id)
    }
}

