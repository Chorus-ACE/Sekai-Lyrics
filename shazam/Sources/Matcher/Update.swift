import CryptoKit
import Foundation

struct Recording: Codable, Equatable {
    let region: SekaiLocale
    let songID: Int
    let vocalID: Int
    let assetBundleName: String
    let title: String
    let artist: String
    let shazamID: Int
    let appleMusicID: Int?
    let artworkURL: String?
    let inputSHA256: String?
    let source: String

    var key: Key { Key(region: region, songID: songID, vocalID: vocalID) }
}

// No-match responses are final for this input. Missing files and request errors are retryable.
struct Unmatched: Codable, Equatable {
    let region: SekaiLocale
    let songID: Int
    let vocalID: Int
    let assetBundleName: String
    let inputSHA256: String

    var key: Key { Key(region: region, songID: songID, vocalID: vocalID) }
}

struct Index: Codable, Equatable {
    let version: Int
    let matches: [Recording]
    var unmatched: [Unmatched]? = nil

    func updated(inputs: [Input], refresh: Bool,
                 tables: [SekaiLocale: [Vocal]] = [:],
                 provider: (String, URL) async throws -> Void = downloadAudio,
                 checkpoint: (Index) async throws -> Void = { _ in },
                 reportStats: (String) -> Void = { _ in },
                 reportFailures: (Int) throws -> Void = { throw MatchError.failedRequests($0) },
                 identify: (URL) async throws -> Track?) async throws -> Index {
        guard version == 1 else { throw MatchError.invalidIndex }
        var results = [Key: Recording]()
        var misses = [Key: Unmatched]()
        for row in matches {
            guard results.updateValue(row, forKey: row.key) == nil else { throw MatchError.duplicate(row.key) }
        }
        for row in unmatched ?? [] {
            guard misses.updateValue(row, forKey: row.key) == nil else { throw MatchError.duplicate(row.key) }
        }
        let processed = results.filter { $0.value.source == "recognition" }.mapValues(\.assetBundleName).merging(misses.mapValues(\.assetBundleName)) { _, last in last }
        let jobs = try Job.plan(local: inputs, tables: tables, previous: processed, refresh: refresh)
        var attempts = 0
        var recognized = 0
        var failures = 0
        var completed = 0
        var changed = false
        for job in jobs {
            try Task.checkCancellation()
            let asset = job.asset
            do {
                let first = job.keys[0]
                let localDigest = try job.localFile.map(Self.digest)
                if !refresh, let localDigest, processed[first] == asset.bundle,
                   (misses[first]?.inputSHA256 ?? results[first]?.inputSHA256) == localDigest { continue }
                _ = try await job.withFile(provider: provider) { file in
                    let digest = try localDigest ?? Self.digest(file)
                    attempts += 1
                    let track = try await identify(file)
                    if track != nil { recognized += 1 }
                    for key in job.keys {
                        if let track {
                            misses[key] = nil
                            results[key] = Recording(region: key.region, songID: key.songID, vocalID: key.vocalID,
                                                     assetBundleName: asset.bundle, title: track.title, artist: track.artist,
                                                     shazamID: track.shazamID, appleMusicID: track.appleMusicID,
                                                     artworkURL: track.artworkURL, inputSHA256: digest, source: "recognition")
                        } else if results[key]?.assetBundleName != asset.bundle || results[key]?.inputSHA256 != digest {
                            // A changed input must not inherit an unrelated match.
                            results[key] = nil
                            misses[key] = Unmatched(region: key.region, songID: key.songID, vocalID: key.vocalID,
                                                    assetBundleName: asset.bundle, inputSHA256: digest)
                        }
                    }
                    completed += 1
                    changed = true
                }
            } catch {
                try Task.checkCancellation()
                print("Failed \(asset.region.rawValue)/\(asset.bundle): \(type(of: error))")
                failures += 1
            }
            if completed > 0, completed.isMultiple(of: 100) {
                try await checkpoint(Self.snapshot(results, misses))
                completed = 0
            }
        }
        let stats = "Jobs: \(jobs.count), recognition attempts: \(attempts), hits this run: \(recognized), failures: \(failures)"
        print(stats)
        print("Index matches: \(results.count), unmatched: \(misses.count)")
        reportStats(stats)
        if failures > 0 { try reportFailures(failures) }
        guard changed else { return self }
        return Self.snapshot(results, misses)
    }

    private static func snapshot(_ results: [Key: Recording], _ misses: [Key: Unmatched]) -> Index {
        Index(version: 1, matches: results.values.sorted { $0.key < $1.key },
              unmatched: misses.isEmpty ? nil : misses.values.sorted { $0.key < $1.key })
    }

    func regional(_ region: SekaiLocale) -> Index {
        Index(version: version, matches: matches.filter { $0.region == region },
              unmatched: unmatched?.filter { $0.region == region })
    }

    mutating func replace(_ region: SekaiLocale, with part: Index) {
        let merged = matches.filter { $0.region != region } + part.matches
        let misses = (unmatched ?? []).filter { $0.region != region } + (part.unmatched ?? [])
        self = Index(version: version, matches: merged.sorted { $0.key < $1.key },
                     unmatched: misses.isEmpty ? nil : misses.sorted { $0.key < $1.key })
    }

    func save(to url: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try (encoder.encode(self) + Data([10])).write(to: url, options: .atomic)
    }

    private static func digest(_ file: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var hash = SHA256()
        while let data = try handle.read(upToCount: 1 << 20), !data.isEmpty { hash.update(data: data) }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }
}

@main
struct Matcher {
    static func main() async {
        do { try await run() }
        catch {
            FileHandle.standardError.write(Data("Recognition stopped: \(error)\n".utf8))
            exit(1)
        }
    }

    static func run() async throws {
        let args = Array(CommandLine.arguments.dropFirst())
        if args.count == 3, args[0] == "--catalog" {
            try await Catalog.run(releases: URL(filePath: args[1]), indexURL: URL(filePath: args[2]))
            return
        }
        if args == ["--check-service"] {
            guard try await Track.identify(.noise()) == nil else { throw MatchError.invalidResponse }
            print("Shazam accepted the synthetic fingerprint and returned no match.")
            return
        }
        if args.count == 3, args[0] == "--export" {
            try await export(from: URL(filePath: args[1]), to: URL(filePath: args[2]))
            return
        }
        guard args.count == 2 || (args.count == 3 && args.last == "--refresh") else {
            throw MatchError.invalidInput("Usage: Matcher LIBRARY INDEX [--refresh] | --catalog RELEASES INDEX | --export LIBRARY OUTPUT | --check-service")
        }
        let directory = URL(filePath: args[0], directoryHint: .isDirectory)
        let indexURL = URL(filePath: args[1])
        let refresh = args.count == 3
        let index = try JSONDecoder().decode(Index.self, from: Data(contentsOf: indexURL))
        guard index.version == 1 else { throw MatchError.invalidIndex }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let publisher = try GitPublisher.configured(for: indexURL)
        let store = ProgressStore(index: index, url: indexURL, publisher: publisher)
        let rows = try await Vocal.load(.jp)
        let inputs = try await Input.scan(directory) { _ in rows }
        if let path = ProcessInfo.processInfo.environment["SHAZAM_INVENTORY"] {
            let url = URL(filePath: path)
            let previous = FileManager.default.fileExists(atPath: path)
                ? try JSONDecoder().decode([Vocal].self, from: Data(contentsOf: url)) : []
            let known = Set(previous)
            let changes = rows.filter { !known.contains($0) }
            var report = "### Shazam JP\n\nVocal versions: \(rows.count) · Library inputs: \(inputs.count)\n\n"
            if previous.isEmpty {
                report += "Initial inventory saved.\n"
            } else {
                report += "New or changed versions: \(changes.count)\n\n"
                for row in changes {
                    report += "- Song \(row.musicId), vocal \(row.id)\n"
                }
            }
            if inputs.isEmpty { report += "\nNo library inputs available for recognition.\n" }
            print(report)
            if let summary = ProcessInfo.processInfo.environment["GITHUB_STEP_SUMMARY"] {
                try report.write(toFile: summary, atomically: false, encoding: .utf8)
            }
            try JSONEncoder().encode(rows).write(to: url, options: .atomic)
        }
        if inputs.isEmpty, ProcessInfo.processInfo.environment["SHAZAM_REQUIRE_INPUTS"] == "true" {
            throw MatchError.invalidInput("Configured Shazam library has no usable Japanese recordings or signatures")
        }
        // Hosted builds have no audio provider. Avoid temporary files for every absent recording.
        #if canImport(SekaiKit)
        let tables: [SekaiLocale: [Vocal]] = [.jp: rows]
        #else
        let tables: [SekaiLocale: [Vocal]] = [:]
        #endif
        var failures = 0
        var stats = ""
        let part = try await index.regional(.jp).updated(
            inputs: inputs, refresh: refresh, tables: tables,
            checkpoint: { try await store.save($0) },
            reportStats: { stats = $0 },
            reportFailures: { failures = $0 }
        ) { file in
            let fingerprint = try Fingerprint(file: file)
            try await Task.sleep(for: .seconds(1))
            return try await Track.identify(fingerprint)
        }
        try await store.save(part)
        if let path = ProcessInfo.processInfo.environment["GITHUB_STEP_SUMMARY"] {
            let handle = try FileHandle(forWritingTo: URL(filePath: path))
            defer { try? handle.close() }
            try handle.seekToEnd()
            try handle.write(contentsOf: Data("\n\(stats)\n".utf8))
        }
        if failures > 0 { throw MatchError.failedRequests(failures) }
    }

    static func export(from library: URL, to directory: URL) async throws {
        struct Entry: Decodable {
            let region: SekaiLocale
            let songID: Int
            let vocalID: Int
            let path: String
        }
        let inputs: [Input]
        if library.pathExtension == "json" {
            let entries = try JSONDecoder().decode([Entry].self, from: Data(contentsOf: library))
            inputs = entries.filter { $0.region == .jp }.map { entry in
                let key = Key(region: entry.region, songID: entry.songID, vocalID: entry.vocalID)
                let file = URL(filePath: entry.path)
                return Input(key: key, bundle: file.deletingPathExtension().lastPathComponent, file: file)
            }
        } else {
            inputs = try await Input.scan(library)
        }
        guard !inputs.isEmpty else { throw MatchError.invalidInput("No recordings") }
        for input in inputs {
            let key = input.key
            let folder = directory.appending(path: "\(key.region.rawValue)/\(key.songID)")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try JSONEncoder().encode(Fingerprint(file: input.file))
                .write(to: folder.appending(path: "\(key.vocalID).signature"), options: .atomic)
        }
    }
}

// Preserve existing non-Japanese rows when publishing Japanese results.
actor ProgressStore {
    private var index: Index
    private let url: URL

    private let publisher: GitPublisher?

    init(index: Index, url: URL, publisher: GitPublisher? = nil) {
        self.publisher = publisher
        self.index = index
        self.url = url
    }

    func save(_ part: Index) throws {
        let region = SekaiLocale.jp
        guard index.regional(region) != part else { return }
        var next = index
        next.replace(region, with: part)
        try next.save(to: url)
        try publisher?.publish()
        index = next
    }
}
