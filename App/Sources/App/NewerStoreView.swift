import SwiftUI

/// Guardrail GR-13: shown INSTEAD of the app when the on-disk store was opened by a newer build
/// (`StoreOpenError.writtenByNewerVersion`). The store was not opened; this screen shows no data and
/// offers no action at all — in particular nothing that resets, erases or replaces the store. The
/// only fix is installing the newer version again, which opens the data as it was.
struct NewerStoreView: View {
    /// The reassurance first: at the largest text sizes it is what shows without scrolling.
    static let message = "Nothing has been changed. Your data was saved by a newer version of "
        + "My Private Tally. Install that version to open it."

    var body: some View {
        GeometryReader { proxy in
            ScrollView {
                VStack(spacing: 20) {
                    Image(systemName: "arrow.up.circle")
                        .font(.system(size: 56, weight: .light))
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                    Text("Newer Version Needed")
                        .font(.title2.weight(.semibold))
                        .multilineTextAlignment(.center)
                        .accessibilityAddTraits(.isHeader)
                        .accessibilityIdentifier("newerStore.title")
                    Text(Self.message)
                        .font(.body)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("newerStore.message")
                }
                .padding(32)
                .frame(maxWidth: .infinity, minHeight: proxy.size.height)
            }
        }
        .background(Color(uiColor: .systemBackground))
    }
}

#Preview {
    NewerStoreView()
}
