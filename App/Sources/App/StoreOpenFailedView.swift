import SwiftUI

/// Shown INSTEAD of the app when the on-disk store could not be opened for a reason other than a
/// newer build (GR-13's newer-store case has its own `NewerStoreView`). Like that screen, this one
/// is read-only: the store was not opened, and this view shows no data and offers nothing that
/// deletes, moves, resets, recreates or re-opens the store (GR-1, G5 "no code path resets the store
/// when it fails to open"). It reassures first, shows the error in small type, says where automatic
/// backups are, and points to the help page. The fix is to reopen the app, update, or restore a
/// backup — none of which this screen performs.
struct StoreOpenFailedView: View {
    /// The underlying error's text, shown in small type so a support contact can read it.
    let errorText: String

    /// Help page (also the Privacy Policy link in Settings → About). The App Store product page's
    /// support contact is the other route named in the copy.
    private let helpURL = URL(string: "https://codizard.github.io/finance-tracker-privacy/")!

    /// The reassurance first: at the largest text sizes it is what shows without scrolling.
    static let message = "Nothing has been deleted or changed. Your saved data couldn't be opened "
        + "this time. Try reopening the app. If it keeps happening, the notes below can help."

    static let backupsMessage = "If you turned on automatic backups, a copy of your data is in the "
        + "folder you chose in the Files app — on this iPhone, or in iCloud Drive if you picked a "
        + "folder there. Each backup is its own FinanceTrackerBackup folder."

    var body: some View {
        GeometryReader { proxy in
            ScrollView {
                VStack(spacing: 20) {
                    Image(systemName: "exclamationmark.triangle")
                        .font(.system(size: 56, weight: .light))
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                    Text("Can't Open Your Data")
                        .font(.title2.weight(.semibold))
                        .multilineTextAlignment(.center)
                        .accessibilityAddTraits(.isHeader)
                        .accessibilityIdentifier("storeOpenFailed.title")
                    Text(Self.message)
                        .font(.body)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("storeOpenFailed.message")
                    Text(Self.backupsMessage)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("storeOpenFailed.backups")
                    Link("Get help", destination: helpURL)
                        .font(.body.weight(.medium))
                        .accessibilityIdentifier("storeOpenFailed.help")
                    Text("Or use the support contact on My Private Tally's App Store page.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(errorText)
                        .font(.caption.monospaced())
                        .foregroundStyle(.tertiary)
                        .multilineTextAlignment(.center)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("storeOpenFailed.error")
                }
                .padding(32)
                .frame(maxWidth: .infinity, minHeight: proxy.size.height)
            }
        }
        .background(Color(uiColor: .systemBackground))
    }
}

#Preview {
    StoreOpenFailedView(errorText: "SQLite error 11: database disk image is malformed.")
}
