import Foundation
@testable import ReadingList
import Testing
import WebKit

/// Loads hostile pages in a real web view. Links that would open in another
/// app are recorded instead.
@Suite("Web preview security")
@MainActor
struct WebPreviewSecurityTests {
    private let site = FakeSite()
    private let coordinator = WebPreviewView.Coordinator()
    private let webView: WKWebView
    private let opened = OpenedLinks()

    init() {
        let configuration = WKWebViewConfiguration()
        configuration.setURLSchemeHandler(site, forURLScheme: "site")
        webView = coordinator.makeWebView(configuration: configuration)
        coordinator.openExternally = { [opened] in opened.urls.append($0) }
    }

    @Test func pageScriptCannotOpenLinksWhileTheArticleLoads() async throws {
        site.pages["news/article"] = articlePage("<script>setInterval(() => window.open('someapp://run'), 5)</script>")
        try await showArticle()
        try await Task.sleep(for: .seconds(1))

        #expect(opened.urls.isEmpty)
    }

    @Test func articleOnlyLoadsFramesFromVideoSites() async throws {
        site.pages["news/article"] = articlePage("<iframe src=\"site://evil/frame?//youtube.com/\"></iframe>")
        site.pages["evil/frame"] = "<script>setInterval(() => window.open('https://evil.example/'), 20)</script>"
        try await showArticle()
        #expect(try await evaluate("return document.querySelectorAll('iframe').length") as? Int == 1)

        site.requests.removeAll()
        try await Task.sleep(for: .seconds(1))
        #expect(!site.requests.contains { $0.host() == "evil" })
        #expect(opened.urls.isEmpty)
    }

    @Test func articleLinksOnlyOpenWebAndMailAddresses() async throws {
        site.pages["news/article"] = articlePage("""
        <p>Some links, <a href="someapp://run?argument=1">one</a>, <a href="smb://evil.example/share">two</a>,
        <a href="https://example.com/next">three</a>, <a href="mailto:jane@example.com">four</a>.</p>
        """)
        try await showArticle()
        for index in 0 ..< 4 {
            _ = try await evaluate("document.links[\(index)].click()")
            try await Task.sleep(for: .milliseconds(200))
        }

        #expect(opened.urls.map(\.absoluteString) == ["https://example.com/next", "mailto:jane@example.com"])
    }

    @Test func articleKeepsTheOriginOfThePageItCameFrom() async throws {
        site.pages["forum/topic"] = articlePage("")
        site.pages["evil/article"] = articlePage("")
        let saved = try #require(URL(string: "site://forum/topic"))
        coordinator.update(url: saved, isReaderModeEnabled: false)
        try await waitUntil("document.readyState == 'complete' && location.host == 'forum'")
        _ = try await evaluate("location.href = 'site://evil/article'")
        try await waitUntil("document.readyState == 'complete' && location.host == 'evil'")

        coordinator.update(url: saved, isReaderModeEnabled: true)
        try await waitUntil(Self.isReaderPage)
        #expect(try await evaluate("return location.origin") as? String == "site://evil")
    }

    @Test func embeddedFrameCannotReplaceThePage() async throws {
        site.pages["news/article"] = articlePage("<iframe src='site://evil/frame'></iframe>")
        site.pages["evil/frame"] = "<script>setInterval(() => window.open('site://evil/login'), 20)</script>"
        site.pages["evil/login"] = "Sign in"
        try coordinator.update(url: #require(URL(string: "site://news/article")), isReaderModeEnabled: false)
        try await waitUntil("document.readyState == 'complete' && location.host == 'news'")
        try await Task.sleep(for: .seconds(1))

        #expect(webView.url?.host() == "news")
    }

    @Test func pageLanguageCannotRemoveTheContentSecurityPolicy() async throws {
        site.pages["news/article"] = articlePage("", attributes: "lang='x\"&#x301; a=&#39;&#x301;'")
        try await showArticle()

        #expect(try await evaluate("return document.documentElement.getAttributeNames().join()") as? String == "lang")
    }

    // MARK: Helpers

    private static let isReaderPage = "!!document.querySelector('meta[http-equiv=Content-Security-Policy]')"

    private func showArticle() async throws {
        try coordinator.update(url: #require(URL(string: "site://news/article")), isReaderModeEnabled: true)
        try await waitUntil(Self.isReaderPage)
    }

    private func evaluate(_ script: String) async throws -> Any? {
        try await webView.callAsyncJavaScript(script, contentWorld: .world(name: "Test"))
    }

    private func waitUntil(_ condition: String) async throws {
        let deadline = ContinuousClock.now + .seconds(10)
        while ContinuousClock.now < deadline {
            if try await evaluate("return \(condition)") as? Bool == true {
                return
            }
            try await Task.sleep(for: .milliseconds(20))
        }
        Issue.record("Timed out waiting for \(condition)")
    }

    private func articlePage(_ extra: String, attributes: String = "") -> String {
        let sentence = "This is a long enough sentence, with commas, for the article extractor to keep. "
        let paragraph = "<p>\(String(repeating: sentence, count: 12))</p>"
        return """
        <!DOCTYPE html><html \(attributes)><head><title>Article</title></head>
        <body><article>\(paragraph)\(paragraph)\(extra)\(paragraph)</article></body></html>
        """
    }
}

@MainActor
private final class OpenedLinks {
    var urls: [URL] = []
}

@MainActor
private final class FakeSite: NSObject, WKURLSchemeHandler {
    var pages: [String: String] = [:]
    var requests: [URL] = []

    func webView(_: WKWebView, start task: any WKURLSchemeTask) {
        guard let url = task.request.url,
              let response = HTTPURLResponse(
                  url: url,
                  statusCode: 200,
                  httpVersion: nil,
                  headerFields: ["Content-Type": "text/html; charset=utf-8"]
              )
        else {
            return
        }
        requests.append(url)
        task.didReceive(response)
        task.didReceive(Data((pages["\(url.host() ?? "")\(url.path())"] ?? "").utf8))
        task.didFinish()
    }

    func webView(_: WKWebView, stop _: any WKURLSchemeTask) {}
}
