import Foundation

// A reviewed release identifies an edition on Apple Music. Shazam supplies the track ID at run time.
struct Release: Decodable {
    let region: SekaiLocale
    let songID, vocalID: Int
    let assetBundleName: String
    let appleMusicID: Int
    let title, artist, source: String
    var key: Key { Key(region: region, songID: songID, vocalID: vocalID) }
}

enum Catalog {
    static func request<T: Decodable>(_ type: T.Type, _ url: URL) async throws -> T {
        for attempt in 1...3 {
            do {
                let (bytes, response) = try await URLSession.shared.data(for: URLRequest(url: url, timeoutInterval: 40))
                guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw MatchError.invalidResponse }
                return try JSONDecoder().decode(type, from: bytes)
            } catch {
                try Task.checkCancellation()
                guard attempt < 3 else {
                    print("Failed to read \(url.host ?? "") after \(attempt) attempts")
                    throw error
                }
                try await Task.sleep(for: .seconds(attempt * 4))
            }
        }
        throw MatchError.invalidResponse
    }

    static func lookup(_ ids: [Int]) async throws -> [String: String] {
        let list = ids.map(String.init).joined(separator: ",")
        let url = URL(string: "https://www.shazam.com/services/sd/s/a2st/JP/ja-JP/\(list)")!
        return try await request([String: String].self, url)
    }

    struct Details: Decodable {
        let key, title, subtitle: String

        func confirms(_ row: Release, id: Int) -> Bool {
            key == String(id) && Discovery.norm(title) == Discovery.norm(row.title)
                && Discovery.norm(subtitle) == Discovery.norm(row.artist)
        }
    }

    static func single(_ row: Release) async throws -> Int? {
        let answer = try await lookup([row.appleMusicID])
        guard let key = answer[String(row.appleMusicID)], let id = Int(key), id > 0 else { return nil }
        let url = URL(string: "https://amp.shazam.com/discovery/v5/ja-JP/JP/iphone/-/track/\(id)?shazamapiversion=v3&video=v3")!
        let details = try await request(Details.self, url)
        return details.confirms(row, id: id) ? id : nil
    }

    static func match(_ releases: [Release], tables: [SekaiLocale: [Vocal]], previous: Index,
                      retryMissing: (Release) async throws -> Int? = single,
                      resolve: ([Int]) async throws -> [String: String] = lookup) async throws -> (Index, String) {
        guard previous.version == 1 else { throw MatchError.invalidIndex }
        var bundles = [Key: String]()
        for (region, rows) in tables {
            for row in rows {
                let key = Key(region: region, songID: row.musicId, vocalID: row.id)
                guard bundles.updateValue(row.assetbundleName, forKey: key) == nil else { throw MatchError.duplicate(key) }
            }
        }
        var results = [Key: Recording]()
        for row in previous.matches {
            guard results.updateValue(row, forKey: row.key) == nil else { throw MatchError.duplicate(row.key) }
        }
        var blocked = Set((previous.unmatched ?? []).map(\.key))
        for row in previous.matches where row.source != "catalog" && row.source != "catalog-credits" {
            blocked.insert(row.key)
        }
        var candidates = [Int: Release]()
        var seen = Set<Key>()
        for row in releases {
            guard row.appleMusicID > 0, row.songID > 0, row.vocalID > 0,
                  !row.title.isEmpty, !row.artist.isEmpty, !row.assetBundleName.isEmpty,
                  ["catalog", "catalog-credits"].contains(row.source) else { throw MatchError.invalidIndex }
            guard seen.insert(row.key).inserted else { throw MatchError.duplicate(row.key) }
            guard bundles[row.key] == row.assetBundleName else { continue }
            guard candidates.updateValue(row, forKey: row.appleMusicID) == nil else { throw MatchError.invalidIndex }
        }
        var keys = [Int: Int]()
        let ids = candidates.keys.sorted()
        for start in stride(from: 0, to: ids.count, by: 25) {
            if start > 0 { try await Task.sleep(for: .seconds(1)) }
            let batch = Array(ids[start..<min(start + 25, ids.count)])
            let answer = try await resolve(batch)
            // The service can return alternative Apple releases. Never associate by position.
            for id in batch {
                if let value = answer[String(id)], let key = Int(value), key > 0 { keys[id] = key }
            }
        }
        // Some editions are omitted only in batch mode. Require the full credited
        // title and artist on the separate track endpoint before accepting these.
        let missing = ids.filter { keys[$0] == nil }
        for id in missing {
            guard let row = candidates[id] else { continue }
            try await Task.sleep(for: .seconds(1))
            do {
                if let value = try await retryMissing(row), value > 0 { keys[id] = value }
            } catch {
                try Task.checkCancellation()
                print("::warning::Single-release check failed for Apple Music ID \(id)")
            }
        }
        print("Single-release lookups: \(missing.count), recovered: \(missing.count - (ids.count - keys.count))")
        let counts = Dictionary(grouping: keys.values, by: { $0 })
        var verified = 0, changed = 0
        for (id, shazamID) in keys {
            guard counts[shazamID]?.count == 1, let row = candidates[id] else { continue }
            verified += 1
            guard !blocked.contains(row.key) else { continue }
            let result = Recording(region: row.region, songID: row.songID, vocalID: row.vocalID,
                                   assetBundleName: row.assetBundleName, title: row.title, artist: row.artist,
                                   shazamID: shazamID, appleMusicID: id, artworkURL: nil, inputSHA256: nil, source: row.source)
            if results.updateValue(result, forKey: row.key) != result { changed += 1 }
        }
        guard verified > 0 else { throw MatchError.invalidResponse }
        let stats = "Release candidates: \(ids.count), verified Shazam IDs: \(verified), new or changed catalog matches: \(changed)"
        return (Index(version: 1, matches: results.values.sorted { $0.key < $1.key }, unmatched: previous.unmatched), stats)
    }

    static func run(releases: URL, indexURL: URL) async throws {
        let decoder = JSONDecoder()
        let previous = try decoder.decode(Index.self, from: Data(contentsOf: indexURL))
        let reviewed = try decoder.decode([Release].self, from: Data(contentsOf: releases))
        let publisher = try GitPublisher.configured(for: indexURL)
        var tables = [SekaiLocale: [Vocal]]()
        for region in Set(reviewed.map(\.region)) { tables[region] = try await Vocal.load(region) }
        let discovered: [Release]
        do {
            discovered = try await Discovery.load(reviewed: reviewed)
            print("New exact-credit candidates: \(discovered.count)")
        } catch {
            try Task.checkCancellation()
            print("::warning::New-release discovery unavailable. Rechecking reviewed editions only.")
            discovered = []
        }
        let (result, stats) = try await match(reviewed + discovered, tables: tables, previous: previous)
        print(stats)
        if let path = ProcessInfo.processInfo.environment["GITHUB_STEP_SUMMARY"] {
            try "### Shazam release lookup\n\n\(stats)\n".write(toFile: path, atomically: false, encoding: .utf8)
        }
        guard !result.matches.isEmpty else { throw MatchError.invalidResponse }
        if result != previous {
            try result.save(to: indexURL)
            try publisher?.publish()
        }
    }
}
