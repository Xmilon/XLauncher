import CoreLocation

struct Place: Decodable, Identifiable, Equatable {
    let id: Int
    let name: String
    let country: String?
    let admin1: String?
    let latitude, longitude: Double

    var region: String { [admin1, country].compactMap { $0 }.joined(separator: ", ") }
    var coordinate: CLLocationCoordinate2D { .init(latitude: latitude, longitude: longitude) }
}

struct Forecast: Decodable {
    struct Current: Decodable { let temperature_2m, wind_speed_10m: Double; let weather_code: Int }
    struct Daily: Decodable { let time: [String]; let temperature_2m_max, temperature_2m_min: [Double]; let weather_code: [Int] }
    let current: Current
    let daily: Daily
}

/// open-meteo.com: free, no account or key.
enum Weather {
    static func search(_ name: String) async throws -> [Place] {
        struct Answer: Decodable { let results: [Place]? }
        let answer: Answer = try await get("https://geocoding-api.open-meteo.com/v1/search", ["name": name, "count": "10"])
        return answer.results ?? []
    }

    static func forecast(latitude: Double, longitude: Double) async throws -> Forecast {
        // About 1 km: enough for weather, without sending the exact position.
        try await get("https://api.open-meteo.com/v1/forecast", [
            "latitude": String(format: "%.2f", latitude), "longitude": String(format: "%.2f", longitude), "timezone": "auto",
            "current": "temperature_2m,wind_speed_10m,weather_code", "daily": "temperature_2m_max,temperature_2m_min,weather_code", "forecast_days": "5",
        ])
    }

    private static func get<Answer: Decodable>(_ address: String, _ query: [String: String]) async throws -> Answer {
        var url = URLComponents(string: address)!
        url.queryItems = query.map(URLQueryItem.init)
        let (data, response) = try await URLSession.shared.data(from: url.url!)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        return try JSONDecoder().decode(Answer.self, from: data)
    }

    /// WMO weather codes.
    static func describe(_ code: Int) -> (text: String, symbol: String) {
        switch code {
        case 0: ("Clear", "sun.max.fill")
        case 1, 2: ("Partly cloudy", "cloud.sun.fill")
        case 3: ("Cloudy", "cloud.fill")
        case 45, 48: ("Fog", "cloud.fog.fill")
        case 51...57: ("Drizzle", "cloud.drizzle.fill")
        case 61...67, 80...82: ("Rain", "cloud.rain.fill")
        case 71...77, 85, 86: ("Snow", "cloud.snow.fill")
        case 95...99: ("Thunderstorm", "cloud.bolt.rain.fill")
        default: ("Unknown", "questionmark")
        }
    }
}
