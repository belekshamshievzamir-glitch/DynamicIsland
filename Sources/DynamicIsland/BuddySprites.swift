import AppKit
import SwiftUI

/// Пиксельный человечек 16×20. Кадры нарисованы буквами:
/// . — пусто, k — контур и глаза, s — кожа, h — волосы, t — футболка, p — штаны,
/// o — обувь, b — румянец, g — оправа очков.
enum BuddyFrame: CaseIterable {
    case idle, blink, walkA, walkB, wave, happy, sleep, dangle
    case singA, singB, moonA, moonB, moonC, moonD, toe
    /// Профиль (лицом вправо), вид со спины и лунная походка в профиль.
    case side, sideFlip, back, moonP1, moonP2, moonP3

    /// Кадр для выбранного персонажа.
    func rows(_ look: BuddyLook) -> [String] {
        switch look.character {
        case .me: return meRows
        case .popKing: return popKingRows(hat: look.outfitHasHat)
        }
    }

    // MARK: «Я» — настраиваемый человечек

    private var meRows: [String] {
        let head = [
            "................",
            ".....hhhhhh.....",
            "...hhhhhhhhhh...",
            "..hhhhhhhhhhhh..",
            "..hhhsssssshhh..",
            "..hssssssssssh..",
        ]
        let eyesOpen = ["..hssksssskssh..", "..hssksssskssh.."]
        let eyesShut = ["..hssssssssssh..", "..hsskkssskkssh."]
        let cheeks = "..hsbssssssbsh.."
        let mouth = "...sssskkssss..."
        let smile = "...ssskkkksss..."
        let body = [
            "....tttttttt....",
            "...tttttttttt...",
            "..sttttttttttts.",
            "...tttttttttt...",
            "....pppppppp....",
            "....pppppppp....",
        ]
        let legs = ["....ppp..ppp....", "....ppp..ppp....", "....ooo..ooo....", "................"]
        let legsA = ["....ppp..ppp....", "...ppp....ppp...", "...ooo....ooo...", "................"]
        let legsB = ["....pppppppp....", ".....pp..pp.....", ".....oo..oo.....", "................"]

        switch self {
        case .idle, .singB:  return head + eyesOpen + [cheeks, mouth] + body + legs
        case .singA: return head + eyesOpen + [cheeks, "...ssskkkksss..."] + body + legs
        case .moonA, .moonC, .moonP1, .moonP3: return BuddyFrame.walkA.meRows
        case .moonB, .moonD, .moonP2: return BuddyFrame.walkB.meRows
        case .side, .sideFlip, .back: return BuddyFrame.idle.meRows
        case .toe:   return BuddyFrame.happy.meRows
        case .blink: return head + eyesShut + [cheeks, mouth] + body + legs
        case .walkA: return head + eyesOpen + [cheeks, mouth] + body + legsA
        case .walkB: return head + eyesOpen + [cheeks, mouth] + body + legsB
        case .wave:
            return head + eyesOpen + [cheeks, "...ssskkkksss.s."] +
                ["....tttttttt.t..", "...tttttttttt...", "..stttttttttt...", "...tttttttttt...",
                 "....pppppppp....", "....pppppppp...."] + legs
        case .happy: return head + eyesShut + [cheeks, smile] + body + legsB
        case .sleep: return head + eyesShut + [cheeks, mouth] + body + legs
        case .dangle:
            return head + eyesOpen + [cheeks, "..sssskkkkssss.."] +
                ["..tttttttttttt..", "...tttttttttt...", "...tttttttttt...", "...tttttttttt...",
                 "....pppppppp....", "....pppppppp...."] + legsB
        }
    }

    // MARK: «Король поп-музыки» — фан-образ в пикселях
    // f — шляпа, x — лента шляпы, j — пиджак, r — рубашка/акцент, w — белое (перчатка, носки).

    private func popKingRows(hat withHat: Bool) -> [String] {
        let hat = ["......ffff......", ".....fxxxxf.....", "...ffffffffff..."]
        let hairTop = ["................", ".....hhhhhh.....", "....hhhhhhhh...."]
        let face = ["...hhhhhhhhhh...", "...hsssssssshh..", "...hskssssksh...", "...hskssssksh...",
                    "...hsssssssshh.."]
        let faceShut = ["...hhhhhhhhhh...", "...hsssssssshh..", "...hssssssssh...", "...hskksskksh...",
                        "...hsssssssshh.."]
        let mouth = "...hssskksssh..."
        let mouthOpen = "...hsskkkkssh..."
        let chin = "....hsssssshh..."
        let body = ["....jjjrrjjj....", "...jjjjrrjjjj...", "..wjjjjrrjjjjs..", "...jjjjjjjjjj...",
                    "....pppppppp....", "....pppppppp...."]
        // Рука в белой перчатке поднята — поёт.
        let bodySing = ["..w.jjjrrjjj....", "..wjjjjrrjjjj...", "...jjjjrrjjjjs..", "...jjjjjjjjjj...",
                        "....pppppppp....", "....pppppppp...."]
        let legs = ["....ppp..ppp....", "....www..www....", "....ooo..ooo....", "................"]
        // Лунная походка: одна нога скользит плоско, другая на носке — и они меняются.
        let moonA = ["....ppp..ppp....", "....www..www....", "..oooo.....o....", "................"]
        let moonB = ["....ppp..ppp....", "....www..www....", "...ooo....oo....", "................"]
        let moonC = ["....ppp..ppp....", "....www..www....", "....o.....oooo..", "................"]
        let toes = ["....pppppppp....", ".....ww..ww.....", "......o..o......", "................"]
        let dangle = ["....pppppppp....", ".....ww..ww.....", ".....oo..oo.....", "................"]

        let top = withHat ? hat : hairTop

        // Профиль: лицом вправо, волосы сзади, нос и перчатка вперёд.
        let pTop = withHat ? ["......fffff.....", "......fxxxxf....", "....ffffffffff.."]
                           : ["................", "......hhhhh.....", ".....hhhhhhh...."]
        let pHead = [".....hhhhhhhh...", ".....hhhsssss...", ".....hhhssskss..", ".....hhhssssss..",
                     ".....hhhsssssss.", ".....hh.ssskss..", "......h..ssss..."]
        let pBody = [".......jjjj.....", "......jjjjjj....", "......jjrjjj....", "......jjjjjjw...",
                     "......ppppp.....", "......ppppp....."]
        let pStand = ["......pp.pp.....", "......pp.pp.....", "......ww.ww.....", ".....ooo.ooo...."]
        // Задняя нога прямая и плоско скользит назад, передняя — на носке; потом меняются.
        let pMoon1 = ["......pp..pp....", ".....pp....pp...", "....ww......ww..", "..ooo........o.."]
        let pMoon2 = ["......pppp......", "......pp.pp.....", "......ww.ww.....", ".....ooo.ooo...."]
        let pMoon3 = ["......pp..pp....", ".......p..pp....", "......w...www...", "......o...ooo..."]
        // Спиной: вместо лица — волосы.
        let backHead = ["...hhhhhhhhhh...", "...hhhhhhhhhhh..", "...hhhhhhhhhh...", "...hhhhhhhhhh...",
                        "...hhhhhhhhhhh..", "...hhhhhhhhhh...", "....hhhhhhhh...."]
        let backBody = ["....jjjjjjjj....", "...jjjjjjjjjj...", "..wjjjjjjjjjjs..", "...jjjjjjjjjj...",
                        "....pppppppp....", "....pppppppp...."]

        switch self {
        case .side, .sideFlip: return pTop + pHead + pBody + pStand
        case .moonP1:         return pTop + pHead + pBody + pMoon1
        case .moonP2:         return pTop + pHead + pBody + pMoon2
        case .moonP3:         return pTop + pHead + pBody + pMoon3
        case .back:           return top + backHead + backBody + legs
        case .idle, .walkA, .walkB, .singB: return top + face + [mouth, chin] + body + legs
        case .blink, .sleep:  return top + faceShut + [mouth, chin] + body + legs
        case .singA:          return top + face + [mouthOpen, chin] + bodySing + legs
        case .wave, .happy, .toe: return top + face + [mouthOpen, chin] + bodySing + toes
        case .moonA:          return top + face + [mouth, chin] + body + moonA
        case .moonB, .moonD:  return top + face + [mouth, chin] + body + moonB
        case .moonC:          return top + face + [mouth, chin] + body + moonC
        case .dangle:         return top + face + [mouthOpen, chin] + body + dangle
        }
    }
}

/// Как выглядит человечек — настраивается в Settings и запоминается.
enum BuddyCharacter: String, Codable, CaseIterable {
    case me, popKing
    var title: String { self == .me ? "Me (custom)" : "King of Pop" }
}

/// Культовые образы «Короля поп-музыки»: меняются на каждом новом треке.
enum PopOutfit: String, Codable, CaseIterable {
    case billieJean, thriller, smoothCriminal, bad

    var title: String {
        switch self {
        case .billieJean: return "Billie Jean"
        case .thriller: return "Thriller"
        case .smoothCriminal: return "Smooth Criminal"
        case .bad: return "Bad"
        }
    }
    var hasHat: Bool { self == .billieJean || self == .smoothCriminal }

    /// Цвета: шляпа, лента, пиджак, рубашка/акцент, брюки.
    var colors: (f: NSColor, x: NSColor, j: NSColor, r: NSColor, p: NSColor) {
        func c(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat) -> NSColor { NSColor(red: r, green: g, blue: b, alpha: 1) }
        switch self {
        case .billieJean:     return (c(0.08, 0.08, 0.09), c(0.20, 0.20, 0.22), c(0.18, 0.18, 0.22), c(0.95, 0.55, 0.70), c(0.07, 0.07, 0.08))
        case .thriller:       return (c(0, 0, 0), c(0, 0, 0), c(0.82, 0.10, 0.12), c(0.08, 0.08, 0.08), c(0.75, 0.10, 0.12))
        case .smoothCriminal: return (c(0.96, 0.96, 0.94), c(0.08, 0.08, 0.08), c(0.95, 0.95, 0.93), c(0.25, 0.40, 0.80), c(0.93, 0.93, 0.91))
        case .bad:            return (c(0, 0, 0), c(0, 0, 0), c(0.09, 0.09, 0.10), c(0.78, 0.80, 0.84), c(0.09, 0.09, 0.10))
        }
    }
}

struct BuddyLook: Codable, Equatable {
    var skin = 1
    var hair = 1
    var shirt = 0
    var glasses = false
    var character: BuddyCharacter = .me
    /// nil — образ меняется сам на каждом треке.
    var fixedOutfit: PopOutfit? = nil
    var outfit: PopOutfit = .billieJean

    var outfitHasHat: Bool { character == .popKing && outfit.hasHat }

    // Старые сохранённые настройки без новых полей тоже читаются.
    enum CodingKeys: String, CodingKey { case skin, hair, shirt, glasses, character, fixedOutfit, outfit }
    init() {}
    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        skin = try c.decodeIfPresent(Int.self, forKey: .skin) ?? 1
        hair = try c.decodeIfPresent(Int.self, forKey: .hair) ?? 1
        shirt = try c.decodeIfPresent(Int.self, forKey: .shirt) ?? 0
        glasses = try c.decodeIfPresent(Bool.self, forKey: .glasses) ?? false
        character = try c.decodeIfPresent(BuddyCharacter.self, forKey: .character) ?? .me
        fixedOutfit = try c.decodeIfPresent(PopOutfit.self, forKey: .fixedOutfit)
        outfit = try c.decodeIfPresent(PopOutfit.self, forKey: .outfit) ?? .billieJean
    }

    static let skins: [(String, NSColor)] = [
        ("Light", NSColor(red: 0.99, green: 0.86, blue: 0.75, alpha: 1)),
        ("Medium", NSColor(red: 0.95, green: 0.76, blue: 0.60, alpha: 1)),
        ("Tan", NSColor(red: 0.80, green: 0.58, blue: 0.42, alpha: 1)),
        ("Dark", NSColor(red: 0.52, green: 0.35, blue: 0.24, alpha: 1)),
    ]
    static let hairs: [(String, NSColor)] = [
        ("Black", NSColor(red: 0.12, green: 0.10, blue: 0.10, alpha: 1)),
        ("Brown", NSColor(red: 0.33, green: 0.21, blue: 0.13, alpha: 1)),
        ("Blond", NSColor(red: 0.90, green: 0.75, blue: 0.38, alpha: 1)),
        ("Red", NSColor(red: 0.72, green: 0.29, blue: 0.16, alpha: 1)),
        ("Gray", NSColor(red: 0.70, green: 0.70, blue: 0.72, alpha: 1)),
    ]
    static let shirts: [(String, NSColor)] = [
        ("Orange", NSColor(red: 0.85, green: 0.47, blue: 0.34, alpha: 1)),
        ("Blue", NSColor(red: 0.27, green: 0.50, blue: 0.85, alpha: 1)),
        ("Green", NSColor(red: 0.25, green: 0.65, blue: 0.40, alpha: 1)),
        ("Black", NSColor(red: 0.16, green: 0.16, blue: 0.18, alpha: 1)),
        ("White", NSColor(red: 0.93, green: 0.93, blue: 0.93, alpha: 1)),
        ("Pink", NSColor(red: 0.93, green: 0.50, blue: 0.66, alpha: 1)),
    ]

    private static let key = "buddyLook"
    static var current: BuddyLook {
        get {
            guard let d = UserDefaults.standard.data(forKey: key),
                  let l = try? JSONDecoder().decode(BuddyLook.self, from: d) else { return BuddyLook() }
            return l
        }
        set {
            UserDefaults.standard.set(try? JSONEncoder().encode(newValue), forKey: key)
            NotificationCenter.default.post(name: .buddyLookChanged, object: nil)
        }
    }

    func color(_ c: Character) -> NSColor? {
        if character == .popKing {
            let o = outfit.colors
            switch c {
            case "s": return NSColor(red: 0.86, green: 0.70, blue: 0.58, alpha: 1)
            case "h": return NSColor(red: 0.08, green: 0.06, blue: 0.06, alpha: 1)
            case "f": return o.f
            case "x": return o.x
            case "j": return o.j
            case "r": return o.r
            case "p": return o.p
            case "w": return NSColor(white: 0.97, alpha: 1)
            case "o": return NSColor(red: 0.05, green: 0.05, blue: 0.06, alpha: 1)
            default: break
            }
        }
        switch c {
        case "k": return NSColor(red: 0.15, green: 0.10, blue: 0.10, alpha: 1)
        case "s": return Self.skins[skin].1
        case "h": return Self.hairs[hair].1
        case "t": return Self.shirts[shirt].1
        case "p": return NSColor(red: 0.20, green: 0.25, blue: 0.36, alpha: 1)
        case "o": return NSColor(red: 0.12, green: 0.12, blue: 0.13, alpha: 1)
        case "b": return NSColor(red: 0.96, green: 0.58, blue: 0.58, alpha: 1)
        case "g": return NSColor(red: 0.10, green: 0.10, blue: 0.10, alpha: 1)
        default: return nil
        }
    }

    /// Кадр в картинку 16×20 (увеличивать с `.nearest`, чтобы пиксели оставались чёткими).
    func image(_ frame: BuddyFrame) -> CGImage {
        let mirrored = frame == .sideFlip
        var rows = frame.rows(self).map { r -> [Character] in
            let a = Array(r.prefix(16))
            return a + Array(repeating: ".", count: max(0, 16 - a.count))
        }
        if character == .me && glasses && frame != .sleep && frame != .blink && frame != .happy {
            // Оправа вокруг глаз (строки 6–7, глаза в колонках 5 и 10).
            for r in [6, 7] { for c in [4, 6, 9, 11] where rows[r][c] == "s" { rows[r][c] = "g" } }
            rows[6][7] = "g"; rows[6][8] = "g"
        }
        let w = 16, h = rows.count
        let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        for (y, row) in rows.enumerated() {
            for (x, ch) in row.enumerated() {
                guard let c = color(ch) else { continue }
                ctx.setFillColor(c.cgColor)
                ctx.fill(CGRect(x: mirrored ? w - 1 - x : x, y: h - 1 - y, width: 1, height: 1))
            }
        }
        return ctx.makeImage()!
    }

    /// Только голова — для острова.
    func headImage() -> CGImage {
        image(.idle).cropping(to: CGRect(x: 1, y: 0, width: 14, height: 11))!   // строки 9–19 снизу = голова
    }
}

extension Notification.Name {
    static let buddyLookChanged = Notification.Name("buddyLookChanged")
    /// Повод порадоваться: Claude закончил, Pomodoro выполнен.
    static let buddyCheer = Notification.Name("buddyCheer")
    /// Смена образа — со вспышкой.
    static let buddyOutfitChanged = Notification.Name("buddyOutfitChanged")
}

/// Голова человечка в SwiftUI (для острова).
struct BuddyHeadView: View {
    var size: CGFloat = 16
    @State private var look = BuddyLook.current

    var body: some View {
        Image(decorative: look.headImage(), scale: 1)
            .resizable()
            .interpolation(.none)
            .frame(width: size * 14 / 11, height: size)
            .onReceive(NotificationCenter.default.publisher(for: .buddyLookChanged)) { _ in
                look = BuddyLook.current
            }
    }
}
