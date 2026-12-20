# Centroid

Centroid is the private photographic journal for paper-target sports described in the v1.0
product and engineering specification: an offline iPhone app over a tested Swift package.

```
Package.swift                  the engine (Swift package)
Sources/CentroidMeasure        geometry, calibration, printed templates, metrics, scoring, hole detection
Sources/CentroidCore           setup history, usage ledger, care, reminders, filters
Sources/CentroidStore          SQLite, original media, sealed private fields, export, backup
Sources/CentroidAppModel       every screen's state and actions (@Observable, no UI framework)
App/Centroid.xcodeproj         the iPhone app (SwiftUI)
App/Centroid/                  its views, camera, Keychain, Face ID, notifications
Tests/CentroidTestSupport      synthetic target photos for the detection tests (no product)
```

| Module | What it holds | I/O |
| :- | :- | :- |
| `CentroidMeasure` | Target coordinates, homography calibration, printed templates and their printed design, template location, hole detection, group metrics, ring scoring, distance units | None |
| `CentroidCore` | Records and rules: setup revisions, installation history, setup-change planning, usage ledger, care, reminders, expenses, analytics filters | None |
| `CentroidStore` | SQLite schema and migrations, original media, sealed private fields, audit log, CSV export, backup and restore, Keychain key | SQLite and files |
| `CentroidAppModel` | Session flow, marking and calibration, journal, analytics, collection, group corrections, privacy lock, data transfer, template PDF | Through the store |

## Running the app

1. Open `App/Centroid.xcodeproj` in **Xcode 16 or later**. It references this package as a
   local package (`..`) and resolves `swift-crypto` on first open.
2. Choose your team under Signing & Capabilities and change the bundle identifier
   (`com.example.centroid`).
3. Run on an iPhone with iOS 17 or later. The camera needs a device; everything else,
   including importing photos, works in the Simulator.

The app asks for nothing at launch. It requests the camera when you first open Scan, Face
ID when you turn on the lock or reveal private details, and notifications when you create
a dated reminder. Denying any of them leaves the rest working.

## Testing the engine

```
swift test
```

117 tests in 23 suites, on Linux or macOS. They cover the spec's acceptance gates and
regression tests, and every screen model: capture and session close, marking with undo,
template and sheet-corner calibration, finding the template and the holes in rendered
photos, reviewing suggestions, corrections and undo, journal search, analytics
exclusions, course-of-fire tags, care visits, reminders, archive, private details, the
privacy lock, CSV export, backup and restore, migration from an earlier schema, and the
printable PDF.

`CENTROID_SWEEP=1 swift test --filter DetectionSweep` runs the detector over 24 random
synthetic groups and prints its error and miss rates (about a minute).

## Status

**Built:** Release A in full (offline collection, photos, setup revisions, care, usage,
manual marks, distance, CSV and backup), plus from Release B the printable Letter and A4
templates, calibration with a print-scale check, automatic template location and hole
detection with review, the review queue and trends.

**Detection is validated on synthetic photos only.** The 95% precision and recall gate in
§10 is still a goal: it needs a set of real, hand-marked photos, which this repository
doesn't have yet. See [Hole detection](#hole-detection) for what was measured.

**Not verified on a device.** The SwiftUI target was written without access to a Mac, so it
has not been compiled or run. Everything it calls is in `CentroidAppModel` and is tested;
the views themselves are thin. Expect a round of compile fixes on first build.

**Not built:** a trained (Core ML) detector, repeat photos of one sheet, A/B comparisons,
match records, PDF reports, private sync and the permanent-deletion flow. The model already
has places for them: a `HoleDetecting` protocol, versioned analyses and candidates, sheets
and bulls, template codes, and official scores kept separate from estimates.

## The app

| Tab | What it does | Model |
| :- | :- | :- |
| Today | Empty-state "Scan a target" / "Add a firearm"; resume; review queue; upcoming care | `TodayModel` |
| Journal | Sessions by month with photo previews, distance, setup and course-of-fire badges; search; batch import from Photos; CSV export | `JournalModel` |
| Scan | Defaults as chips (firearm, setup, distance, course of fire, ammunition, shots, location), one tap to start; camera with framing guide; Photos picker; setup strip; "Saved · safe to close"; setup change with scope and preview; session close | `SessionFlow` |
| Analytics | One distance at a time, optionally one course of fire; mean-radius trend with tap-to-open; scores; shot distribution on a fixed square scale; excluded counts | `AnalyticsModel` |
| Collection | Firearm gallery and accessories; firearm detail with counters that open their records, setup, care, reminders, photos, masked private details, history, archive | `CollectionModel`, `FirearmDetailModel` |

Marking (`MarkingModel`): tap to add numbered marks, drag to move with a magnified inset so
the photo stays visible, arrow buttons and VoiceOver actions as alternatives to gestures, a
per-hole count for overlaps, confirmed misses, undo and redo, and a live preview. Physical
measurements and scores appear only after calibrating from a Centroid template's four
marks or a known sheet's corners. Accepting saves a new analysis; correcting later saves
another one based on it, and the earlier one is kept.

When a photo opens, the app looks for a Centroid template's four marks and calibrates from
them, then looks for holes. What it finds appears as dashed, numbered suggestions. Clear
ones can be confirmed together; ones that need a decision (overlaps, odd shapes, faint
holes, holes cut off at the edge of the search) are drawn in the accent color with a "?"
and must be confirmed, corrected or removed before the result can be accepted. Moving a
suggestion or setting its shot count confirms it; "Not a hole" turns it down. A plain sheet
calibrated by its corners is searched too, without knowledge of what is printed on it.

## Hole detection

Two steps, both in `CentroidMeasure` with no image framework, so they run and are tested on
Linux. The app hands them an upright grayscale copy of the photo, at most 2000 pixels on its
long side, and positions come back in the original photo's pixels.

**Finding the template** (`TemplateLocator`). Dark blobs with a light center, like the
registration marks, are found with a local threshold. Every plausible set of four is tried
in each of its four orientations against each template, and scored by how well the photo
agrees with the printed rings, black and numbers under that calibration. The best match
above 0.6 correlation wins; this tells Letter from A4 and an upside-down page from an
upright one. Marks found in the downsampled copy land within about 2 original pixels.

**Finding holes** (`ContrastHoleDetector`, algorithm `contrast-blob`, version 1). The photo
is resampled into target millimeters at a resolution set by the hole size. With a template,
the printed design says which areas are paper and which are ink; ring lines, numbers and the
edge of the black are left out rather than guessed. On a plain sheet, ink is inferred from
the photo and thin lines are masked. Each tone gets a background level from local medians,
which handles uneven light. A hole is a compact patch departing from its background in
either direction, so it shows on white paper with a dark backing and in the black with a
light one. Patches are kept by contrast, area, fill and width; the number of shots is
estimated from area, and overlapping holes are split only when they form separate lobes.
Otherwise one mark holds the count and no positions are invented. Confidence combines
contrast, size, fill, roundness and closeness to the edge of the search. Anything at or
below 0.5, and every overlap, needs a person's decision.

**What was measured**, on 24 random synthetic groups (181 .22 shots) with perspective,
uneven light, blur, noise and five backing shades:

| | |
| :- | :- |
| Shots missed | 15 of 181. 12 of them were on white paper with a white backing, where a hole barely shows |
| False holes | 1 |
| Position error, holes clear of others | median 0.11 mm, 95th percentile 0.43 mm, max 1.32 mm (49 holes) |
| Clear holes more than 0.5 mm off | all flagged for a decision |
| Touching holes flagged for a decision | 113 of 121 |

Real photos will be harder: torn paper, shadows inside holes, glare and creases are not
modeled. Photographing the target on something dark helps most, and the app says so when a
search finds nothing or leaves holes unclear.

**Records.** Each search is saved as its own candidate analysis with the detector's name and
version, the hole size, the target and the scoring rule, and its proposals as `proposed`
observations with their confidence. The accepted result is a separate analysis: every mark
that came from a proposal links to it, and proposals turned down are saved as `rejected`,
linked the same way. The detector's own result is never edited, so a later detector can be
compared with what a person accepted. A trained model can replace the detector through
`HoleDetecting` without changing any of this.

Privacy: Face ID or passcode lock with a timeout, a cover in the app switcher, private
details revealed only after authentication, notifications that never name a firearm, shared
photos re-encoded without EXIF or GPS, and a Keychain field key that never leaves the device.

## Spec to code

| Spec | Where | Test |
| :- | :- | :- |
| §04 Group owns an immutable setup revision, pinned at capture | `ShotGroup.setup`, `CentroidStore.recordGroup`, triggers in `Schema.v1` | `twoSetupExample`, `backfilledGroupPinsHistoricalSetup`, `immutability` |
| §04 Combination key, difference summary | `SetupRevision.combinationKey`, `SetupDifference` | `summary`, `combinationKey` |
| §04 From next group / This group only / Selected previous groups | `SetupPlanner.plan` | `thisGroupOnly`, `selectedPreviousGroups` |
| §04 Accessory moves between firearms, prompt before closing | `Installations`, `SetupPlanningError.installationConflict` | `accessoryMove`, `historicalAccessoryConflict` |
| §04 Backdated change suggests, never reassigns | `SetupChangePlan.suggestedGroups` | `backdated` |
| §04 Reversible corrections with before/after | `correctSetups`, `undo`, `audit_event` | `retroactiveCorrection` |
| §04 Imports propose the revision in effect, else Unknown | `ImportProposal.setup` | `importProposal` |
| §05 Rounds stored once per group, confirmed residual only | `usage_entry_one_per_group`, `reconcile`, `confirmResidual` | `usageCase`, `oneUsagePerGroup`, `rescoring` |
| §05 Exact / estimated / unknown; "at least N recorded" | `RoundCount` | `counts` |
| §05 Only full cleanings reset the clock; same-day order asked | `CareEvent.isFullCleaning`, `CareLedger` | `cleaningDate`, `sameDayOrdering` |
| §05 Acknowledge, snooze, complete are separate | `ReminderState` | `reminders` |
| §06 Originals saved first; duplicates flagged, never discarded | `ingestPhoto` | `usageCase`, `degradedPermissions` |
| §06 Interrupted batch import resumes without duplicates | `importBatch`, `import_job_item` | `interruptedImport` |
| §06 Reanalysis is a candidate; concurrent accepts keep both | `addAnalysis`, `accept(_:replacing:)` | `rescoring`, `concurrentEdits` |
| §07 Metrics, n − 1, undefined below two | `GroupMetrics` | `specFixture`, `singleMark`, `sampleSD` |
| §07 10 yd ≠ 10 m; unknown distance excluded, with counts | `ShootingDistance`, `GroupFilter` | `distances`, `distanceFilter` |
| §08 SQLite with migrations, foreign keys, transactions | `Database`, `Schema` | `newerSchema`, `pinnedRevisionMatchesFirearm` |
| §09 Private fields sealed; ordinary exports exclude them | `FieldSealer`, `exportCSV` | `standardExportIsPrivate`, `sealedContext` |
| §09 Private backup with passphrase; restore preview, idempotent | `writeBackup`, `previewRestore`, `restore` | `privateBackup`, `twoSetupExample`, `exportAndBackupRoundTrip` |
| §01 Capture saved before review; defaults as chips; resume | `SessionFlow` | `captureIsSavedBeforeReviewAndPinsTheActiveSetup`, `reopeningResumesTheOpenSessionWithItsDefaults` |
| §01 Close reconciles by firearm, never requires resolving photos | `SessionFlow.closeSummary`, `close` | `closingCountsRoundsAndLeavesUnreviewedPhotosQueued` |
| §06 Marks: add, move, remove, undo, overlap counts, misses, discrepancy kept | `MarkingModel` | `editingIsUndoableAndCountsOverlapsAndMisses` |
| §06 No physical measurement until calibrated; transform stored | `MarkingModel`, `CalibrationDraft` | `uncalibratedMarksCountShotsButMeasureNothing`, `paperCornerCalibrationIsRestoredOnReopen` |
| §06 Letter and A4 PDFs with registration marks, scale bar, code | `TemplatePDF` | `templatePDFIsAValidOnePageDocumentAtActualSize` |
| §09 Lock, app-switcher cover | `PrivacyLock` | `privacyLockObscuresAndRelocksAfterTimeout` |
| §06 Template found from its marks; orientation and paper size told apart | `TemplateLocator` | `letter`, `a4`, `orientation`, `downsampled`, `noTemplate` |
| §06 Holes proposed with confidence and review state; overlaps never invent positions | `ContrastHoleDetector`, `DetectedHole` | `mixedTones`, `stackedHoles`, `noFalseHoles`, `plainSheet` |
| §06 Ambiguous holes need a person's decision before accepting | `MarkingModel.acceptBlocker`, `Mark.needsDecision` | `endToEnd`, `searchingAgain` |
| §08 Detections, corrections, analysis and rule versions kept; replaceable detector | `MarkingModel.propose`, `ObservationDraft.priorObservationID`, `HoleDetecting` | `endToEnd`, `savedForLater` |
| Course of fire per target (slow, timed, rapid, custom; time limit) | `FireType`, `ShotGroup.fireType`, `Schema.v2`, `GroupFilter.fireType` | `migratesVersionOne`, `fireTypeShowsAsAChipAndCarriesForward`, `analyticsFiltersByCourseOfFireAndCountsWhatItLeavesOut` |

The tests were checked by injecting bugs (scorecards reading the live firearm name, partial
cleanings resetting the clock, import jobs not resuming, groups pinning the latest setup,
historical conflicts ignored, population SD, CSV header drift). Every one makes the suite fail.

## Decisions the spec left open

1. **Print-scale check.** Registration marks shrink along with everything else when a
   printer scales to fit, so a scale bar measured against them always looks correct.
   `PrintedTemplate.printScale` measures the marks against the paper's physical corners
   instead. The printed bar is kept for a ruler check.
2. **"Selected previous groups"** applies only the changed slots onto each selected group's
   own revision, so a fix made today does not overwrite parts that were different back
   then. The change also stays active from the next group on, and unselected groups in the
   same period are suggested for review.
3. **"This group only"** records the change at the group's time and a restore revision one
   second later, so the installation history stays accurate.
4. **Same distance** means the same physical distance to the centimeter: 10 yd and 30 ft
   compare together, while 10 yd and 10 m stay separate. Each group keeps the value and unit
   as entered.
5. **Combination keys** ignore labels and settings notes, so renaming an accessory or noting
   a re-zero does not split a recurring combination.
6. **Moving an accessory** marks its old slot as `absent` on the firearm it left. The prompt
   that asks for confirmation is also where the UI should offer a replacement.
7. **Backups vs exports.** CSV exports drop serials, receipts, venue, notes, provider and
   equipment photos. A standard backup is for restoring your own data, so it keeps venue,
   notes and equipment photos, but drops private details and receipts. A private backup adds
   those back and encrypts every file with scrypt and AES-GCM.
8. **Image coordinates** are pixels of the original photo as displayed upright, with its EXIF
   orientation applied. The original file is never rotated or re-encoded.
9. **Imported photos** arrive in the review queue without a session. Opening one files it,
   unassigned and with distance unknown, under a closed session for its capture day, so a
   batch from one range trip lands together.
10. **Batch import jobs** are identified by the set of photos chosen, so choosing the same
    photos again after an interruption resumes the job instead of importing twice.
11. **Notifications** cover dated reminders only and say "A maintenance reminder is due."
    Round-count reminders show in Today when due.
12. **Course of fire** is a tag on each group (target): slow, timed or rapid fire, or the
    shooter's own label ("Sustained", "Stage 3"), with an optional time limit in seconds.
    It is not equipment history, so retagging never touches the pinned setup and is not a
    setup change. Typed labels that name a standard kind become that kind, and a custom
    label typed in another case takes the spelling already used, so one tag is never split
    in two. It carries to the next target like distance does. In Analytics it narrows the
    series, and groups left out for having no course of fire, or another one, are counted
    on separate lines. Groups recorded before the tag existed have none.
13. **Accepting confirms clear suggestions.** Pressing Accept is a review of what is on
    screen, so suggestions the detector was clear about are saved as confirmed, linked to
    the proposal. Suggestions that need a decision block Accept until each is confirmed,
    corrected or removed; the screen says how many are left.
14. **A hole holding several shots keeps its center on the target.** The individual shots
    have no positions and are not measured or scored by position, but the hole itself is
    located, and an observation with no target still means only "not calibrated".
15. **A search after corrections respects them.** Searching again skips holes already
    confirmed and spots already turned down, and replaces only suggestions nobody touched.
    Removing a suggestion records the decision; removing a mark a person placed or moved
    records nothing.
16. **A template found automatically** is saved on the photo like one placed by taps, as a
    reversible transform, and the screen asks for a glance at the four marks. Choosing a
    calibration by hand always takes precedence.
