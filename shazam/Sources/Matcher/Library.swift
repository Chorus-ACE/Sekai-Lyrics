import Foundation

enum SekaiLocale: String, Codable, CaseIterable {
    case jp, en, tw, cn, kr
    var assetCode: String { self == .tw ? "tc" : rawValue }
}

struct Key: Hashable, Comparable {
    static func < (lhs: Key, rhs: Key) -> Bool {
        (lhs.region.rawValue, lhs.songID, lhs.vocalID) < (rhs.region.rawValue, rhs.songID, rhs.vocalID)
    }

    let region: SekaiLocale
    let songID: Int
    let vocalID: Int
}

struct Vocal: Codable, Hashable {
    let musicId: Int
    let id: Int
    let assetbundleName: String

    static func load(_ region: SekaiLocale) async throws -> [Vocal] {
        guard region == .jp else { throw MatchError.invalidInput(region.rawValue) }
        let url = URL(string: "https://raw.githubusercontent.com/Sekai-World/sekai-master-db-diff/main/musicVocals.json")!
        let (data, response) = try await URLSession.shared.data(from: url)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw MatchError.invalidResponse }
        let rows = try JSONDecoder().decode([Vocal].self, from: data)
        guard !rows.isEmpty else { throw MatchError.invalidResponse }
        return rows
    }
}

struct Input {
    let key: Key
    let bundle: String
    let file: URL

    static func scan(_ directory: URL, load: (SekaiLocale) async throws -> [Vocal] = Vocal.load) async throws -> [Input] {
        let root = directory.standardizedFileURL.resolvingSymlinksInPath()
        let fm = FileManager.default
        let formats = ["mp3", "wav", "ogg", "m4a", "flac", "signature"]
        var seen = Set<Key>()
        var inputs = [Input]()
        func validate(_ path: URL) throws {
            guard path.resolvingSymlinksInPath().pathComponents.starts(with: root.pathComponents) else {
                throw MatchError.invalidInput(path.lastPathComponent)
            }
        }
        func add(_ file: URL, _ key: Key, _ bundle: String) throws {
            try validate(file)
            guard try file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true,
                  key.songID > 0, key.vocalID > 0, !bundle.isEmpty else {
                throw MatchError.invalidInput(file.lastPathComponent)
            }
            guard seen.insert(key).inserted else { throw MatchError.duplicate(key) }
            inputs.append(Input(key: key, bundle: bundle, file: file))
        }
        func children(_ dir: URL) throws -> [URL] {
            try validate(dir)
            return try fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)
        }
        let region = SekaiLocale.jp
        let folder = root.appending(path: region.rawValue)
        let mirror = root.appending(path: "sekai-\(region.assetCode)-assets/music/long")
        let direct = fm.fileExists(atPath: folder.path)
        let mirrored = fm.fileExists(atPath: mirror.path)
        guard direct || mirrored else { return [] }
        let rows = try await load(region)
        var bundles = [Key: String]()
        for row in rows {
            let key = Key(region: region, songID: row.musicId, vocalID: row.id)
            guard bundles.updateValue(row.assetbundleName, forKey: key) == nil else { throw MatchError.duplicate(key) }
            let name = row.assetbundleName
            if mirrored, name.range(of: "^[A-Za-z0-9_-]+$", options: .regularExpression) != nil {
                for ext in formats {
                    let file = mirror.appending(path: "\(name)/\(name).\(ext)")
                    if fm.fileExists(atPath: file.path) { try add(file, key, name) }
                }
            }
        }
        if direct {
            for song in try children(folder) {
                for file in try children(song) where formats.contains(file.pathExtension.lowercased()) {
                    guard let id = Int(song.lastPathComponent), let vocal = Int(file.deletingPathExtension().lastPathComponent)
                    else { throw MatchError.invalidInput(file.lastPathComponent) }
                    let key = Key(region: region, songID: id, vocalID: vocal)
                    guard let bundle = bundles[key] else { throw MatchError.invalidInput(file.lastPathComponent) }
                    try add(file, key, bundle)
                }
            }
        }
        return inputs.sorted { $0.file.path < $1.file.path }
    }
}
