import Foundation

/// Manages only SHADY SKIN's own data. No Serato files are accessed.
public struct ThemeRepository {
    public let root: URL
    private let fm = FileManager.default
    private var current: URL { root.appendingPathComponent("current.shadyskin") }
    private var history: URL { root.appendingPathComponent("History", isDirectory: true) }

    public init(root: URL) { self.root = root }

    public func readFile(_ url: URL) throws -> Theme {
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true else { throw ThemeError.unsafeFile }
        guard let size = values.fileSize, size <= Theme.maxFileBytes else { throw ThemeError.tooLarge }
        return try Theme.decode(Data(contentsOf: url))
    }

    public func loadCurrent() throws -> Theme? {
        guard fm.fileExists(atPath: current.path) else { return nil }
        return try readFile(current)
    }

    /// Write a backup before replacing the current document.
    /// The app updates its in-memory state only after this returns successfully.
    public func commit(_ next: Theme, preserving draft: Theme? = nil) throws {
        let encoded = try next.encoded()
        try fm.createDirectory(at: history, withIntermediateDirectories: true)
        let previous = try loadCurrent()
        if let previous, previous != next { try snapshot(previous) }
        if let draft, draft != next, draft != previous { try snapshot(draft) }
        try encoded.write(to: current, options: .atomic)
    }

    public func export(_ theme: Theme, to url: URL) throws {
        // User-selected destinations only; refuse symlinks and internal app storage.
        let destination = url.standardizedFileURL.resolvingSymlinksInPath()
        let ownRoot = root.standardizedFileURL.resolvingSymlinksInPath().path
        guard !destination.pathComponents.contains(where: { $0.lowercased().hasSuffix(".app") }) else { throw ThemeError.unsafeFile }
        guard destination.path != ownRoot, !destination.path.hasPrefix(ownRoot + "/"),
              url.pathExtension.lowercased() == "shadyskin" else { throw ThemeError.unsafeFile }
        try theme.encoded().write(to: url, options: .atomic)
    }

    private func snapshot(_ theme: Theme) throws {
        let file = history.appendingPathComponent(UUID().uuidString + ".shadyskin")
        try theme.encoded().write(to: file, options: .atomic)
    }

    public func backups() throws -> [Backup] {
        guard fm.fileExists(atPath: history.path) else { return [] }
        let urls = try fm.contentsOfDirectory(at: history,
                                               includingPropertiesForKeys: [.creationDateKey, .contentModificationDateKey],
                                               options: [.skipsHiddenFiles])
        // Read metadata only; load full image data only for a requested backup.
        return urls.compactMap { url in
            guard url.pathExtension == "shadyskin",
                  UUID(uuidString: url.deletingPathExtension().lastPathComponent) != nil,
                  let values = try? url.resourceValues(forKeys: [.creationDateKey, .contentModificationDateKey])
            else { return nil }
            let date = values.creationDate ?? values.contentModificationDate ?? .distantPast
            return Backup(id: url.deletingPathExtension().lastPathComponent, date: date,
                          name: String(url.deletingPathExtension().lastPathComponent.prefix(8)))
        }.sorted { $0.date > $1.date }
    }

    public func loadBackup(id: String) throws -> Theme {
        guard UUID(uuidString: id) != nil else { throw ThemeError.unsafeFile }
        return try readFile(history.appendingPathComponent(id + ".shadyskin"))
    }
}
