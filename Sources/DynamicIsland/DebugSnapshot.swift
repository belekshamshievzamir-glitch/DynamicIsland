import AppKit
import SwiftUI

/// Отладка: остров рисует сам себя в PNG (без записи экрана).
/// Включается файлом ~/Library/Logs/DynamicIsland/debug, срабатывает на уведомление с меткой DI-TEST.
/// Красная рамка — место камеры (вырез): туда не должен заезжать контент.
enum DebugSnapshot {
    static var dir: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/DynamicIsland")
    }
    static var enabled: Bool {
        FileManager.default.fileExists(atPath: dir.appendingPathComponent("debug").path)
    }

    @MainActor
    static func capture(model: IslandModel) {
        var frames: [(String, IslandModel.Mode, IslandModel.Tab?)] = []
        if model.notification != nil { frames.append(("notification", .notification, nil)) }
        if !model.convertFiles.isEmpty { frames.insert(("convert", .convert, nil), at: 0) }
        if model.landed != nil { frames.insert(("landed", .landed, nil), at: 0) }
        if model.claudeSince != nil || model.claudeAttention != nil { frames.append(("compactClaude", .compactClaude, nil)) }
        frames.append(("compactTimer", .compactTimer, nil))
        frames.append(("volume / brightness HUD", .volume, nil))
        frames.append(("screenshot", .screenshot, nil))
        for t in IslandModel.Tab.allCases where t != .mirror {
            frames.append(("expanded: \(t.rawValue)", .expanded, t))
        }

        // Ненастоящие звонок и сообщение — только чтобы увидеть вид (ничего не отправляется).
        let realNote = model.notification
        let fakes: [(String, IslandNotification)] = [
            ("call (fake)", IslandNotification(appName: "FaceTime", title: "Anna Petrova", body: "iPhone · Incoming call",
                                                icon: nil, bundleID: "com.apple.FaceTime", element: nil)),
            ("message (fake)", IslandNotification(appName: "Messages", title: "Anna", body: "Are you coming tonight?",
                                                   icon: NSWorkspace.shared.icon(forFile: "/System/Applications/Messages.app"),
                                                   bundleID: "com.apple.MobileSMS", element: nil)),
        ]
        var fakeImages: [(String, CGImage)] = []
        for (name, note) in fakes {
            model.debugSetNotification(note)
            let n = model.notchSize
            let v = ZStack(alignment: .top) {
                Rectangle().fill(Color(white: 0.32))
                Rectangle().fill(Color(white: 0.22)).frame(height: n.height)
                IslandView(model: model, forcedMode: .notification)
                RoundedRectangle(cornerRadius: 8).stroke(Color.red.opacity(0.8), lineWidth: 1)
                    .frame(width: n.width, height: n.height)
            }
            .frame(width: 600, height: model.size(for: .notification).height + 24)
            .environment(\.colorScheme, .dark)
            let r = ImageRenderer(content: v); r.scale = 2
            if let cg = r.cgImage { fakeImages.append((name, cg)) }
        }
        model.debugSetNotification(realNote)

        // Все кадры человечка: «я» и каждый образ «Короля поп-музыки».
        var looks: [BuddyLook] = [BuddyLook()]
        for o in PopOutfit.allCases { var l = BuddyLook(); l.character = .popKing; l.outfit = o; looks.append(l) }
        let buddy = VStack(spacing: 8) {
            ForEach(looks.indices, id: \.self) { i in
                HStack(spacing: 10) {
                    ForEach(BuddyFrame.allCases, id: \.self) { f in
                        Image(decorative: looks[i].image(f), scale: 1).resizable().interpolation(.none)
                            .frame(width: 32, height: 40)
                    }
                    Image(decorative: looks[i].headImage(), scale: 1).resizable().interpolation(.none)
                        .frame(width: 26, height: 20)
                }
            }
        }
        .padding(12).background(Color(white: 0.4))
        let br = ImageRenderer(content: buddy); br.scale = 2
        if let cg = br.cgImage { fakeImages.append(("buddy frames", cg)) }

        let saved = model.tab
        var images: [(String, CGImage)] = []
        for (name, mode, tab) in frames {
            if let tab { model.tab = tab }
            let n = model.notchSize
            let view = ZStack(alignment: .top) {
                Rectangle().fill(Color(white: 0.32))
                Rectangle().fill(Color(white: 0.22)).frame(height: n.height)
                IslandView(model: model, forcedMode: mode)
                RoundedRectangle(cornerRadius: 8)
                    .stroke(Color.red.opacity(0.8), lineWidth: 1)
                    .frame(width: n.width, height: n.height)
            }
            .frame(width: 600, height: model.size(for: mode).height + 24)
            .environment(\.colorScheme, .dark)
            let r = ImageRenderer(content: view)
            r.scale = 2
            if let cg = r.cgImage { images.append((name, cg)) }
        }
        model.tab = saved
        images.insert(contentsOf: fakeImages, at: 0)

        // Образцы уведомлений мессенджеров (вымышленные данные) — проверить разбор «кто / где / вложение».
        let samples: [(String, String, String)] = [
            ("/Applications/Telegram.app", "Anna", "Are you coming tonight?"),
            ("/Applications/WhatsApp.app", "Family", "Mom: 📷 Photo"),
            ("/Applications/Telegram.app", "Timur", "🎤 Voice message (0:12)"),
            ("/Applications/WhatsApp.app", "Work Chat", "Askar Bekov: 📎 report Q4.pdf"),
            ("/Applications/Telegram.app", "Dana", "Sticker 😀"),
            ("/Applications/Telegram.app", "Alikhan @ Devs", "📷 Look at this new design, what do you think about the colors?"),
            ("/Applications/WhatsApp.app", "Bek", "Важно: завтра в 9"),
        ]
        let chatSheet = VStack(alignment: .leading, spacing: 10) {
            ForEach(samples.indices, id: \.self) { i in
                let (app, title, body) = samples[i]
                ChatNotificationRow(chat: ChatInfo.parse(title: title, body: body),
                                    icon: NSWorkspace.shared.icon(forFile: app))
                    .padding(.horizontal, 18)
                    .frame(width: 460, height: 80)
                    .background(RoundedRectangle(cornerRadius: 26).fill(Color(white: 0.1)))
            }
        }
        .padding(16)
        .foregroundStyle(.white)
        .environment(\.colorScheme, .dark)
        // Образцы умного буфера.
        let clipSheet = VStack(spacing: 10) {
            ForEach(["1250*1.12", "#D97757", "https://example.com/some/path", "RR123456789CN",
                     "Please send me the final report before the meeting tomorrow"], id: \.self) { t in
                if let sug = ClipSuggestion.detect(t) {
                    ClipSuggestionView(suggestion: sug, model: model)
                        .frame(width: 490, height: model.notchSize.height + 88)
                        .background(RoundedRectangle(cornerRadius: 30).fill(Color(white: 0.1)))
                }
            }
        }
        .padding(16)
        .foregroundStyle(.white)
        .environment(\.colorScheme, .dark)
        let clr = ImageRenderer(content: clipSheet); clr.scale = 2
        if let cg = clr.cgImage { images.insert(("clip samples", cg), at: 0) }

        let cr = ImageRenderer(content: chatSheet); cr.scale = 2
        if let cg = cr.cgImage { images.insert(("chat samples", cg), at: 0) }

        let sheet = VStack(spacing: 16) {
            ForEach(images.indices, id: \.self) { i in
                VStack(spacing: 4) {
                    Text(images[i].0).font(.system(size: 12, design: .monospaced)).foregroundStyle(.white)
                    Image(decorative: images[i].1, scale: 2)
                }
            }
        }
        .padding(20)
        .background(Color(white: 0.15))

        let renderer = ImageRenderer(content: sheet)
        renderer.scale = 2
        guard let cg = renderer.cgImage else { return }
        let rep = NSBitmapImageRep(cgImage: cg)
        if let png = rep.representation(using: .png, properties: [:]) {
            try? png.write(to: dir.appendingPathComponent("snapshot.png"))
        }
    }
}
