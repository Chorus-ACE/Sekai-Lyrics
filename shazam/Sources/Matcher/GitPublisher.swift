import Foundation

/// Opt in only for the main-branch Actions run. Never stage the audio library.
struct GitPublisher {
    let repository: URL
    static let path = "shazam/matches.json"

    enum Failure: Error {
        case unexpectedWorkspace
        case git(String, Int32)
    }

    static func configured(for index: URL) throws -> GitPublisher? {
        let env = ProcessInfo.processInfo.environment
        guard env["SHAZAM_PUBLISH"] == "true" else { return nil }
        guard env["GITHUB_ACTIONS"] == "true", env["GITHUB_REF"] == "refs/heads/main",
              let workspace = env["GITHUB_WORKSPACE"] else { throw Failure.unexpectedWorkspace }
        let root = URL(filePath: workspace, directoryHint: .isDirectory)
        guard index.standardizedFileURL.path == root.appending(path: path).standardizedFileURL.path else {
            throw Failure.unexpectedWorkspace
        }
        return GitPublisher(repository: root)
    }

    func publish() throws {
        try git(["add", "--", Self.path])
        if try git(["diff", "--cached", "--quiet", "--", Self.path], allowingDifference: true) == 0 { return }
        try git(["commit", "--only", "-m", "Save Shazam recognition progress", "--", Self.path])
        // Wait for the remote to acknowledge this batch before processing another one.
        for attempt in 1...3 {
            do {
                try git(["push", "origin", "HEAD:refs/heads/main"])
                return
            } catch {
                guard attempt < 3 else { throw error }
                Thread.sleep(forTimeInterval: Double(attempt * 2))
            }
        }
    }

    @discardableResult
    private func git(_ arguments: [String], allowingDifference: Bool = false) throws -> Int32 {
        let task = Process()
        task.currentDirectoryURL = repository
        task.executableURL = URL(filePath: "/usr/bin/git")
        task.arguments = arguments
        try task.run()
        task.waitUntilExit()
        let code = task.terminationStatus
        guard task.terminationReason == .exit, code == 0 || (allowingDifference && code == 1) else {
            throw Failure.git(arguments[0], code)
        }
        return code
    }
}
