import SwiftUI
import UIKit

/// A hide-keyboard bar above any keyboard on this screen, for forms with decimal pads (which have
/// no return key). Our own bar via `safeAreaInset`, not `ToolbarItem(placement: .keyboard)` (which
/// logs SwiftUI "Invalid frame dimension" on iOS 18; see AGENT_GUIDE). Works without knowing which
/// field is focused: it follows the keyboard notifications and resigns the first responder.
/// `TransactionEntryView` has its own bar (with "Next") and doesn't use this.
struct KeyboardHideBar: ViewModifier {
    @State private var isKeyboardVisible = false

    func body(content: Content) -> some View {
        content
            .scrollDismissesKeyboard(.interactively)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if isKeyboardVisible {
                    HStack {
                        Spacer()
                        Button {
                            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder),
                                                            to: nil, from: nil, for: nil)
                        } label: {
                            Image(systemName: "keyboard.chevron.compact.down")
                                .frame(minWidth: 44, minHeight: 44)
                                .contentShape(Rectangle())
                        }
                        .accessibilityLabel("Hide Keyboard")
                        .accessibilityIdentifier("form.hideKeyboard")
                    }
                    .padding(.horizontal)
                    .background(.bar)
                    .overlay(alignment: .top) { Divider() }
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in
                isKeyboardVisible = true
            }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in
                isKeyboardVisible = false
            }
    }
}

extension View {
    /// Adds `KeyboardHideBar` (see there).
    func keyboardHideBar() -> some View { modifier(KeyboardHideBar()) }
}
