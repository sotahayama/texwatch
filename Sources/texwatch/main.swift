import Foundation
import TeXWatchCore

let arguments = Array(CommandLine.arguments.dropFirst())

guard let command = arguments.first else {
    print(usage)
    exit(2)
}

switch command {
case "parse":
    guard let path = arguments.dropFirst().first(where: { !$0.hasPrefix("--") }) else {
        FileHandle.standardError.write(Data("ログファイルのパスを指定してください\n".utf8))
        exit(2)
    }
    let showAll = arguments.contains("--all")
    run(parse: path, showAll: showAll)

case "watch":
    guard let path = arguments.dropFirst().first(where: { !$0.hasPrefix("--") }) else {
        FileHandle.standardError.write(Data(".tex ファイルのパスを指定してください\n".utf8))
        exit(2)
    }
    runWatch(path)

case "-h", "--help", "help":
    print(usage)

default:
    FileHandle.standardError.write(Data("不明なコマンド: \(command)\n".utf8))
    print(usage)
    exit(2)
}

// MARK: -

func run(parse path: String, showAll: Bool) {
    guard let data = FileManager.default.contents(atPath: path) else {
        FileHandle.standardError.write(Data("ログを読めませんでした: \(path)\n".utf8))
        exit(1)
    }
    // ログには処理したファイル名がそのまま入るため、環境によっては
    // UTF-8 として不正なバイトが混ざる。破棄せず置換して読み進める。
    let text = String(decoding: data, as: UTF8.self)

    let result = LogParser().parse(text)
    print(format(result, showAll: showAll))
    exit(result.succeeded ? 0 : 1)
}

@Sendable func format(_ result: LogParser.Result, showAll: Bool) -> String {
    var out: [String] = []

    let headline = result.succeeded ? "✅ ビルド成功" : "❌ ビルド失敗"
    out.append("\(headline)  (ログ \(result.totalLines) 行 → 指摘 \(result.diagnostics.count) 件)")

    if let primary = result.primary, !result.succeeded {
        out.append("")
        out.append("原因: \(primary.message)")
        if let location = primary.location {
            out.append("場所: \(location)")
        }
    }

    if result.needsRerun {
        out.append("")
        out.append("↻ 相互参照が未確定です。もう一度コンパイルが必要です。")
    }

    let shown = showAll ? result.diagnostics : result.diagnostics.filter { !$0.kind.isCosmetic }
    if !shown.isEmpty {
        out.append("")
        for diagnostic in shown {
            let mark = diagnostic.severity == .error ? "  ✗" : "  ・"
            let count = diagnostic.occurrences > 1 ? "  ×\(diagnostic.occurrences)" : ""
            let place = diagnostic.location.map { " (\($0))" } ?? ""
            out.append("\(mark) \(diagnostic.message)\(place)\(count)")
        }
    }

    // 畳んだぶんの件数は必ず示す。黙って消すと「出ていない」のか
    // 「隠れている」のか判断できなくなる。
    if !showAll {
        let hidden = result.diagnostics.filter(\.kind.isCosmetic)
        if !hidden.isEmpty {
            let total = hidden.reduce(0) { $0 + $1.occurrences }
            out.append("")
            out.append("  体裁上の指摘 \(hidden.count) 種類 / 延べ \(total) 件は省略しました（--all で表示）")
        }
    }

    return out.joined(separator: "\n")
}

func runWatch(_ path: String) {
    guard FileManager.default.fileExists(atPath: path) else {
        FileHandle.standardError.write(Data("ファイルが見つかりません: \(path)\n".utf8))
        exit(1)
    }

    // 出力先が端末でないとき、標準出力はまとめて書き出す設定になる。
    // 常駐して逐次報告するツールでは、ログに残らないまま溜まってしまうので
    // 行単位で流し出すよう明示する。
    setvbuf(stdout, nil, _IOLBF, 0)

    let name = URL(fileURLWithPath: path).lastPathComponent
    print("👀 監視中: \(name)")
    print("   保存すると自動でビルドします。Ctrl+C で終了。\n")

    let session = WatchSession(texPath: path) { event in
        switch event {
        case .started(let reason):
            print("\(timestamp())  ⏳ ビルド開始（\(reason)）")

        case .finished(let outcome):
            let seconds = String(format: "%.1f", outcome.duration)
            let passes = outcome.passes > 1 ? " / \(outcome.passes) 回通し" : ""
            print(format(outcome.result, showAll: false))
            print("   \(outcome.engine) \(seconds) 秒\(passes)\n")

        case .failed(let message):
            print("\(timestamp())  ⚠️  \(message)\n")
        }
    }

    session.start()
    // FSEvents はランループ上で配送されるため、明け渡して待つ。
    RunLoop.main.run()
}

@Sendable func timestamp() -> String {
    let formatter = DateFormatter()
    formatter.dateFormat = "HH:mm:ss"
    return formatter.string(from: Date())
}

var usage: String {
    """
    texwatch — LaTeX のログから、直すべき 1 件を取り出す

    使い方:
      texwatch parse <file.log> [--all]     ログを 1 回だけ解析する
      texwatch watch <file.tex>             保存を検知して自動でビルドする

    オプション:
      --all    行のはみ出しや欠落文字など、体裁上の指摘も全て表示する
    """
}
