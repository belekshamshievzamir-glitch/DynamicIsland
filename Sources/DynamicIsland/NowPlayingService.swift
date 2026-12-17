import AppKit
import SwiftUI

struct Track: Equatable {
    var title: String
    var artist: String
    var album: String
    var isPlaying: Bool
    var duration: Double
    var position: Double
    var bundleID: String
    var appName: String
    var updatedAt: Date

    var key: String { "\(bundleID)|\(title)|\(artist)" }

    func position(at date: Date) -> Double {
        let p = isPlaying ? position + date.timeIntervalSince(updatedAt) : position
        return duration > 0 ? min(p, duration) : p
    }
}

/// «Сейчас играет» для всей системы: любой плеер, браузер, видео.
/// Данные приходят от MediaRemoteBridge.dylib, запущенного внутри /usr/bin/perl
/// (MediaRemote отвечает только процессам Apple). Протокол — JSON-строки в stdout
/// и текстовые команды в stdin.
final class NowPlayingService: ObservableObject {
    @Published private(set) var track: Track?
    @Published private(set) var artwork: NSImage?
    @Published private(set) var appIcon: NSImage?
    @Published private(set) var accent: Color = .white

    private var process: Process?
    private var input: FileHandle?
    private var buffer = Data()
    private var artworkID: Int = 0
    private var restartDelay: TimeInterval = 1

    init() {
        start()
    }

    deinit {
        process?.terminate()
    }

    // MARK: Управление

    func playPause() {
        if var t = track {
            t.position = t.position(at: Date())
            t.isPlaying.toggle()
            t.updatedAt = Date()
            track = t
        }
        send("toggle")
    }

    func next() { send("next") }
    func previous() { send("prev") }

    func seek(to seconds: Double) {
        if var t = track {
            t.position = seconds
            t.updatedAt = Date()
            track = t
        }
        send("seek \(seconds)")
    }

    private func send(_ command: String) {
        guard let data = (command + "\n").data(using: .utf8) else { return }
        try? input?.write(contentsOf: data)
    }

    // MARK: Процесс-мост

    private func start() {
        guard let res = Bundle.main.resourceURL,
              FileManager.default.fileExists(atPath: res.appendingPathComponent("MediaRemoteBridge.dylib").path)
        else {
            NSLog("DynamicIsland: MediaRemoteBridge.dylib not found — run the built .app")
            return
        }

        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/perl")
        p.arguments = [
            res.appendingPathComponent("mediaremote.pl").path,
            res.appendingPathComponent("MediaRemoteBridge.dylib").path,
        ]
        let out = Pipe(), inp = Pipe()
        p.standardOutput = out
        p.standardInput = inp
        p.standardError = FileHandle.nullDevice

        out.fileHandleForReading.readabilityHandler = { [weak self] h in
            let chunk = h.availableData
            guard !chunk.isEmpty else { return }
            DispatchQueue.main.async { self?.consume(chunk) }
        }
        p.terminationHandler = { [weak self] _ in
            DispatchQueue.main.async { self?.restart() }
        }

        do {
            try p.run()
            process = p
            input = inp.fileHandleForWriting
        } catch {
            NSLog("DynamicIsland: failed to start bridge: \(error)")
        }
    }

    private func restart() {
        process = nil
        input = nil
        buffer.removeAll()
        let delay = restartDelay
        restartDelay = min(restartDelay * 2, 30)
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in self?.start() }
    }

    private func consume(_ chunk: Data) {
        buffer.append(chunk)
        while let nl = buffer.firstIndex(of: 0x0A) {
            let line = buffer[buffer.startIndex..<nl]
            buffer.removeSubrange(buffer.startIndex...nl)
            if let obj = try? JSONSerialization.jsonObject(with: line) as? [String: Any] {
                handle(obj)
            }
        }
    }

    private func handle(_ m: [String: Any]) {
        restartDelay = 1
        if m["error"] != nil || m["empty"] as? Bool == true {
            track = nil
            artwork = nil
            appIcon = nil
            artworkID = 0
            accent = .white
            return
        }

        let new = Track(
            title: m["title"] as? String ?? "",
            artist: m["artist"] as? String ?? "",
            album: m["album"] as? String ?? "",
            isPlaying: (m["playing"] as? NSNumber)?.boolValue ?? false,
            duration: (m["duration"] as? NSNumber)?.doubleValue ?? 0,
            position: (m["elapsed"] as? NSNumber)?.doubleValue ?? 0,
            bundleID: m["bundleID"] as? String ?? "",
            appName: m["appName"] as? String ?? "",
            updatedAt: Date()
        )

        if new.bundleID != track?.bundleID {
            appIcon = NSWorkspace.shared.urlForApplication(withBundleIdentifier: new.bundleID)
                .map { NSWorkspace.shared.icon(forFile: $0.path) }
        }
        track = new

        let id = (m["artworkID"] as? NSNumber)?.intValue ?? 0
        if let b64 = m["artwork"] as? String, let data = Data(base64Encoded: b64), let img = NSImage(data: data) {
            artworkID = id
            artwork = img
            accent = img.accentColor ?? .white
        } else if id == 0 && artworkID != 0 {
            artworkID = 0
            artwork = nil
            accent = .white
        }
    }
}

extension NSImage {
    /// Средний цвет обложки, слегка осветлённый, — для эквалайзера и прогресса.
    var accentColor: Color? {
        guard let cg = cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        var pixel = [UInt8](repeating: 0, count: 4)
        guard let ctx = CGContext(
            data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        ctx.interpolationQuality = .medium
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        let ns = NSColor(
            red: CGFloat(pixel[0]) / 255, green: CGFloat(pixel[1]) / 255,
            blue: CGFloat(pixel[2]) / 255, alpha: 1
        )
        var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        ns.usingColorSpace(.deviceRGB)?.getHue(&h, saturation: &s, brightness: &b, alpha: &a)
        return Color(hue: h, saturation: min(s * 1.3, 1), brightness: max(b, 0.75))
    }
}
