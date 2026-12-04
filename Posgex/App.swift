import SwiftUI
import WebKit
import UIKit
import AVFoundation
import UserNotifications

@main
struct PosgexApp: App {
    @StateObject private var bridge = Bridge()
    var body: some Scene {
        WindowGroup {
            ContentView(bridge: bridge)
                .preferredColorScheme(.dark)
                .statusBarHidden(false)
                .onAppear { bridge.start() }
        }
    }
}

struct ContentView: View {
    let bridge: Bridge
    var body: some View {
        WebHost(bridge: bridge)
            .background(Color.black)
            .ignoresSafeArea(.container, edges: .bottom)
    }
}

struct WebHost: UIViewRepresentable {
    let bridge: Bridge

    func makeUIView(context: Context) -> WKWebView {
        let cfg = WKWebViewConfiguration()
        cfg.allowsInlineMediaPlayback = true
        cfg.mediaTypesRequiringUserActionForPlayback = []
        let ucc = WKUserContentController()
        ucc.add(bridge, name: "native")
        cfg.userContentController = ucc

        let wv = WKWebView(frame: .zero, configuration: cfg)
        wv.isOpaque = false
        wv.backgroundColor = .black
        wv.scrollView.backgroundColor = .black
        wv.scrollView.bounces = false
        wv.allowsBackForwardNavigationGestures = false
        bridge.webView = wv

        if let url = Bundle.main.url(forResource: "index", withExtension: "html") {
            wv.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
        }
        return wv
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}
}
