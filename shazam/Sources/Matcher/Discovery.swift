import Foundation

// Discover new Japanese unit recordings only when both the song and every credited
// performer match. Other editions still need review or a fingerprint.
enum Discovery {
    static let units = [1569779644: "Leo/need", 1572829361: "MORE MORE JUMP!",
                        1574121417: "Vivid BAD SQUAD", 1576287048: "ワンダーランズ×ショウタイム",
                        1578872800: "25時、ナイトコードで。"]

    struct Song: Decodable { let id: Int; let title: String? }
    struct Character: Decodable { let id: Int; let firstName, givenName: String? }
    struct Version: Decodable {
        struct Singer: Decodable { let characterId: Int; let characterType: String }
        let id, musicId: Int
        let musicVocalType, assetbundleName: String
        let characters: [Singer]?
    }
    struct Track: Decodable {
        let kind, trackName, artistName, collectionName: String?
        let artistId, trackId, trackTimeMillis: Int?
    }
    struct Response: Decodable { let results: [Track] }
    struct Credits: Hashable { let title: String; let singers: Set<String> }

    static func norm(_ value: String) -> String {
        value.precomposedStringWithCompatibilityMapping.lowercased().filter { !$0.isWhitespace }
    }

    static func credits(_ track: Track) -> Credits? {
        guard track.kind == "song", let id = track.artistId, let unit = units[id],
              let artist = track.artistName, norm(artist) == norm(unit),
              let title = track.trackName?.precomposedStringWithCompatibilityMapping,
              let album = track.collectionName, (track.trackTimeMillis ?? 0) > 45000,
              album.range(of: #"karaoke|instrumental|remix|ライ[ヴブ]音源|ライブ盤|\blive\b|オルゴール|カラオケ|歌ってみた|\bcover\b"#,
                          options: [.caseInsensitive, .regularExpression]) == nil,
              let split = title.range(of: "(feat.", options: .caseInsensitive), title.hasSuffix(")") else { return nil }
        let cast = String(title[split.upperBound...].dropLast()).replacingOccurrences(of: " & ", with: ",")
            .replacingOccurrences(of: " × ", with: ",").replacingOccurrences(of: "、", with: ",")
        return Credits(title: norm(String(title[..<split.lowerBound])), singers: Set(cast.components(separatedBy: ",").map(norm)))
    }

    static func candidates(songs: [Song], characters: [Character], versions: [Version],
                           tracks: [Track], reviewed: [Release]) -> [Release] {
        var names = [Int: String](), titles = [Int: String]()
        for row in characters { names[row.id] = norm((row.firstName ?? "") + (row.givenName ?? "")) }
        for row in songs { titles[row.id] = row.title.map(norm) }
        var editions = [Credits: [Int: Track]]()
        for track in tracks {
            guard let key = credits(track), let id = track.trackId, id > 0 else { continue }
            editions[key, default: [:]][id] = track
        }
        let known = Set(reviewed.map(\.key))
        let used = Set(reviewed.map(\.appleMusicID))
        var found = [Release]()
        for row in versions where row.musicVocalType == "sekai" {
            guard let title = titles[row.musicId], !title.isEmpty, let cast = row.characters, !cast.isEmpty,
                  cast.allSatisfy({ $0.characterType == "game_character" }) else { continue }
            let singers = Set(cast.compactMap { names[$0.characterId] })
            guard singers.count == cast.count, !singers.contains(""),
                  let releases = editions[Credits(title: title, singers: singers)], releases.count == 1,
                  let (id, track) = releases.first, !used.contains(id),
                  let name = track.trackName, let artist = track.artistName else { continue }
            found.append(Release(region: .jp, songID: row.musicId, vocalID: row.id, assetBundleName: row.assetbundleName,
                                 appleMusicID: id, title: name, artist: artist, source: "catalog-credits"))
        }
        let counts = Dictionary(grouping: found, by: \.appleMusicID)
        return found.filter { counts[$0.appleMusicID]?.count == 1 && !known.contains($0.key) }
    }

    static func load(reviewed: [Release]) async throws -> [Release] {
        let base = URL(string: "https://raw.githubusercontent.com/Sekai-World/sekai-master-db-diff/main/")!
        let ids = units.keys.sorted().map(String.init).joined(separator: ",")
        let url = URL(string: "https://itunes.apple.com/lookup?country=jp&entity=song&limit=200&id=\(ids)")!
        let tracks = try await Catalog.request(Response.self, url).results
        guard !tracks.isEmpty else { throw MatchError.invalidResponse }
        let songs = try await Catalog.request([Song].self, base.appending(path: "musics.json"))
        let characters = try await Catalog.request([Character].self, base.appending(path: "gameCharacters.json"))
        let versions = try await Catalog.request([Version].self, base.appending(path: "musicVocals.json"))
        return candidates(songs: songs, characters: characters, versions: versions, tracks: tracks, reviewed: reviewed)
    }
}
