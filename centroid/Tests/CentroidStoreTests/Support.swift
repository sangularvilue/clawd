import CentroidCore
import CentroidMeasure
import Foundation
@testable import CentroidStore

let chicago = TimeZone(identifier: "America/Chicago")!

/// The given local time in Chicago, on 2026-03-14 unless told otherwise.
func at(_ hour: Int, _ minute: Int = 0, day: Int = 14, month: Int = 3) -> Date {
    var c = DateComponents()
    c.year = 2026; c.month = month; c.day = day; c.hour = hour; c.minute = minute
    var cal = Calendar(identifier: .gregorian)
    cal.timeZone = chicago
    return cal.date(from: c)!
}

final class TestClock {
    var now: Date
    init(_ now: Date) { self.now = now }
}

/// A store in a fresh temporary directory, reopenable as if the app had restarted.
final class Harness {
    let directory: URL
    let keys: EphemeralKeyProvider
    let clock: TestClock
    private(set) var store: CentroidStore!

    init(start: Date = at(9), keys: EphemeralKeyProvider = EphemeralKeyProvider()) throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("centroid-tests-" + UUID().uuidString)
        self.keys = keys
        let clock = TestClock(start)
        self.clock = clock
        store = try CentroidStore(directory: directory, keys: keys, clock: { clock.now })
    }

    /// Closes the database and opens it again from disk.
    func restart() throws {
        store = nil
        let clock = self.clock
        store = try CentroidStore(directory: directory, keys: keys, clock: { clock.now })
    }

    /// A second, empty store on another "device" with its own field key.
    static func freshDevice(start: Date) throws -> Harness {
        try Harness(start: start, keys: EphemeralKeyProvider())
    }

    var now: Date {
        get { clock.now }
        set { clock.now = newValue }
    }

    func tempDirectory(_ name: String) -> URL {
        directory.deletingLastPathComponent().appendingPathComponent("centroid-tests-\(name)-" + UUID().uuidString)
    }

    deinit { try? FileManager.default.removeItem(at: directory) }
}

/// Stand-in photo bytes: distinct for distinct names, identical for identical names.
func photo(_ name: String, size: Int = 4096) -> Data {
    var data = Data("JPEG:\(name):".utf8)
    var x: UInt64 = 0x9E37_79B9_7F4A_7C15
    for c in name.unicodeScalars { x = x &* 31 &+ UInt64(c.value) }
    while data.count < size {
        x ^= x << 13; x ^= x >> 7; x ^= x << 17
        data.append(UInt8(truncatingIfNeeded: x))
    }
    return data
}

extension SetupItem {
    static let factoryFront = SetupItem.factory(.frontSight, "Factory front sight")
    static let factoryRear = SetupItem.factory(.rearSight, "Factory rear sight")
    static let originalGrips = SetupItem.factory(.grip, "Original grips")
    static let walnutGrips = SetupItem(slot: .grip, state: .aftermarket, label: "Walnut grips")
}

func shots(_ points: [(Double, Double)]) -> [ObservationDraft] {
    points.map { ObservationDraft.hit(x: $0.0, y: $0.1) }
}
