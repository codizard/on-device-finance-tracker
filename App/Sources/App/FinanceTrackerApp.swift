import SwiftUI
import FinanceCore
import SwiftData

@main
struct FinanceTrackerApp: App {
    /// Created once at launch. A failure here means the on-disk store is unreadable; there is no safe
    /// way to continue without risking the user's data, so fail loudly instead of silently resetting.
    /// The one exception (GR-13): a store a NEWER build has opened is not opened at all — `container`
    /// stays nil and only `NewerStoreView` is shown (no store, no other UI, nothing to reset).
    let container: ModelContainer?

    @Environment(\.scenePhase) private var scenePhase

    // App lock (Settings > App Lock). `isLocked` gates the UI until AppLock succeeds; `isObscured`
    // covers content in the app switcher while the scene is inactive.
    @State private var isLocked: Bool
    @State private var isObscured = false
    @State private var isAuthenticating = false
    /// Auto-prompt once per lock (launch / return from background); after a failed or cancelled
    /// prompt the user taps Unlock, so the prompt's own inactive->active bounce never loops.
    @State private var shouldAutoPrompt: Bool
    /// Window-level copy of the lock / privacy cover, so it also covers presented sheets.
    @State private var lockWindow = AppLockWindow()
    @State private var wentToBackground = false
    /// Settings → Appearance (`Theme`). Applied to every window, so sheets and the lock cover follow.
    @AppStorage(Theme.appearanceKey) private var appearanceRaw: String?
    @AppStorage(Theme.accentKey) private var accentRaw: String?

    init() {
        LaunchOptions.prepareDefaults()
        do {
            container = try PersistenceController.shared
        } catch StoreOpenError.writtenByNewerVersion {
            container = nil
        } catch {
            fatalError("Could not open the My Private Tally data store: \(error)")
        }
        let lockOnLaunch = container.map { Self.appLockEnabled(in: ModelContext($0)) } ?? false
        _isLocked = State(initialValue: lockOnLaunch)
        _shouldAutoPrompt = State(initialValue: lockOnLaunch)
    }

    var body: some Scene {
        WindowGroup {
            Group {
                if let container {
                    ZStack {
                        RootView()
                        // Fallback cover inside the hierarchy (e.g. before a window scene exists). Sheets
                        // and covers draw above it, so `lockWindow` is the cover that actually guards them.
                        if isLocked || isObscured {
                            AppLockOverlay(isLocked: isLocked) { unlock() }
                                .transition(.opacity)
                        }
                    }
                    .modelContainer(container)
                } else {
                    // GR-13: the store was written by a newer build; it was not opened.
                    NewerStoreView()
                }
            }
            // The SwiftUI tint is set in RootView: a modifier here isn't re-rendered when the App's
            // @AppStorage changes (menu pickers stayed on the old accent).
            .onAppear { Theme.applyToWindows() }
            .onChange(of: appearanceRaw) { _, _ in Theme.applyToWindows() }
            .onChange(of: accentRaw) { _, _ in Theme.applyToWindows() }
            .onChange(of: isLocked, initial: true) { _, _ in syncLockWindow() }
            .onChange(of: isObscured) { _, _ in syncLockWindow() }
        }
        // Recurring auto-create rules: on launch (initial) and every time the app becomes active.
        // Nothing runs without an opened store (GR-13 refusal).
        .onChange(of: scenePhase, initial: true) { _, phase in
            guard let container else { return }
            if phase == .active {
                RecurringProcessor.run(context: container.mainContext)
            }
            handleAppLock(phase, container: container)
        }
    }

    // MARK: - App lock

    @MainActor
    private func syncLockWindow() {
        lockWindow.update(isLocked: isLocked, isObscured: isObscured) { unlock() }
        // A file from "Open in…" waits while the app is locked (IMP-2).
        IncomingImport.shared.isLocked = isLocked
        // A newly created cover window gets the chosen appearance and accent too.
        Theme.applyToWindows()
    }

    @MainActor
    private func handleAppLock(_ phase: ScenePhase, container: ModelContainer) {
        switch phase {
        case .background:
            wentToBackground = true
            if Self.appLockEnabled(in: container.mainContext) {
                isLocked = true
                shouldAutoPrompt = true
            }
        case .inactive:
            isObscured = true
        case .active:
            isObscured = false
            // DEBUG `-UITestOpenURLOnReturn`: a file arrives as the app comes back (as a real "Open in…" does).
            if wentToBackground {
                wentToBackground = false
                LaunchOptions.deliverAsOpenIn(LaunchOptions.openURLOnReturn)
            }
            if isLocked && shouldAutoPrompt {
                shouldAutoPrompt = false
                unlock()
            }
        @unknown default:
            break
        }
        // Scene-phase changes are made from a Scene modifier; the view-level `onChange(of:
        // isObscured)` does not reliably fire for them (seen on the iOS 18 simulator: the cover
        // stayed up after the app became active), so sync the window here too.
        syncLockWindow()
    }

    @MainActor
    private func unlock() {
        // Lock was turned off, or this device can no longer authenticate: never strand the user.
        guard let container, Self.appLockEnabled(in: container.mainContext) else {
            isLocked = false
            syncLockWindow()
            return
        }
        guard !isAuthenticating else { return }
        isAuthenticating = true
        Task { @MainActor in
            let success = await AppLock.authenticate(reason: "Unlock My Private Tally")
            isAuthenticating = false
            if success { isLocked = false }
            syncLockWindow()
        }
    }

    /// Lock applies only when enabled AND the device can authenticate (biometrics or passcode).
    private static func appLockEnabled(in context: ModelContext) -> Bool {
        var descriptor = FetchDescriptor<AppSettingsRecord>(sortBy: [SortDescriptor(\AppSettingsRecord.createdAt)])
        descriptor.fetchLimit = 1
        let enabled = (try? context.fetch(descriptor).first?.appLockEnabled) ?? false
        return enabled && AppLock.isAvailable
    }
}
