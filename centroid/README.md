# Centroid core

The offline engine behind Centroid, the private photographic journal for paper-target
sports described in the v1.0 product and engineering specification. It is a Swift package
with no UI, and the SwiftUI iPhone client will build on it.

| Module | What it holds | I/O |
| :- | :- | :- |
| `CentroidMeasure` | Target coordinates, homography calibration, printed templates, group metrics, ring scoring, distance units | None |
| `CentroidCore` | Records and rules: setup revisions, installation history, setup-change planning, usage ledger, care, reminders, expenses, analytics filters | None |
| `CentroidStore` | SQLite schema and migrations, original media, sealed private fields, audit log, CSV export, backup and restore | SQLite and files |

Requires Swift 5.10 or later, iOS 17 or macOS 14. Dependency: `swift-crypto` 4.x, which
uses CryptoKit on Apple platforms.

```
swift test
```

## Status

This covers the data and rules for **Release A (personal alpha)**: offline collection,
photos, setup revisions, care, usage, manual marks, distance, CSV and backup. The spec's
ship gate for that release is green: the two-setup example and the usage test case both pass
live, after a restart, and after restoring a backup onto a fresh device.

Not built yet:

- **The SwiftUI app.** It needs Xcode on a Mac. The store is designed to sit behind an actor
  that the views call.
- **The Keychain `KeyProvider`.** `EphemeralKeyProvider` stands in for it in tests. The real
  one should store a 256-bit key as `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`.
- **Release B and C features:** PDF generation, the hole detector, the review UI,
  comparisons, match records, sync and the permanent-deletion flow. The model already has
  places for them: versioned analyses and candidates, template codes, and official scores
  kept separate from estimates.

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
| §09 Private backup with passphrase; restore preview, idempotent | `writeBackup`, `previewRestore`, `restore` | `privateBackup`, `twoSetupExample` |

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
