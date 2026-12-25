import SwiftUI
import WebKit

/// What YouTube's player reports about itself.
enum YouTubePlayerEvent: Equatable {
    case ready
    case time(seconds: Double, duration: Double)
    case ended
    /// YouTube's own error number; 0 when the player never arrived.
    case failed(code: Int)

    /// Messages come from the page below: a name and up to two numbers.
    init?(message: Any) {
        guard let parts = message as? [Any], let name = parts.first as? String else { return nil }
        func number(_ index: Int) -> Double { parts.count > index ? (parts[index] as? NSNumber)?.doubleValue ?? 0 : 0 }
        switch name {
        case "ready": self = .ready
        case "time": self = .time(seconds: number(1), duration: number(2))
        case "ended": self = .ended
        case "error": self = .failed(code: Int(number(1)))
        default: return nil
        }
    }
}

/// YouTube's own player with nothing over it, telling the app how far it got.
struct YouTubePlayerWebView: UIViewRepresentable {
    let videoID: String
    let startSeconds: Int
    let onEvent: (YouTubePlayerEvent) -> Void

    static func page(videoID: String, startSeconds: Int) -> String? {
        guard !videoID.isEmpty,
              videoID.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") })
        else { return nil }
        return """
        <!doctype html><html><head><meta name="viewport" content="width=device-width,initial-scale=1">
        <style>html,body,#player{margin:0;width:100%;height:100%;background:#000;overflow:hidden;border:0}</style></head>
        <body><div id="player"></div><script>
        const say=(...m)=>webkit.messageHandlers.vesper.postMessage(m);
        let player;
        function onYouTubeIframeAPIReady(){
          player=new YT.Player('player',{host:'https://www.youtube-nocookie.com',width:'100%',height:'100%',
            videoId:'\(videoID)',playerVars:{autoplay:1,playsinline:1,rel:0,start:\(max(0, startSeconds))},
            events:{
              onReady:e=>{say('ready');e.target.playVideo();},
              onStateChange:e=>{ if(e.data===0){say('ended');} else {tell();} },
              onError:e=>say('error',e.data)}});
        }
        function tell(){ if(player&&player.getDuration){ const d=player.getDuration(); if(d>0) say('time',player.getCurrentTime(),d); } }
        setInterval(tell,1000);
        </script><script src="https://www.youtube.com/iframe_api" onerror="say('error',0)"></script></body></html>
        """
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> WKWebView {
        context.coordinator.onEvent = onEvent
        let configuration = WKWebViewConfiguration()
        configuration.allowsInlineMediaPlayback = true
        configuration.mediaTypesRequiringUserActionForPlayback = []
        configuration.allowsPictureInPictureMediaPlayback = true
        configuration.allowsAirPlayForMediaPlayback = true
        configuration.preferences.isElementFullscreenEnabled = true
        // No account and nothing kept from one video to the next.
        configuration.websiteDataStore = .nonPersistent()
        configuration.userContentController.add(WeakHandler(context.coordinator), name: "vesper")
        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.isOpaque = false
        webView.backgroundColor = .black
        webView.scrollView.backgroundColor = .black
        webView.scrollView.isScrollEnabled = false
        webView.navigationDelegate = context.coordinator
        if let page = Self.page(videoID: videoID, startSeconds: startSeconds) {
            webView.loadHTMLString(page, baseURL: TrailerPicker.embedBaseURL)
        }
        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {
        context.coordinator.onEvent = onEvent
    }

    static func dismantleUIView(_ webView: WKWebView, coordinator: Coordinator) {
        webView.configuration.userContentController.removeScriptMessageHandler(forName: "vesper")
        webView.loadHTMLString("", baseURL: nil)
    }

    final class Coordinator: NSObject, WKScriptMessageHandler, WKNavigationDelegate {
        var onEvent: (YouTubePlayerEvent) -> Void = { _ in }

        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            guard let event = YouTubePlayerEvent(message: message.body) else { return }
            onEvent(event)
        }

        /// The page itself never goes anywhere: a tapped link must not replace
        /// the player with youtube.com.
        func webView(
            _ webView: WKWebView,
            decidePolicyFor action: WKNavigationAction,
            decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
        ) {
            let isMainFrame = action.targetFrame?.isMainFrame ?? true
            decisionHandler(isMainFrame && action.navigationType == .linkActivated ? .cancel : .allow)
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            onEvent(.failed(code: 0))
        }
    }

    /// The content controller holds on to its handler; this breaks the circle.
    private final class WeakHandler: NSObject, WKScriptMessageHandler {
        weak var target: Coordinator?
        init(_ target: Coordinator) { self.target = target }
        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            target?.userContentController(controller, didReceive: message)
        }
    }
}
