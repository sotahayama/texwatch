import Foundation

/// .tex を実際にコンパイルし、出てきたログを解析して返す。
public struct BuildRunner: Sendable {

    public struct Outcome: Sendable {
        public let result: LogParser.Result
        /// 相互参照の確定のために何回通したか
        public let passes: Int
        /// 全パスの合計所要時間（秒）
        public let duration: TimeInterval
        public let engine: String
        public let logPath: String
    }

    public enum Failure: Error, CustomStringConvertible {
        case engineNotFound(String)
        case logNotWritten(String)

        public var description: String {
            switch self {
            case .engineNotFound(let name):
                return "コンパイラが見つかりません: \(name)"
            case .logNotWritten(let path):
                return "ログが出力されませんでした: \(path)"
            }
        }
    }

    /// 相互参照が落ち着くまでに許す最大パス数。
    /// 収束しない文書もあるため、無限に回さないよう上限を置く。
    private let maxPasses: Int

    public init(maxPasses: Int = 3) {
        self.maxPasses = maxPasses
    }

    public func build(_ texPath: String) throws -> Outcome {
        let url = URL(fileURLWithPath: texPath)
        let directory = url.deletingLastPathComponent()
        let logPath = directory.appendingPathComponent(url.deletingPathExtension().lastPathComponent + ".log").path
        let engine = self.engine(for: texPath)

        guard let executable = locate(engine) else {
            throw Failure.engineNotFound(engine)
        }

        let started = Date()
        var passes = 0
        var parsed: LogParser.Result

        repeat {
            passes += 1
            run(executable, on: url.lastPathComponent, in: directory)

            guard let data = FileManager.default.contents(atPath: logPath) else {
                throw Failure.logNotWritten(logPath)
            }
            parsed = LogParser().parse(String(decoding: data, as: UTF8.self))

            // エラーで止まっているのに通し直しても同じ場所で落ちるだけなので抜ける。
            if !parsed.errors.isEmpty { break }
        } while parsed.needsRerun && passes < maxPasses

        return Outcome(
            result: parsed,
            passes: passes,
            duration: Date().timeIntervalSince(started),
            engine: engine,
            logPath: logPath
        )
    }

    // MARK: - コンパイラの決定

    /// 先頭付近の `% !TEX program = lualatex` を読む。
    ///
    /// 文書ごとにエンジンが違う（jlreq + luatexja なら lualatex、
    /// 別の文書は uplatex）ため、決め打ちにすると片方が必ず壊れる。
    func engine(for texPath: String) -> String {
        guard let data = FileManager.default.contents(atPath: texPath) else { return "lualatex" }
        let head = String(decoding: data.prefix(1024), as: UTF8.self)

        for line in head.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard trimmed.hasPrefix("%") else { continue }
            guard let range = trimmed.range(of: "!TEX program", options: .caseInsensitive),
                  let equals = trimmed[range.upperBound...].firstIndex(of: "=")
            else { continue }
            let name = trimmed[trimmed.index(after: equals)...].trimmingCharacters(in: .whitespaces)
            if !name.isEmpty { return name }
        }
        return "lualatex"
    }

    private func locate(_ engine: String) -> String? {
        // TeX Live は PATH に入っていないことがあるため、代表的な場所も見る。
        let candidates = ["/Library/TeX/texbin", "/usr/local/texlive/2024/bin/universal-darwin", "/usr/local/bin", "/opt/homebrew/bin"]
        for directory in candidates {
            let path = directory + "/" + engine
            if FileManager.default.isExecutableFile(atPath: path) { return path }
        }

        let which = Process()
        which.executableURL = URL(fileURLWithPath: "/usr/bin/which")
        which.arguments = [engine]
        let pipe = Pipe()
        which.standardOutput = pipe
        which.standardError = FileHandle.nullDevice
        try? which.run()
        which.waitUntilExit()

        let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return output.isEmpty ? nil : output
    }

    private func run(_ executable: String, on filename: String, in directory: URL) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = [
            "-interaction=nonstopmode",   // 入力待ちで止まらせない。止まると監視ごと固まる
            "-file-line-error",
            filename,
        ]
        process.currentDirectoryURL = directory
        // 標準出力は捨てる。同じ内容がログに残るうえ、パイプを読まずに
        // 放置するとバッファが詰まってコンパイラ側が止まる。
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice

        try? process.run()
        process.waitUntilExit()
    }
}
