import Testing
@testable import TeXWatchCore

@Suite("ログ解析")
struct LogParserTests {

    @Test("打ち切りはエラーとして拾う")
    func emergencyStopIsReportedAsError() {
        let log = """
        This is e-upTeX, Version 3.141592653
        entering extended mode
        ! I can't find file `template.tex'.
        <*> template.tex

        ! Emergency stop.
        No pages of output.
        """

        let result = LogParser().parse(log)

        #expect(result.succeeded == false)
        #expect(result.errors.count == 2)
        #expect(result.errors.first?.kind == .fileNotFound)
    }

    @Test("同じ欠落文字は 1 件にまとめる")
    func missingCharactersAreMergedIntoOneEntry() {
        let repeated = Array(
            repeating: "Missing character: There is no O (U+004F) in font ts1-stix2text!",
            count: 120
        ).joined(separator: "\n")
        let log = repeated + "\nOutput written on out.pdf (1 page).\n"

        let result = LogParser().parse(log)
        let merged = result.diagnostics.filter { $0.kind == .missingCharacter }

        #expect(merged.count == 1)
        #expect(merged.first?.occurrences == 120)
        #expect(result.succeeded)
    }

    @Test("はみ出しは元の行番号を持つ")
    func overfullBoxCarriesSourceLine() {
        let result = LogParser().parse("Overfull \\hbox (58.67152pt too wide) in paragraph at lines 430--447")

        #expect(result.diagnostics.first?.kind == .overfullBox)
        #expect(result.diagnostics.first?.line == 430)
    }

    @Test("未定義コマンドは元の行番号を持つ")
    func undefinedControlSequenceCarriesSourceLine() {
        let log = """
        ! Undefined control sequence.
        l.42 \\progbar
                      {100}
        """

        let result = LogParser().parse(log)

        #expect(result.errors.first?.kind == .undefinedControlSequence)
        #expect(result.errors.first?.line == 42)
    }

    @Test("再コンパイル要求を検出する")
    func rerunIsDetected() {
        let log = """
        LaTeX Warning: Label(s) may have changed. Rerun to get cross-references right.
        Output written on out.pdf (12 pages).
        """

        #expect(LogParser().parse(log).needsRerun)
    }

    @Test("折り返された行を復元してから照合する")
    func wrappedLinesAreJoinedBeforeMatching() {
        // TeX は max_print_line バイトで機械的に折り返す。
        // 復元しないと行末で切れたメッセージを取りこぼす。
        let parser = LogParser(maxPrintLine: 20)

        #expect(parser.unwrap(["12345678901234567890", "continued", "next"])
                == ["12345678901234567890continued", "next"])
    }

    @Test("重要度順に並ぶ")
    func diagnosticsAreOrderedBySeverity() {
        let log = """
        Overfull \\hbox (10.0pt too wide) in paragraph at lines 1--2
        LaTeX Warning: Reference `fig:1' undefined on input line 5.
        ! Undefined control sequence.
        l.9 \\nope
        """

        let result = LogParser().parse(log)

        #expect(result.diagnostics.first?.severity == .error)
        #expect(result.diagnostics.last?.kind == .overfullBox)
    }

    @Test("括弧の入れ子から発生元ファイルを特定する")
    func fileAttributionFollowsParenthesisNesting() {
        let log = """
        (./main.tex (./chapter.tex
        Overfull \\hbox (5.0pt too wide) in paragraph at lines 3--4
        ))
        """

        #expect(LogParser().parse(log).diagnostics.first?.file == "./chapter.tex")
    }

    @Test("ファイル名に含まれる括弧で名前が切れない")
    func filenameContainingParenthesesIsKeptWhole() {
        // 実際のプロジェクトのファイル名がこの形をしていて、
        // 括弧を入れ子の記号として扱うと名前が途中で欠けていた。
        let log = """
        (./28_計画書・設計書(2026年6月26日版)_24G1110.tex
        Overfull \\hbox (5.0pt too wide) in paragraph at lines 3--4
        )
        """

        let result = LogParser().parse(log)

        #expect(result.diagnostics.first?.file == "./28_計画書・設計書(2026年6月26日版)_24G1110.tex")
    }

    @Test("文中の括弧を入れ子と誤認しない")
    func parenthesesInProseDoNotCorruptTheStack() {
        // 実ログにあった行。`(1)` の閉じ括弧を名前として飲み込むと
        // 深さが戻らなくなり、以降すべての帰属先が壊れていた。
        let log = """
        (./main.tex
        LaTeX Font Info:    No file TS1HiraginoSansW6(1).fd. on input line 421.
        Overfull \\hbox (5.0pt too wide) in paragraph at lines 3--4
        )
        """

        let result = LogParser().parse(log)

        #expect(result.diagnostics.first?.file == "./main.tex")
    }

    @Test("ファイル名の直後の閉じ括弧で深さが戻る")
    func closingParenthesisRightAfterFilenamePopsTheStack() {
        let log = """
        (./main.tex (./inner.tex)
        Overfull \\hbox (5.0pt too wide) in paragraph at lines 3--4
        )
        """

        let result = LogParser().parse(log)

        #expect(result.diagnostics.first?.file == "./main.tex")
    }
}
