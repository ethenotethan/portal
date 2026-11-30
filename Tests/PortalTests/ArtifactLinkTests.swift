import Foundation
import Testing
import WebKit
@testable import Portal

// Links from one HTML artifact to another: what counts as a link, how the
// trail steps, and what the real navigation delegate does with one.

@Suite("Artifact links")
internal struct ArtifactLinkTests {
    private func id(_ string: String) -> String? {
        URL(string: string).flatMap(HTMLArtifactLink.init(url:))?.artifactID
    }

    @Test("an artifact: href names the target by id, in either spelling")
    internal func parsesBothSpellings() {
        #expect(id("artifact:q3-report") == "q3-report")
        #expect(id("artifact://q3-report") == "q3-report")
        #expect(id("ARTIFACT:team.roster_2") == "team.roster_2")
        #expect(id("artifact:q3-report#totals") == "q3-report")
        #expect(id("artifact:q3-report?tab=1") == "q3-report")
    }

    @Test("anything that is not an artifact id is not a link")
    internal func rejectsOtherURLs() {
        #expect(id("https://example.com/artifact:q3") == nil)
        #expect(id("artifact:") == nil)
        #expect(id("artifact:-leading-dash") == nil)
        #expect(id("artifact:a/b") == nil)
        #expect(id("artifact:" + String(repeating: "a", count: 129)) == nil)
        #expect(id("hermes-artifact-action://invoke?binding_id=x") == nil)
    }

    @Test("the trail steps forward through followed links and back out again")
    internal func historySteps() {
        var history = ArtifactLinkHistory()
        #expect(history.current == nil)

        history.follow("index", root: "index")
        #expect(history.current == nil, "a link to the artifact on screen goes nowhere")

        history.follow("page-one", root: "index")
        history.follow("page-one", root: "index")
        history.follow("page-two", root: "index")
        #expect(history.followed == ["page-one", "page-two"])
        #expect(history.previous(root: "index") == "page-one")

        // Linking back to the start is another step, so Back retraces it.
        history.follow("index", root: "index")
        #expect(history.current == "index")
        #expect(history.previous(root: "index") == "page-two")

        history.back()
        history.back()
        #expect(history.current == "page-one")
        #expect(history.previous(root: "index") == "index")
        history.back()
        history.back()
        #expect(history.current == nil)
    }
}

#if os(macOS)
@MainActor
private final class LinkPage {
    internal let webView: WKWebView
    internal let delegate = HTMLNavigationDelegate()
    internal private(set) var opened: [String] = []

    internal init(html: String) async {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 800, height: 600), configuration: configuration)
        delegate.onArtifactLink = { [weak self] id in self?.opened.append(id) }
        webView.navigationDelegate = delegate
        webView.loadHTMLString(html, baseURL: nil)
        await wait { await self.value("document.getElementById('next') ? 'ready' : ''") == "ready" }
    }

    internal func run(_ script: String) async {
        _ = try? await webView.evaluateJavaScript(script)
    }

    /// Activate the good link and wait for it to be reported. Navigation
    /// requests are decided in order, so whatever a test did before this has
    /// been decided by the time it returns: no sleep stands in for "nothing
    /// happened".
    internal func clickGoodLink() async {
        let before = opened.count
        await run("document.getElementById('next').click()")
        await wait { self.opened.count > before }
    }

    internal var title: String {
        get async { await value("document.title") }
    }

    private func value(_ script: String) async -> String {
        (try? await webView.evaluateJavaScript(script) as? String) ?? ""
    }

    private func wait(until condition: @MainActor () async -> Bool) async {
        for _ in 0..<400 {
            if await condition() { return }
            try? await Task.sleep(nanoseconds: 25_000_000)
        }
    }
}

@Suite("Artifact links on a real page", .serialized)
@MainActor
internal struct ArtifactLinkPageTests {
    private static let html = """
        <html><head><title>index</title></head><body>
        <a id="next" href="artifact:page-one">Page one</a>
        <a id="bad" href="artifact:not/an/id">Broken</a>
        </body></html>
        """

    @Test("an activated link reports its target and leaves the page where it is")
    internal func activatedLinkOpensTarget() async {
        let page = await LinkPage(html: Self.html)
        await page.clickGoodLink()
        #expect(page.opened == ["page-one"])
        #expect(await page.title == "index")
    }

    @Test("a script that sets location to an artifact moves nothing")
    internal func scriptedLocationIsIgnored() async {
        let page = await LinkPage(html: Self.html)
        await page.run("window.location.href = 'artifact:page-two'")
        await page.clickGoodLink()
        #expect(page.opened == ["page-one"])
        #expect(await page.title == "index")
    }

    @Test("a malformed artifact link is cancelled without opening anything")
    internal func malformedLinkIsCancelled() async {
        let page = await LinkPage(html: Self.html)
        await page.run("document.getElementById('bad').click()")
        await page.clickGoodLink()
        #expect(page.opened == ["page-one"])
        #expect(await page.title == "index")
    }
}
#endif
