import Foundation
import CoreLocation

/// Погода: местоположение (с разрешения) → бесплатный Open-Meteo без ключа, раз в 30 минут.
/// Координаты округляем до ~1 км.
final class WeatherService: NSObject, ObservableObject, CLLocationManagerDelegate {
    @Published private(set) var temperature: Int?
    @Published private(set) var symbol = "cloud.fill"

    /// Дождь или снег скоро начнётся: (через сколько минут, снег ли).
    var onPrecipSoon: ((Int, Bool) -> Void)?
    private var lastPrecipAlert = Date.distantPast

    private let manager = CLLocationManager()
    private var location: CLLocationCoordinate2D?
    private var timer: Timer?

    func start() {
        guard Feature.weather.isOn else { return }
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyKilometer
        manager.requestWhenInUseAuthorization()
        manager.requestLocation()
        timer = Timer.scheduledTimer(withTimeInterval: 15 * 60, repeats: true) { [weak self] _ in
            self?.manager.requestLocation()
        }
    }

    func locationManagerDidChangeAuthorization(_ m: CLLocationManager) {
        if m.authorizationStatus == .authorized || m.authorizationStatus == .authorizedAlways {
            m.requestLocation()
        }
    }

    func locationManager(_ m: CLLocationManager, didUpdateLocations locs: [CLLocation]) {
        guard let c = locs.last?.coordinate else { return }
        location = c
        fetch(c)
    }

    func locationManager(_ m: CLLocationManager, didFailWithError error: Error) {
        if let c = location { fetch(c) }
    }

    private func fetch(_ c: CLLocationCoordinate2D) {
        guard Feature.weather.isOn else { return }
        let lat = String(format: "%.2f", c.latitude), lon = String(format: "%.2f", c.longitude)
        guard let url = URL(string:
            "https://api.open-meteo.com/v1/forecast?latitude=\(lat)&longitude=\(lon)&current=temperature_2m,weather_code,is_day&minutely_15=precipitation,snowfall&forecast_minutely_15=4")
        else { return }
        URLSession.shared.dataTask(with: url) { [weak self] data, _, _ in
            guard let data,
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let cur = json["current"] as? [String: Any],
                  let t = cur["temperature_2m"] as? Double
            else { return }
            let code = cur["weather_code"] as? Int ?? 0
            let day = (cur["is_day"] as? Int ?? 1) == 1
            // Осадки по 15 минут: [сейчас, +15, +30, +45] мм.
            let m15 = json["minutely_15"] as? [String: Any]
            let rain = (m15?["precipitation"] as? [Double]) ?? []
            let snow = (m15?["snowfall"] as? [Double]) ?? []
            DispatchQueue.main.async {
                self?.temperature = Int(t.rounded())
                self?.symbol = Self.symbol(code: code, day: day)
                self?.checkPrecip(rain: rain, snow: snow)
            }
        }.resume()
    }

    /// Сейчас сухо, а в ближайшие 30 минут пойдёт — предупреждаем (не чаще раза в 2 часа).
    private func checkPrecip(rain: [Double], snow: [Double]) {
        guard rain.count >= 3, rain[0] < 0.1, Date().timeIntervalSince(lastPrecipAlert) > 2 * 3600 else { return }
        for i in 1...2 where rain[i] >= 0.2 {
            lastPrecipAlert = Date()
            let isSnow = i < snow.count && snow[i] > 0
            onPrecipSoon?(i * 15, isSnow)
            return
        }
    }

    /// Коды WMO → символы SF.
    static func symbol(code: Int, day: Bool) -> String {
        switch code {
        case 0: return day ? "sun.max.fill" : "moon.stars.fill"
        case 1, 2: return day ? "cloud.sun.fill" : "cloud.moon.fill"
        case 3: return "cloud.fill"
        case 45, 48: return "cloud.fog.fill"
        case 51...57: return "cloud.drizzle.fill"
        case 61...67, 80...82: return "cloud.rain.fill"
        case 71...77, 85, 86: return "cloud.snow.fill"
        case 95...99: return "cloud.bolt.rain.fill"
        default: return "cloud.fill"
        }
    }
}
