import Foundation

/// Original photos and attachments as files beside the database.
///
/// Files are named by random identifiers, never by anything describing their content
/// or owner. Originals are written atomically before any database row refers to them,
/// and are never modified.
struct MediaStore {
    let directory: URL

    init(directory: URL) throws {
        self.directory = directory
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    func url(for fileName: String) -> URL {
        directory.appendingPathComponent(fileName, isDirectory: false)
    }

    /// Writes a new file and returns its name.
    func write(_ data: Data) throws -> String {
        let name = UUID().uuidString.lowercased() + ".original"
        #if os(iOS)
        try data.write(to: url(for: name), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        #else
        try data.write(to: url(for: name), options: [.atomic])
        #endif
        return name
    }

    func read(_ fileName: String) throws -> Data {
        try Data(contentsOf: url(for: fileName))
    }

    func remove(_ fileName: String) {
        try? FileManager.default.removeItem(at: url(for: fileName))
    }

    func allFileNames() throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: directory.path).filter { $0.hasSuffix(".original") }
    }
}
