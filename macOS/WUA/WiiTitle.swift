import Foundation

private final class TitleXML: NSObject, XMLParserDelegate {
    var values = [String: String]()
    private var text = ""

    static func read(_ url: URL) throws -> [String: String] {
        let attributes = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey])
        guard attributes.isRegularFile == true, attributes.isSymbolicLink != true,
              let size = attributes.fileSize, size <= 2_097_152 else {
            throw ConversionError(tr("Ungültige Metadaten in %@.", url.lastPathComponent))
        }
        let data = try Data(contentsOf: url)
        guard let xml = String(data: data, encoding: .utf8), !xml.contains("<!DOCTYPE") else {
            throw ConversionError(tr("Nicht unterstütztes XML in %@.", url.lastPathComponent))
        }
        let delegate = TitleXML()
        let parser = XMLParser(data: data)
        parser.shouldResolveExternalEntities = false
        parser.delegate = delegate
        guard parser.parse() else { throw ConversionError(tr("Fehlerhaftes XML in %@.", url.lastPathComponent)) }
        return delegate.values
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) { text = "" }
    func parser(_ parser: XMLParser, foundCharacters string: String) { text += string }
    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        values[elementName] = text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

struct WiiTitle: Sendable {
    enum Kind: String, Sendable { case game = "00050000", update = "0005000e", dlc = "0005000c" }

    let folder: URL
    let titleID: String
    let kind: Kind
    let version: UInt16
    let region: UInt32
    let name: String
    var family: String { String(titleID.suffix(8)) }
    var archiveRoot: String { "\(titleID)_v\(version)" }
    var regionName: String {
        switch region {
        case 1: "JPN"
        case 2: "USA"
        case 4: "EUR"
        case 16: "CHN"
        case 32: "KOR"
        case 64: "TWN"
        default: "Region \(region)"
        }
    }

    init(folder: URL) throws {
        self.folder = folder
        for dir in ["code", "content", "meta"] {
            let info = try folder.appendingPathComponent(dir).resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            guard info.isDirectory == true, info.isSymbolicLink != true else {
                throw ConversionError(tr("Der Ordner „%@“ fehlt oder ist ein Link.", dir))
            }
        }
        let app = try TitleXML.read(folder.appendingPathComponent("code/app.xml"))
        let meta = try TitleXML.read(folder.appendingPathComponent("meta/meta.xml"))
        // Updates often carry the base ID in meta.xml. Only app.xml identifies the executable title.
        guard let id = app["title_id"]?.lowercased(), id.utf8.count == 16, UInt64(id, radix: 16) != nil,
              let kind = Kind(rawValue: String(id.prefix(8))),
              let version = UInt16(app["title_version"] ?? "", radix: 16) else {
            throw ConversionError(tr("Titel-ID oder Version in code/app.xml nicht unterstützt."))
        }
        if let metadataID = meta["title_id"]?.lowercased(), !metadataID.isEmpty,
           metadataID.suffix(8) != id.suffix(8) {
            throw ConversionError(tr("Die Titel-IDs in app.xml und meta.xml passen nicht zusammen."))
        }
        if kind == .game {
            let code = try FileManager.default.contentsOfDirectory(at: folder.appendingPathComponent("code"),
                                                                   includingPropertiesForKeys: [.isRegularFileKey])
            guard code.contains(where: { $0.pathExtension.lowercased() == "rpx" &&
                (try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true }) else {
                throw ConversionError(tr("Im Grundspiel fehlt die RPX-Datei."))
            }
        }
        titleID = id
        self.kind = kind
        self.version = version
        region = UInt32(meta["region"] ?? "", radix: 16) ?? 0
        let language = AppLanguage.current.resolved.rawValue
        let names = ["shortname_\(language)", "shortname_en", "shortname_de",
                     "longname_\(language)", "longname_en", "longname_de", "product_code"]
        let raw = names.compactMap { meta[$0] }.first { !$0.isEmpty } ?? folder.lastPathComponent
        name = raw.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }
}

struct WUAPlan: Identifiable, Sendable {
    let game: WiiTitle
    let update: WiiTitle?
    let dlc: WiiTitle?
    var id: String { game.titleID }
    var titles: [WiiTitle] { [game, update, dlc].compactMap { $0 } }

    func output(in directory: URL) -> URL {
        let invalid = CharacterSet(charactersIn: "/\\:*?\"<>|").union(.controlCharacters)
        var name = game.name.components(separatedBy: invalid).joined(separator: " ")
            .split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        while name.utf8.count > 160 { name.removeLast() }
        if name.isEmpty || name.hasPrefix(".") { name = "Wii U" }
        let base = "\(name) [\(game.regionName)] [\(id)]"
        var n = 1
        while true {
            let suffix = n == 1 ? "" : " \(n)"
            let candidate = directory.appendingPathComponent(base + suffix + ".wua", isDirectory: false)
            if !FileManager.default.fileExists(atPath: candidate.path) { return candidate }
            n += 1
        }
    }
}

struct WUACatalog: Sendable {
    var titles = [WiiTitle]()
    var problems = [String]()

    static func discover(_ roots: [URL]) throws -> Self {
        var result = Self()
        var stack = roots.map { $0.resolvingSymlinksInPath() }
        var visited = Set<String>()
        let manager = FileManager.default
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isSymbolicLinkKey]
        while let folder = stack.popLast() {
            try Task.checkCancellation()
            guard folder.isFileURL, visited.insert(folder.standardizedFileURL.path).inserted else { continue }
            do {
                let app = folder.appendingPathComponent("code/app.xml")
                if manager.fileExists(atPath: app.path) ||
                    manager.fileExists(atPath: folder.appendingPathComponent("meta/meta.xml").path) {
                    result.titles.append(try WiiTitle(folder: folder))
                    continue
                }
                let children = try manager.contentsOfDirectory(at: folder, includingPropertiesForKeys: Array(keys),
                                                               options: [.skipsHiddenFiles, .skipsPackageDescendants])
                for child in children {
                    let info = try child.resourceValues(forKeys: keys)
                    if info.isDirectory == true && info.isSymbolicLink != true { stack.append(child) }
                }
            } catch {
                result.problems.append("\(folder.lastPathComponent) – \(error.localizedDescription)")
            }
        }
        return result
    }

    func grouped() -> (plans: [WUAPlan], notes: [String]) {
        var plans = [WUAPlan]()
        var notes = problems
        let groups = Dictionary(grouping: titles, by: \.family)
        for key in groups.keys.sorted() {
            let members = groups[key]!.sorted {
                if $0.version == $1.version { return $0.folder.path < $1.folder.path }
                return $0.version > $1.version
            }
            guard let game = members.first(where: { $0.kind == .game }) else {
                notes.append(tr("Kein Grundspiel für %@ gefunden.", key.uppercased()))
                continue
            }
            let compatible = members.filter { $0.region == 0 || game.region == 0 || ($0.region & game.region) != 0 }
            if compatible.count != members.count { notes.append(tr("%@ – abweichende Region übersprungen.", key)) }
            let plan = WUAPlan(game: game, update: compatible.first { $0.kind == .update },
                               dlc: compatible.first { $0.kind == .dlc })
            if compatible.count > plan.titles.count {
                notes.append(tr("%@ – je Typ wird nur die höchste Version verwendet.", key))
            }
            plans.append(plan)
        }
        return (plans, notes)
    }
}

/// Recreate the descriptive outer folders only after the archive has been
/// verified. The WUA root ID is authoritative even if an update's meta.xml
/// declares the base game's ID.
enum RestoredTitleFolders {
    private static let labels: [WiiTitle.Kind: String] = [.game: "Game", .update: "Update", .dlc: "DLC"]

    static func rename(in staging: URL, roots: [String], archive: URL) throws {
        var names = [String: String]()
        var counts = [String: Int]()
        var items = [(folder: URL, id: String, kind: WiiTitle.Kind, version: String)]()
        // Prefer the base game's title over labels such as "Additional Content".
        for root in roots {
            try Task.checkCancellation()
            let id = String(root.prefix(16)).lowercased()
            guard let kind = WiiTitle.Kind(rawValue: String(id.prefix(8))) else { continue }
            let folder = staging.appendingPathComponent(root, isDirectory: true)
            items.append((folder, id, kind, String(root.dropFirst(17)).lowercased()))
            counts[id, default: 0] += 1
        }
        for kind in [WiiTitle.Kind.game, .update, .dlc] {
            for item in items where item.kind == kind {
                try Task.checkCancellation()
                let family = String(item.id.suffix(8))
                guard names[family] == nil,
                      let meta = try? TitleXML.read(item.folder.appendingPathComponent("meta/meta.xml")) else { continue }
                let preferred = ["longname_en", "longname_de", "shortname_en", "shortname_de"]
                let other = meta.keys.filter { $0.hasPrefix("longname_") || $0.hasPrefix("shortname_") }.sorted()
                for key in preferred + other {
                    if let value = meta[key], let name = clean(value) {
                        names[family] = name
                        break
                    }
                }
            }
        }
        let stem = archive.deletingPathExtension().lastPathComponent
        let fallback = clean(stem.replacingOccurrences(
            of: #"(?i)(\s*\[(?:[0-9a-f]{16}|USA|EUR|JPN|KOR|TWN|CHN|Game|Update|DLC)\])+$"#,
            with: "", options: .regularExpression)) ?? "Wii U"
        for item in items {
            try Task.checkCancellation()
            guard let label = labels[item.kind] else { continue }
            let title = names[String(item.id.suffix(8))] ?? fallback
            let version = counts[item.id, default: 0] > 1 ? " [\(item.version)]" : ""
            let component = "\(title)\(version) [\(label)] [\(item.id)]"
            let destination = staging.appendingPathComponent(component, isDirectory: true)
            try DiskFile.publish(item.folder, to: destination)
        }
    }

    static func clean(_ text: String) -> String? {
        let separators = CharacterSet(charactersIn: "/\\:*|<>").union(.controlCharacters).union(.whitespacesAndNewlines)
        let omit = CharacterSet(charactersIn: "'’‘\"“”!?™®©")
        var result = ""
        var space = false
        for scalar in text.precomposedStringWithCanonicalMapping.unicodeScalars {
            if separators.contains(scalar) { space = !result.isEmpty; continue }
            if omit.contains(scalar) || (result.isEmpty && scalar == ".") { continue }
            if space { result.append(" "); space = false }
            result.unicodeScalars.append(scalar)
            if result.utf8.count > 200 { result.removeLast(); break }
        }
        let name = result.trimmingCharacters(in: CharacterSet(charactersIn: " ."))
        return name.isEmpty ? nil : name
    }
}
