import Foundation
import EventKit
import SwiftUI

/// Ближайшее событие из Календаря и напоминание в острове за 5 минут до начала.
final class CalendarService: ObservableObject {
    struct Event: Equatable {
        let id: String
        let title: String
        let start: Date
        let end: Date
        let color: Color
        var isNow: Bool { start <= Date() && end > Date() }
    }

    @Published private(set) var next: Event?
    @Published private(set) var authorized = false

    var onSoon: ((Event) -> Void)?

    private let store = EKEventStore()
    private var timer: Timer?
    private var alerted = Set<String>()

    func start() {
        store.requestFullAccessToEvents { [weak self] granted, _ in
            DispatchQueue.main.async {
                guard let self else { return }
                self.authorized = granted
                guard granted else { return }
                self.refresh()
                NotificationCenter.default.addObserver(
                    forName: .EKEventStoreChanged, object: self.store, queue: .main
                ) { [weak self] _ in self?.refresh() }
                // Раз в 30 секунд — дешёвая проверка «скоро начнётся».
                self.timer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
                    self?.refresh()
                }
            }
        }
    }

    private func refresh() {
        let now = Date()
        let cal = Calendar.current
        let endOfDay = cal.date(byAdding: .day, value: 1, to: cal.startOfDay(for: now)) ?? now.addingTimeInterval(86400)
        let predicate = store.predicateForEvents(withStart: now.addingTimeInterval(-3600), end: endOfDay, calendars: nil)
        let events = store.events(matching: predicate)
            .filter { !$0.isAllDay && $0.endDate > now }
            .sorted { $0.startDate < $1.startDate }

        let n = events.first.map {
            Event(id: $0.calendarItemIdentifier + "\($0.startDate.timeIntervalSince1970)",
                  title: $0.title ?? "Event",
                  start: $0.startDate, end: $0.endDate,
                  color: Color(nsColor: $0.calendar?.color ?? .systemBlue))
        }
        if n != next { next = n }

        for e in events.prefix(3) {
            let id = e.calendarItemIdentifier + "\(e.startDate.timeIntervalSince1970)"
            let until = e.startDate.timeIntervalSince(now)
            if until > 0 && until <= 5 * 60 && !alerted.contains(id) {
                alerted.insert(id)
                onSoon?(Event(id: id, title: e.title ?? "Event", start: e.startDate, end: e.endDate,
                              color: Color(nsColor: e.calendar?.color ?? .systemBlue)))
            }
        }
    }

    /// «через 12 мин», «в 15:30», «идёт сейчас».
    static func when(_ e: Event, now: Date = Date()) -> String {
        if e.isNow { return "now" }
        let mins = Int((e.start.timeIntervalSince(now) / 60).rounded(.up))
        if mins < 60 { return "in \(mins) min" }
        return "at " + e.start.formatted(date: .omitted, time: .shortened)
    }
}
