import Foundation

/// Ordered migrations. Each runs once, inside a transaction, and bumps `user_version`.
/// Never edit a shipped migration: add a new one.
enum Schema {
    static let migrations: [String] = [v1, v2]

    /// Tables in an order that satisfies foreign keys, for backup and restore.
    static let tables: [String] = [
        "media", "firearm", "firearm_private", "accessory", "accessory_private",
        "setup_revision", "setup_item", "equipment_photo",
        "session", "sheet", "bull", "shot_group", "capture", "group_capture",
        "analysis", "observation", "usage_entry",
        "care_event", "care_event_item", "care_order", "reminder",
        "expense", "expense_link", "audit_event", "import_job_item",
    ]

    /// Tables holding sensitive details. Left out of standard backups and every export.
    static let privateTables: Set<String> = ["firearm_private", "accessory_private"]

    static func migrate(_ db: Database) throws {
        let current = try db.userVersion
        guard current <= migrations.count else {
            throw StoreError.newerDatabase(found: current, supported: migrations.count)
        }
        for (index, sql) in migrations.enumerated() where index >= current {
            try db.transaction {
                try db.execute(sql)
                try db.setUserVersion(index + 1)
            }
        }
    }

    static let v1 = """
    CREATE TABLE media (
        id TEXT PRIMARY KEY,
        sha256 TEXT NOT NULL,
        file_name TEXT NOT NULL UNIQUE,
        byte_count INTEGER NOT NULL CHECK (byte_count >= 0),
        kind TEXT NOT NULL CHECK (kind IN ('target', 'equipment', 'receipt', 'other')),
        private INTEGER NOT NULL DEFAULT 0 CHECK (private IN (0, 1)),
        created_at REAL NOT NULL
    );
    CREATE INDEX media_sha256 ON media(sha256);

    CREATE TABLE firearm (
        id TEXT PRIMARY KEY,
        display_name TEXT NOT NULL CHECK (length(trim(display_name)) > 0),
        manufacturer TEXT, model TEXT, variant TEXT, chambering TEXT,
        year INTEGER, year_estimated INTEGER NOT NULL DEFAULT 0,
        barrel_length_value REAL, barrel_length_unit TEXT,
        ownership TEXT NOT NULL CHECK (ownership IN ('owned', 'borrowed', 'rental')),
        status TEXT NOT NULL,
        notes TEXT,
        cover_media_id TEXT REFERENCES media(id),
        created_at REAL NOT NULL,
        archived_at REAL
    );

    -- Sensitive details, sealed with a key held outside the database.
    CREATE TABLE firearm_private (
        firearm_id TEXT PRIMARY KEY REFERENCES firearm(id) ON DELETE CASCADE,
        sealed BLOB NOT NULL,
        updated_at REAL NOT NULL
    );

    CREATE TABLE accessory (
        id TEXT PRIMARY KEY,
        category TEXT NOT NULL,
        manufacturer TEXT, model TEXT,
        label TEXT NOT NULL CHECK (length(trim(label)) > 0),
        status TEXT NOT NULL,
        notes TEXT,
        created_at REAL NOT NULL,
        archived_at REAL
    );

    CREATE TABLE accessory_private (
        accessory_id TEXT PRIMARY KEY REFERENCES accessory(id) ON DELETE CASCADE,
        sealed BLOB NOT NULL,
        updated_at REAL NOT NULL
    );

    CREATE TABLE setup_revision (
        id TEXT PRIMARY KEY,
        firearm_id TEXT NOT NULL REFERENCES firearm(id),
        parent_id TEXT REFERENCES setup_revision(id) DEFERRABLE INITIALLY DEFERRED,
        firearm_label TEXT NOT NULL,
        name TEXT NOT NULL,
        change_note TEXT,
        effective_at REAL NOT NULL,
        created_at REAL NOT NULL,
        combination_key TEXT NOT NULL,
        photo_media_id TEXT REFERENCES media(id),
        UNIQUE (id, firearm_id)
    );
    CREATE INDEX setup_revision_firearm ON setup_revision(firearm_id, effective_at);
    CREATE INDEX setup_revision_combination ON setup_revision(combination_key);

    CREATE TABLE setup_item (
        revision_id TEXT NOT NULL REFERENCES setup_revision(id) DEFERRABLE INITIALLY DEFERRED,
        position INTEGER NOT NULL,
        slot TEXT NOT NULL,
        state TEXT NOT NULL CHECK (state IN ('factory', 'aftermarket', 'absent', 'unknown')),
        accessory_id TEXT REFERENCES accessory(id),
        label TEXT NOT NULL,
        settings_note TEXT,
        flagged INTEGER NOT NULL DEFAULT 0,
        PRIMARY KEY (revision_id, position)
    );
    CREATE INDEX setup_item_accessory ON setup_item(accessory_id);

    -- Revisions are history: they are never edited in place.
    CREATE TRIGGER setup_revision_immutable BEFORE UPDATE ON setup_revision
    BEGIN SELECT RAISE(ABORT, 'setup revisions are immutable'); END;
    CREATE TRIGGER setup_item_immutable BEFORE UPDATE ON setup_item
    BEGIN SELECT RAISE(ABORT, 'setup items are immutable'); END;

    CREATE TABLE equipment_photo (
        id TEXT PRIMARY KEY,
        media_id TEXT NOT NULL REFERENCES media(id),
        firearm_id TEXT REFERENCES firearm(id),
        accessory_id TEXT REFERENCES accessory(id),
        revision_id TEXT REFERENCES setup_revision(id),
        care_event_id TEXT REFERENCES care_event(id) DEFERRABLE INITIALLY DEFERRED,
        taken_at REAL,
        caption TEXT,
        created_at REAL NOT NULL,
        CHECK (firearm_id IS NOT NULL OR accessory_id IS NOT NULL)
    );

    CREATE TABLE session (
        id TEXT PRIMARY KEY,
        started_at REAL NOT NULL,
        ended_at REAL,
        time_zone TEXT NOT NULL,
        venue TEXT,
        kind TEXT NOT NULL,
        notes TEXT,
        created_at REAL NOT NULL
    );

    CREATE TABLE sheet (
        id TEXT PRIMARY KEY,
        session_id TEXT NOT NULL REFERENCES session(id),
        template_code TEXT,
        template_version INTEGER,
        label TEXT,
        created_at REAL NOT NULL
    );

    CREATE TABLE bull (
        id TEXT PRIMARY KEY,
        sheet_id TEXT NOT NULL REFERENCES sheet(id),
        position INTEGER NOT NULL,
        label TEXT,
        UNIQUE (sheet_id, position)
    );

    CREATE TABLE shot_group (
        id TEXT PRIMARY KEY,
        session_id TEXT NOT NULL REFERENCES session(id),
        bull_id TEXT REFERENCES bull(id),
        firearm_id TEXT REFERENCES firearm(id),
        firearm_label TEXT,
        setup_state TEXT NOT NULL CHECK (setup_state IN ('revision', 'unknown', 'mixed')),
        setup_revision_id TEXT,
        distance_value REAL,
        distance_unit TEXT CHECK (distance_unit IN ('m', 'yd', 'ft')),
        distance_m REAL,
        ammunition TEXT,
        expected_shots INTEGER CHECK (expected_shots IS NULL OR expected_shots >= 0),
        aim_x REAL, aim_y REAL,
        status TEXT NOT NULL,
        started_at REAL NOT NULL,
        created_at REAL NOT NULL,
        notes TEXT,
        -- A pinned revision must belong to the group's firearm.
        FOREIGN KEY (setup_revision_id, firearm_id) REFERENCES setup_revision(id, firearm_id),
        CHECK ((setup_state = 'revision') = (setup_revision_id IS NOT NULL)),
        CHECK (setup_revision_id IS NULL OR firearm_id IS NOT NULL),
        CHECK ((distance_value IS NULL) = (distance_unit IS NULL))
    );
    CREATE INDEX shot_group_session ON shot_group(session_id);
    CREATE INDEX shot_group_firearm ON shot_group(firearm_id, started_at);

    CREATE TABLE capture (
        id TEXT PRIMARY KEY,
        media_id TEXT NOT NULL REFERENCES media(id),
        session_id TEXT REFERENCES session(id),
        sheet_id TEXT REFERENCES sheet(id),
        captured_at REAL,
        imported_at REAL NOT NULL,
        reviewed_at REAL,
        source TEXT NOT NULL,
        duplicate_of TEXT REFERENCES capture(id) DEFERRABLE INITIALLY DEFERRED,
        review TEXT NOT NULL CHECK (review IN ('unreviewed', 'deferred', 'reviewed')),
        transform TEXT
    );

    CREATE TABLE group_capture (
        group_id TEXT NOT NULL REFERENCES shot_group(id),
        capture_id TEXT NOT NULL REFERENCES capture(id),
        PRIMARY KEY (group_id, capture_id)
    );

    CREATE TABLE analysis (
        id TEXT PRIMARY KEY,
        group_id TEXT NOT NULL REFERENCES shot_group(id),
        capture_id TEXT REFERENCES capture(id),
        algorithm TEXT NOT NULL,
        algorithm_version TEXT NOT NULL,
        target_code TEXT, target_version INTEGER,
        rule_id TEXT, rule_version INTEGER,
        hole_diameter_mm REAL CHECK (hole_diameter_mm IS NULL OR hole_diameter_mm >= 0),
        state TEXT NOT NULL CHECK (state IN ('candidate', 'accepted', 'superseded')),
        based_on TEXT REFERENCES analysis(id) DEFERRABLE INITIALLY DEFERRED,
        created_at REAL NOT NULL,
        accepted_at REAL
    );
    -- At most one accepted result per group.
    CREATE UNIQUE INDEX analysis_one_accepted ON analysis(group_id) WHERE state = 'accepted';

    CREATE TABLE observation (
        id TEXT PRIMARY KEY,
        analysis_id TEXT NOT NULL REFERENCES analysis(id),
        kind TEXT NOT NULL CHECK (kind IN ('hit', 'miss')),
        image_x REAL, image_y REAL,
        target_x REAL, target_y REAL,
        confidence REAL,
        review TEXT NOT NULL CHECK (review IN ('proposed', 'confirmed', 'rejected')),
        count INTEGER NOT NULL DEFAULT 1 CHECK (count >= 1),
        prior_observation_id TEXT REFERENCES observation(id) DEFERRABLE INITIALLY DEFERRED,
        CHECK ((image_x IS NULL) = (image_y IS NULL)),
        CHECK ((target_x IS NULL) = (target_y IS NULL))
    );
    -- Corrections create a new analysis; observations are never rewritten.
    CREATE TRIGGER observation_immutable BEFORE UPDATE ON observation
    BEGIN SELECT RAISE(ABORT, 'observations are immutable'); END;

    CREATE TABLE usage_entry (
        id TEXT PRIMARY KEY,
        firearm_id TEXT NOT NULL REFERENCES firearm(id),
        session_id TEXT REFERENCES session(id),
        group_id TEXT REFERENCES shot_group(id),
        setup_revision_id TEXT REFERENCES setup_revision(id),
        source TEXT NOT NULL CHECK (source IN ('group', 'unscored', 'session-residual', 'prior-estimate')),
        rounds INTEGER CHECK (rounds IS NULL OR rounds >= 0),
        quality TEXT NOT NULL CHECK (quality IN ('exact', 'estimated', 'unknown')),
        time REAL NOT NULL,
        time_precision TEXT NOT NULL CHECK (time_precision IN ('exact', 'day')),
        time_zone TEXT NOT NULL,
        notes TEXT,
        created_at REAL NOT NULL,
        CHECK ((quality = 'unknown') = (rounds IS NULL)),
        CHECK ((source = 'group') = (group_id IS NOT NULL))
    );
    -- Rounds for a group are stored exactly once.
    CREATE UNIQUE INDEX usage_entry_one_per_group ON usage_entry(group_id) WHERE group_id IS NOT NULL;
    CREATE INDEX usage_entry_firearm ON usage_entry(firearm_id, time);

    CREATE TABLE care_event (
        id TEXT PRIMARY KEY,
        firearm_id TEXT REFERENCES firearm(id),
        kind TEXT NOT NULL CHECK (kind IN ('cleaned', 'inspected', 'serviced', 'part-replaced', 'other')),
        scope TEXT NOT NULL CHECK (scope IN ('firearm', 'partial', 'accessories-only')),
        performed_at REAL NOT NULL,
        precision TEXT NOT NULL CHECK (precision IN ('exact', 'day')),
        time_zone TEXT NOT NULL,
        visit_id TEXT,
        notes TEXT,
        provider TEXT,
        created_at REAL NOT NULL
    );

    CREATE TABLE care_event_item (
        care_event_id TEXT NOT NULL REFERENCES care_event(id) ON DELETE CASCADE,
        accessory_id TEXT NOT NULL REFERENCES accessory(id),
        PRIMARY KEY (care_event_id, accessory_id)
    );

    CREATE TABLE care_order (
        usage_entry_id TEXT NOT NULL REFERENCES usage_entry(id) ON DELETE CASCADE,
        care_event_id TEXT NOT NULL REFERENCES care_event(id) ON DELETE CASCADE,
        usage_came TEXT NOT NULL CHECK (usage_came IN ('before', 'after')),
        PRIMARY KEY (usage_entry_id, care_event_id)
    );

    CREATE TABLE reminder (
        id TEXT PRIMARY KEY,
        firearm_id TEXT REFERENCES firearm(id),
        accessory_id TEXT REFERENCES accessory(id),
        title TEXT NOT NULL,
        basis TEXT NOT NULL,
        state TEXT NOT NULL,
        completed_by TEXT REFERENCES care_event(id),
        created_at REAL NOT NULL
    );

    CREATE TABLE expense (
        id TEXT PRIMARY KEY,
        amount_minor INTEGER NOT NULL,
        currency TEXT NOT NULL,
        category TEXT NOT NULL,
        incurred_at REAL,
        notes TEXT,
        created_at REAL NOT NULL
    );

    CREATE TABLE expense_link (
        expense_id TEXT NOT NULL REFERENCES expense(id) ON DELETE CASCADE,
        entity_type TEXT NOT NULL,
        entity_id TEXT NOT NULL,
        PRIMARY KEY (expense_id, entity_type, entity_id)
    );

    CREATE TABLE audit_event (
        id TEXT PRIMARY KEY,
        batch_id TEXT NOT NULL,
        kind TEXT NOT NULL,
        entity_type TEXT NOT NULL,
        entity_id TEXT NOT NULL,
        field TEXT NOT NULL,
        before_json TEXT,
        after_json TEXT,
        actor TEXT NOT NULL,
        at REAL NOT NULL,
        undoes TEXT
    );
    CREATE INDEX audit_event_batch ON audit_event(batch_id);
    CREATE TRIGGER audit_event_append_only BEFORE UPDATE ON audit_event
    BEGIN SELECT RAISE(ABORT, 'the audit log is append-only'); END;

    -- Progress of batch imports, so an interrupted import resumes without duplicates.
    CREATE TABLE import_job_item (
        job_id TEXT NOT NULL,
        source_key TEXT NOT NULL,
        capture_id TEXT NOT NULL REFERENCES capture(id),
        completed_at REAL NOT NULL,
        PRIMARY KEY (job_id, source_key)
    );
    """

    /// Course of fire per group: slow, timed, rapid or a custom label, and an optional
    /// time limit. Groups recorded before this migration have neither.
    static let v2 = """
    ALTER TABLE shot_group ADD COLUMN fire_type TEXT
        CHECK (fire_type IS NULL OR fire_type IN ('slow', 'timed', 'rapid') OR fire_type GLOB 'custom:?*');
    ALTER TABLE shot_group ADD COLUMN time_limit_s REAL
        CHECK (time_limit_s IS NULL OR time_limit_s > 0);
    """
}
