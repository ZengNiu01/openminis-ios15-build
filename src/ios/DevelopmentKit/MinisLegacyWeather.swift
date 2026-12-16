import Foundation

/// Public weather backend for systems without WeatherKit. The returned source
/// is explicit; absent minute coverage/alerts are never reported as no rain.
enum MinisLegacyWeather {
    static func fetch(latitude: Double, longitude: Double, completion: @escaping (NSDictionary?, Error?) -> Void) {
        var components = URLComponents(string: "https://api.open-meteo.com/v1/forecast")!
        components.queryItems = [
            .init(name: "latitude", value: String(latitude)), .init(name: "longitude", value: String(longitude)),
            .init(name: "timezone", value: "auto"), .init(name: "forecast_days", value: "10"),
            .init(name: "current", value: "temperature_2m,relative_humidity_2m,apparent_temperature,is_day,precipitation,weather_code,cloud_cover,pressure_msl,wind_speed_10m,wind_direction_10m,wind_gusts_10m"),
            .init(name: "hourly", value: "temperature_2m,relative_humidity_2m,apparent_temperature,precipitation_probability,precipitation,weather_code,visibility,wind_speed_10m,wind_direction_10m,wind_gusts_10m"),
            .init(name: "daily", value: "weather_code,temperature_2m_max,temperature_2m_min,sunrise,sunset,uv_index_max,precipitation_sum,precipitation_probability_max,wind_speed_10m_max,wind_gusts_10m_max,wind_direction_10m_dominant")
        ]
        guard let url = components.url else { completion(nil, CocoaError(.fileReadUnknown)); return }
        var request = URLRequest(url: url); request.timeoutInterval = 25
        URLSession.shared.dataTask(with: request) { data, response, error in
            do {
                if let error { throw error }
                guard let http = response as? HTTPURLResponse, http.statusCode == 200, let data, data.count <= 4 * 1024 * 1024,
                      let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw CocoaError(.fileReadCorruptFile) }
                let current = root["current"] as? [String: Any] ?? [:]
                let hourly = root["hourly"] as? [String: Any] ?? [:]
                let daily = root["daily"] as? [String: Any] ?? [:]
                func value(_ source: [String: Any], _ key: String, _ index: Int) -> Any? {
                    guard let list = source[key] as? [Any], list.indices.contains(index), !(list[index] is NSNull) else { return nil }
                    return list[index]
                }
                func condition(_ value: Any?) -> String { (value as? NSNumber).map { "WMO \($0.intValue)" } ?? "unknown" }
                var now: [String: Any] = ["condition": condition(current["weather_code"]), "location": ["latitude": latitude, "longitude": longitude], "source": "Open-Meteo"]
                for (old, new) in [("temperature_2m","temperature_c"),("apparent_temperature","apparent_temperature_c"),("relative_humidity_2m","humidity"),("wind_speed_10m","wind_speed_kmh"),("wind_direction_10m","wind_direction_degrees"),("wind_gusts_10m","wind_gust_kmh"),("cloud_cover","cloud_cover"),("pressure_msl","pressure_hpa")] {
                    if let number = current[old] as? NSNumber { now[new] = ["relative_humidity_2m","cloud_cover"].contains(old) ? number.doubleValue / 100 : number.doubleValue }
                }
                if let day = current["is_day"] as? NSNumber { now["is_daylight"] = day.boolValue }
                let times = hourly["time"] as? [String] ?? []
                let currentTime = current["time"] as? String ?? ""
                let start = times.firstIndex { $0 >= currentTime } ?? 0
                var hours: [[String: Any]] = []
                for i in start..<min(times.count, start + 48) {
                    var row: [String: Any] = ["time": times[i], "condition": condition(value(hourly,"weather_code",i))]
                    for (old, new) in [("temperature_2m","temp_c"),("apparent_temperature","apparent_temp_c"),("relative_humidity_2m","humidity"),("precipitation_probability","precip_chance"),("precipitation","precip_amount_mm"),("visibility","visibility_m"),("wind_speed_10m","wind_speed_kmh"),("wind_direction_10m","wind_direction_degrees"),("wind_gusts_10m","wind_gust_kmh")] {
                        if let number = value(hourly,old,i) as? NSNumber { row[new] = ["relative_humidity_2m","precipitation_probability"].contains(old) ? number.doubleValue / 100 : number.doubleValue }
                    }
                    hours.append(row)
                }
                var days: [[String: Any]] = []
                for (i, date) in (daily["time"] as? [String] ?? []).enumerated() {
                    var row: [String: Any] = ["date": date, "condition": condition(value(daily,"weather_code",i))]
                    for (old, new) in [("temperature_2m_max","high_c"),("temperature_2m_min","low_c"),("sunrise","sunrise"),("sunset","sunset"),("uv_index_max","uv_index"),("precipitation_sum","precip_amount_mm"),("wind_speed_10m_max","wind_speed_kmh"),("wind_gusts_10m_max","wind_gust_kmh")] { row[new] = value(daily,old,i) }
                    if let chance = value(daily,"precipitation_probability_max",i) as? NSNumber { row["precip_chance"] = chance.doubleValue / 100 }
                    days.append(row)
                }
                completion(["source": "Open-Meteo", "current": now, "hourly": hours, "daily": days,
                            "minute": ["available": false, "minutes": [], "reason": "This backend has no minute-by-minute precipitation feed."],
                            "alerts": [], "warnings": ["Weather alerts are not supplied by this backend."]] as NSDictionary, nil)
            } catch { completion(nil, error) }
        }.resume()
    }
}
