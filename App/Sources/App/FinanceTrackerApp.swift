import SwiftUI
import FinanceCore
import SwiftData

@main
struct FinanceTrackerApp: App {
    /// Created once at launch. A failure here means the on-disk store is unreadable. There is no safe
    /// way to continue without risking the user's data, so the store is NOT reset, moved or recreated:
    /// `container` stays nil and a read-only recovery screen is shown instead (GR-1, G5 — nothing on
    /// that path resets the store). Two nil cases, told apart by `storeOpenErrorText`:
    ///   • GR-13: a store a NEWER build has opened is not opened at all → `storeOpenErrorText` nil,
    ///     only `NewerStoreView` is shown.
    ///   • any other open failure → `storeOpenErrorText` holds the error and `StoreOpenFailedView` is
    ///     shown (calm, read-only; avoids a crash-on-launch loop a `fatalError` would cause).
    let container: ModelContainer?
    /// Set only when the store could not be opened for a reason other than the newer-store case; nil
    /// otherwise. Decides which recovery screen is shown when `container` is nil.
    let storeOpenErrorText: String?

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
        // Automatic backup (AB1): count every store save (B2) and follow the device lock (D-8).
        StoreSaveCounter.shared.start()
        ProtectedData.startMonitoring()
        // NOTIFY1: taps on a reminder deep-link (the delegate must be set before launch finishes).
        ReminderService.shared.installDelegate()
        do {
            container = try PersistenceController.shared
            storeOpenErrorText = nil
        } catch StoreOpenError.writtenByNewerVersion {
            container = nil
            storeOpenErrorText = nil
        } catch {
            // The store is left exactly as it was: not opened, reset, moved or recreated (GR-1, G5).
            // Showing a calm read-only screen instead of a fatalError avoids a relaunch crash loop.
            container = nil
            storeOpenErrorText = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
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
                } else if let storeOpenErrorText {
                    // The store could not be opened; it was left untouched (no reset/recreate).
                    StoreOpenFailedView(errorText: storeOpenErrorText)
                } else {
                    // GR-13: the store was written by a newer build; it was not opened.
                    NewerStoreView()
                }
            }
            // DEBUG `-UITestNoAnimations` (UI tests): SwiftUI animations off here, UIKit's and every
            // window's in `applyAnimationSwitch`. A release build has no such switch (always false).
            .transaction { transaction in
                if LaunchOptions.noAnimations {
                    transaction.disablesAnimations = true
                    transaction.animation = nil
                }
            }
            // The SwiftUI tint is set in RootView: a modifier here isn't re-rendered when the App's
            // @AppStorage changes (menu pickers stayed on the old accent).
            .onAppear {
                LaunchOptions.applyAnimationSwitch()
                Theme.applyToWindows()
            }
            .onChange(of: appearanceRaw) { _, _ in Theme.applyToWindows() }
            .onChange(of: accentRaw) { _, _ in Theme.applyToWindows() }
            .onChange(of: isLocked, initial: true) { _, _ in syncLockWindow() }
            .onChange(of: isObscured) { _, _ in syncLockWindow() }
        }
        // Recurring auto-create rules: on launch (initial) and every time the app becomes active.
        // Automatic backup (D-1): when due, on leaving the app (inside a background task) and on coming
        // back after the recurring processor — called directly from here (SESSION_HANDOFF §5).
        // Nothing runs without an opened store (GR-13 refusal).
        .onChange(of: scenePhase, initial: true) { _, phase in
            guard let container else { return }
            if phase == .active {
                RecurringProcessor.run(context: container.mainContext)
                AutoBackupModel.shared.sceneBecameActive(container: container)
                // WIDGET1: the widget snapshot after launch / on return (and after every save, debounced).
                WidgetSnapshotService.shared.start(container: container)
                WidgetSnapshotService.shared.scheduleRefresh()
                // NOTIFY1: reminders rebuilt from the data on open (and after every save, debounced).
                ReminderService.shared.start(container: container)
                ReminderService.shared.scheduleRebuild()
            } else if phase == .background {
                AutoBackupModel.shared.sceneEnteredBackground(container: container)
                WidgetSnapshotService.shared.refreshNow()
                // ASK1: Siri's category / account phrases follow the names the user has now.
                FinanceShortcuts.updateAppShortcutParameters()
            }
            handleAppLock(phase, container: container)
            // DESKTOP1: Open on Desktop runs only while the app is active (inactive / background stop it).
            DesktopModel.shared.scenePhaseChanged(Self.desktopPhase(phase))
        }
    }

    // MARK: - App lock

    @MainActor
    private func syncLockWindow() {
        lockWindow.update(isLocked: isLocked, isObscured: isObscured) { unlock() }
        // A file from "Open in…" waits while the app is locked (IMP-2).
        IncomingImport.shared.isLocked = isLocked
        // DESKTOP1: App Lock engaging stops Open on Desktop; while locked the browser can't add.
        DesktopModel.shared.appLockChanged(isLocked: isLocked)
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

    private static func desktopPhase(_ phase: ScenePhase) -> DesktopLifecycle.ScenePhase {
        switch phase {
        case .active: return .active
        case .inactive: return .inactive
        default: return .background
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
