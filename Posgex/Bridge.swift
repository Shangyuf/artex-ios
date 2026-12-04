import Foundation
import WebKit
import UIKit
import AVFoundation
import UserNotifications

final class Bridge: NSObject, WKScriptMessageHandler {
    weak var webView: WKWebView?
    private var bgTask: UIBackgroundTaskIdentifier = .invalid
    private var player: AVAudioPlayer?

    // MARK: 生命周期
    func start() {
        requestNotifications()
        beginBackgroundAudio()
        NotificationCenter.default.addObserver(
            forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main
        ) { [weak self] _ in self?.beginBackgroundTask() }
        NotificationCenter.default.addObserver(
            forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main
        ) { [weak self] _ in self?.endBackgroundTask() }
    }

    private func requestNotifications() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    // MARK: 后台保活
    private func beginBackgroundTask() {
        endBackgroundTask()
        bgTask = UIApplication.shared.beginBackgroundTask(withName: "posgex") { [weak self] in
            self?.endBackgroundTask()
        }
    }

    private func endBackgroundTask() {
        if bgTask != .invalid {
            UIApplication.shared.endBackgroundTask(bgTask)
            bgTask = .invalid
        }
    }

    /// 静音音频循环，拿到长时间后台存活
    private func beginBackgroundAudio() {
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
            try session.setActive(true)

            let sr: Double = 8000
            let seconds: Double = 1
            let frames = Int(sr * seconds)
            var data = Data()
            let headerSize = 44
            let dataSize = frames * 2
            data.append(contentsOf: Array("RIFF".utf8))
            data.append(uint32(UInt32(36 + dataSize)))
            data.append(contentsOf: Array("WAVEfmt ".utf8))
            data.append(uint32(16))
            data.append(uint16(1))
            data.append(uint16(1))
            data.append(uint32(UInt32(sr)))
            data.append(uint32(UInt32(sr) * 2))
            data.append(uint16(2))
            data.append(uint16(16))
            data.append(contentsOf: Array("data".utf8))
            data.append(uint32(UInt32(dataSize)))
            data.append(Data(count: dataSize))
            _ = headerSize

            player = try AVAudioPlayer(data: data)
            player?.numberOfLoops = -1
            player?.volume = 0
            player?.play()
        } catch {
            // 静音失败不影响主流程
        }
    }

    private func uint16(_ v: UInt16) -> Data { withUnsafeBytes(of: v.littleEndian) { Data($0) } }
    private func uint32(_ v: UInt32) -> Data { withUnsafeBytes(of: v.littleEndian) { Data($0) } }

    // MARK: 消息入口
    func userContentController(_ userContentController: WKUserContentController,
                               didReceive message: WKScriptMessage) {
        guard let body = message.body as? [String: Any],
              let action = body["action"] as? String else { return }
        let id = body["id"] as? String ?? ""

        switch action {
        case "ping":
            reply(id: id, ok: true, payload: ["pong": true])
        case "fetch":
            handleFetch(id: id, body: body)
        case "files.list":
            reply(id: id, ok: true, payload: ["items": listFiles()])
        case "files.write":
            let name = body["name"] as? String ?? "untitled.txt"
            let text = body["text"] as? String ?? ""
            reply(id: id, ok: writeFile(name: name, text: text), payload: ["path": path(for: name) ?? ""])
        case "files.read":
            let name = body["name"] as? String ?? ""
            reply(id: id, ok: true, payload: ["text": readFile(name: name) ?? ""])
        case "files.delete":
            let name = body["name"] as? String ?? ""
            reply(id: id, ok: deleteFile(name: name), payload: [:])
        case "notify":
            notify(title: body["title"] as? String ?? "POSGEX",
                   text: body["text"] as? String ?? "")
            reply(id: id, ok: true, payload: [:])
        case "info":
            let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first?.path ?? ""
            reply(id: id, ok: true, payload: [
                "docs": docs,
                "ios": UIDevice.current.systemVersion,
                "model": UIDevice.current.model
            ])
        default:
            reply(id: id, ok: false, payload: ["error": "unknown action"])
        }
    }

    // MARK: 网络（绕 CORS）
    private func handleFetch(id: String, body: [String: Any]) {
        guard let urlStr = body["url"] as? String, let url = URL(string: urlStr) else {
            reply(id: id, ok: false, payload: ["error": "bad url"]); return
        }
        var req = URLRequest(url: url)
        req.httpMethod = body["method"] as? String ?? "GET"
        req.timeoutInterval = 120
        if let headers = body["headers"] as? [String: String] {
            for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
        }
        if let b = body["body"] as? String {
            req.httpBody = b.data(using: .utf8)
        }
        URLSession.shared.dataTask(with: req) { [weak self] data, resp, err in
            guard let self = self else { return }
            if let err = err {
                self.reply(id: id, ok: false, payload: ["error": err.localizedDescription]); return
            }
            let http = resp as? HTTPURLResponse
            let text = data.flatMap { String(data: $0, encoding: .utf8) } ?? ""
            self.reply(id: id, ok: true, payload: [
                "status": http?.statusCode ?? 0,
                "text": text
            ])
        }.resume()
    }

    // MARK: 回传
    private func reply(id: String, ok: Bool, payload: [String: Any]) {
        var obj: [String: Any] = ["id": id, "ok": ok]
        obj.merge(payload) { _, new in new }
        guard let json = try? JSONSerialization.data(withJSONObject: obj, options: []),
              let str = String(data: json, encoding: .utf8) else { return }
        let js = "window.__native && window.__native(\(str));"
        DispatchQueue.main.async { [weak self] in
            self?.webView?.evaluateJavaScript(js, completionHandler: nil)
        }
    }

    private func notify(title: String, text: String) {
        let c = UNMutableNotificationContent()
        c.title = title; c.body = text; c.sound = .default
        let r = UNNotificationRequest(identifier: UUID().uuidString, content: c, trigger: nil)
        UNUserNotificationCenter.current().add(r, withCompletionHandler: nil)
    }

    // MARK: 文件（沙盒 Documents/posgex）
    private var dir: URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let d = docs.appendingPathComponent("posgex", isDirectory: true)
        if !FileManager.default.fileExists(atPath: d.path) {
            try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        }
        return d
    }

    private func path(for name: String) -> String? {
        let safe = name.replacingOccurrences(of: "/", with: "_")
        return dir.appendingPathComponent(safe).path
    }

    private func listFiles() -> [[String: Any]] {
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey]) else { return [] }
        return items.map { u in
            let size = (try? u.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            return ["name": u.lastPathComponent, "size": size, "path": u.path]
        }
    }

    private func writeFile(name: String, text: String) -> Bool {
        guard let p = path(for: name) else { return false }
        return (try? text.write(toFile: p, atomically: true, encoding: .utf8)) != nil
    }

    private func readFile(name: String) -> String? {
        guard let p = path(for: name) else { return nil }
        return try? String(contentsOfFile: p, encoding: .utf8)
    }

    private func deleteFile(name: String) -> Bool {
        guard let p = path(for: name) else { return false }
        return (try? FileManager.default.removeItem(atPath: p)) != nil
    }
}
