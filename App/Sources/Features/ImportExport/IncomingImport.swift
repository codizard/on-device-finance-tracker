import SwiftUI
import UIKit

// IMP-2 "Open in… / share sheet / AirDrop / Mail" (docs/requirements/IMPORT.md §7.1, iteration I1b).
// iOS hands a file to the app through `onOpenURL` (RootView). This coordinator decides WHEN its
// import flow may start, so nothing the user is doing is lost:
// - the app is locked → it waits until unlock (the lock cover shows nothing about it);
// - onboarding is showing → onboarding takes the file into its "Bring my data" path (IMP-32);
// - an entry form or any other sheet / alert is open → the file waits and a banner says "A file is
//   ready to import — finish or cancel this first"; nothing typed is discarded (the sheet is never
//   closed for it). The flow starts once nothing is presented any more;
// - never before the launch cleanup of leftover Inbox copies has run (IMP-3; the waiting and incoming
//   files are kept by it).
// Several files shared together (URLs arriving within a moment) become ONE import (IMP-45).

@MainActor
final class IncomingImport: ObservableObject {
    static let shared = IncomingImport()

    enum Destination: Equatable { case root, onboarding }

    struct Batch: Identifiable, Equatable {
        let id = UUID()
        let urls: [URL]
        let destination: Destination
    }

    /// A batch that may start now, and where. The destination clears it when it takes it.
    @Published var ready: Batch? {
        didSet { if ready == nil { schedule() } }
    }
    /// True while a file waits behind an open sheet (the banner shows).
    @Published private(set) var isWaiting = false

    /// Set by the app scene (`FinanceTrackerApp.syncLockWindow`).
    var isLocked = false { didSet { if !isLocked { schedule() } } }

    private var pending: [URL] = []
    /// Every URL handed over in this process: the launch cleanup never deletes one of them.
    private(set) var received: Set<URL> = []
    private(set) var launchCleanupDone = false
    private var timer: Timer?
    private let banner = IncomingBannerWindow()
    /// How much of the screen's bottom the keyboard covers (the banner sits above it).
    @Published private(set) var keyboardHeight: CGFloat = 0
    private var keyboardObserver: NSObjectProtocol?

    init() {
        keyboardObserver = NotificationCenter.default.addObserver(forName: UIResponder.keyboardWillChangeFrameNotification,
                                                                  object: nil, queue: .main) { [weak self] note in
            guard let frame = note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect else { return }
            // The notification's object is the keyboard's screen.
            let screenHeight = (note.object as? UIScreen)?.bounds.height ?? frame.maxY
            let height = max(0, screenHeight - frame.minY)
            Task { @MainActor in self?.keyboardHeight = height }
        }
    }

    /// `onOpenURL`. Arrivals within 0.4 s of each other form one batch.
    func receive(_ url: URL) {
        pending.append(url)
        received.insert(url.standardizedFileURL)
        restartTimer(after: 0.4)
    }

    /// Launch cleanup of leftover Inbox copies (IMP-3): runs once, before any flow starts; keeps every
    /// file received in this process and any copy younger than two minutes.
    func runLaunchCleanup(documents: URL? = nil, now: Date = Date()) {
        guard !launchCleanupDone else { return }
        ImportInbox.cleanLeftovers(documents: documents, keeping: received, olderThan: now.addingTimeInterval(-120))
        launchCleanupDone = true
        schedule()
    }

    private func schedule() { if !pending.isEmpty { restartTimer(after: 0.1) } }

    private func restartTimer(after delay: TimeInterval) {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: delay, repeats: false) { [weak self] _ in
            Task { @MainActor in self?.tryDeliver() }
        }
    }

    /// Delivers the pending batch if the app is in a state to start it; else checks again in 0.5 s.
    private func tryDeliver() {
        guard !pending.isEmpty else { setWaiting(false); return }
        guard ready == nil, launchCleanupDone, !isLocked else { restartTimer(after: 0.5); return }
        let depth = Self.presentedDepth()
        let onboardingDone = UserDefaults.standard.bool(forKey: OnboardingGate.completedKey)
        let destination: Destination?
        if onboardingDone {
            destination = depth == 0 ? .root : nil
        } else {
            // The onboarding cover is the one presented screen; anything above it (its own preview, a
            // picker) means wait.
            destination = depth == 1 ? .onboarding : nil
        }
        guard let destination else {
            setWaiting(depth > (onboardingDone ? 0 : 1))
            restartTimer(after: 0.5)
            return
        }
        setWaiting(false)
        let batch = pending
        pending = []
        ready = Batch(urls: batch, destination: destination)
    }

    private func setWaiting(_ waiting: Bool) {
        guard waiting != isWaiting else { return }
        isWaiting = waiting
        banner.update(visible: waiting)
        if waiting {
            UIAccessibility.post(notification: .announcement, argument: IncomingBannerView.text)
        }
    }

    /// How many screens are presented over the root (sheets, covers, alerts, pickers).
    static func presentedDepth() -> Int {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        guard let root = scenes.flatMap(\.windows).first(where: { $0.isKeyWindow })?.rootViewController
            ?? scenes.first?.windows.first?.rootViewController else { return 0 }
        var depth = 0
        var current = root.presentedViewController
        while let presented = current {
            if !presented.isBeingDismissed { depth += 1 }
            current = presented.presentedViewController
        }
        return depth
    }
}

/// "A file is ready to import — finish or cancel this first": a small banner in its own window ABOVE
/// sheets (so it shows over the entry form) and below the app lock cover, at the bottom; hidden while
/// the keyboard is up. It takes no touches.
@MainActor
final class IncomingBannerWindow {
    private var window: UIWindow?

    func update(visible: Bool) {
        guard visible else {
            window?.isHidden = true
            window = nil
            return
        }
        guard window == nil else { return }
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        guard let scene = scenes.first(where: { $0.activationState == .foregroundActive }) ?? scenes.first else { return }
        let host = UIHostingController(rootView: IncomingBannerView())
        host.view.backgroundColor = .clear
        let newWindow = UIWindow(windowScene: scene)
        newWindow.windowLevel = .normal + 1
        newWindow.isUserInteractionEnabled = false
        newWindow.rootViewController = host
        newWindow.isHidden = false
        window = newWindow
        Theme.applyToWindows()
    }
}

struct IncomingBannerView: View {
    static let text = "A file is ready to import — finish or cancel this first."
    @ObservedObject private var incoming = IncomingImport.shared

    var body: some View {
        // While the keyboard is up the banner hides (it would cover the field being typed); it shows
        // again when the keyboard goes away. The VoiceOver announcement was made when the file arrived.
        if incoming.keyboardHeight == 0 { banner }
    }

    private var banner: some View {
        // At the bottom, above the keyboard and the forms' keyboard bar: the top would cover the sheet's
        // Cancel and Save.
        VStack {
            Spacer()
            Label(Self.text, systemImage: "tray.and.arrow.down")
                .font(.subheadline.weight(.semibold))
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(.regularMaterial, in: Capsule())
                .accessibilityElement(children: .combine)
                .accessibilityLabel(Self.text)
                .accessibilityIdentifier("openIn.banner")
                .padding(.horizontal)
                // Above the tab bar / a form's lower rows.
                .padding(.bottom, 64)
        }
        .ignoresSafeArea(.keyboard)
    }
}
