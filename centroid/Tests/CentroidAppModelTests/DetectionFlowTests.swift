import CentroidTestSupport
import Foundation
import Testing
@testable import CentroidAppModel

/// Finding the template and the holes, then reviewing the suggestions before accepting.
@MainActor
@Suite("Hole detection in the marking flow")
struct DetectionFlowTests {
    /// A .22 group on the Letter template: five clear holes and one overlapping pair.
    static let holes: [SyntheticPhoto.Hole] = [
        .init(45, 12), .init(-33, -50), .init(4, 6), .init(-10, -9), .init(20, -24),
        .init(-60, 35), .init(-56.8, 36),
    ]

    func marking(_ f: Fixture, photo: SyntheticPhoto? = nil) throws -> (MarkingModel, ShotGroup) {
        let rifle = f.firearm("Club rifle", chambering: ".22 LR")
        let flow = SessionFlow(app: f.app)
        flow.defaults = CaptureDefaults(firearmID: rifle.id, distance: ShootingDistance(25, .meters)!, expectedShots: 7)
        let saved = try #require(flow.capture(jpeg("rimfire"), source: .camera, capturedAt: nil))
        let size = photo.map { PixelSize(width: Double($0.width), height: Double($0.height)) } ?? SquarePhoto.size
        return (MarkingModel(app: f.app, group: saved.group, capture: saved.capture, imageSize: size), saved.group)
    }

    /// Calibrates from the template's marks placed exactly, at 10 pixels per millimeter.
    func calibrated(_ f: Fixture) throws -> (MarkingModel, ShotGroup) {
        let (m, group) = try marking(f)
        m.beginCalibration(.template(SquarePhoto.template, bull: 0))
        for p in SquarePhoto.markPixels { m.calibration?.place(p) }
        #expect(m.saveCalibration())
        return (m, group)
    }

    func hole(_ x: Double, _ y: Double, count: Int = 1, confidence: Double = 0.9) -> DetectedHole {
        DetectedHole(image: SquarePhoto.pixel(x, y), target: TargetPoint(x: x, y: y), count: count,
                     confidence: confidence, diameterMM: 5.6, contrast: 0.4,
                     note: count > 1 ? "About \(count) shots through one hole" : nil)
    }

    @Test("The template is found, its holes proposed, and nothing is accepted without review")
    func endToEnd() async throws {
        var photo = SyntheticPhoto()
        photo.holes = Self.holes
        let image = photo.render()
        let f = try Fixture()
        let (m, group) = try marking(f, photo: photo)
        #expect(m.holeDiameterMM == 5.6)
        #expect(m.detectionBlocker != nil)
        #expect(await m.findHoles(in: image, imageScale: 1) == nil)

        // The marks are found and saved on the capture as a reversible transform.
        #expect(await m.locateTemplate(in: image, imageScale: 1))
        #expect(m.template == .letterSingleBull)
        #expect(m.calibrationWasFound)
        for (found, truth) in zip(try #require(m.calibration?.points), photo.markPixels) {
            #expect(hypot(found.x - truth.x, found.y - truth.y) < 1.5)
        }
        let capture = try #require(try f.app.store.captures(group: group.id).first)
        #expect(capture.transform?.templateCode == PrintedTemplate.letterSingleBull.code)
        #expect(m.detectionBlocker == nil)

        let added = try #require(await m.findHoles(in: image, imageScale: 1))
        #expect(added == m.marks.count)
        #expect(m.marks.allSatisfy { $0.isSuggested })
        #expect(m.marks.map(\.count).reduce(0, +) == 7)
        for truth in Self.holes.prefix(5) {
            let near = m.marks.compactMap { m.target(of: $0) }.min { $0.distance(to: truth.center) < $1.distance(to: truth.center) }
            #expect(try #require(near).distance(to: truth.center) < 0.5, "hole at \(truth.center)")
        }
        // The overlapping pair needs a decision; the rest are clear.
        #expect(m.undecidedCount == 2)
        #expect(m.suggestionCount == 7)

        // The raw proposals are stored as their own candidate, untouched by review.
        let run = try #require(m.detection)
        #expect(run.algorithm == "contrast-blob")
        #expect(run.proposed == 7)
        let proposals = try f.app.store.observations(analysis: run.analysisID)
        #expect(proposals.count == 7)
        #expect(proposals.allSatisfy { $0.review == .proposed && $0.confidence != nil })

        // Accepting waits until the pair is decided.
        #expect(m.acceptBlocker?.contains("2 suggested holes") == true)
        #expect(!m.accept())
        #expect(try f.app.store.acceptedAnalysis(group: group.id) == nil)

        let pair = m.marks.filter(\.needsDecision)
        m.confirm(pair[0].id)
        m.confirm(pair[1].id)
        #expect(m.acceptBlocker == nil)
        // One clear suggestion turned down: kept as a decision, not a shot.
        let declined = try #require(m.marks.first { $0.isSuggested })
        m.remove(declined.id)
        #expect(m.rejections.count == 1)
        #expect(m.shotCount == 6)
        #expect(m.accept())

        let card = try f.app.store.scorecard(group.id)
        let accepted = try #require(card.analysis)
        #expect(accepted.algorithm == "manual")
        #expect(card.evaluation.located == 6)
        #expect(card.evaluation.pending == 0)
        #expect(card.marks.count == 6)
        let proposalIDs = Set(proposals.map(\.id))
        #expect(card.observations.allSatisfy { $0.priorObservationID.map(proposalIDs.contains) == true })
        let rejected = card.observations.filter { $0.review == .rejected }
        #expect(rejected.count == 1)
        #expect(rejected.first?.priorObservationID == declined.origin)
        #expect(card.score != nil)
        // The detector's own result is still there, unchanged.
        #expect(try f.app.store.observations(analysis: run.analysisID) == proposals)

        // Reopening shows the accepted marks, the decision, and no new search.
        let reopened = MarkingModel(app: f.app, group: card.group, capture: capture, imageSize: m.imageSize)
        #expect(reopened.marks.count == 6)
        #expect(reopened.suggestionCount == 0)
        #expect(reopened.rejections.count == 1)
        #expect(reopened.detection?.analysisID == run.analysisID)
        #expect(reopened.calibrationWasFound == false)
    }

    @Test("A search again skips holes already marked or turned down and replaces untouched suggestions")
    func searchingAgain() throws {
        let f = try Fixture()
        let (m, group) = try calibrated(f)
        let manual = m.add(at: SquarePhoto.pixel(0, 0))

        #expect(m.propose([hole(0.5, 0), hole(20, 0), hole(-20, 0), hole(0, 20, count: 2, confidence: 0.5)],
                          algorithm: "test", version: "1") == 3)
        #expect(m.marks.count == 4)
        #expect(m.marks[0].id == manual.id && !m.marks[0].isSuggested)
        #expect(m.suggestionCount == 3)
        #expect(m.undecidedCount == 1)

        let left = try #require(m.marks.first { abs((m.target(of: $0)?.x ?? 0) + 20) < 1e-6 })
        m.remove(left.id)
        #expect(m.rejections.count == 1)

        #expect(m.propose([hole(20.3, 0), hole(-20.2, 0), hole(0, 20, count: 2, confidence: 0.5)],
                          algorithm: "test", version: "1") == 2)
        #expect(m.marks.count == 3)
        #expect(m.rejections.count == 2)
        #expect(abs((m.target(of: m.marks[1])?.x ?? 0) - 20.3) < 1e-6)

        m.undo()
        #expect(m.marks.count == 3)
        #expect(abs((m.target(of: m.marks[1])?.x ?? 0) - 20) < 1e-6)
        #expect(m.rejections.count == 1)
        m.redo()
        #expect(m.rejections.count == 2)

        #expect(m.confirmClearSuggestions() == 1)
        #expect(m.suggestionCount == 1)
        #expect(m.undecidedCount == 1)
        #expect(m.nextUndecided?.count == 2)
        #expect(!m.accept())

        // Setting the count is a decision too.
        let pair = try #require(m.nextUndecided)
        m.setCount(pair.id, 2)
        #expect(m.undecidedCount == 0)
        #expect(m.accept())

        let card = try f.app.store.scorecard(group.id)
        #expect(card.evaluation.located == 2)
        #expect(card.evaluation.unlocated == 2)
        #expect(!card.evaluation.needsCalibration)
        #expect(card.observations.filter { $0.review == .rejected }.count == 2)
        #expect(try f.app.store.analyses(group: group.id).filter { $0.algorithm == "test" }.count == 2)
        // The overlapping hole keeps its center on the target, but it is not measured.
        let overlap = try #require(card.marks.first { $0.count == 2 })
        #expect(overlap.target != nil)
        #expect(card.score?.unresolved == 2)
    }

    @Test("Moving a suggestion confirms it and drops the detector's confidence")
    func movingConfirms() throws {
        let f = try Fixture()
        let (m, _) = try calibrated(f)
        m.propose([hole(10, 10, confidence: 0.3)], algorithm: "test", version: "1")
        let s = try #require(m.marks.first)
        #expect(s.needsDecision)
        #expect(s.concern == "Faint or irregular")
        m.nudge(s.id, dx: 2, dy: 0)
        #expect(!m.marks[0].isSuggested)
        #expect(m.marks[0].confidence == nil)
        #expect(m.marks[0].origin == s.origin)
        // Removing a mark a person placed or moved records nothing.
        m.remove(s.id)
        #expect(m.rejections.isEmpty)
    }

    @Test("Saved for later, suggestions stay suggestions and decisions are kept")
    func savedForLater() throws {
        let f = try Fixture()
        let (m, group) = try calibrated(f)
        m.propose([hole(10, 0), hole(-10, 0), hole(0, 10), hole(0, -10, count: 2, confidence: 0.4)], algorithm: "test", version: "1")
        m.confirm(m.marks[0].id)
        m.remove(m.marks[1].id)
        m.add(at: SquarePhoto.pixel(30, 30))
        m.saveForLater()
        #expect(try f.app.store.acceptedAnalysis(group: group.id) == nil)

        let capture = try #require(try f.app.store.captures(group: group.id).first)
        let resumed = MarkingModel(app: f.app, group: group, capture: capture, imageSize: SquarePhoto.size)
        #expect(resumed.marks.count == 4)
        #expect(resumed.marks.map(\.isSuggested) == [false, true, true, false])
        #expect(resumed.marks.map(\.needsDecision) == [false, false, true, false])
        #expect(resumed.marks[1].confidence == 0.9)
        #expect(resumed.marks[0].origin == m.marks[0].origin)
        #expect(resumed.rejections.count == 1)
        #expect(resumed.detection?.proposed == 4)
        #expect(!resumed.accept())
    }

    @Test("A plain sheet is searched inside its edges")
    func sheetSearch() throws {
        let f = try Fixture()
        let (m, _) = try marking(f)
        m.beginCalibration(.letter)
        for p in [ImagePoint(x: 0, y: 0), ImagePoint(x: 2159, y: 0), ImagePoint(x: 2159, y: 2794), ImagePoint(x: 0, y: 2794)] {
            m.calibration?.place(p)
        }
        let search = try #require(m.holeSearch(imageScale: 2))
        #expect(search.design == nil)
        #expect(search.imageScale == 2)
        #expect(search.region.contains(TargetPoint(x: 100, y: 130)))
        #expect(!search.region.contains(TargetPoint(x: 106, y: 0)))
        m.holeDiameterMM = nil
        #expect(m.holeSearch(imageScale: 1) == nil)
        #expect(m.detectionBlocker == "Enter the hole diameter first.")
    }
}
