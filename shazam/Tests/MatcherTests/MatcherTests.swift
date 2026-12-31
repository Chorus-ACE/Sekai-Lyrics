import Foundation
import XCTest
@testable import Matcher

final class MatcherTests: XCTestCase {
    let fm = FileManager.default
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    override func tearDownWithError() throws {
        if fm.fileExists(atPath: root.path) { try fm.removeItem(at: root) }
    }

    func testResponse() throws {
        let data = Data(#"{"matches":[{}],"track":{"key":"9876543210","title":"A","subtitle":"B","images":{"coverart":"https://example.org/cover"},"artists":[{"adamid":"999"}],"hub":{"actions":[{"type":"applemusicplay","id":"456"}]}}}"#.utf8)
        let track = try XCTUnwrap(Track.parse(data))
        XCTAssertEqual(track.appleMusicID, 456)
        XCTAssertEqual(track.shazamID, 9876543210)
        XCTAssertEqual(track.artworkURL, "https://example.org/cover")
        XCTAssertNil(try Track.parse(Data(#"{"matches":[]}"#.utf8)))
        XCTAssertThrowsError(try Track.parse(Data(#"{"error":"offline"}"#.utf8)))
    }

    func testFingerprintRoundTrip() throws {
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        let file = root.appending(path: "test.signature")
        let fp = try Fingerprint.noise()
        XCTAssertEqual(fp.samples, 12000)
        try JSONEncoder().encode(fp).write(to: file)
        XCTAssertEqual(try Fingerprint(file: file).uri, fp.uri)
        try Data(#"{"uri":"bad","samples":12}"#.utf8).write(to: file)
        XCTAssertThrowsError(try Fingerprint(file: file))
    }

    func testIncremental() async throws {
        let folder = root.appending(path: "jp/3")
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appending(path: "5.wav")
        try Data([1]).write(to: file)
        let empty = Index(version: 1, matches: [])
        let inputs = try await Input.scan(root) { _ in [Vocal(musicId: 3, id: 5, assetbundleName: "bundle")] }
        var stats = ""
        let first = try await empty.updated(inputs: inputs, refresh: false, reportStats: { stats = $0 }) { _ in
            Track(shazamID: 123, appleMusicID: nil, title: "A", artist: "B", artworkURL: nil)
        }
        XCTAssertEqual(first.matches.first?.assetBundleName, "bundle")
        XCTAssertTrue(stats.contains("recognition attempts: 1, hits this run: 1"))
        let second = try await first.updated(inputs: inputs, refresh: false, reportStats: { stats = $0 }) { _ in
            XCTFail()
            return nil
        }
        XCTAssertTrue(stats.contains("recognition attempts: 0, hits this run: 0"))
        XCTAssertEqual(first, second)
        let miss = try await first.updated(inputs: inputs, refresh: true) { _ in nil }
        XCTAssertEqual(first, miss)
        try Data([2]).write(to: file)
        do {
            _ = try await first.updated(inputs: inputs, refresh: false) { _ in throw URLError(.timedOut) }
            XCTFail()
        } catch MatchError.failedRequests(1) {}
    }

    func testRegionalMirrorAndDuplicate() async throws {
        let folder = root.appending(path: "sekai-jp-assets/music/long/0003_01")
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data().write(to: folder.appending(path: "0003_01.signature"))
        func scan() async throws -> [Input] {
            try await Input.scan(root) { region in
                XCTAssertEqual(region, .jp)
                return [Vocal(musicId: 3, id: 5, assetbundleName: "0003_01")]
            }
        }
        let inputs = try await scan()
        XCTAssertEqual(inputs.map(\.key), [Key(region: .jp, songID: 3, vocalID: 5)])
        try Data().write(to: folder.appending(path: "0003_01.wav"))
        do { _ = try await scan(); XCTFail() } catch MatchError.duplicate {}
    }

    func testEmptyProvider() async throws {
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        let inputs = try await Input.scan(root) { _ in XCTFail(); return [] }
        XCTAssertTrue(inputs.isEmpty)
    }
}

extension MatcherTests {
    func testOfflineAudioExport() async throws {
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        let file = root.appending(path: "noise.wav")
        let process = Process()
        process.executableURL = URL(filePath: "/usr/bin/env")
        process.arguments = ["ffmpeg", "-nostdin", "-v", "error", "-f", "lavfi", "-i", "anoisesrc=d=14", file.path]
        try process.run()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0)
        let index = root.appending(path: "index.json")
        try JSONSerialization.data(withJSONObject: [
            ["region": "jp", "songID": 3, "vocalID": 5, "path": file.path] as [String: Any]
        ]).write(to: index)
        try await Matcher.export(from: index, to: root)
        let fingerprint = try Fingerprint(file: root.appending(path: "jp/3/5.signature"))
        XCTAssertEqual(fingerprint.samples, 12000)
    }
}

extension MatcherTests {
    func testProviderReceivesOnlyJapaneseBundlesAndManagedPath() async throws {
        let rows = [Vocal(musicId: 3, id: 5, assetbundleName: "shared"),
                    Vocal(musicId: 3, id: 6, assetbundleName: "shared")]
        let tables: [SekaiLocale: [Vocal]] = [.jp: rows, .tw: [Vocal(musicId: 9, id: 10, assetbundleName: "ignored")]]
        var calls = [String]()
        var paths = [URL]()
        func supply(_ name: String, _ file: URL) throws {
            calls.append(name)
            paths.append(file)
            XCTAssertFalse(fm.fileExists(atPath: file.path))
            try Data(name.utf8).write(to: file)
        }
        let track = Track(shazamID: 123, appleMusicID: nil, title: "A", artist: "B", artworkURL: nil)
        let first = try await Index(version: 1, matches: []).updated(
            inputs: [], refresh: false, tables: tables, provider: supply
        ) { file in
            XCTAssertEqual(file, paths.last)
            XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), calls.last)
            return track
        }
        XCTAssertEqual(first.matches.count, 2)
        XCTAssertTrue(first.matches.allSatisfy { $0.region == .jp })
        XCTAssertEqual(calls, ["shared"])
        XCTAssertTrue(paths.allSatisfy { !fm.fileExists(atPath: $0.deletingLastPathComponent().path) })
        calls.removeAll()
        let second = try await first.updated(inputs: [], refresh: false, tables: tables, provider: supply) { _ in
            XCTFail(); return nil
        }
        XCTAssertEqual(first, second)
        XCTAssertTrue(calls.isEmpty)
        var changed = tables
        changed[.jp] = [Vocal(musicId: 3, id: 5, assetbundleName: "new")]
        _ = try await first.updated(inputs: [], refresh: false, tables: changed, provider: supply) { _ in track }
        XCTAssertEqual(calls, ["new"])
        calls.removeAll()
        _ = try await first.updated(inputs: [], refresh: true, tables: tables, provider: supply) { _ in track }
        XCTAssertEqual(calls, ["shared"])
    }

    func testMissingProviderFilesAndCleanupOnFailure() async throws {
        let rows = [Vocal(musicId: 3, id: 5, assetbundleName: "a"), Vocal(musicId: 3, id: 6, assetbundleName: "b")]
        let index = Index(version: 1, matches: [])
        var files = [URL]()
        var stats = ""
        let skipped = try await index.updated(inputs: [], refresh: false, tables: [.jp: rows],
                                              provider: { _, file in files.append(file) },
                                              reportStats: { stats = $0 }) { _ in XCTFail(); return nil }
        XCTAssertTrue(stats.contains("recognition attempts: 0, hits this run: 0"))
        XCTAssertEqual(skipped, index)
        XCTAssertEqual(files.count, 2)
        do {
            _ = try await index.updated(inputs: [], refresh: false, tables: [.jp: rows], provider: { _, file in
                files.append(file)
                try Data([1]).write(to: file)
                throw URLError(.timedOut)
            }) { _ in XCTFail(); return nil }
            XCTFail()
        } catch MatchError.failedRequests(2) {}
        XCTAssertEqual(files.count, 4)
        XCTAssertTrue(files.allSatisfy { !fm.fileExists(atPath: $0.deletingLastPathComponent().path) })
    }
}

extension MatcherTests {
    func testUnlimitedFirstRunAndPersistedMisses() async throws {
        let original = try JSONDecoder().decode(Index.self, from: Data(#"{"version":1,"matches":[]}"#.utf8))
        let rows = (1...201).map { Vocal(musicId: 1, id: $0, assetbundleName: "v\($0)") }
        var calls = [String]()
        func supply(_ name: String, _ url: URL) throws {
            calls.append(name)
            try Data(name.utf8).write(to: url)
        }
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        let path = root.appending(path: "progress.json")
        let store = ProgressStore(index: original, url: path)
        let first = try await original.updated(inputs: [], refresh: false, tables: [.jp: rows], provider: supply,
                                               checkpoint: { try await store.save($0) }) { _ in nil }
        let checkpoint = try JSONDecoder().decode(Index.self, from: Data(contentsOf: path))
        XCTAssertEqual(checkpoint.unmatched?.count, 200)
        XCTAssertEqual(calls.count, 201)
        XCTAssertEqual(first.unmatched?.count, 201)
        let saved = try JSONDecoder().decode(Index.self, from: JSONEncoder().encode(first))
        calls.removeAll()
        let added = rows + [Vocal(musicId: 2, id: 202, assetbundleName: "added")]
        let second = try await saved.updated(inputs: [], refresh: false, tables: [.jp: added], provider: supply) { _ in nil }
        XCTAssertEqual(calls, ["added"])
        XCTAssertEqual(second.unmatched?.count, 202)
        calls.removeAll()
        let refreshed = try await second.updated(inputs: [], refresh: true, tables: [.jp: added], provider: supply) { _ in
            Track(shazamID: 123, appleMusicID: nil, title: "A", artist: "B", artworkURL: nil)
        }
        XCTAssertEqual(calls.count, 202)
        XCTAssertEqual(refreshed.matches.count, 202)
        XCTAssertNil(refreshed.unmatched)
    }

    func testRetryOnlyIncompleteInputs() async throws {
        let rows = (1...3).map { Vocal(musicId: 1, id: $0, assetbundleName: "v\($0)") }
        var failures = 0
        let first = try await Index(version: 1, matches: []).updated(
            inputs: [], refresh: false, tables: [.jp: rows], provider: { name, url in
                if name == "v2" { throw URLError(.timedOut) }
                if name == "v1" { try Data([1]).write(to: url) }
            }, reportFailures: { failures = $0 }
        ) { _ in nil }
        XCTAssertEqual(failures, 1)
        var seen = [String]()
        _ = try await first.updated(inputs: [], refresh: false, tables: [.jp: rows], provider: { name, _ in
            seen.append(name)
        }) { _ in XCTFail(); return nil }
        XCTAssertEqual(seen, ["v2", "v3"])
    }
}

extension MatcherTests {
    func testPushCheckpointsAndResumeFromRemote() async throws {
        let repo = root.appending(path: "work")
        let remote = root.appending(path: "remote.git")
        let file = repo.appending(path: GitPublisher.path)
        try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)

        @discardableResult
        func git(_ args: String...) throws -> Data {
            let process = Process()
            process.executableURL = URL(filePath: "/usr/bin/git")
            process.currentDirectoryURL = repo
            process.arguments = args
            let pipe = Pipe()
            process.standardOutput = pipe
            try process.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            guard process.terminationStatus == 0 else { throw GitPublisher.Failure.git(args[0], process.terminationStatus) }
            return data
        }
        try git("init", "--bare", "-b", "main", remote.path)
        try git("init", "-b", "main")
        try git("config", "user.name", "Test")
        try git("config", "user.email", "test@example.org")
        try git("config", "commit.gpgSign", "false")
        try git("remote", "add", "origin", remote.path)
        try Data([1]).write(to: repo.appending(path: "unrelated"))
        try git("add", "unrelated")
        let old = Unmatched(region: .tw, songID: 7, vocalID: 1, assetBundleName: "legacy", inputSHA256: "old")
        let index = Index(version: 1, matches: [], unmatched: [old])
        let store = ProgressStore(index: index, url: file, publisher: GitPublisher(repository: repo))
        let rows = (1...201).map { Vocal(musicId: 1, id: $0, assetbundleName: "v\($0)") }
        let result = try await index.regional(.jp).updated(
            inputs: [], refresh: false, tables: [.jp: rows],
            provider: { _, url in try Data([1]).write(to: url) },
            checkpoint: { try await store.save($0) }
        ) { _ in nil }
        func published(_ revision: String) throws -> Index {
            let data = try git("--git-dir", remote.path, "show", revision + ":" + GitPublisher.path)
            return try JSONDecoder().decode(Index.self, from: data)
        }
        let interrupted = try published("main")
        XCTAssertEqual(interrupted.regional(.jp).unmatched?.count, 200)
        XCTAssertEqual(try published("main~1").regional(.jp).unmatched?.count, 100)
        var remaining = [String]()
        _ = try await interrupted.regional(.jp).updated(inputs: [], refresh: false, tables: [.jp: rows],
                                                        provider: { name, _ in remaining.append(name) }) { _ in nil }
        XCTAssertEqual(remaining, ["v201"])
        try await store.save(result)
        try await store.save(result)
        let last = try published("main")
        XCTAssertEqual(last.regional(.jp).unmatched?.count, 201)
        XCTAssertEqual(last.regional(.tw).unmatched, [old])
        XCTAssertEqual(try git("--git-dir", remote.path, "rev-list", "--count", "main"), Data("3\n".utf8))
        XCTAssertEqual(try git("--git-dir", remote.path, "ls-tree", "-r", "--name-only", "main"),
                       Data((GitPublisher.path + "\n").utf8))
    }
}

extension MatcherTests {
    func testCatalogRequiresExactEditionAndUniqueKeys() async throws {
        let rows = (1...6).map { Vocal(musicId: 1, id: $0, assetbundleName: "v\($0)") }
        let releases = rows.map {
            Release(region: .jp, songID: 1, vocalID: $0.id, assetBundleName: $0.id == 5 ? "old" : $0.assetbundleName,
                    appleMusicID: $0.id, title: "A", artist: "B", source: "catalog")
        }
        let prior = Recording(region: .jp, songID: 1, vocalID: 6, assetBundleName: "v6", title: "A", artist: "B",
                              shazamID: 66, appleMusicID: nil, artworkURL: nil, inputSHA256: "digest", source: "recognition")
        let (index, _) = try await Catalog.match(releases, tables: [.jp: rows], previous: Index(version: 1, matches: [prior]),
                                                 retryMissing: { row in
            XCTAssertEqual(row.appleMusicID, 4)
            XCTAssertFalse(Catalog.Details(key: "40", title: "A", subtitle: "Other").confirms(row, id: 40))
            XCTAssertFalse(Catalog.Details(key: "40", title: "A (Remix)", subtitle: "B").confirms(row, id: 40))
            XCTAssertTrue(Catalog.Details(key: "40", title: "A", subtitle: "B").confirms(row, id: 40))
            return 40
        }) { ids in
            XCTAssertEqual(ids, [1, 2, 3, 4, 6])
            return ["1":"12", "2":"22", "3":"22", "44":"40", "6":"60"]
        }
        XCTAssertEqual(index.matches.map(\.shazamID), [12, 40, 66])
        XCTAssertEqual(index.matches.last, prior)
        let updated = try await index.updated(inputs: [], refresh: false, tables: [.jp: rows], provider: { name, file in
            if name == "v2" { try Data([1]).write(to: file) }
        }) { _ in nil }
        XCTAssertEqual(updated.matches, index.matches)
        XCTAssertEqual(updated.unmatched?.first?.vocalID, 2)
    }

    func testNewReleaseNeedsExactCastAndEdition() {
        let songs = [Discovery.Song(id: 1, title: "Song")]
        let characters = [Discovery.Character(id: 2, firstName: "A", givenName: "B")]
        let v = Discovery.Version(id: 4, musicId: 1, musicVocalType: "sekai", assetbundleName: "v4",
                                  characters: [.init(characterId: 2, characterType: "game_character")])
        func track(_ id: Int, cast: String = "A B", album: String = "Album") -> Discovery.Track {
            .init(kind: "song", trackName: "Song (feat. \(cast))", artistName: "Leo/need", collectionName: album,
                  artistId: 1569779644, trackId: id, trackTimeMillis: 180000)
        }
        func candidates(_ tracks: [Discovery.Track]) -> [Int] {
            Discovery.candidates(songs: songs, characters: characters, versions: [v], tracks: tracks, reviewed: []).map(\.appleMusicID)
        }
        XCTAssertEqual(candidates([track(12)]), [12])
        XCTAssertTrue(candidates([track(12, cast: "A B & C")]).isEmpty)
        XCTAssertTrue(candidates([track(12, album: "REMIX")]).isEmpty)
        XCTAssertTrue(candidates([track(12), track(13)]).isEmpty)
    }
}
