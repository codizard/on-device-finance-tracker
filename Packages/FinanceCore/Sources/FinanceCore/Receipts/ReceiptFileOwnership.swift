import Foundation

/// Which receipt image files may be deleted (Guardrail GR-7: an image is deleted only when no saved
/// record references it). Pure bookkeeping; the app deletes the files.
///
/// The entry form owns the images it captured in this session (`created`) and knows the saved
/// record's image when it opened (`original`):
/// - Cancel: the images it created go; the original stays (nothing was saved).
/// - After a successful save: the images it created and the original go, except the one the saved
///   record now uses.
/// - Always: an image any saved record still references is kept (`unreferenced`), so a slip in the
///   bookkeeping, a shared file name or a restore can never delete a photo that is in use.
public struct ReceiptFileOwnership: Hashable, Sendable {
    /// The saved record's image when the form opened (nil for a new transaction).
    public let original: String?
    /// Images captured in this session (a capture handed in by the caller counts too).
    public private(set) var created: Set<String>

    public init(original: String?, created: Set<String> = []) {
        self.original = original
        self.created = created
    }

    /// A new capture: this form owns it until it is saved.
    public mutating func captured(_ fileName: String) {
        created.insert(fileName)
    }

    /// Images that would be lost without asking if the form closed now (swipe-down guard).
    public var hasUnsavedImages: Bool { !created.isEmpty }

    /// Cancel: only what this session created, never one a saved record uses.
    public func toDeleteOnCancel(referenced: Set<String>) -> Set<String> {
        Self.unreferenced(created, referenced: referenced)
    }

    /// After a successful save, with `referenced` read AFTER the save (it includes the kept image).
    /// `kept` is the image the saved record uses now, excluded even if `referenced` is incomplete.
    public func toDeleteAfterSave(kept: String?, referenced: Set<String>) -> Set<String> {
        var candidates = created
        if let original { candidates.insert(original) }
        if let kept { candidates.remove(kept) }
        return Self.unreferenced(candidates, referenced: referenced)
    }

    /// The files this form no longer owns once they are deleted (or kept by the save).
    public mutating func settled() {
        created = []
    }

    /// Of `candidates`, the ones no saved record references.
    public static func unreferenced(_ candidates: Set<String>, referenced: Set<String>) -> Set<String> {
        candidates.subtracting(referenced)
    }
}
