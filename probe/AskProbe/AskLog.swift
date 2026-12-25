import Foundation

/// 記録を「ファイル」アプリの AskProbe フォルダに残す。鍵と質問文は書かない（選んだ答えは書く）。
@MainActor
final class AskLog {
    private let file: FileHandle?
    let fileName: String?

    init() {
        let formatter = ISO8601DateFormatter()
        let stamp = formatter.string(from: Date()).replacingOccurrences(of: ":", with: "-")
        let directory = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
        var opened: FileHandle?
        var name: String?
        if let url = directory?.appendingPathComponent("askprobe-\(stamp).log"),
           FileManager.default.createFile(atPath: url.path, contents: nil,
                                          attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication]) {
            opened = try? FileHandle(forWritingTo: url)
            name = opened == nil ? nil : url.lastPathComponent
        }
        file = opened
        fileName = name
    }

    func append(_ line: String) {
        guard let file else { return }
        try? file.write(contentsOf: Data((line + "\n").utf8))
    }
}
