import SwiftUI
import FinanceCore
import UIKit
import LocalAuthentication

/// Optional Face ID / Touch ID app lock (spec §15). Uses `.deviceOwnerAuthentication`, so biometrics
/// fall back to the device passcode. Everything is handled by iOS; nothing leaves the device.
enum AppLock {
    /// Face ID / Touch ID is enrolled and usable right now.
    static var canUseBiometrics: Bool {
        LAContext().canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil)
    }

    /// The device can authenticate the owner at all (biometrics or passcode). The lock must never be
    /// enforced when this is false, or the user would be locked out of their own data.
    static var isAvailable: Bool {
        LAContext().canEvaluatePolicy(.deviceOwnerAuthentication, error: nil)
    }

    /// "Face ID", "Touch ID" or "Passcode", for labels.
    static var methodName: String {
        let context = LAContext()
        guard context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil) else {
            return "Passcode"
        }
        switch context.biometryType {
        case .faceID: return "Face ID"
        case .touchID: return "Touch ID"
        default: return "Passcode"
        }
    }

    /// Prompts for biometrics (with passcode fallback). Returns false on failure, cancel or when the
    /// device cannot authenticate.
    static func authenticate(reason: String) async -> Bool {
        let context = LAContext()
        context.localizedCancelTitle = "Cancel"
        var error: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else { return false }
        do {
            return try await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason)
        } catch {
            return false
        }
    }
}

/// Opaque full-screen cover shown while locked, and as the app-switcher privacy cover.
struct AppLockOverlay: View {
    /// true = locked (shows Unlock button); false = privacy cover only (app is inactive).
    let isLocked: Bool
    let onUnlock: () -> Void

    @ScaledMetric(relativeTo: .largeTitle) private var iconSize: CGFloat = 44
    /// Hosted in its own window, outside RootView's environment: read the accent here.
    @AppStorage(Theme.accentKey) private var accentRaw: String?

    var body: some View {
        ZStack {
            Rectangle()
                .fill(Color(uiColor: .systemBackground))
                .ignoresSafeArea()
            VStack(spacing: 16) {
                Image(systemName: "lock.fill")
                    .font(.system(size: iconSize, weight: .semibold))
                    .foregroundStyle(.tint)
                    .accessibilityHidden(true)
                Text("My Private Tally")
                    .font(.title2.weight(.semibold))
                if isLocked {
                    Text("Locked")
                        .foregroundStyle(.secondary)
                    Button {
                        onUnlock()
                    } label: {
                        Label("Unlock with \(AppLock.methodName)", systemImage: "lock.open")
                            .padding(.horizontal, 8)
                    }
                    .prominentButton(AccentChoice.stored(accentRaw))
                    .padding(.top, 8)
                }
            }
        }
        .tint(Theme.accent(AccentChoice.stored(accentRaw)))
        .accessibilityElement(children: .contain)
    }
}

/// Hosts `AppLockOverlay` in its own `UIWindow` above every SwiftUI presentation. An overlay inside
/// the root view sits UNDER presented sheets and full-screen covers, so a sheet left open when the
/// app locked (the entry form, an editor, a preview) would stay visible and usable on top of the
/// lock, and would show in the app-switcher snapshot. A window at alert level covers all of them.
///
/// Not actor-isolated so the App can hold it in `@State`; `update` itself runs on the main actor.
final class AppLockWindow {
    private var window: UIWindow?
    private var host: UIHostingController<AppLockOverlay>?

    /// Shows, updates or removes the cover. Call whenever `isLocked` / `isObscured` change.
    @MainActor
    func update(isLocked: Bool, isObscured: Bool, onUnlock: @escaping () -> Void) {
        guard isLocked || isObscured else {
            window?.isHidden = true
            window = nil
            host = nil
            return
        }
        let overlay = AppLockOverlay(isLocked: isLocked, onUnlock: onUnlock)
        if let host, let window {
            host.rootView = overlay
            window.isHidden = false
        } else {
            let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            guard let scene = scenes.first(where: { $0.activationState == .foregroundActive })
                ?? scenes.first(where: { $0.activationState == .foregroundInactive })
                ?? scenes.first
            else { return } // No scene yet: the in-hierarchy overlay in FinanceTrackerApp still covers.
            let newHost = UIHostingController(rootView: overlay)
            let newWindow = UIWindow(windowScene: scene)
            newWindow.windowLevel = .alert + 1
            newWindow.rootViewController = newHost
            newWindow.isHidden = false
            host = newHost
            window = newWindow
        }
        // Locked: drop the keyboard of any text field underneath (the keyboard draws above alerts).
        if isLocked, let current = window, let scene = current.windowScene {
            for other in scene.windows where other !== current {
                other.endEditing(true)
            }
        }
    }
}
