import Foundation
#if canImport(SekaiKit)
import SekaiKit

/// 从授权曲库提供一份音频。目标目录已创建，直接将文件写到 destination 即可。
/// 未找到时可直接返回，其他错误请抛出。调用方负责校验、识别和清理临时文件。
func downloadAudio(
    assetBundleName: String,
    destination: URL
) async throws {
    // 防止传入非法路径字符导致 Song.musicURL 内部 URL(string:)! 强解包崩溃
    guard !assetBundleName.isEmpty,
          !assetBundleName.contains("/"),
          !assetBundleName.contains("\\"),
          assetBundleName.rangeOfCharacter(from: .whitespacesAndNewlines) == nil
    else {
        return
    }

    guard let song = await Song.allWithCache()?.first else {
        throw URLError(.cannotLoadFromNetwork)
    }

    let url = song.musicURL(vocalAssetBundleName: assetBundleName)

    let (tempURL, response) = try await URLSession.shared.download(from: url)
    defer {
        try? FileManager.default.removeItem(at: tempURL)
    }

    guard let httpResponse = response as? HTTPURLResponse else {
        throw URLError(.badServerResponse)
    }

    // 文件不存在时直接返回
    if httpResponse.statusCode == 404 {
        return
    }

    guard (200..<300).contains(httpResponse.statusCode) else {
        throw URLError(.badServerResponse)
    }

    let fileManager = FileManager.default
    if fileManager.fileExists(atPath: destination.path) {
        _ = try fileManager.replaceItemAt(destination, withItemAt: tempURL)
    } else {
        try fileManager.moveItem(at: tempURL, to: destination)
    }
}

#else
// Missing library files stay pending for subsequent runs.
func downloadAudio(assetBundleName: String, destination: URL) async throws {}
#endif
