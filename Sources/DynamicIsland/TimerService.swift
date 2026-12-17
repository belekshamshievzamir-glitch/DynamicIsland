import AppKit

/// Таймер: обратный отсчёт по бокам выреза, звук и событие в конце.
/// Режим Pomodoro: 25 мин фокуса → 5 мин отдыха → снова фокус…; считает сессии за день.
final class TimerService: ObservableObject {
    enum Kind: Equatable { case plain, focus, rest }

    @Published private(set) var endDate: Date?
    @Published private(set) var pausedRemaining: TimeInterval?
    @Published private(set) var total: TimeInterval = 0
    @Published private(set) var kind: Kind = .plain
    @Published private(set) var focusToday: Int = 0

    /// (заголовок, подпись, это Pomodoro)
    var onFinish: ((String, String, Kind) -> Void)?
    private var finishWork: DispatchWorkItem?

    static let focusMinutes = 25.0
    static let restMinutes = 5.0

    var isActive: Bool { endDate != nil || pausedRemaining != nil }
    var isPaused: Bool { pausedRemaining != nil }

    init() { loadToday() }

    func remaining(at date: Date = Date()) -> TimeInterval {
        if let p = pausedRemaining { return p }
        guard let end = endDate else { return 0 }
        return max(0, end.timeIntervalSince(date))
    }

    func start(minutes: Double) { begin(kind: .plain, minutes: minutes) }
    func startPomodoro() { begin(kind: .focus, minutes: Self.focusMinutes) }

    private func begin(kind: Kind, minutes: Double) {
        self.kind = kind
        total = minutes * 60
        pausedRemaining = nil
        schedule(end: Date().addingTimeInterval(total))
    }

    func pause() {
        guard let end = endDate else { return }
        pausedRemaining = max(0, end.timeIntervalSinceNow)
        endDate = nil
        finishWork?.cancel()
    }

    func resume() {
        guard let p = pausedRemaining else { return }
        pausedRemaining = nil
        schedule(end: Date().addingTimeInterval(p))
    }

    func cancel() {
        finishWork?.cancel()
        endDate = nil
        pausedRemaining = nil
        kind = .plain
    }

    private func schedule(end: Date) {
        endDate = end
        finishWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.finished() }
        finishWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + end.timeIntervalSinceNow, execute: work)
    }

    private func finished() {
        endDate = nil
        NSSound(named: "Glass")?.play()
        switch kind {
        case .plain:
            onFinish?("Timer", "Done", .plain)
        case .focus:
            focusToday += 1
            saveToday()
            onFinish?("Focus done", "Break \(Int(Self.restMinutes)) min", .focus)
            begin(kind: .rest, minutes: Self.restMinutes)
        case .rest:
            onFinish?("Break over", "Focus \(Int(Self.focusMinutes)) min", .rest)
            begin(kind: .focus, minutes: Self.focusMinutes)
        }
    }

    // MARK: Счётчик за день

    private static let dayKey = "pomodoroDay", countKey = "pomodoroCount"

    private func loadToday() {
        let today = Calendar.current.startOfDay(for: Date()).timeIntervalSince1970
        if UserDefaults.standard.double(forKey: Self.dayKey) == today {
            focusToday = UserDefaults.standard.integer(forKey: Self.countKey)
        }
    }

    private func saveToday() {
        let today = Calendar.current.startOfDay(for: Date()).timeIntervalSince1970
        if UserDefaults.standard.double(forKey: Self.dayKey) != today {
            UserDefaults.standard.set(today, forKey: Self.dayKey)
            focusToday = 1
        }
        UserDefaults.standard.set(focusToday, forKey: Self.countKey)
    }

    static func format(_ t: TimeInterval) -> String {
        let s = Int(t.rounded(.up))
        return s >= 3600
            ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60)
            : String(format: "%d:%02d", s / 60, s % 60)
    }
}
