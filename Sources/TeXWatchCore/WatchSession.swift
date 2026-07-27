import Foundation

/// 保存を検知して自動でビルドする一連の流れをまとめたもの。
public final class WatchSession: @unchecked Sendable {

    /// 保存されても反応しない拡張子を決めるための、反応する側の一覧。
    ///
    /// ここを絞るのは好みの問題ではなく必須の対策で、ビルドは監視対象と
    /// 同じ場所に .log / .aux / .pdf を書き出す。これに反応してしまうと
    /// 「ビルド → ファイルが変わる → ビルド」で永久に止まらなくなる。
    public static let sourceExtensions: Set<String> = [
        "tex", "sty", "cls", "bib", "png", "jpg", "jpeg",
    ]

    /// 保存に反応すべきファイルか。
    ///
    /// 拡張子だけでは足りない。エディタは保存のたびに `.!5287!doc.tex` や
    /// `.doc.tex.swp` のような作業用ファイルを同じ場所に作って消すので、
    /// 拡張子だけ見ていると、実体のない名前を「変更されたファイル」として
    /// 報告してしまう。隠しファイルは無視する。
    public static func isSourceFile(_ path: String) -> Bool {
        let name = URL(fileURLWithPath: path).lastPathComponent
        guard !name.hasPrefix(".") else { return false }
        return sourceExtensions.contains(URL(fileURLWithPath: path).pathExtension.lowercased())
    }

    public enum Event: Sendable {
        case started(reason: String)
        case finished(BuildRunner.Outcome)
        case failed(String)
    }

    private let texPath: String
    private let runner: BuildRunner
    private let notify: @Sendable (Event) -> Void

    private let queue = DispatchQueue(label: "dev.texwatch.build")
    private let lock = NSLock()
    private var building = false
    private var dirty = false
    private var watcher: FileWatcher?

    public init(
        texPath: String,
        runner: BuildRunner = BuildRunner(),
        onEvent: @escaping @Sendable (Event) -> Void
    ) {
        self.texPath = texPath
        self.runner = runner
        self.notify = onEvent
    }

    public func start() {
        let directory = URL(fileURLWithPath: texPath).deletingLastPathComponent().path

        let watcher = FileWatcher(directories: [directory]) { [weak self] changed in
            guard let self else { return }
            let sources = changed.filter(Self.isSourceFile)
            guard !sources.isEmpty else { return }
            let names = sources.map { URL(fileURLWithPath: $0).lastPathComponent }.sorted()
            self.requestBuild(reason: names.joined(separator: ", "))
        }
        watcher.start()
        self.watcher = watcher

        requestBuild(reason: "起動時")
    }

    public func stop() {
        watcher?.stop()
        watcher = nil
    }

    /// ビルド要求。走っている最中なら「あとでもう一度」だけ覚えておく。
    ///
    /// 走行中のコンパイラを止めて割り込む手もあるが、途中で殺すと
    /// .aux が半端な状態で残り、次のビルドが実際には存在しない
    /// エラーを出す。原因の分からないエラーを見せるくらいなら、
    /// 1 回分待たせるほうがましだと判断した。
    private func requestBuild(reason: String) {
        lock.lock()
        if building {
            dirty = true
            lock.unlock()
            return
        }
        building = true
        lock.unlock()

        queue.async { [self] in
            perform(reason: reason)

            while true {
                lock.lock()
                if dirty {
                    dirty = false
                    lock.unlock()
                    perform(reason: "変更あり")
                    continue
                }
                building = false
                lock.unlock()
                break
            }
        }
    }

    private func perform(reason: String) {
        notify(.started(reason: reason))
        do {
            notify(.finished(try runner.build(texPath)))
        } catch {
            notify(.failed(String(describing: error)))
        }
    }
}
