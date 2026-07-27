import Foundation

/// ログから拾い出した 1 件の指摘。
///
/// 同じ原因のメッセージ（例：同一フォントで同一文字が欠けている）は
/// パーサ側で 1 件にまとめ、`occurrences` に回数を持たせる。
public struct Diagnostic: Sendable, Equatable {
    public enum Severity: String, Sendable, Comparable {
        case error
        case warning
        case info

        /// 表示順のための重み。error が最も先。
        var rank: Int {
            switch self {
            case .error: return 0
            case .warning: return 1
            case .info: return 2
            }
        }

        public static func < (lhs: Severity, rhs: Severity) -> Bool {
            lhs.rank < rhs.rank
        }
    }

    public enum Kind: String, Sendable {
        /// `! Emergency stop.` など、ビルドが打ち切られたもの
        case fatal
        /// `! Undefined control sequence.`
        case undefinedControlSequence
        /// `! I can't find file ...` / `File \`foo.sty' not found.`
        case fileNotFound
        /// 上記以外の `! LaTeX Error: ...`
        case latexError
        /// 行がはみ出した
        case overfullBox
        /// 行の詰めが緩い
        case underfullBox
        /// フォントに文字が無い（大量に出るのでまとめる対象）
        case missingCharacter
        /// `LaTeX Font Warning: ...`
        case fontWarning
        /// `LaTeX Warning: ...`
        case latexWarning
        /// `Package xxx Warning: ...`
        case packageWarning
        /// 相互参照が未確定。もう一度通す必要がある
        case rerunRequired

        /// 本文とは関係のない体裁上の指摘か。
        ///
        /// 既定の表示ではこれらを畳んで件数だけ出す。全部並べると
        /// 本当のエラーが埋もれるため。
        public var isCosmetic: Bool {
            switch self {
            case .overfullBox, .underfullBox, .missingCharacter, .fontWarning:
                return true
            default:
                return false
            }
        }
    }

    public let severity: Severity
    public let kind: Kind
    /// 人が読む 1 行の説明
    public let message: String
    /// 発生元の .tex ファイル（追跡できた場合）
    public let file: String?
    /// .tex 上の行番号（分かった場合）
    public let line: Int?
    /// ログ中で同じ指摘が出た回数
    public internal(set) var occurrences: Int

    public init(
        severity: Severity,
        kind: Kind,
        message: String,
        file: String? = nil,
        line: Int? = nil,
        occurrences: Int = 1
    ) {
        self.severity = severity
        self.kind = kind
        self.message = message
        self.file = file
        self.line = line
        self.occurrences = occurrences
    }

    /// 同一の指摘としてまとめるためのキー。
    ///
    /// 行番号は含めない。同じ原因が複数箇所で出た場合、行ごとに
    /// 別件として並べると件数が爆発して読めなくなるため。
    var mergeKey: String {
        "\(kind.rawValue)|\(message)|\(file ?? "")"
    }

    /// `path/to/file.tex:42` 形式の位置表記。
    public var location: String? {
        guard let file else { return line.map { "行 \($0)" } }
        guard let line else { return file }
        return "\(file):\(line)"
    }
}
