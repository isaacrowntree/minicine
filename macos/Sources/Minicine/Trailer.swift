import SwiftUI
import WebKit

/// Settings for trailers. Banner trailers are on by default, muted, and start only after the artwork has had a moment.
enum TrailerSettings {
    static let bannerKey = "bannerTrailers"
    static var bannerEnabled: Bool { UserDefaults.standard.object(forKey: bannerKey) as? Bool ?? true }
    /// How long the banner shows its artwork before the trailer fades in.
    static let bannerDelay: Double = 4.5
}

/// A YouTube trailer through YouTube's standard embedded player (privacy-enhanced, no-cookie host).
/// Reports when it starts, ends or fails, so callers can fade it in and out.
struct TrailerPlayer: NSViewRepresentable {
    let videoID: String
    var muted: Bool
    var controls: Bool
    /// Banner mode: fill the frame (cropping), hide YouTube's chrome.
    var cover: Bool
    /// A title's page: fill the width whatever the video's shape, crop top and bottom evenly (a little above centre,
    /// where the header is visible); any letterbox bars left over fall into the black stage around it.
    var fillWidth = false
    var onState: (String) -> Void = { _ in }

    func makeCoordinator() -> Coordinator { Coordinator(onState: onState) }

    func makeNSView(context: Context) -> WKWebView {
        let cfg = WKWebViewConfiguration()
        cfg.mediaTypesRequiringUserActionForPlayback = []
        cfg.userContentController.add(context.coordinator, name: "minicine")
        let web = WKWebView(frame: .zero, configuration: cfg)
        web.setValue(false, forKey: "drawsBackground")
        web.underPageBackgroundColor = .black
        context.coordinator.web = web
        context.coordinator.muted = muted
        web.loadHTMLString(html, baseURL: URL(string: "https://isaacrowntree.com/minicine/"))
        return web
    }

    func updateNSView(_ web: WKWebView, context: Context) {
        context.coordinator.onState = onState
        if context.coordinator.muted != muted {
            context.coordinator.muted = muted
            web.evaluateJavaScript(muted ? "player && player.mute()" : "player && player.unMute()")
        }
    }

    static func dismantleNSView(_ web: WKWebView, coordinator: Coordinator) {
        web.evaluateJavaScript("player && player.stopVideo()")
        web.configuration.userContentController.removeScriptMessageHandler(forName: "minicine")
        web.loadHTMLString("", baseURL: nil)
    }

    final class Coordinator: NSObject, WKScriptMessageHandler {
        var onState: (String) -> Void
        weak var web: WKWebView? { didSet { watchWindow() } }
        var muted = true
        private var token: NSObjectProtocol?
        init(onState: @escaping (String) -> Void) { self.onState = onState }
        deinit { if let token { NotificationCenter.default.removeObserver(token) } }

        /// Plays only while Minicine's window can actually be seen (pauses when it's hidden or covered).
        private func watchWindow() {
            token = NotificationCenter.default.addObserver(forName: NSWindow.didChangeOcclusionStateNotification, object: nil, queue: .main) { [weak self] n in
                guard let self, let web = self.web, let w = n.object as? NSWindow, w === web.window else { return }
                let visible = w.occlusionState.contains(.visible)
                web.evaluateJavaScript(visible ? "player && player.playVideo()" : "player && player.pauseVideo()")
                Task { @MainActor in Demo.log("trailer window visible=\(visible)") }
            }
        }
        func userContentController(_ c: WKUserContentController, didReceive m: WKScriptMessage) {
            if let s = m.body as? String {
                Task { @MainActor in Demo.log("trailer: \(s)") }
                DispatchQueue.main.async { self.onState(s) }
            }
        }
    }

    private var html: String {
        // In cover mode the 16:9 player is scaled up slightly to fill a wider banner and crop letterboxing.
        let frameCSS = fillWidth
            ? "position:absolute;left:0;top:42%;width:100vw;height:56.25vw;transform:translateY(-50%);pointer-events:none;"
            : cover
            ? "position:absolute;top:50%;left:50%;width:max(100vw,177.78vh);height:max(56.25vw,100vh);transform:translate(-50%,-50%) scale(1.18);pointer-events:none;"
            : "position:absolute;inset:0;width:100%;height:100%;"
        return """
        <!doctype html><html><head><meta name="viewport" content="width=device-width">
        <style>html,body{margin:0;height:100%;background:#000;overflow:hidden}#p,iframe{\(frameCSS)border:0}</style></head>
        <body><div id="p"></div>
        <script src="https://www.youtube.com/iframe_api"></script>
        <script>
        var player;
        function post(s){ try { window.webkit.messageHandlers.minicine.postMessage(s) } catch(e) {} }
        window.onerror = function(m){ post('jserror ' + m) };
        post('page');
        function onYouTubeIframeAPIReady(){
          player = new YT.Player('p', {
            host: 'https://www.youtube-nocookie.com', videoId: '\(videoID)', width: '100%', height: '100%',
            playerVars: { autoplay: 1, mute: \(muted ? 1 : 0), controls: \(controls ? 1 : 0), playsinline: 1, rel: 0, iv_load_policy: 3,
                          disablekb: \(controls ? 0 : 1), fs: 0, modestbranding: 1, origin: 'https://isaacrowntree.com' },
            events: {
              onReady: function(e){ e.target.playVideo(); post('ready'); setTimeout(function(){ post('state ' + player.getPlayerState()) }, 5000) },
              onStateChange: function(e){ if (e.data === 1) post('playing'); if (e.data === 0) post('ended') },
              onError: function(e){ post('error ' + (e && e.data)) }
            }
          });
        }
        setTimeout(function(){ if (!player) post('error') }, 12000);
        </script></body></html>
        """
    }
}
