import AVFoundation
import Foundation
import ShazamKit

enum MatchError: Error {
    case invalidInput(String), invalidResponse, invalidIndex, duplicate(Key), failedRequests(Int)
}

struct Fingerprint: Codable {
    let uri: String
    let samples: Int // duration in milliseconds, compatible with existing .signature files
    static let prefix = "data:audio/vnd.shazam.sig;base64,"

    init(signature: SHSignature) throws {
        // ShazamKit wraps the discovery signature in a versioned file header.
        let bytes = signature.dataRepresentation
        let header: [UInt8] = [0x80, 0x25, 0x80, 0x25, 2, 0, 0, 0, 12, 0, 0, 0]
        let payload = bytes.dropFirst(bytes.starts(with: header) ? header.count : 0)
        guard payload.starts(with: [0x80, 0x25, 0xfe, 0xca]) else {
            throw MatchError.invalidInput("Unsupported ShazamKit signature format")
        }
        uri = Self.prefix + payload.base64EncodedString()
        samples = Int((signature.duration * 1000).rounded())
    }

    init(file: URL) throws {
        if file.pathExtension.lowercased() == "signature" {
            self = try JSONDecoder().decode(Self.self, from: Data(contentsOf: file))
            guard samples > 0, uri.hasPrefix(Self.prefix), uri.utf8.count < 131200,
                  let bytes = Data(base64Encoded: String(uri.dropFirst(Self.prefix.count))), !bytes.isEmpty
            else { throw MatchError.invalidInput(file.lastPathComponent) }
            return
        }
        // Decode a bounded mono window. ffmpeg also supports Ogg/Vorbis on macOS.
        let process = Process()
        let pipe = Pipe()
        process.executableURL = URL(filePath: "/usr/bin/env")
        process.arguments = ["ffmpeg", "-nostdin", "-v", "error", "-protocol_whitelist", "file",
                             "-i", file.path, "-t", "12", "-ac", "1", "-ar", "16000", "-f", "f32le", "pipe:1"]
        process.standardOutput = pipe
        try process.run()
        let bytes = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0, !bytes.isEmpty, bytes.count % 4 == 0,
              let format = AVAudioFormat(standardFormatWithSampleRate: 16000, channels: 1),
              let pcm = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: UInt32(bytes.count / 4)),
              let channel = pcm.floatChannelData?[0] else { throw MatchError.invalidInput(file.lastPathComponent) }
        pcm.frameLength = pcm.frameCapacity
        bytes.copyBytes(to: UnsafeMutableRawBufferPointer(start: channel, count: bytes.count))
        self = try Self.generate(pcm)
    }

    static func generate(_ pcm: AVAudioPCMBuffer) throws -> Self {
        let generator = SHSignatureGenerator()
        try generator.append(pcm, at: nil)
        return try Self(signature: generator.signature())
    }

    static func noise() throws -> Self {
        let format = AVAudioFormat(standardFormatWithSampleRate: 16000, channels: 1)!
        let pcm = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 192000)!
        pcm.frameLength = pcm.frameCapacity
        for i in 0..<Int(pcm.frameLength) { pcm.floatChannelData![0][i] = Float.random(in: -0.5...0.5) }
        return try generate(pcm)
    }
}

struct Track {
    let shazamID: Int
    let appleMusicID: Int?
    let title: String
    let artist: String
    let artworkURL: String?

    static func parse(_ data: Data) throws -> Track? {
        typealias Object = [String: Any]
        guard let body = try JSONSerialization.jsonObject(with: data) as? Object,
              let matches = body["matches"] as? [Object] else { throw MatchError.invalidResponse }
        if matches.isEmpty { return nil }
        guard let track = body["track"] as? Object,
              let key = track["key"] as? String, let id = Int(key), id > 0,
              let title = track["title"] as? String, !title.isEmpty,
              let artist = track["subtitle"] as? String, !artist.isEmpty else { throw MatchError.invalidResponse }
        let actions = (track["hub"] as? Object)?["actions"] as? [Object] ?? []
        let appleID = actions.compactMap { action -> Int? in
            guard action["type"] as? String == "applemusicplay" else { return nil }
            return (action["id"] as? String).flatMap(Int.init) ?? action["id"] as? Int
        }.first { $0 > 0 }
        let cover = (track["images"] as? Object)?["coverart"] as? String
        return Track(shazamID: id, appleMusicID: appleID, title: title, artist: artist,
                     artworkURL: cover?.hasPrefix("https://") == true ? cover : nil)
    }

    static func identify(_ fingerprint: Fingerprint) async throws -> Track? {
        let base = "https://amp.shazam.com/discovery/v5/ja-JP/JP/iphone/-/tag"
        let url = URL(string: "\(base)/\(UUID())/\(UUID())?sync=true&webv3=true&sampling=true&shazamapiversion=v3&sharehub=true&hubv5minorversion=v5.1")!
        var request = URLRequest(url: url, timeoutInterval: 45)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "timezone": "Asia/Tokyo", "timestamp": Int(Date().timeIntervalSince1970 * 1000),
            "signature": ["uri": fingerprint.uri, "samplems": fingerprint.samples] as [String: Any],
            "context": [:] as [String: String], "geolocation": [:] as [String: String]
        ])
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw MatchError.invalidResponse }
        return try parse(data)
    }
}
