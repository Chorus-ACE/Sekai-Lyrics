import Foundation

struct Job {
    struct Asset: Hashable {
        let region: SekaiLocale
        let bundle: String
    }

    let asset: Asset
    var keys: [Key]
    let localFile: URL?

    static func plan(local: [Input], tables: [SekaiLocale: [Vocal]], previous: [Key: String],
                     refresh: Bool) throws -> [Job] {
        let local = local.filter { $0.key.region == .jp }
        let existing = Set(local.map(\.key))
        var queue = local.map {
            Job(asset: Asset(region: $0.key.region, bundle: $0.bundle), keys: [$0.key], localFile: $0.file)
        }
        var positions = [Asset: Int]()
        var seen = Set<Key>()
        let region = SekaiLocale.jp
        for row in tables[region] ?? [] {
            let key = Key(region: region, songID: row.musicId, vocalID: row.id)
            guard seen.insert(key).inserted else { throw MatchError.duplicate(key) }
            let name = row.assetbundleName
            guard row.musicId > 0, row.id > 0, !name.isEmpty, !existing.contains(key) else { continue }
            if !refresh, previous[key] == name { continue }
            let asset = Asset(region: region, bundle: name)
            if let position = positions[asset] {
                queue[position].keys.append(key)
            } else {
                positions[asset] = queue.count
                queue.append(Job(asset: asset, keys: [key], localFile: nil))
            }
        }
        return queue
    }

    /// Keep only its current file on disk.
    func withFile<T>(provider: (String, URL) async throws -> Void,
                     process: (URL) async throws -> T) async throws -> T? {
        if let localFile { return try await process(localFile) }
        let fm = FileManager.default
        let directory = fm.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try fm.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: directory) }
        let file = directory.appending(path: "audio.mp3")
        try await provider(asset.bundle, file)
        guard fm.fileExists(atPath: file.path) else { return nil }
        let values = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true, (values.fileSize ?? 0) > 0 else {
            throw MatchError.invalidInput(asset.bundle)
        }
        return try await process(file)
    }
}
