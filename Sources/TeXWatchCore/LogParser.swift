import Foundation

/// LaTeX の .log を読んで、人が対処できる形の指摘に変換する。
///
/// ログは実測で 2,000 行を超えるが、そのうち原因究明に必要なのは数行しかない。
/// 残りは同じ警告の繰り返しなので、ここで畳んでから外に出す。
public struct LogParser: Sendable {

    public struct Result: Sendable {
        /// 重要度順（error → warning → info）に並んだ指摘
        public let diagnostics: [Diagnostic]
        /// 相互参照の確定にもう一度コンパイルが要るか
        public let needsRerun: Bool
        /// PDF が出力されたか
        public let producedOutput: Bool
        /// ログの総行数（畳む前の量を示すために保持）
        public let totalLines: Int

        public var errors: [Diagnostic] { diagnostics.filter { $0.severity == .error } }
        public var warnings: [Diagnostic] { diagnostics.filter { $0.severity == .warning } }

        /// ビルドが成功したとみなせるか。
        public var succeeded: Bool { errors.isEmpty && producedOutput }

        /// 最初に直すべき 1 件。通知に出すのはこれだけでいい。
        public var primary: Diagnostic? {
            errors.first ?? diagnostics.first { !$0.kind.isCosmetic }
        }
    }

    /// TeX が出力を折り返す桁数（`max_print_line`）。既定は 79。
    private let maxPrintLine: Int

    public init(maxPrintLine: Int = 79) {
        self.maxPrintLine = maxPrintLine
    }

    // MARK: - 本体

    public func parse(_ text: String) -> Result {
        let rawLines = text.components(separatedBy: .newlines)
        let lines = unwrap(rawLines)

        var collected: [Diagnostic] = []
        var order: [String: Int] = [:]   // mergeKey -> collected 内の位置
        var fileStack: [String?] = []
        var needsRerun = false
        var producedOutput = false

        func add(_ diagnostic: Diagnostic) {
            if let index = order[diagnostic.mergeKey] {
                collected[index].occurrences += diagnostic.occurrences
            } else {
                order[diagnostic.mergeKey] = collected.count
                collected.append(diagnostic)
            }
        }

        for (index, line) in lines.enumerated() {
            // 括弧の追跡はこの行を読み終えてから行うので、指摘の帰属先は
            // 「この行に入る直前に開いていたファイル」になる。行の途中で
            // ファイルが切り替わる稀なケースでは 1 つ手前に寄るが、
            // 原因箇所の特定には十分な精度がある。
            let currentFile = fileStack.compactMap { $0 }.last

            if line.hasPrefix("!") {
                add(parseError(line, following: lines, from: index, file: currentFile))
            } else if let diagnostic = parseWarning(line, file: currentFile) {
                add(diagnostic)
            }

            if line.contains("Rerun to get") || line.contains("Label(s) may have changed") {
                needsRerun = true
            }
            if line.hasPrefix("Output written on") {
                producedOutput = true
            }

            track(line, into: &fileStack)
        }

        let sorted = collected.enumerated()
            .sorted { lhs, rhs in
                if lhs.element.severity != rhs.element.severity {
                    return lhs.element.severity < rhs.element.severity
                }
                // 同じ重要度なら、体裁上の指摘を後ろへ回す
                if lhs.element.kind.isCosmetic != rhs.element.kind.isCosmetic {
                    return !lhs.element.kind.isCosmetic
                }
                return lhs.offset < rhs.offset   // それ以外はログの出現順
            }
            .map(\.element)

        return Result(
            diagnostics: sorted,
            needsRerun: needsRerun,
            producedOutput: producedOutput,
            totalLines: rawLines.count
        )
    }

    // MARK: - 折り返しの復元

    /// TeX は `max_print_line` 桁で機械的に改行するため、ファイル名や
    /// メッセージが途中で切れる。バイト長が丁度その桁数の行は継続行とみなして
    /// 連結する（TeX が数えているのは文字数ではなくバイト数）。
    func unwrap(_ lines: [String]) -> [String] {
        var result: [String] = []
        var buffer: String?

        for line in lines {
            let joined = (buffer ?? "") + line
            if line.utf8.count == maxPrintLine {
                buffer = joined
            } else {
                result.append(joined)
                buffer = nil
            }
        }
        if let buffer { result.append(buffer) }
        return result
    }

    // MARK: - エラー行

    private func parseError(
        _ line: String,
        following lines: [String],
        from index: Int,
        file: String?
    ) -> Diagnostic {
        let body = line.dropFirst().trimmingCharacters(in: .whitespaces)
        let lineNumber = findSourceLine(after: index, in: lines)

        let kind: Diagnostic.Kind
        if body.hasPrefix("Undefined control sequence") {
            kind = .undefinedControlSequence
        } else if body.contains("I can't find file") || body.contains("not found") {
            kind = .fileNotFound
        } else if body.hasPrefix("Emergency stop") || body.contains("Fatal error") {
            kind = .fatal
        } else {
            kind = .latexError
        }

        return Diagnostic(
            severity: .error,
            kind: kind,
            message: body,
            file: file,
            line: lineNumber
        )
    }

    /// エラーの直後に現れる `l.123 \foo` から、.tex 側の行番号を取る。
    private func findSourceLine(after index: Int, in lines: [String]) -> Int? {
        let window = lines[index..<min(index + 8, lines.count)]
        for line in window where line.hasPrefix("l.") {
            let digits = line.dropFirst(2).prefix { $0.isNumber }
            if let number = Int(digits) { return number }
        }
        return nil
    }

    // MARK: - 警告行

    private func parseWarning(_ line: String, file: String?) -> Diagnostic? {
        if line.hasPrefix("Missing character:") {
            // 「この文字がこのフォントに無い」は同じ組み合わせで数百行出る。
            // 文字とフォントだけ残せば 1 件に畳める。
            return Diagnostic(
                severity: .warning,
                kind: .missingCharacter,
                message: line.replacingOccurrences(of: "Missing character: There is no ", with: "文字が無い: "),
                file: file
            )
        }

        if line.hasPrefix("Overfull \\hbox") || line.hasPrefix("Overfull \\vbox") {
            return Diagnostic(
                severity: .warning,
                kind: .overfullBox,
                message: line,
                file: file,
                line: sourceLine(inParagraphOf: line)
            )
        }

        if line.hasPrefix("Underfull \\hbox") || line.hasPrefix("Underfull \\vbox") {
            return Diagnostic(
                severity: .warning,
                kind: .underfullBox,
                message: line,
                file: file,
                line: sourceLine(inParagraphOf: line)
            )
        }

        if line.hasPrefix("LaTeX Font Warning:") {
            return Diagnostic(
                severity: .warning,
                kind: .fontWarning,
                message: String(line.dropFirst("LaTeX Font Warning:".count)).trimmingCharacters(in: .whitespaces),
                file: file
            )
        }

        if line.hasPrefix("LaTeX Warning:") {
            let body = String(line.dropFirst("LaTeX Warning:".count)).trimmingCharacters(in: .whitespaces)
            return Diagnostic(
                severity: .warning,
                kind: .latexWarning,
                message: body,
                file: file,
                line: sourceLine(onInputLineOf: body)
            )
        }

        if line.hasPrefix("Package "), let range = line.range(of: " Warning:") {
            let name = line[line.index(line.startIndex, offsetBy: 8)..<range.lowerBound]
            let body = String(line[range.upperBound...]).trimmingCharacters(in: .whitespaces)
            return Diagnostic(
                severity: .warning,
                kind: .packageWarning,
                message: "[\(name)] \(body)",
                file: file,
                line: sourceLine(onInputLineOf: body)
            )
        }

        return nil
    }

    /// `... at lines 430--447` から先頭の行番号を取る。
    private func sourceLine(inParagraphOf line: String) -> Int? {
        guard let range = line.range(of: "at lines ") else { return nil }
        let digits = line[range.upperBound...].prefix { $0.isNumber }
        return Int(digits)
    }

    /// `... on input line 42.` から行番号を取る。
    private func sourceLine(onInputLineOf line: String) -> Int? {
        guard let range = line.range(of: "on input line ") else { return nil }
        let digits = line[range.upperBound...].prefix { $0.isNumber }
        return Int(digits)
    }

    // MARK: - 処理中ファイルの追跡

    /// ログ中の `(` `)` は読み込んだファイルの入れ子を表す。深さを保ちながら
    /// 現在処理中のファイルを追う。
    ///
    /// 括弧はファイル以外の用途でも現れるため、ファイル名らしくないものは
    /// `nil` として積む。捨てずに積むのは、深さがずれて以降の帰属が
    /// 総崩れになるのを防ぐため。
    private func track(_ line: String, into stack: inout [String?]) {
        var iterator = line.startIndex
        while iterator < line.endIndex {
            let character = line[iterator]
            if character == "(" {
                let after = line.index(after: iterator)
                let token = filename(startingAt: after, in: line)
                stack.append(looksLikePath(token) ? String(token) : nil)
                // 末尾に残した閉じ括弧はこの後の走査で普通に閉じ括弧として拾う。
                iterator = line.index(after, offsetBy: token.count)
                continue
            }
            if character == ")" , !stack.isEmpty {
                stack.removeLast()
            }
            iterator = line.index(after: iterator)
        }
    }

    /// 開き括弧の直後からファイル名を切り出す。
    ///
    /// ファイル名自体に括弧が入りうるのが厄介なところで（実際に
    /// `計画書(2026年6月26日版).tex` のような名前が使われる）、
    /// 括弧で一律に切ると名前が途中で欠ける。
    ///
    /// かといって空白まで飲み込むと、今度は
    /// `No file TS1HiraginoSansW6(1).fd.` のような文中の括弧で
    /// 閉じ括弧まで巻き込み、入れ子の深さが戻らなくなる。
    ///
    /// そこで、自分で開いた括弧に対応する閉じ括弧だけを名前の一部とし、
    /// 釣り合わない閉じ括弧に当たったらそこで切る。
    private func filename(startingAt index: String.Index, in line: String) -> Substring {
        var depth = 0
        var end = index

        while end < line.endIndex {
            let character = line[end]
            if character.isWhitespace { break }
            if character == ")" {
                if depth == 0 { break }   // 自分の開き括弧より外側なので名前ではない
                depth -= 1
            }
            if character == "(" { depth += 1 }
            end = line.index(after: end)
        }

        return line[index..<end]
    }

    private func looksLikePath(_ token: Substring) -> Bool {
        guard token.count > 2, token.contains(".") else { return false }
        // `(preloaded format=uplatex 2024.5.23)` のような代入表記を除く
        guard !token.contains("=") else { return false }
        return true
    }
}
