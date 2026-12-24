import Foundation

/// Current weather as the ambient HUD needs it.
public struct WeatherSample: Equatable, Sendable {
    public var entityId: String
    public var condition: String
    public var temperature: Double?
    public var temperatureUnit: String?
    public var friendlyName: String?

    public init(
        entityId: String,
        condition: String,
        temperature: Double? = nil,
        temperatureUnit: String? = nil,
        friendlyName: String? = nil
    ) {
        self.entityId = entityId
        self.condition = condition
        self.temperature = temperature
        self.temperatureUnit = temperatureUnit
        self.friendlyName = friendlyName
    }

    /// `Cloudy · 4°C` style line. Condition only when temperature is missing.
    public var hudText: String {
        let label = Self.conditionLabel(condition)
        guard let temperature, temperature.isFinite else { return label }
        let rounded = Int(temperature.rounded())
        let unit = Self.unitLabel(temperatureUnit)
        return "\(label) · \(rounded)\(unit)"
    }

    public static func conditionLabel(_ raw: String) -> String {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        switch value {
        case "clear-night": return "Clear"
        case "cloudy": return "Cloudy"
        case "exceptional": return "Exceptional"
        case "fog": return "Fog"
        case "hail": return "Hail"
        case "lightning": return "Lightning"
        case "lightning-rainy": return "Thunderstorm"
        case "partlycloudy": return "Partly cloudy"
        case "pouring": return "Pouring"
        case "rainy": return "Rain"
        case "snowy": return "Snow"
        case "snowy-rainy": return "Sleet"
        case "sunny": return "Sunny"
        case "windy": return "Windy"
        case "windy-variant": return "Windy"
        case "", "unknown", "unavailable": return "Weather"
        default:
            return raw.replacingOccurrences(of: "-", with: " ").capitalized
        }
    }

    public static func unitLabel(_ raw: String?) -> String {
        let unit = (raw ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if unit.isEmpty { return "°" }
        if unit.contains("°") { return unit }
        if unit.uppercased() == "C" || unit.lowercased() == "celsius" { return "°C" }
        if unit.uppercased() == "F" || unit.lowercased() == "fahrenheit" { return "°F" }
        return unit
    }
}

/// One calendar event from `/api/calendars/<entity>`.
public struct CalendarEventSample: Equatable, Sendable {
    public var summary: String
    public var start: Date
    public var end: Date?
    public var allDay: Bool

    public init(summary: String, start: Date, end: Date? = nil, allDay: Bool = false) {
        self.summary = summary
        self.start = start
        self.end = end
        self.allDay = allDay
    }
}

/// Clock, weather, and next-event formatting for the kiosk HUD.
public enum KioskHUD {
    public static func clockText(now: Date, calendar: Calendar = .current) -> String {
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.locale = calendar.locale ?? Locale.current
        formatter.timeZone = calendar.timeZone
        formatter.dateFormat = "HH:mm"
        return formatter.string(from: now)
    }

    public static func weatherLine(_ sample: WeatherSample?) -> String? {
        guard let sample else { return nil }
        let text = sample.hudText.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }

    /// Next event that has not ended. All-day events stay until the end of that day.
    public static func nextEvent(
        _ events: [CalendarEventSample],
        now: Date,
        calendar: Calendar = .current
    ) -> CalendarEventSample? {
        let upcoming = events.filter { event in
            if let end = event.end { return end > now }
            if event.allDay {
                let startOfDay = calendar.startOfDay(for: event.start)
                let nextDay = calendar.date(byAdding: .day, value: 1, to: startOfDay) ?? event.start
                return nextDay > now
            }
            return event.start >= now
        }
        return upcoming.min { $0.start < $1.start }
    }

    public static func eventLine(
        _ event: CalendarEventSample?,
        now: Date,
        calendar: Calendar = .current
    ) -> String? {
        guard let event else { return nil }
        let title = event.summary.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = title.isEmpty ? "Event" : title
        if event.allDay { return name }
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.locale = calendar.locale ?? Locale.current
        formatter.timeZone = calendar.timeZone
        formatter.dateFormat = "HH:mm"
        return "\(formatter.string(from: event.start)) \(name)"
    }

    /// Window used when asking Home Assistant for upcoming events.
    public static func calendarWindow(now: Date, hours: Double = 36) -> (start: Date, end: Date) {
        (now, now.addingTimeInterval(max(1, hours) * 3600))
    }

    public static func parseWeather(from data: Data) throws -> WeatherSample {
        let object = try JSONSerialization.jsonObject(with: data)
        let dictionary: [String: Any]
        if let list = object as? [Any], let first = list.first as? [String: Any] {
            dictionary = first
        } else if let item = object as? [String: Any] {
            dictionary = item
        } else {
            throw HomeAssistantClientError.malformedResponse
        }
        guard let entityId = dictionary["entity_id"] as? String, !entityId.isEmpty else {
            throw HomeAssistantClientError.malformedResponse
        }
        let state: String
        if let text = dictionary["state"] as? String {
            state = text
        } else {
            state = "unknown"
        }
        let attributes = dictionary["attributes"] as? [String: Any]
        return WeatherSample(
            entityId: entityId,
            condition: state,
            temperature: DaylightMath.number(from: attributes?["temperature"]),
            temperatureUnit: attributes?["temperature_unit"] as? String,
            friendlyName: attributes?["friendly_name"] as? String
        )
    }

    public static func parseCalendarEvents(from data: Data) throws -> [CalendarEventSample] {
        let object = try JSONSerialization.jsonObject(with: data)
        guard let list = object as? [Any] else {
            throw HomeAssistantClientError.malformedResponse
        }
        return list.compactMap { item in
            guard let dictionary = item as? [String: Any] else { return nil }
            return event(from: dictionary)
        }
    }

    public static func iso8601String(from date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        return formatter.string(from: date)
    }

    private static func event(from dictionary: [String: Any]) -> CalendarEventSample? {
        let summary = (dictionary["summary"] as? String)
            ?? (dictionary["message"] as? String)
            ?? ""
        guard let startInfo = startDate(dictionary["start"]) else { return nil }
        let endInfo = startDate(dictionary["end"])
        return CalendarEventSample(
            summary: summary,
            start: startInfo.date,
            end: endInfo?.date,
            allDay: startInfo.allDay
        )
    }

    private static func startDate(_ value: Any?) -> (date: Date, allDay: Bool)? {
        if let text = value as? String, let date = parseDate(text) {
            return (date, text.count == 10)
        }
        guard let dictionary = value as? [String: Any] else { return nil }
        if let text = dictionary["dateTime"] as? String, let date = parseDate(text) {
            return (date, false)
        }
        if let text = dictionary["date"] as? String, let date = parseDate(text) {
            return (date, true)
        }
        return nil
    }

    private static func parseDate(_ text: String) -> Date? {
        if let date = DaylightMath.date(from: text) { return date }
        let day = DateFormatter()
        day.calendar = Calendar(identifier: .gregorian)
        day.locale = Locale(identifier: "en_US_POSIX")
        day.timeZone = TimeZone(secondsFromGMT: 0)
        day.dateFormat = "yyyy-MM-dd"
        return day.date(from: text)
    }
}
