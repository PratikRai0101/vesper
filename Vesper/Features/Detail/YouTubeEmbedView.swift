import SwiftUI
import WebKit

/// YouTube's own player inside a `WKWebView`, using the privacy-enhanced
/// `youtube-nocookie.com` embed. The page is loaded with
/// `youtube-nocookie.com` as its base URL; without a proper base URL YouTube
/// answers the embed with error 153.
///
/// Reusable wherever a YouTube video should play in place: the film page's
/// Trailer and later the Picks page.
struct YouTubeEmbedView: View {
    let videoKey: String
    var accessibilityLabelText: String = "Trailer"

    var body: some View {
        YouTubeWebView(videoKey: videoKey, accessibilityLabelText: accessibilityLabelText)
            .background(Color.black)
    }
}

/// Full-screen Trailer presentation used by the film page. Black, with a
/// close button top-left like the other full-screen boards.
struct YouTubeTrailerSheet: View {
    let videoKey: String
    var title: String? = nil
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ZStack(alignment: .topLeading) {
            Color.black.ignoresSafeArea()
            YouTubeEmbedView(
                videoKey: videoKey,
                accessibilityLabelText: title.map { "\($0) trailer" } ?? "Trailer"
            )
            .ignoresSafeArea()

            VesperCloseButton {
                dismiss()
            }
            .padding(.top, 26)
            .padding(.leading, 32)
        }
        .background(Color.black.ignoresSafeArea())
        .preferredColorScheme(.dark)
    }
}

private struct YouTubeWebView: UIViewRepresentable {
    let videoKey: String
    let accessibilityLabelText: String

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.allowsInlineMediaPlayback = true
        configuration.mediaTypesRequiringUserActionForPlayback = []
        if #available(iOS 17.0, *) {
            configuration.allowsPictureInPictureMediaPlayback = true
        }
        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.isOpaque = true
        webView.backgroundColor = .black
        webView.scrollView.backgroundColor = .black
        webView.scrollView.isScrollEnabled = false
        webView.navigationDelegate = context.coordinator
        webView.allowsBackForwardNavigationGestures = false
        webView.accessibilityLabel = accessibilityLabelText
        webView.isAccessibilityElement = true
        load(into: webView)
        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {
        guard webView.accessibilityIdentifier != videoKey else { return }
        load(into: webView)
    }

    private func load(into webView: WKWebView) {
        webView.accessibilityIdentifier = videoKey
        guard let html = TrailerPicker.embedHTML(for: videoKey) else {
            webView.loadHTMLString("<html><body style=\"background:#000\"></body></html>", baseURL: TrailerPicker.embedBaseURL)
            return
        }
        webView.loadHTMLString(html, baseURL: TrailerPicker.embedBaseURL)
    }

    final class Coordinator: NSObject, WKNavigationDelegate {
        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationAction: WKNavigationAction,
            decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
        ) {
            guard let url = navigationAction.request.url else {
                decisionHandler(.cancel)
                return
            }
            let host = url.host?.lowercased() ?? ""
            if url.scheme == "about" || host == "www.youtube-nocookie.com" || host == "youtube-nocookie.com" {
                decisionHandler(.allow)
            } else if navigationAction.navigationType == .linkActivated {
                decisionHandler(.cancel)
            } else {
                decisionHandler(.allow)
            }
        }
    }
}

#Preview("YouTube embed") {
    YouTubeTrailerSheet(videoKey: "sample-trailer", title: "Trailer")
        .frame(width: 834, height: 600)
}
