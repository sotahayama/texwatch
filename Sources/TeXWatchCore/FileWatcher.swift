import Foundation
import CoreServices

/// ディレクトリを監視して、保存されたファイルを通知する。
///
/// 単一ファイルを直接監視しない理由：多くのエディタは保存時に
/// 「一時ファイルへ書く → 元の名前に置き換える」という手順を踏む。
/// ファイルを直接握っていると、置き換えられた瞬間に監視対象が
/// 古い実体のまま取り残され、以後の保存を一切拾えなくなる。
/// だから親ディレクトリを見る。
public final class FileWatcher: @unchecked Sendable {

    public typealias Handler = @Sendable (Set<String>) -> Void

    private let directories: [String]
    private let latency: TimeInterval
    private let debounce: TimeInterval
    private let handler: Handler

    private let queue = DispatchQueue(label: "dev.texwatch.filewatcher")
    private var stream: FSEventStreamRef?
    private var accumulated: Set<String> = []
    private var pending: DispatchWorkItem?

    /// - Parameters:
    ///   - latency: FSEvents 側でイベントをまとめる秒数
    ///   - debounce: 最後の変更からこの秒数だけ待ってから通知する
    public init(
        directories: [String],
        latency: TimeInterval = 0.1,
        debounce: TimeInterval = 0.3,
        handler: @escaping Handler
    ) {
        self.directories = directories
        self.latency = latency
        self.debounce = debounce
        self.handler = handler
    }

    deinit { stop() }

    public func start() {
        var context = FSEventStreamContext(
            version: 0,
            info: Unmanaged.passUnretained(self).toOpaque(),
            retain: nil,
            release: nil,
            copyDescription: nil
        )

        let flags = UInt32(
            kFSEventStreamCreateFlagFileEvents |   // ディレクトリ単位ではなくファイル単位で受け取る
            kFSEventStreamCreateFlagNoDefer        // まとめ時間の先頭で発火させる（保存直後に動かしたい）
        )

        guard let stream = FSEventStreamCreate(
            kCFAllocatorDefault,
            eventCallback,
            &context,
            directories as CFArray,
            FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
            latency,
            flags
        ) else { return }

        self.stream = stream
        FSEventStreamSetDispatchQueue(stream, queue)
        FSEventStreamStart(stream)
    }

    public func stop() {
        guard let stream else { return }
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
        self.stream = nil
    }

    /// FSEvents から届いたパスを溜め、静まってからまとめて渡す。
    ///
    /// 1 回の保存で複数のイベントが来る（書き込み・属性変更・名前変更）。
    /// そのたびにビルドを始めると同じ内容を何度も組み直すことになるので、
    /// 変更が止まるまで待ち合わせる。
    fileprivate func received(_ paths: [String]) {
        queue.async { [self] in
            accumulated.formUnion(paths)
            pending?.cancel()

            let work = DispatchWorkItem { [self] in
                let batch = accumulated
                accumulated.removeAll()
                guard !batch.isEmpty else { return }
                handler(batch)
            }
            pending = work
            queue.asyncAfter(deadline: .now() + debounce, execute: work)
        }
    }
}

/// FSEvents は C の関数ポインタしか受け取らないため、コンテキストに
/// 渡しておいた自身のポインタからインスタンスを復元する。
private let eventCallback: FSEventStreamCallback = { _, info, count, eventPaths, _, _ in
    guard let info else { return }
    let watcher = Unmanaged<FileWatcher>.fromOpaque(info).takeUnretainedValue()

    let paths = eventPaths.assumingMemoryBound(to: UnsafePointer<CChar>?.self)
    var collected: [String] = []
    for index in 0..<count {
        if let raw = paths[index] {
            collected.append(String(cString: raw))
        }
    }
    watcher.received(collected)
}
