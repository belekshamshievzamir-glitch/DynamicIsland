import SwiftUI

// Разблокировка в стиле Apple.
// По умолчанию — замок, как на iPhone: белый закрытый замок на экране блокировки,
// при разблокировке он открывается и становится зелёным (#30D158), остров сворачивается.
// Вариант «отпечаток»: белый отпечаток → зелёная заливка → галочка (переключается в меню).

extension Color {
    /// Системный зелёный iOS в тёмной теме (#30D158).
    static let appleGreen = Color(red: 48 / 255, green: 209 / 255, blue: 88 / 255)
}

enum LockPhase: Equatable {
    case hidden, locked, success
}

final class LockState: ObservableObject {
    @Published var phase: LockPhase = .hidden
}

enum UnlockStyle: String {
    case lock, fingerprint

    private static let key = "unlockStyle"
    static var current: UnlockStyle {
        get { UnlockStyle(rawValue: UserDefaults.standard.string(forKey: key) ?? "") ?? .lock }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: key) }
    }
}

/// Длительность анимации успеха, после неё остров сворачивается.
var unlockSuccessDuration: TimeInterval { UnlockStyle.current == .lock ? 0.8 : 0.95 }

// MARK: - Отпечаток

/// Линия отпечатка — дуга эллипса вокруг центра.
/// Углы в градусах по математике (0° — вправо, 90° — вверх); дуга идёт от start к end через верх.
private struct Ridge {
    let rx: CGFloat, ry: CGFloat
    let start: Double, end: Double
}

private let ridges: [Ridge] = [
    Ridge(rx: 0.46, ry: 0.47, start: 208, end: -28),
    Ridge(rx: 0.37, ry: 0.385, start: 222, end: 45),
    Ridge(rx: 0.37, ry: 0.385, start: 25, end: -52),
    Ridge(rx: 0.28, ry: 0.295, start: 238, end: -66),
    Ridge(rx: 0.19, ry: 0.205, start: 255, end: 120),
    Ridge(rx: 0.19, ry: 0.205, start: 100, end: -84),
    Ridge(rx: 0.10, ry: 0.115, start: 262, end: -82),
    Ridge(rx: 0.37, ry: 0.385, start: 238, end: 228),
]

private struct RidgeShape: Shape {
    let ridge: Ridge

    func path(in rect: CGRect) -> Path {
        let s = min(rect.width, rect.height)
        let cx = rect.midX, cy = rect.midY + s * 0.04
        var p = Path()
        let steps = 48
        for i in 0...steps {
            let t = Double(i) / Double(steps)
            let a = (ridge.start + (ridge.end - ridge.start) * t) * .pi / 180
            let pt = CGPoint(x: cx + CGFloat(cos(a)) * ridge.rx * s,
                             y: cy - CGFloat(sin(a)) * ridge.ry * s)
            i == 0 ? p.move(to: pt) : p.addLine(to: pt)
        }
        return p
    }
}

private struct CoreShape: Shape {
    func path(in rect: CGRect) -> Path {
        let s = min(rect.width, rect.height)
        var p = Path()
        p.move(to: CGPoint(x: rect.midX, y: rect.midY))
        p.addLine(to: CGPoint(x: rect.midX, y: rect.midY + s * 0.2))
        return p
    }
}

struct CheckShape: Shape {
    func path(in rect: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: rect.minX + rect.width * 0.2, y: rect.minY + rect.height * 0.52))
        p.addLine(to: CGPoint(x: rect.minX + rect.width * 0.42, y: rect.minY + rect.height * 0.74))
        p.addLine(to: CGPoint(x: rect.minX + rect.width * 0.82, y: rect.minY + rect.height * 0.28))
        return p
    }
}

struct FingerprintGlyph: View {
    /// 0…1 — какая часть линий прорисована (линии идут по очереди, снаружи внутрь).
    var progress: CGFloat
    var color: Color
    var lineWidth: CGFloat = 3

    var body: some View {
        ZStack {
            ForEach(ridges.indices, id: \.self) { i in
                let n = CGFloat(ridges.count)
                let local = min(max((progress - CGFloat(i) / (n + 2)) * (n + 2) / 3, 0), 1)
                RidgeShape(ridge: ridges[i])
                    .trim(from: 0, to: local)
                    .stroke(color, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
            }
            CoreShape()
                .trim(from: 0, to: min(max((progress - 0.75) * 4, 0), 1))
                .stroke(color, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
        }
    }
}

// MARK: - Глиф разблокировки

struct UnlockGlyph: View {
    let phase: LockPhase
    /// Только для отладочных снимков: 0 — ожидание, 1+ — успех.
    var staticStep: Int? = nil
    var size: CGFloat = 20

    var body: some View {
        switch UnlockStyle.current {
        case .lock: LockUnlockGlyph(phase: phase, staticStep: staticStep, size: size)
        case .fingerprint: FingerprintUnlockGlyph(phase: phase, staticStep: staticStep, size: size)
        }
    }
}

/// Замок как на iPhone: закрытый белый → открывается и зеленеет системной анимацией SF Symbols.
struct LockUnlockGlyph: View {
    let phase: LockPhase
    var staticStep: Int? = nil
    var size: CGFloat = 20

    @State private var open = false

    var body: some View {
        let isOpen = staticStep.map { $0 >= 1 } ?? open
        Image(systemName: isOpen ? "lock.open.fill" : "lock.fill")
            .font(.system(size: size * 0.78, weight: .semibold))
            .foregroundStyle(isOpen ? Color.appleGreen : .white)
            .contentTransition(.symbolEffect(.replace.magic(fallback: .downUp.byLayer)))
            .scaleEffect(isOpen ? 1.06 : 1)
            .frame(width: size + 6, height: size)
            .onAppear { start(phase) }
            .onChange(of: phase) { _, p in start(p) }
    }

    private func start(_ p: LockPhase) {
        guard staticStep == nil else { return }
        switch p {
        case .locked:
            open = false
        case .success:
            // Небольшая пауза: капсула успевает «вдохнуть», затем замок открывается.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
                withAnimation(.spring(response: 0.35, dampingFraction: 0.62)) { open = true }
            }
        case .hidden:
            break
        }
    }
}

/// Отпечаток Touch ID: белый «дышит» → заливается зелёным → галочка.
struct FingerprintUnlockGlyph: View {
    let phase: LockPhase
    /// Только для отладочных снимков: 0 — ожидание, 1 — заливка зелёным, 2 — галочка.
    var staticStep: Int? = nil
    /// Размер глифа: 20 — компактно сбоку от выреза.
    var size: CGFloat = 20

    @State private var fill: CGFloat = 0
    @State private var check = false
    @State private var breathe = false

    private var line: CGFloat { max(1.5, size * 0.07) }

    var body: some View {
        let fillV = staticStep.map { $0 >= 1 ? 1 : 0 } ?? fill
        let checkV = staticStep.map { $0 >= 2 } ?? check

        ZStack {
            // Ожидание Touch ID: белый отпечаток мягко «дышит».
            FingerprintGlyph(progress: 1, color: .white.opacity(0.85), lineWidth: line)
                .opacity(checkV ? 0 : (breathe ? 0.45 : 1))
            // Успех: зелёный «скан» поверх белого.
            FingerprintGlyph(progress: fillV, color: .appleGreen, lineWidth: line)
                .opacity(checkV ? 0 : 1)
            CheckShape()
                .trim(from: 0, to: checkV ? 1 : 0)
                .stroke(Color.appleGreen, style: StrokeStyle(lineWidth: max(2.4, size * 0.11), lineCap: .round, lineJoin: .round))
                .frame(width: size * 0.95, height: size * 0.95)
                .opacity(checkV ? 1 : 0)
                .scaleEffect(checkV ? 1 : 0.8)
        }
        .frame(width: size, height: size)
        .scaleEffect(checkV ? 1.08 : 1)
        .onAppear { start(phase) }
        .onChange(of: phase) { _, p in start(p) }
    }

    private func start(_ p: LockPhase) {
        guard staticStep == nil else { return }
        switch p {
        case .locked:
            fill = 0; check = false
            withAnimation(.easeInOut(duration: 1.4).repeatForever(autoreverses: true)) { breathe = true }
        case .success:
            withAnimation(.easeOut(duration: 0.2)) { breathe = false }
            withAnimation(.easeOut(duration: 0.38)) { fill = 1 }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.42) {
                withAnimation(.spring(response: 0.32, dampingFraction: 0.7)) { check = true }
            }
        case .hidden:
            break
        }
    }
}

// MARK: - Остров на экране блокировки

/// Отдельное окно над экраном блокировки. Компактная капсула высотой с вырез:
/// глиф слева от камеры — ничего не опускается вниз и не перекрывает дату и время.
struct LockIslandView: View {
    @ObservedObject var state: LockState
    let notch: CGSize

    var body: some View {
        let open = state.phase != .hidden
        let size = open ? Self.cardSize(notch) : notch
        let shape = NotchShape(topFlare: 7, bottomRadius: open ? notch.height / 2 : 10)

        VStack(spacing: 0) {
            ZStack(alignment: .top) {
                shape.fill(Color.black)
                if open {
                    UnlockWings(phase: state.phase, notch: notch)
                        .transition(.islandContent)
                }
            }
            .frame(width: size.width + 14, height: size.height)
            .clipShape(shape)
            .animation(.island, value: open)
            Spacer(minLength: 0)
        }
        .frame(width: canvasSize.width, height: canvasSize.height)
    }

    static let wing: CGFloat = 36

    static func cardSize(_ notch: CGSize) -> CGSize {
        CGSize(width: notch.width + 2 * wing, height: notch.height)
    }
}

/// Содержимое компактной капсулы: глиф в левом «крыле», справа пусто, середина — камера.
struct UnlockWings: View {
    let phase: LockPhase
    let notch: CGSize
    var staticStep: Int? = nil

    var body: some View {
        HStack(spacing: 0) {
            UnlockGlyph(phase: phase, staticStep: staticStep, size: min(20, notch.height - 12))
                .frame(width: LockIslandView.wing)
            Color.clear.frame(width: notch.width)
            Color.clear.frame(width: LockIslandView.wing)
        }
        .padding(.horizontal, 7)
        .frame(height: notch.height)
    }
}
