import AppKit
import SwiftUI
import NaturalLanguage
import CoreImage.CIFilterBuiltins
import Translation

/// Умный буфер обмена: скопировали что-то узнаваемое — остров предлагает действие.
/// Ссылка → открыть / QR-код; адрес → Карты; телефон → позвонить; «1250*1.12» → ответ;
/// «#D97757» → цвет; трек-номер → где посылка; текст на другом языке → перевод (на устройстве).
struct ClipSuggestion: Identifiable, Equatable {
    enum Kind: Equatable {
        case link(URL)
        case address(String)
        case phone(String)
        case math(expression: String, result: String)
        case color(hex: String, r: Int, g: Int, b: Int)
        case tracking(String)
        case foreign(text: String, from: String, to: String)
    }
    let id = UUID()
    let kind: Kind

    static func == (a: ClipSuggestion, b: ClipSuggestion) -> Bool { a.id == b.id }

    var icon: String {
        switch kind {
        case .link: return "link"
        case .address: return "map.fill"
        case .phone: return "phone.fill"
        case .math: return "equal.circle.fill"
        case .color: return "paintpalette.fill"
        case .tracking: return "shippingbox.fill"
        case .foreign: return "character.bubble.fill"
        }
    }
    var title: String {
        switch kind {
        case .link: return "Link copied"
        case .address: return "Address copied"
        case .phone: return "Phone number copied"
        case .math: return "Calculation"
        case .color: return "Color copied"
        case .tracking: return "Tracking number"
        case .foreign(_, let from, _): return "Text in \(ClipSuggestion.languageName(from))"
        }
    }

    static func languageName(_ code: String) -> String {
        Locale(identifier: "en").localizedString(forLanguageCode: code)?.capitalized ?? code
    }

    // MARK: Распознавание

    static func detect(_ raw: String) -> ClipSuggestion? {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty, s.count <= 2000 else { return nil }

        if let color = hexColor(s) { return ClipSuggestion(kind: color) }
        if let m = mathResult(s) { return ClipSuggestion(kind: .math(expression: s, result: m)) }
        if let t = tracking(s) { return ClipSuggestion(kind: .tracking(t)) }

        // Ссылка, адрес, телефон — только если это весь скопированный текст (а не кусок статьи).
        if s.count <= 300, let d = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue
                                                       | NSTextCheckingResult.CheckingType.address.rawValue
                                                       | NSTextCheckingResult.CheckingType.phoneNumber.rawValue),
           let m = d.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)),
           m.range.length >= (s as NSString).length * 8 / 10 {
            switch m.resultType {
            case .link: if let u = m.url, u.scheme?.hasPrefix("http") == true { return ClipSuggestion(kind: .link(u)) }
            case .address: return ClipSuggestion(kind: .address(s))
            case .phoneNumber: if let p = m.phoneNumber { return ClipSuggestion(kind: .phone(p)) }
            default: break
            }
        }

        if let f = foreign(s) { return ClipSuggestion(kind: f) }
        return nil
    }

    private static func hexColor(_ s: String) -> Kind? {
        var h = s.uppercased()
        if h.hasPrefix("#") { h.removeFirst() } else if !s.hasPrefix("#") { return nil }   // без «#» не гадаем
        guard [3, 6].contains(h.count), h.allSatisfy(\.isHexDigit) else { return nil }
        if h.count == 3 { h = h.map { "\($0)\($0)" }.joined() }
        guard let v = Int(h, radix: 16) else { return nil }
        return .color(hex: "#" + h, r: (v >> 16) & 255, g: (v >> 8) & 255, b: v & 255)
    }

    /// Выражение из цифр и операторов, хотя бы с одним оператором.
    private static func mathResult(_ s: String) -> String? {
        let allowed = CharacterSet(charactersIn: "0123456789.,+-*/×÷x^%() ")
        guard s.count <= 120, s.unicodeScalars.allSatisfy(allowed.contains),
              s.contains(where: { "+-*/×÷x^%".contains($0) }),
              s.contains(where: \.isNumber),
              !(s.hasPrefix("+") && s.filter(\.isNumber).count >= 10)   // это телефон, а не пример
        else { return nil }
        // Даты, телефоны и номера через дефис («2026-12-17», «8-800-555-35-35») — не примеры.
        let ops = s.filter { "+*/×÷x^%".contains($0) }
        if ops.isEmpty && !s.contains(" - ") { return nil }
        let expr = s.replacingOccurrences(of: "×", with: "*").replacingOccurrences(of: "x", with: "*")
            .replacingOccurrences(of: "÷", with: "/").replacingOccurrences(of: ",", with: ".")
        var parser = MathParser(expr)
        guard let v = parser.parse(), v.isFinite else { return nil }
        let f = NumberFormatter()
        f.numberStyle = .decimal
        f.maximumFractionDigits = 6
        f.groupingSeparator = " "
        return f.string(from: NSNumber(value: v))
    }

    /// Международные почтовые (RR123456789CN), UPS (1Z…), китайские маркетплейсы (LP…, YT…).
    private static func tracking(_ s: String) -> String? {
        let t = s.replacingOccurrences(of: " ", with: "").uppercased()
        let patterns = ["^[A-Z]{2}\\d{9}[A-Z]{2}$", "^1Z[0-9A-Z]{16}$", "^LP\\d{14,16}$", "^YT\\d{16}$", "^CAINIAO\\d+$"]
        return patterns.contains { t.range(of: $0, options: .regularExpression) != nil } ? t : nil
    }

    /// Текст не на русском → переведём на русский; русский → на английский.
    private static func foreign(_ s: String) -> Kind? {
        guard s.split(separator: " ").count >= 5, !s.contains("://"), !s.contains("{"), !s.contains(";\n") else { return nil }
        let r = NLLanguageRecognizer()
        r.processString(s)
        guard let (lang, p) = r.languageHypotheses(withMaximum: 1).first, p > 0.8 else { return nil }
        let code = lang.rawValue
        // Свой русский текст переводить не предлагаем — только иностранный на русский.
        guard code != "ru" else { return nil }
        return .foreign(text: s, from: code, to: "ru")
    }

    // MARK: Помощники

    static func qr(_ text: String) -> NSImage? {
        let f = CIFilter.qrCodeGenerator()
        f.message = Data(text.utf8)
        f.correctionLevel = "M"
        guard let out = f.outputImage?.transformed(by: CGAffineTransform(scaleX: 8, y: 8)) else { return nil }
        let rep = NSCIImageRep(ciImage: out)
        let img = NSImage(size: rep.size)
        img.addRepresentation(rep)
        return img
    }

    /// Перевод прямо на Маке (Apple Translation, macOS 26). Нужны скачанные языки.
    static func translate(_ text: String, from: String, to: String) async -> Result<String, Error> {
        if #available(macOS 26, *) {
            do {
                let session = TranslationSession(installedSource: Locale.Language(identifier: from),
                                                 target: Locale.Language(identifier: to))
                let r = try await session.translate(text)
                return .success(r.targetText)
            } catch {
                return .failure(error)
            }
        }
        return .failure(NSError(domain: "Translate", code: 1,
                                userInfo: [NSLocalizedDescriptionKey: "Needs macOS 26"]))
    }
}

/// Безопасный калькулятор: + − × ÷ ^ %, скобки, десятичные. Неверное выражение → nil (без падений).
struct MathParser {
    private let chars: [Character]
    private var i = 0
    /// Последний разобранный множитель — «чистый процент» (10%): тогда «40 - 10%» = 36, как в калькуляторе.
    private var lastWasPercent = false

    init(_ s: String) { chars = Array(s.filter { $0 != " " }) }

    mutating func parse() -> Double? {
        guard let v = expr(), i == chars.count else { return nil }
        return v
    }

    private mutating func expr() -> Double? {
        guard var v = term() else { return nil }
        while i < chars.count, chars[i] == "+" || chars[i] == "-" {
            let op = chars[i]; i += 1
            lastWasPercent = false
            guard var r = term() else { return nil }
            if lastWasPercent { r = v * r }   // «v ± p%» — процент от v
            v = op == "+" ? v + r : v - r
        }
        return v
    }

    private mutating func term() -> Double? {
        guard var v = power() else { return nil }
        while i < chars.count, chars[i] == "*" || chars[i] == "/" {
            lastWasPercent = false
            let op = chars[i]; i += 1
            guard let r = power() else { return nil }
            if op == "/" && r == 0 { return nil }
            v = op == "*" ? v * r : v / r
        }
        return v
    }

    private mutating func power() -> Double? {
        guard let base = unary() else { return nil }
        if i < chars.count, chars[i] == "^" {
            i += 1
            guard let e = power() else { return nil }
            return pow(base, e)
        }
        return base
    }

    private mutating func unary() -> Double? {
        if i < chars.count, chars[i] == "-" { i += 1; return unary().map { -$0 } }
        if i < chars.count, chars[i] == "+" { i += 1; return unary() }
        return postfix()
    }

    private mutating func postfix() -> Double? {
        guard var v = primary() else { return nil }
        while i < chars.count, chars[i] == "%" { i += 1; v /= 100; lastWasPercent = true }
        return v
    }

    private mutating func primary() -> Double? {
        guard i < chars.count else { return nil }
        if chars[i] == "(" {
            i += 1
            guard let v = expr(), i < chars.count, chars[i] == ")" else { return nil }
            i += 1
            return v
        }
        let start = i
        while i < chars.count, chars[i].isNumber || chars[i] == "." { i += 1 }
        guard i > start else { return nil }
        return Double(String(chars[start..<i]))
    }
}

// MARK: - Карточка в острове

struct ClipSuggestionView: View {
    let suggestion: ClipSuggestion
    @ObservedObject var model: IslandModel
    @State private var translated: String?
    @State private var translateError: String?
    @State private var showQR = false

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: suggestion.icon).font(.system(size: 10.5, weight: .semibold))
                Text(suggestion.title.uppercased()).font(.system(size: 10.5, weight: .semibold)).kerning(0.3)
                Spacer()
                Button { model.dismissClip() } label: {
                    Image(systemName: "xmark").font(.system(size: 8.5, weight: .bold))
                        .frame(width: 18, height: 18).background(Circle().fill(.white.opacity(0.14)))
                }
                .buttonStyle(PressableStyle())
            }
            .foregroundStyle(.white.opacity(0.55))
            .frame(height: model.notchSize.height)
            .padding(.horizontal, 18)

            content
                .padding(.horizontal, 18)
                .frame(maxHeight: .infinity)
                .padding(.bottom, 12)
        }
        .foregroundStyle(.white)
    }

    @ViewBuilder
    private var content: some View {
        switch suggestion.kind {
        case .link(let url):
            HStack(spacing: 12) {
                if showQR, let qr = ClipSuggestion.qr(url.absoluteString) {
                    Image(nsImage: qr).interpolation(.none).resizable()
                        .frame(width: 64, height: 64)
                        .background(Color.white).clipShape(RoundedRectangle(cornerRadius: 6))
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(url.host ?? url.absoluteString).font(.system(size: 14, weight: .semibold)).lineLimit(1)
                    Text(url.absoluteString).font(.system(size: 11)).foregroundStyle(.white.opacity(0.5))
                        .lineLimit(1).truncationMode(.middle)
                }
                Spacer(minLength: 6)
                ClipChip(text: "Open", icon: "safari", tint: .islandBlue) { NSWorkspace.shared.open(url); model.dismissClip() }
                ClipChip(text: showQR ? "Hide QR" : "QR", icon: "qrcode", tint: .white) { showQR.toggle(); model.keepClip() }
            }
        case .address(let a):
            row(text: a, sub: "Open in Maps") {
                ClipChip(text: "Maps", icon: "map", tint: .appleGreen) {
                    let q = a.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? a
                    if let u = URL(string: "maps://?q=\(q)") { NSWorkspace.shared.open(u) }
                    model.dismissClip()
                }
            }
        case .phone(let p):
            row(text: p, sub: "Call with your iPhone") {
                ClipChip(text: "Call", icon: "phone.fill", tint: .appleGreen) {
                    let digits = p.filter { $0.isNumber || $0 == "+" }
                    if let u = URL(string: "tel:\(digits)") { NSWorkspace.shared.open(u) }
                    model.dismissClip()
                }
            }
        case .math(let e, let r):
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 0) {
                    Text(e).font(.system(size: 12, design: .rounded)).foregroundStyle(.white.opacity(0.55)).lineLimit(1)
                    Text("= \(r)").font(.system(size: 26, weight: .semibold, design: .rounded)).lineLimit(1)
                        .minimumScaleFactor(0.6).textSelection(.enabled)
                }
                Spacer()
                ClipChip(text: "Copy", icon: "doc.on.doc", tint: .white) {
                    model.clipboard.copy(r.replacingOccurrences(of: " ", with: "")); model.dismissClip()
                }
            }
        case .color(let hex, let r, let g, let b):
            HStack(spacing: 12) {
                RoundedRectangle(cornerRadius: 10)
                    .fill(Color(red: Double(r) / 255, green: Double(g) / 255, blue: Double(b) / 255))
                    .frame(width: 48, height: 48)
                    .overlay(RoundedRectangle(cornerRadius: 10).stroke(.white.opacity(0.25)))
                VStack(alignment: .leading, spacing: 2) {
                    Text(hex).font(.system(size: 15, weight: .semibold, design: .monospaced))
                    Text("rgb(\(r), \(g), \(b))").font(.system(size: 11.5, design: .monospaced)).foregroundStyle(.white.opacity(0.55))
                }
                Spacer()
                ClipChip(text: "RGB", icon: "doc.on.doc", tint: .white) { model.clipboard.copy("rgb(\(r), \(g), \(b))"); model.dismissClip() }
            }
        case .tracking(let t):
            row(text: t, sub: "Track the parcel") {
                ClipChip(text: "Track", icon: "shippingbox", tint: .islandOrange) {
                    if let u = URL(string: "https://t.17track.net/en#nums=\(t)") { NSWorkspace.shared.open(u) }
                    model.dismissClip()
                }
            }
        case .foreign(let text, let from, let to):
            VStack(alignment: .leading, spacing: 6) {
                Text(translated ?? text)
                    .font(.system(size: 13))
                    .foregroundStyle(.white.opacity(translated == nil ? 0.55 : 0.95))
                    .lineLimit(2)
                    .textSelection(.enabled)
                HStack {
                    if let err = translateError {
                        Text(err).font(.system(size: 10.5)).foregroundStyle(.orange).lineLimit(2)
                    }
                    Spacer()
                    if let t = translated {
                        ClipChip(text: "Copy", icon: "doc.on.doc", tint: .white) { model.clipboard.copy(t); model.dismissClip() }
                    } else {
                        ClipChip(text: "Translate to \(ClipSuggestion.languageName(to))", icon: "translate", tint: .islandBlue) {
                            model.keepClip()
                            Task {
                                switch await ClipSuggestion.translate(text, from: from, to: to) {
                                case .success(let s): translated = s
                                case .failure:
                                    translateError = "Download \(ClipSuggestion.languageName(from)) and \(ClipSuggestion.languageName(to)) in System Settings → General → Language & Region → Translation Languages"
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    private func row<B: View>(text: String, sub: String, @ViewBuilder button: () -> B) -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(text).font(.system(size: 14, weight: .semibold)).lineLimit(1).truncationMode(.middle)
                Text(sub).font(.system(size: 11)).foregroundStyle(.white.opacity(0.5))
            }
            Spacer()
            button()
        }
    }
}

/// Компактная кнопка для карточки буфера (общий Chip может растягиваться на всю ширину).
struct ClipChip: View {
    let text: String
    var icon: String? = nil
    let tint: Color
    let action: () -> Void

    var body: some View {
        Chip(text: text, icon: icon, tint: tint, action: action).fixedSize()
    }
}
