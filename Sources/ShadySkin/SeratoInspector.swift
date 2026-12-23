import Foundation

/// Read-only installation check. No application resources are copied or patched.
struct SeratoInspector {
    let url: URL
    let version: String
    let build: String
    let identifier: String
    let resourceCounts: [String: Int]
    let candidates: [String]

    var isVersion4: Bool { version.split(separator: ".").first == "4" }

    static func inspect(_ url: URL) throws -> SeratoInspector {
        guard url.pathExtension.lowercased() == "app",
              let bundle = Bundle(url: url),
              let id = bundle.bundleIdentifier,
              id.lowercased().contains("serato"),
              let info = bundle.infoDictionary,
              let version = info["CFBundleShortVersionString"] as? String
        else { throw InspectionError.notSerato }
        let product = (info["CFBundleName"] as? String ?? "") + " " +
            (info["CFBundleDisplayName"] as? String ?? "") + " " + url.deletingPathExtension().lastPathComponent
        let normalized = product.lowercased().filter { $0.isLetter || $0.isNumber }
        guard normalized.contains("seratodjpro") else { throw InspectionError.notSerato }
        let root = url.appendingPathComponent("Contents/Resources", isDirectory: true)
        let fm = FileManager.default
        var counts: [String: Int] = [:]
        var candidates: [String] = []
        if let iterator = fm.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey],
                                        options: [.skipsHiddenFiles, .skipsPackageDescendants]) {
            for case let entry as URL in iterator {
                let values = try? entry.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
                if values?.isSymbolicLink == true { iterator.skipDescendants(); continue }
                guard values?.isRegularFile == true else { continue }
                let ext = entry.pathExtension.lowercased()
                guard ["png", "jpg", "jpeg", "webp", "svg", "icns", "car", "pdf", "json", "xml", "css", "qrc", "rcc"].contains(ext)
                else { continue }
                counts[ext, default: 0] += 1
                let lower = entry.lastPathComponent.lowercased()
                if candidates.count < 80 && ["deck", "vinyl", "skin", "theme", "back", "wallpaper", "waveform"].contains(where: { lower.contains($0) }) {
                    candidates.append(String(entry.path.dropFirst(root.path.count + 1)))
                }
            }
        }
        return SeratoInspector(url: url, version: version,
                               build: info["CFBundleVersion"] as? String ?? "Unknown",
                               identifier: id, resourceCounts: counts, candidates: candidates)
    }

    var report: String {
        let lines = resourceCounts.sorted { $0.key < $1.key }.map { "\($0.key): \($0.value)" }
        return ([
            "SHADY SKIN 0.1.0 — read-only diagnostic",
            "Serato DJ Pro: \(version) (build \(build))",
            "Bundle identifier: \(identifier)",
            "4.x: \(isVersion4 ? "yes" : "no")",
            "Native theme application: NOT implemented / NOT verified",
            "Candidate visual/configuration resources (names only):"
        ] + lines + ["Possible resource names (not a validated mapping):"] + candidates.sorted()).joined(separator: "\n")
    }
}

enum InspectionError: Error { case notSerato }
