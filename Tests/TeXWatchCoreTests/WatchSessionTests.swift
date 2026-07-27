import Testing
@testable import TeXWatchCore

@Suite("監視対象の判定")
struct WatchSessionTests {

    @Test("原稿と素材には反応する")
    func reactsToSources() {
        #expect(WatchSession.isSourceFile("/w/doc.tex"))
        #expect(WatchSession.isSourceFile("/w/hack-fonts.sty"))
        #expect(WatchSession.isSourceFile("/w/ガントチャート.png"))
        #expect(WatchSession.isSourceFile("/w/DOC.TEX"), "拡張子の大小は問わない")
    }

    @Test("自分が生成した中間ファイルには反応しない")
    func ignoresBuildProducts() {
        // ここに反応すると、ビルドが次のビルドを呼ぶ無限ループになる。
        #expect(WatchSession.isSourceFile("/w/doc.log") == false)
        #expect(WatchSession.isSourceFile("/w/doc.aux") == false)
        #expect(WatchSession.isSourceFile("/w/doc.pdf") == false)
        #expect(WatchSession.isSourceFile("/w/doc.toc") == false)
    }

    @Test("エディタの一時ファイルには反応しない")
    func ignoresEditorTemporaries() {
        // 原子的な保存の途中で現れて消える名前。実際に画面に出てしまった。
        #expect(WatchSession.isSourceFile("/w/.!5287!doc.tex") == false)
        #expect(WatchSession.isSourceFile("/w/.doc.tex.swp") == false)
        #expect(WatchSession.isSourceFile("/w/.DS_Store") == false)
    }
}
