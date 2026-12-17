import SwiftUI

/// Разбор уведомления мессенджера: кто написал, в каком чате, текст и вложение.
///
/// Баннер macOS даёт только заголовок и текст, поэтому смысл восстанавливаем по устоявшимся форматам:
/// - групповые чаты: заголовок — группа, текст «Имя: сообщение» (WhatsApp, Telegram, Slack);
/// - вложения: «📷 Photo», «🎤 Voice message (0:05)», «📎 report.pdf», «Sticker 😀», «Фото»…
struct ChatInfo: Equatable {
    enum Kind: Equatable {
        case photo, video, voice, file, sticker, location, contact, gif, poll

        var icon: String {
            switch self {
            case .photo: return "photo.fill"
            case .video: return "video.fill"
            case .voice: return "mic.fill"
            case .file: return "doc.fill"
            case .sticker: return "face.smiling.inverse"
            case .location: return "mappin.and.ellipse"
            case .contact: return "person.crop.circle.fill"
            case .gif: return "sparkles.rectangle.stack.fill"
            case .poll: return "chart.bar.fill"
            }
        }
        var title: String {
            switch self {
            case .photo: return "Photo"
            case .video: return "Video"
            case .voice: return "Voice message"
            case .file: return "File"
            case .sticker: return "Sticker"
            case .location: return "Location"
            case .contact: return "Contact"
            case .gif: return "GIF"
            case .poll: return "Poll"
            }
        }
        var tint: Color {
            switch self {
            case .photo, .gif: return .islandBlue
            case .video: return .purple
            case .voice: return .islandOrange
            case .file: return .white
            case .sticker: return .yellow
            case .location: return .red
            case .contact, .poll: return .appleGreen
            }
        }
    }

    struct Attachment: Equatable {
        let kind: Kind
        /// Имя файла, длительность голосового и т. п. Пусто — только тип.
        let detail: String
    }

    let sender: String
    let group: String?
    let text: String
    let attachment: Attachment?

    var initials: String {
        let words = sender.split { $0 == " " || $0 == "-" }.prefix(2)
        let s = words.compactMap { $0.first.map(String.init) }.joined()
        return s.isEmpty ? "?" : s.uppercased()
    }

    /// Свой цвет у каждого имени — как аватарки в мессенджерах.
    var color: Color {
        let palette: [Color] = [.red, .orange, .yellow, .green, .mint, .teal, .cyan, .blue, .indigo, .purple, .pink]
        let h = sender.unicodeScalars.reduce(5381) { ($0 << 5) &+ $0 &+ Int($1.value) }
        return palette[abs(h) % palette.count]
    }

    // MARK: Разбор

    /// Слова, после которых двоеточие — это не «имя отправителя», а часть сообщения.
    private static let notNames: Set<String> = [
        "важно", "внимание", "срочно", "напоминание", "вопрос", "ответ", "итог", "итого", "примечание",
        "update", "note", "important", "reminder", "question", "answer", "re", "fwd", "fw", "todo",
        "ps", "p.s", "upd", "info", "инфо", "привет", "hi", "hello", "ссылка", "link", "адрес", "address",
        "время", "time", "дата", "date", "цена", "price", "код", "code", "пароль", "password",
    ]

    static func parse(title: String, body: String) -> ChatInfo {
        var sender = title
        var group: String?
        var lines = body.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }

        // Групповой чат: «Имя: сообщение» в первой строке текста.
        // Похоже на имя: 1–3 слова без цифр и ссылок (чтобы «Важно: завтра в 9» не стало «отправителем»).
        if let first = lines.first, let r = first.range(of: ": "),
           case let name = first[..<r.lowerBound],
           (1...30).contains(name.count), name.split(separator: " ").count <= 3,
           !name.contains("http"), !name.contains(where: \.isNumber),
           name.split(separator: " ").count > 1 || name.first?.isUppercase == true,
           !notNames.contains(name.lowercased()),
           lines.count == 1 || group == nil {
            group = title
            sender = String(first[..<r.lowerBound])
            lines[0] = String(first[r.upperBound...])
        }
        // Telegram: «Имя @ Группа» в заголовке.
        if group == nil, let r = title.range(of: " @ ") {
            sender = String(title[..<r.lowerBound])
            group = String(title[r.upperBound...])
        }

        var text = lines.joined(separator: "\n")
        let attachment = detectAttachment(&text)
        return ChatInfo(sender: sender.isEmpty ? "Someone" : sender, group: group,
                        text: text, attachment: attachment)
    }

    /// Находит вложение в начале текста и убирает его оттуда (подпись к фото остаётся текстом).
    private static func detectAttachment(_ text: inout String) -> Attachment? {
        let markers: [(Kind, [String])] = [
            (.photo, ["📷", "🖼", "photo", "фотография", "фото", "image", "изображение"]),
            (.video, ["🎥", "📹", "video message", "video", "видеосообщение", "видео"]),
            (.voice, ["🎤", "🎙", "voice message", "audio", "голосовое сообщение", "голосовое", "аудиосообщение", "аудио"]),
            (.gif, ["gif"]),
            (.sticker, ["sticker", "стикер"]),
            (.location, ["📍", "location", "live location", "геопозиция", "местоположение"]),
            (.contact, ["👤", "contact", "контакт"]),
            (.poll, ["📊", "poll", "опрос"]),
            (.file, ["📎", "📄", "📁", "document", "file", "документ", "файл"]),
        ]
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        let low = trimmed.lowercased()
        for (kind, words) in markers {
            for w in words where low.hasPrefix(w) {
                var rest = String(trimmed.dropFirst(w.count)).trimmingCharacters(in: CharacterSet(charactersIn: " :-·,"))
                // «📷 Photo» — второе слово тоже маркер того же типа.
                for w2 in words where rest.lowercased().hasPrefix(w2) {
                    rest = String(rest.dropFirst(w2.count)).trimmingCharacters(in: CharacterSet(charactersIn: " :-·,"))
                    break
                }
                // Голосовое: «(0:05)» — длительность в подписи.
                if kind == .voice, rest.hasPrefix("("), let close = rest.firstIndex(of: ")") {
                    let dur = String(rest[rest.index(after: rest.startIndex)..<close])
                    text = String(rest[rest.index(after: close)...]).trimmingCharacters(in: .whitespaces)
                    return Attachment(kind: .voice, detail: dur)
                }
                if kind == .file, looksLikeFileName(rest) {
                    text = ""
                    return Attachment(kind: .file, detail: rest)
                }
                // Стикер обычно приходит со смайлом: «Sticker 😀».
                if kind == .sticker { text = ""; return Attachment(kind: .sticker, detail: rest) }
                text = rest
                return Attachment(kind: kind, detail: "")
            }
        }
        // Просто имя файла: «report.pdf».
        if looksLikeFileName(trimmed) {
            text = ""
            return Attachment(kind: .file, detail: trimmed)
        }
        return nil
    }

    private static func looksLikeFileName(_ s: String) -> Bool {
        guard !s.isEmpty, s.count <= 80, !s.contains("\n"), !s.lowercased().hasPrefix("http") else { return false }
        let ext = (s as NSString).pathExtension
        return (2...5).contains(ext.count) && ext.allSatisfy { $0.isLetter || $0.isNumber } && s.contains(".")
            && !s.hasSuffix(".")
    }
}

extension IslandNotification {
    /// Мессенджеры, для которых показываем «от кого / в каком чате / вложение».
    static let chatBundles: Set<String> = [
        "ru.keepcoder.Telegram", "org.telegram.desktop", "net.whatsapp.WhatsApp", "desktop.WhatsApp",
        "com.apple.MobileSMS", "com.tinyspeck.slackmacgap", "com.hnc.Discord", "com.viber.osx",
        "org.whispersystems.signal-desktop", "com.facebook.archon", "com.microsoft.teams2",
    ]

    var isChat: Bool {
        if let b = bundleID, Self.chatBundles.contains(b) { return true }
        let n = appName.lowercased()
        return ["telegram", "whatsapp", "messages", "сообщения", "slack", "discord", "viber", "signal", "messenger"]
            .contains { n.contains($0) }
    }

    var chat: ChatInfo? { isChat ? ChatInfo.parse(title: title, body: body) : nil }

    /// Мессенджер (не «Сообщения» — у них свой путь через AppleScript) с быстрым ответом в баннере.
    var canBannerReply: Bool { isChat && !isMessage && actions.contains(where: \.isReply) }
}

// MARK: - Вид

/// Строка уведомления мессенджера: аватар с инициалами и значком приложения, кто, где, что.
struct ChatNotificationRow: View {
    let chat: ChatInfo
    let icon: NSImage?

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            ZStack(alignment: .bottomTrailing) {
                Circle()
                    .fill(LinearGradient(colors: [chat.color.opacity(0.95), chat.color.opacity(0.65)],
                                         startPoint: .top, endPoint: .bottom))
                    .frame(width: 44, height: 44)
                    .overlay(Text(chat.initials).font(.system(size: 16, weight: .semibold)).foregroundStyle(.white))
                if let icon {
                    Image(nsImage: icon).resizable().frame(width: 18, height: 18)
                        .background(Circle().fill(.black).frame(width: 20, height: 20))
                        .offset(x: 3, y: 3)
                }
            }

            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    Text(chat.sender)
                        .font(.system(size: 15, weight: .semibold))
                        .lineLimit(1)
                    if let g = chat.group {
                        Text("in \(g)")
                            .font(.system(size: 12))
                            .foregroundStyle(.white.opacity(0.5))
                            .lineLimit(1)
                    }
                    Spacer(minLength: 6)
                    Text("now")
                        .font(.system(size: 12))
                        .foregroundStyle(.white.opacity(0.45))
                }
                if let a = chat.attachment {
                    AttachmentChip(attachment: a)
                }
                if !chat.text.isEmpty {
                    Text(chat.text)
                        .font(.system(size: 13.5))
                        .foregroundStyle(.white.opacity(0.78))
                        .lineLimit(chat.attachment == nil ? 2 : 1)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }
}

struct AttachmentChip: View {
    let attachment: ChatInfo.Attachment

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: attachment.kind.icon)
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(attachment.kind.tint)
            Text(attachment.detail.isEmpty ? attachment.kind.title
                 : attachment.kind == .voice ? "\(attachment.kind.title) · \(attachment.detail)"
                 : attachment.detail)
                .font(.system(size: 12, weight: .medium))
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .padding(.horizontal, 8)
        .frame(height: 22)
        .background(Capsule().fill(.white.opacity(0.12)))
    }
}
