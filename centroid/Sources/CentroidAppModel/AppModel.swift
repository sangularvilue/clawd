@_exported import CentroidCore
@_exported import CentroidMeasure
@_exported import CentroidStore
import Foundation
import Observation

/// The app's root state: the store, the lists most screens need, and a change counter
/// that screens watch to know when to reload.
///
/// Every write goes through `perform`, which reports failures as a message instead of
/// throwing into a view, then refreshes the shared lists.
@MainActor
@Observable
public final class AppModel {
    public let store: CentroidStore
    let clock: () -> Date

    public private(set) var firearms: [Firearm] = []
    public private(set) var archivedFirearms: [Firearm] = []
    public private(set) var accessories: [Accessory] = []
    /// The most recent session not yet closed.
    public private(set) var openSession: Session?
    /// Photos not yet reviewed, including those saved for later.
    public private(set) var reviewQueue: [Capture] = []
    public private(set) var dueReminders: [Reminder] = []
    public private(set) var hasAnyRecords = false
    /// Incremented after every successful write. Screens reload with `.task(id:)` on it.
    public private(set) var changeCount = 0
    /// The last failure, for an alert.
    public var errorMessage: String?

    public init(store: CentroidStore, clock: @escaping () -> Date = Date.init) {
        self.store = store
        self.clock = clock
        reload()
    }

    /// Courses of fire to offer: the standard kinds, then custom labels already in use.
    public var fireTypeChoices: [FireType] {
        FireType.standard + ((read { try $0.fireTypesUsed() } ?? []).filter(\.isCustom))
    }

    public var now: Date { clock() }

    public func reload() {
        do {
            firearms = try store.firearms()
            archivedFirearms = try store.firearms(includeArchived: true).filter { $0.archivedAt != nil }
            accessories = try store.accessories(includeArchived: true)
            openSession = try store.openSessions().first
            reviewQueue = try store.reviewQueue()
            dueReminders = try store.dueReminders(now: clock())
            let hasSessions = try !store.sessions().isEmpty
            hasAnyRecords = !firearms.isEmpty || !archivedFirearms.isEmpty || hasSessions
        } catch {
            errorMessage = Self.describe(error)
        }
    }

    /// Runs a write, reports any failure, and refreshes shared state. Returns nil on failure.
    @discardableResult
    public func perform<T>(_ work: (CentroidStore) throws -> T) -> T? {
        do {
            let result = try work(store)
            changeCount += 1
            reload()
            return result
        } catch {
            errorMessage = Self.describe(error)
            return nil
        }
    }

    /// Runs a read, reporting a failure instead of throwing.
    public func read<T>(_ work: (CentroidStore) throws -> T) -> T? {
        do { return try work(store) } catch {
            errorMessage = Self.describe(error)
            return nil
        }
    }

    public func firearm(_ id: FirearmID?) -> Firearm? {
        guard let id else { return nil }
        return firearms.first { $0.id == id } ?? archivedFirearms.first { $0.id == id }
    }

    public func accessory(_ id: AccessoryID?) -> Accessory? {
        guard let id else { return nil }
        return accessories.first { $0.id == id }
    }

    static let importNote = "Imported photos"

    /// The group to mark for a photo in the review queue. A photo imported from the
    /// library has none yet: it gets one, unassigned and with distance unknown, in a
    /// closed session for its capture day that is created once and reused.
    public func groupForReview(_ capture: Capture) -> ShotGroup? {
        if let existing = (read { try $0.groups(capture: capture.id).first }) ?? nil { return existing }
        let time = capture.capturedAt ?? capture.importedAt
        return perform { store in
            var session: Session
            if let id = capture.sessionID, let s = try store.session(id) {
                session = s
            } else if let s = try store.sessions().first(where: { $0.notes == Self.importNote && Calendar.current.isDate($0.startedAt, inSameDayAs: time) }) {
                session = s
            } else {
                session = try store.startSession(Session(startedAt: time, endedAt: time, kind: .other, notes: Self.importNote, createdAt: self.now))
            }
            if time < session.startedAt || session.endedAt.map({ time > $0 }) == true {
                session.startedAt = min(session.startedAt, time)
                session.endedAt = max(session.endedAt ?? time, time)
                try store.updateSession(session)
            }
            let g = try store.recordGroup(session: session.id, firearm: nil, distance: nil, startedAt: time)
            try store.linkCapture(capture.id, to: g.id)
            if capture.sessionID == nil { try store.setCaptureSession(capture.id, session.id) }
            return g
        }
    }

    /// Plans a setup change for preview. Nothing is saved until the plan is applied.
    public func planSetupChange(_ draft: SetupDraft, scope: SetupChangeScope, confirmMove: Bool = false) -> Result<SetupChangePlan, StoreError> {
        let request = SetupChangeRequest(firearm: draft.firearm, items: draft.setupItems, name: draft.name.nilIfBlank ?? "Setup",
                                         changeNote: draft.note.nilIfBlank, scope: scope, effectiveAt: now,
                                         confirmCloseConflicts: confirmMove)
        do { return .success(try store.planSetupChange(request)) } catch let e as StoreError {
            return .failure(e)
        } catch {
            return .failure(.invalid(Self.describe(error)))
        }
    }

    /// Applies a previewed setup change. Returns the correction batch when earlier groups were re-pinned.
    @discardableResult
    public func apply(_ plan: SetupChangePlan) -> Bool {
        perform { try $0.apply(plan) } != nil
    }

    /// Plain-language text for an error, suitable for an alert.
    public static func describe(_ error: Error) -> String {
        switch error {
        case let e as StoreError:
            switch e {
            case .newerDatabase: return "This journal was saved by a newer version of Centroid. Update the app to open it."
            case .sealingFailed: return "Private details could not be protected. Nothing was saved."
            case .unsupportedBackup(let what): return "This backup can't be read (\(what))."
            case .wrongPassphrase: return "That passphrase doesn't open this backup."
            case .notFound: return "That record no longer exists."
            case .invalid(let message): return message
            case .analysisConflict: return "These marks were changed elsewhere since you started. Both versions are kept; choose which to use."
            case .undoConflict: return "Those records have changed since, so the change can't be undone automatically."
            case .stalePlan: return "Something changed while you were editing. Review the change again."
            case .planning(let p): return SetupChangeText.describe(p)
            }
        case let e as SQLiteError where e.isConstraint:
            return "That change would make the journal inconsistent, so it wasn't saved."
        default:
            return "Something went wrong: \(error.localizedDescription)"
        }
    }
}

public enum SetupChangeText {
    public static func describe(_ error: SetupPlanningError) -> String {
        switch error {
        case .installationConflict(let intervals):
            return "\(intervals.count == 1 ? "An accessory is" : "Accessories are") still fitted to another firearm. Confirm to move \(intervals.count == 1 ? "it" : "them")."
        case .historicalConflict:
            return "The history shows that accessory on another firearm during that time. Correct that history first."
        case .unknownGroup: return "That group no longer exists."
        case .groupBelongsToAnotherFirearm: return "Choose groups shot with this firearm."
        case .emptySelection: return "Select at least one group."
        }
    }
}
