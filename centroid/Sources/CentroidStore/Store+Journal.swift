import CentroidCore
import CentroidMeasure
import Foundation

/// What a new session or group starts from. Each value is editable; one tap accepts all.
public struct SessionDefaults: Hashable, Sendable {
    public let firearmID: FirearmID?
    public let setup: SetupRevision?
    public let distance: ShootingDistance?
    public let ammunition: String?
    public let fireType: FireType?
    public let timeLimit: TimeInterval?
}

public struct ObservationDraft: Hashable, Sendable {
    public var kind: ObservationKind
    public var image: ImagePoint?
    public var target: TargetPoint?
    public var confidence: Double?
    public var review: ObservationReview
    public var count: Int
    public var priorObservationID: ObservationID?

    public init(kind: ObservationKind = .hit, image: ImagePoint? = nil, target: TargetPoint? = nil, confidence: Double? = nil, review: ObservationReview = .confirmed, count: Int = 1, priorObservationID: ObservationID? = nil) {
        self.kind = kind
        self.image = image
        self.target = target
        self.confidence = confidence
        self.review = review
        self.count = count
        self.priorObservationID = priorObservationID
    }

    public static func hit(x: Double, y: Double) -> ObservationDraft { ObservationDraft(target: TargetPoint(x: x, y: y)) }
}

public struct BatchImportItem {
    /// Stable identity of the item in its source, such as a Photos asset identifier.
    public let sourceKey: String
    /// Every capture time available for the photo.
    public let captureTimes: [Date]
    public let load: () throws -> Data

    public init(sourceKey: String, captureTimes: [Date], load: @escaping () throws -> Data) {
        self.sourceKey = sourceKey
        self.captureTimes = captureTimes
        self.load = load
    }
}

public struct BatchImportReport: Hashable, Sendable {
    public var imported: [CaptureID] = []
    /// Items this job had already finished before it was interrupted.
    public var alreadyImported = 0
    /// Imported items byte-identical to an existing photo, flagged for review.
    public var exactDuplicates: [CaptureID] = []
}

/// A group as it should be presented: always from what was pinned at capture.
public struct Scorecard: Sendable {
    public let group: ShotGroup
    /// The firearm's name when the group was recorded.
    public let firearmLabel: String?
    /// The firearm's name today, when it has since been renamed.
    public let currentFirearmName: String?
    public let setup: SetupRevision?
    public let analysis: Analysis?
    public let evaluation: GroupEvaluation
    public let score: ScoreSummary?
    /// The accepted observations, in the order they were marked. Includes detector
    /// proposals that were turned down, kept as a record of the decision.
    public let observations: [ShotObservation]

    /// The holes marked on the photo: hits not turned down, in the order they were marked.
    public var marks: [ShotObservation] { observations.filter { $0.kind == .hit && $0.review != .rejected } }

    /// Component labels as displayed at capture.
    public var components: [String] { setup?.items.map { "\($0.slot.family): \($0.label)" } ?? [] }
}

extension CentroidStore {
    // MARK: Sessions

    @discardableResult
    public func startSession(_ s: Session) throws -> Session {
        try db.transaction {
            try db.run(
                "INSERT INTO session (id, started_at, ended_at, time_zone, venue, kind, notes, created_at) VALUES (?,?,?,?,?,?,?,?)",
                s.id.uuid, s.startedAt, s.endedAt, s.timeZoneID, s.venue, s.kind.rawValue, s.notes, s.createdAt
            )
        }
        return s
    }

    /// Closing never requires every photo to be resolved.
    public func endSession(_ id: SessionID, at: Date) throws {
        try db.transaction { try db.run("UPDATE session SET ended_at = ? WHERE id = ?", at, id.uuid) }
    }

    public func session(_ id: SessionID) throws -> Session? {
        try db.query("SELECT * FROM session WHERE id = ?", id.uuid).first.map(session)
    }

    public func sessions() throws -> [Session] {
        try db.query("SELECT * FROM session ORDER BY started_at DESC").map(session)
    }

    func session(_ r: Row) -> Session {
        Session(
            id: SessionID(r.string("id")!)!, startedAt: r.date("started_at")!, endedAt: r.date("ended_at"),
            timeZoneID: r.string("time_zone")!, venue: r.string("venue"),
            kind: SessionKind(rawValue: r.string("kind")!) ?? .other, notes: r.string("notes"), createdAt: r.date("created_at")!
        )
    }

    @discardableResult
    public func addSheet(_ sheet: Sheet, bulls: Int = 1) throws -> (Sheet, [Bull]) {
        try db.transaction {
            try db.run(
                "INSERT INTO sheet (id, session_id, template_code, template_version, label, created_at) VALUES (?,?,?,?,?,?)",
                sheet.id.uuid, sheet.sessionID.uuid, sheet.templateCode, sheet.templateVersion, sheet.label, sheet.createdAt
            )
            let made = (0..<bulls).map { Bull(sheetID: sheet.id, index: $0) }
            for b in made {
                try db.run("INSERT INTO bull (id, sheet_id, position, label) VALUES (?,?,?,?)", b.id.uuid, b.sheetID.uuid, b.index, b.label)
            }
            return (sheet, made)
        }
    }

    /// The last firearm, its current setup, distance, ammunition and course of fire.
    public func suggestedDefaults() throws -> SessionDefaults? {
        guard let last = try db.query("SELECT * FROM shot_group ORDER BY started_at DESC, created_at DESC, rowid DESC LIMIT 1").first.map(group) else {
            return nil
        }
        let setup = try last.firearmID.flatMap { try activeRevision(for: $0) }
        return SessionDefaults(firearmID: last.firearmID, setup: setup, distance: last.distance, ammunition: last.ammunition,
                               fireType: last.fireType, timeLimit: last.timeLimit)
    }

    // MARK: Groups

    /// Records a group and pins the setup in effect at `startedAt`. Later setup changes,
    /// even while the photo waits for review, do not alter it.
    @discardableResult
    public func recordGroup(
        session: SessionID,
        firearm: FirearmID?,
        distance: ShootingDistance?,
        ammunition: String? = nil,
        expectedShots: Int? = nil,
        fireType: FireType? = nil,
        timeLimit: TimeInterval? = nil,
        bull: BullID? = nil,
        startedAt: Date,
        setup override: SetupReference? = nil
    ) throws -> ShotGroup {
        let pinned: SetupReference
        if let override { pinned = override }
        else if let firearm, let r = try activeRevision(for: firearm, at: startedAt) { pinned = .revision(r.id) }
        else { pinned = .unknown }
        let label = try firearm.flatMap { try self.firearm($0)?.displayName }
        let g = ShotGroup(
            sessionID: session, bullID: bull, firearmID: firearm, firearmLabel: label, setup: pinned, distance: distance,
            ammunition: ammunition, expectedShots: expectedShots, fireType: fireType, timeLimit: timeLimit,
            status: .open, startedAt: startedAt, createdAt: clock()
        )
        try db.transaction { try insert(g) }
        return g
    }

    func insert(_ g: ShotGroup) throws {
        try db.run(
            """
            INSERT INTO shot_group (id, session_id, bull_id, firearm_id, firearm_label, setup_state, setup_revision_id,
                distance_value, distance_unit, distance_m, ammunition, expected_shots, fire_type, time_limit_s,
                aim_x, aim_y, status, started_at, created_at, notes)
            VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)
            """,
            g.id.uuid, g.sessionID.uuid, g.bullID?.uuid, g.firearmID?.uuid, g.firearmLabel, setupState(g.setup), g.setup.revisionID?.uuid,
            g.distance?.enteredValue, g.distance?.unit.rawValue, g.distance?.meters, g.ammunition, g.expectedShots,
            g.fireType?.storageKey, g.timeLimit, g.aimPoint?.x, g.aimPoint?.y, g.status.rawValue, g.startedAt, g.createdAt, g.notes
        )
    }

    func setupState(_ s: SetupReference) -> String {
        switch s {
        case .revision: "revision"
        case .unknown: "unknown"
        case .mixed: "mixed"
        }
    }

    public func group(_ id: GroupID) throws -> ShotGroup? {
        try db.query("SELECT * FROM shot_group WHERE id = ?", id.uuid).first.map(group)
    }

    public func groups(session: SessionID) throws -> [ShotGroup] {
        try db.query("SELECT * FROM shot_group WHERE session_id = ? ORDER BY started_at, created_at, rowid", session.uuid).map(group)
    }

    public func groups(firearm: FirearmID) throws -> [ShotGroup] {
        try db.query("SELECT * FROM shot_group WHERE firearm_id = ? ORDER BY started_at, created_at, rowid", firearm.uuid).map(group)
    }

    public func allGroups() throws -> [ShotGroup] {
        try db.query("SELECT * FROM shot_group ORDER BY started_at, created_at, rowid").map(group)
    }

    func group(_ r: Row) -> ShotGroup {
        let setup: SetupReference
        switch r.string("setup_state") {
        case "revision": setup = .revision(SetupRevisionID(r.string("setup_revision_id")!)!)
        case "mixed": setup = .mixed
        default: setup = .unknown
        }
        let distance = r.double("distance_value").flatMap { v in
            r.string("distance_unit").flatMap(LengthUnit.init).flatMap { ShootingDistance(v, $0) }
        }
        let aim = r.double("aim_x").flatMap { x in r.double("aim_y").map { TargetPoint(x: x, y: $0) } }
        return ShotGroup(
            id: GroupID(r.string("id")!)!, sessionID: SessionID(r.string("session_id")!)!,
            bullID: r.string("bull_id").flatMap(BullID.init), firearmID: r.string("firearm_id").flatMap(FirearmID.init),
            firearmLabel: r.string("firearm_label"), setup: setup, distance: distance, ammunition: r.string("ammunition"),
            expectedShots: r.int("expected_shots"), fireType: r.string("fire_type").flatMap(FireType.init(storageKey:)),
            timeLimit: r.double("time_limit_s"), aimPoint: aim, status: GroupStatus(rawValue: r.string("status")!) ?? .open,
            startedAt: r.date("started_at")!, createdAt: r.date("created_at")!, notes: r.string("notes")
        )
    }

    /// Each course of fire recorded on any group, standard kinds first, then custom
    /// labels in alphabetical order.
    public func fireTypesUsed() throws -> [FireType] {
        let used = try db.query("SELECT DISTINCT fire_type FROM shot_group WHERE fire_type IS NOT NULL")
            .compactMap { $0.string("fire_type").flatMap(FireType.init(storageKey:)) }
        let standard = FireType.standard.filter(used.contains)
        let custom = used.filter(\.isCustom).sorted { $0.label.localizedStandardCompare($1.label) == .orderedAscending }
        return standard + custom
    }

    public func setGroupStatus(_ id: GroupID, _ status: GroupStatus) throws {
        try db.transaction { _ = try db.run("UPDATE shot_group SET status = ? WHERE id = ?", status.rawValue, id.uuid) }
    }

    /// Changes a group's distance with an audit record. Not part of setup history.
    public func setGroupDistance(_ id: GroupID, _ distance: ShootingDistance?) throws {
        guard let g = try group(id) else { throw StoreError.notFound("group \(id)") }
        try db.transaction {
            try db.run(
                "UPDATE shot_group SET distance_value = ?, distance_unit = ?, distance_m = ? WHERE id = ?",
                distance?.enteredValue, distance?.unit.rawValue, distance?.meters, id.uuid
            )
            try audit(AuditBatchID(), kind: "edit", entity: "shot_group", id: id.description, field: "distance",
                      before: g.distance?.label, after: distance?.label)
        }
    }

    // MARK: Captures

    /// Saves an original photo before anything else happens to it. Once this returns the
    /// capture is safe to dismiss: it survives a forced quit and waits in the review queue.
    ///
    /// A byte-identical photo is recorded too, marked as a duplicate for the user to review.
    /// It adds no usage: rounds come only from what the user records.
    @discardableResult
    public func ingestPhoto(
        _ data: Data,
        source: CaptureSource,
        capturedAt: Date?,
        session: SessionID? = nil,
        sheet: SheetID? = nil,
        groups: [GroupID] = []
    ) throws -> Capture {
        try db.transaction { try ingest(data, source: source, capturedAt: capturedAt, session: session, sheet: sheet, groups: groups) }
    }

    private func ingest(_ data: Data, source: CaptureSource, capturedAt: Date?, session: SessionID?, sheet: SheetID?, groups: [GroupID]) throws -> Capture {
        let stored = try storeMedia(data, kind: "target", isPrivate: false)
        let earlier = try db.query(
            "SELECT capture.id FROM capture JOIN media ON media.id = capture.media_id WHERE media.sha256 = ? AND capture.duplicate_of IS NULL ORDER BY capture.imported_at LIMIT 1",
            stored.sha256
        ).first?.string("id").flatMap(CaptureID.init)
        let capture = Capture(
            mediaID: stored.id, sessionID: session, sheetID: sheet, capturedAt: capturedAt, importedAt: clock(),
            source: source, duplicateOf: earlier, review: .unreviewed
        )
        try db.run(
            "INSERT INTO capture (id, media_id, session_id, sheet_id, captured_at, imported_at, reviewed_at, source, duplicate_of, review, transform) VALUES (?,?,?,?,?,?,?,?,?,?,?)",
            capture.id.uuid, capture.mediaID.uuid, session?.uuid, sheet?.uuid, capturedAt, capture.importedAt, nil as Date?,
            source.rawValue, earlier?.uuid, capture.review.rawValue, nil as String?
        )
        for g in groups { try link(capture.id, to: g) }
        if !groups.isEmpty {
            try db.run(
                "UPDATE shot_group SET status = 'awaitingReview' WHERE status = 'open' AND id IN (\(groups.map { _ in "?" }.joined(separator: ",")))",
                groups.map(\.uuid)
            )
        }
        return capture
    }

    private func link(_ capture: CaptureID, to group: GroupID) throws {
        try db.run("INSERT OR IGNORE INTO group_capture (group_id, capture_id) VALUES (?,?)", group.uuid, capture.uuid)
    }

    public func linkCapture(_ capture: CaptureID, to group: GroupID) throws {
        try db.transaction { try link(capture, to: group) }
    }

    /// Imports photos, each in its own transaction. Re-running the same job after an
    /// interruption skips the items it already finished, so nothing is imported twice.
    public func importBatch(jobID: UUID, items: [BatchImportItem], session: SessionID? = nil) throws -> BatchImportReport {
        var report = BatchImportReport()
        for item in items {
            let done = try db.query("SELECT capture_id FROM import_job_item WHERE job_id = ? AND source_key = ?", jobID, item.sourceKey)
            if !done.isEmpty { report.alreadyImported += 1; continue }
            let data = try item.load()
            let capture = try db.transaction {
                let c = try ingest(data, source: .batchImport, capturedAt: item.captureTimes.min(), session: session, sheet: nil, groups: [])
                try db.run("INSERT INTO import_job_item (job_id, source_key, capture_id, completed_at) VALUES (?,?,?,?)", jobID, item.sourceKey, c.id.uuid, clock())
                return c
            }
            report.imported.append(capture.id)
            if capture.duplicateOf != nil { report.exactDuplicates.append(capture.id) }
        }
        return report
    }

    public func capture(_ id: CaptureID) throws -> Capture? {
        try db.query("SELECT * FROM capture WHERE id = ?", id.uuid).first.map(capture)
    }

    public func captures(group: GroupID) throws -> [Capture] {
        try db.query(
            "SELECT capture.* FROM capture JOIN group_capture ON group_capture.capture_id = capture.id WHERE group_capture.group_id = ? ORDER BY COALESCE(captured_at, imported_at)",
            group.uuid
        ).map(capture)
    }

    public func allCaptures() throws -> [Capture] {
        try db.query("SELECT * FROM capture ORDER BY imported_at").map(capture)
    }

    /// Photos not yet reviewed, including deferred ones.
    public func reviewQueue() throws -> [Capture] {
        try db.query("SELECT * FROM capture WHERE review != 'reviewed' ORDER BY imported_at").map(capture)
    }

    public func setReview(_ id: CaptureID, _ review: CaptureReview) throws {
        try db.transaction {
            _ = try db.run("UPDATE capture SET review = ?, reviewed_at = ? WHERE id = ?", review.rawValue, review == .reviewed ? clock() : nil, id.uuid)
        }
    }

    /// Stores the crop, rotation and calibration applied to a photo. The original file is
    /// untouched, so this can always be changed back.
    public func setTransform(_ id: CaptureID, _ transform: CaptureTransform?) throws {
        let json = try transform.map { String(decoding: try JSONEncoder.canonical.encode($0), as: UTF8.self) }
        try db.transaction { _ = try db.run("UPDATE capture SET transform = ? WHERE id = ?", json, id.uuid) }
    }

    public func originalData(of capture: CaptureID) throws -> Data {
        guard let c = try self.capture(capture) else { throw StoreError.notFound("capture \(capture)") }
        return try mediaData(c.mediaID)
    }

    func capture(_ r: Row) -> Capture {
        Capture(
            id: CaptureID(r.string("id")!)!, mediaID: MediaID(r.string("media_id")!)!,
            sessionID: r.string("session_id").flatMap(SessionID.init), sheetID: r.string("sheet_id").flatMap(SheetID.init),
            capturedAt: r.date("captured_at"), importedAt: r.date("imported_at")!, reviewedAt: r.date("reviewed_at"),
            source: CaptureSource(rawValue: r.string("source")!) ?? .photos,
            duplicateOf: r.string("duplicate_of").flatMap(CaptureID.init),
            review: CaptureReview(rawValue: r.string("review")!) ?? .unreviewed,
            transform: r.string("transform").flatMap { try? JSONDecoder.canonical.decode(CaptureTransform.self, from: Data($0.utf8)) }
        )
    }

    // MARK: Analyses

    /// Saves a candidate set of observations. Candidates never replace the accepted
    /// result until `accept` is called.
    @discardableResult
    public func addAnalysis(
        group: GroupID,
        capture: CaptureID?,
        algorithm: String = "manual",
        algorithmVersion: String = "1",
        target: RingTarget? = nil,
        rule: ScoringRule? = nil,
        holeDiameterMM: Double? = nil,
        basedOn: AnalysisID? = nil,
        observations: [ObservationDraft]
    ) throws -> Analysis {
        let a = Analysis(
            groupID: group, captureID: capture, algorithm: algorithm, algorithmVersion: algorithmVersion,
            targetCode: target?.code, targetVersion: target?.version, ruleID: rule?.id, ruleVersion: rule?.version,
            holeDiameterMM: holeDiameterMM, state: .candidate, basedOn: basedOn, createdAt: clock()
        )
        try db.transaction {
            try db.run(
                "INSERT INTO analysis (id, group_id, capture_id, algorithm, algorithm_version, target_code, target_version, rule_id, rule_version, hole_diameter_mm, state, based_on, created_at, accepted_at) VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?)",
                a.id.uuid, group.uuid, capture?.uuid, algorithm, algorithmVersion, a.targetCode, a.targetVersion, a.ruleID,
                a.ruleVersion, holeDiameterMM, a.state.rawValue, basedOn?.uuid, a.createdAt, nil as Date?
            )
            for o in observations {
                try db.run(
                    "INSERT INTO observation (id, analysis_id, kind, image_x, image_y, target_x, target_y, confidence, review, count, prior_observation_id) VALUES (?,?,?,?,?,?,?,?,?,?,?)",
                    ObservationID().uuid, a.id.uuid, o.kind.rawValue, o.image?.x, o.image?.y, o.target?.x, o.target?.y,
                    o.confidence, o.review.rawValue, max(1, o.count), o.priorObservationID?.uuid
                )
            }
        }
        return a
    }

    /// Makes a candidate the group's result. `replacing` is the accepted analysis the
    /// candidate was made from (nil for the first). If another result was accepted in
    /// the meantime nothing changes and `.analysisConflict` names both, which stay stored.
    public func accept(_ candidate: AnalysisID, replacing expected: AnalysisID?) throws {
        try db.transaction {
            guard let row = try db.query("SELECT group_id, state FROM analysis WHERE id = ?", candidate.uuid).first else {
                throw StoreError.notFound("analysis \(candidate)")
            }
            let group = row.string("group_id")!
            let current = try db.query("SELECT id FROM analysis WHERE group_id = ? AND state = 'accepted'", group)
                .first?.string("id").flatMap(AnalysisID.init)
            if current == candidate { return }
            guard current == expected else { throw StoreError.analysisConflict(current: current, candidate: candidate) }
            if let current {
                try db.run("UPDATE analysis SET state = 'superseded' WHERE id = ?", current.uuid)
            }
            try db.run("UPDATE analysis SET state = 'accepted', accepted_at = ? WHERE id = ?", clock(), candidate.uuid)
            try db.run("UPDATE shot_group SET status = 'reviewed' WHERE id = ?", group)
        }
    }

    public func acceptedAnalysis(group: GroupID) throws -> Analysis? {
        try db.query("SELECT * FROM analysis WHERE group_id = ? AND state = 'accepted'", group.uuid).first.map(analysis)
    }

    public func analyses(group: GroupID) throws -> [Analysis] {
        try db.query("SELECT * FROM analysis WHERE group_id = ? ORDER BY created_at, rowid", group.uuid).map(analysis)
    }

    public func observations(analysis: AnalysisID) throws -> [ShotObservation] {
        try db.query("SELECT * FROM observation WHERE analysis_id = ? ORDER BY rowid", analysis.uuid).map { r in
            ShotObservation(
                id: ObservationID(r.string("id")!)!, analysisID: analysis, kind: ObservationKind(rawValue: r.string("kind")!) ?? .hit,
                image: r.double("image_x").flatMap { x in r.double("image_y").map { ImagePoint(x: x, y: $0) } },
                target: r.double("target_x").flatMap { x in r.double("target_y").map { TargetPoint(x: x, y: $0) } },
                confidence: r.double("confidence"), review: ObservationReview(rawValue: r.string("review")!) ?? .proposed,
                count: r.int("count") ?? 1, priorObservationID: r.string("prior_observation_id").flatMap(ObservationID.init)
            )
        }
    }

    func analysis(_ r: Row) -> Analysis {
        Analysis(
            id: AnalysisID(r.string("id")!)!, groupID: GroupID(r.string("group_id")!)!,
            captureID: r.string("capture_id").flatMap(CaptureID.init), algorithm: r.string("algorithm")!,
            algorithmVersion: r.string("algorithm_version")!, targetCode: r.string("target_code"),
            targetVersion: r.int("target_version"), ruleID: r.string("rule_id"), ruleVersion: r.int("rule_version"),
            holeDiameterMM: r.double("hole_diameter_mm"), state: AnalysisState(rawValue: r.string("state")!) ?? .candidate,
            basedOn: r.string("based_on").flatMap(AnalysisID.init), createdAt: r.date("created_at")!, acceptedAt: r.date("accepted_at")
        )
    }

    // MARK: Scorecards

    public func scorecard(_ id: GroupID) throws -> Scorecard {
        guard let g = try group(id) else { throw StoreError.notFound("group \(id)") }
        let setup = try g.setup.revisionID.flatMap { try revision($0) }
        let accepted = try acceptedAnalysis(group: id)
        let observations = try accepted.map { try self.observations(analysis: $0.id) } ?? []
        let evaluation = GroupEvaluation(observations: observations, expectedShots: g.expectedShots, reference: g.aimPoint ?? .zero)
        var score: ScoreSummary?
        if let a = accepted, let code = a.targetCode, let tv = a.targetVersion, let target = RingTarget.lookup(code: code, version: tv),
           let ruleID = a.ruleID, let rv = a.ruleVersion, let rule = ScoringRule.lookup(id: ruleID, version: rv) {
            score = Scorer.score(GroupEvaluation.scoringMarks(observations), holeDiameterMM: a.holeDiameterMM ?? 0, target: target, rule: rule)
        }
        let label = setup?.firearmLabel ?? g.firearmLabel
        let currentName = try g.firearmID.flatMap { try firearm($0)?.displayName }
        return Scorecard(
            group: g, firearmLabel: label, currentFirearmName: currentName == label ? nil : currentName,
            setup: setup, analysis: accepted, evaluation: evaluation, score: score, observations: observations
        )
    }
}
