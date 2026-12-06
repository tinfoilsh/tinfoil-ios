//
//  WeatherWidget.swift
//  TinfoilChat
//

import SwiftUI

private typealias WeatherLayout = Constants.UI.WeatherCard

/// The conditions the weather card draws. SF Symbols stand in until
/// Tinfoil's icon set has weather icons.
enum WeatherCondition: String {
    case clear
    case partlyCloudy = "partly_cloudy"
    case cloudy
    case rain
    case drizzle
    case thunderstorm
    case snow
    case sleet
    case fog
    case wind

    /// A condition a newer declaration names that this client predates
    /// draws as cloudy.
    init(icon: String) {
        self = WeatherCondition(rawValue: icon) ?? .cloudy
    }

    func symbolName(isDay: Bool) -> String {
        switch self {
        case .clear: return isDay ? "sun.max" : "moon.stars"
        case .partlyCloudy: return isDay ? "cloud.sun" : "cloud.moon"
        case .cloudy: return "cloud"
        case .rain: return "cloud.rain"
        case .drizzle: return "cloud.drizzle"
        case .thunderstorm: return "cloud.bolt.rain"
        case .snow: return "cloud.snow"
        case .sleet: return "cloud.sleet"
        case .fog: return "cloud.fog"
        case .wind: return "wind"
        }
    }

    var label: String {
        switch self {
        case .clear: return "Clear"
        case .partlyCloudy: return "Partly cloudy"
        case .cloudy: return "Cloudy"
        case .rain: return "Rain"
        case .drizzle: return "Drizzle"
        case .thunderstorm: return "Thunderstorms"
        case .snow: return "Snow"
        case .sleet: return "Sleet"
        case .fog: return "Fog"
        case .wind: return "Windy"
        }
    }
}

/// The SF Symbols of the weather card's details.
enum WeatherDetailSymbol {
    static let feelsLike = "thermometer.medium"
    static let humidity = "humidity"
    static let wind = "wind"
    static let precipitation = "umbrella"
}

enum WeatherUnit: String, Decodable {
    case celsius
    case fahrenheit

    var symbol: String {
        switch self {
        case .celsius: return "C"
        case .fahrenheit: return "F"
        }
    }

    var name: String {
        switch self {
        case .celsius: return "Celsius"
        case .fahrenheit: return "Fahrenheit"
        }
    }
}

enum WeatherFormat {
    /// Rounds halves up, as the web app's `Math.round` does.
    static func whole(_ value: Double) -> String {
        let rounded = (value + 0.5).rounded(.down)
        guard let integer = Int(exactly: rounded) else { return String(rounded) }
        return String(integer)
    }

    static func degrees(_ value: Double) -> String {
        "\(whole(value))°"
    }

    static func percent(_ value: Double) -> String {
        "\(whole(value))%"
    }

    /// Where a day's range sits on a track spanning every day's lows and
    /// highs, as shares of the track.
    static func rangeFill(low: Double, high: Double, floor: Double, ceiling: Double) -> (start: Double, width: Double) {
        let span = ceiling - floor
        guard span > 0 else { return (0, 1) }
        let lower = min(low, high)
        let upper = max(low, high)
        let width = max((upper - lower) / span, WeatherLayout.minimumRangeFill)
        return (min((lower - floor) / span, 1 - width), width)
    }

    fileprivate static func precipitationSummary(_ chance: Double?) -> [String] {
        guard let chance else { return [] }
        return ["\(percent(chance)) chance of precipitation"]
    }

    fileprivate static func nonBlank(_ text: String?) -> String? {
        guard let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
        return trimmed
    }
}

struct WeatherWidget: GenUIWidget {
    struct Current: Decodable {
        let temperature: Double
        let condition: String
        let icon: String
        let isDay: Bool?
        let feelsLike: Double?
        let humidity: Double?
        let windSpeed: Double?
        let windUnit: String?
        let precipitationChance: Double?
    }

    struct Hour: Decodable {
        let time: String
        let temperature: Double
        let icon: String
        let isDay: Bool?
        let precipitationChance: Double?
    }

    struct Day: Decodable {
        let day: String
        let high: Double
        let low: Double
        let icon: String
        let precipitationChance: Double?
    }

    struct Args: Decodable {
        let location: String
        let unit: WeatherUnit
        let current: Current
        let high: Double?
        let low: Double?
        let hourly: [Hour]?
        let daily: [Day]?
        let asOf: String?
        let source: String?
    }

    let name = "render_weather"

    @MainActor
    func renderInline(args: Args, context: GenUIRenderContext) -> AnyView? {
        AnyView(WeatherView(args: args, isDarkMode: context.isDarkMode))
    }
}

struct WeatherDetail: Equatable {
    let label: String
    let value: String
    let symbol: String
}

extension WeatherWidget.Args {
    /// What VoiceOver reads of the card's header, as one element.
    var headerSummary: String {
        var parts = [location, "\(WeatherFormat.whole(current.temperature)) degrees \(unit.name)", current.condition]
        if let high { parts.append("high \(WeatherFormat.whole(high))") }
        if let low { parts.append("low \(WeatherFormat.whole(low))") }
        return parts.joined(separator: ", ")
    }

    var footer: String? {
        let parts = [WeatherFormat.nonBlank(source).map { "Source: \($0)" }, WeatherFormat.nonBlank(asOf)]
            .compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

extension WeatherWidget.Current {
    var conditionIcon: WeatherCondition { WeatherCondition(icon: icon) }

    var details: [WeatherDetail] {
        var items: [WeatherDetail] = []
        if let feelsLike {
            items.append(WeatherDetail(label: "Feels like", value: WeatherFormat.degrees(feelsLike), symbol: WeatherDetailSymbol.feelsLike))
        }
        if let humidity {
            items.append(WeatherDetail(label: "Humidity", value: WeatherFormat.percent(humidity), symbol: WeatherDetailSymbol.humidity))
        }
        if let windSpeed {
            let unit = windUnit?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let value = unit.isEmpty ? WeatherFormat.whole(windSpeed) : "\(WeatherFormat.whole(windSpeed)) \(unit)"
            items.append(WeatherDetail(label: "Wind", value: value, symbol: WeatherDetailSymbol.wind))
        }
        if let precipitationChance {
            items.append(WeatherDetail(label: "Precipitation", value: WeatherFormat.percent(precipitationChance), symbol: WeatherDetailSymbol.precipitation))
        }
        return items
    }
}

extension WeatherWidget.Hour {
    var conditionIcon: WeatherCondition { WeatherCondition(icon: icon) }

    var summary: String {
        ([time, "\(WeatherFormat.whole(temperature)) degrees", conditionIcon.label]
            + WeatherFormat.precipitationSummary(precipitationChance))
            .joined(separator: ", ")
    }
}

extension WeatherWidget.Day {
    var conditionIcon: WeatherCondition { WeatherCondition(icon: icon) }

    var summary: String {
        ([day, conditionIcon.label, "low \(WeatherFormat.whole(low))", "high \(WeatherFormat.whole(high))"]
            + WeatherFormat.precipitationSummary(precipitationChance))
            .joined(separator: ", ")
    }
}

private struct WeatherView: View {
    let args: WeatherWidget.Args
    let isDarkMode: Bool
    @Environment(\.accent) private var accent
    @ScaledMetric(relativeTo: .subheadline) private var detailMinimumWidth = WeatherLayout.detailMinimumWidth

    private var rangeText: String? {
        let parts = [
            args.high.map { "High \(WeatherFormat.degrees($0))" },
            args.low.map { "Low \(WeatherFormat.degrees($0))" },
        ].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: WeatherLayout.sectionSpacing) {
            header

            let details = args.current.details
            if !details.isEmpty {
                detailGrid(details)
            }

            if let hourly = args.hourly, !hourly.isEmpty {
                WeatherHourlyForecast(hours: hourly, isDarkMode: isDarkMode)
            }

            if let daily = args.daily, !daily.isEmpty {
                WeatherDailyForecast(days: daily, isDarkMode: isDarkMode)
            }

            if let footer = args.footer {
                VStack(alignment: .leading, spacing: WeatherLayout.footerSpacing) {
                    Divider()
                        .background(GenUIStyle.borderColor(isDarkMode))
                    Text(footer)
                        .font(.caption2)
                        .foregroundColor(GenUIStyle.mutedText(isDarkMode))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .genUICard(isDarkMode: isDarkMode)
        .accessibilityElement(children: .contain)
    }

    private var header: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .top, spacing: WeatherLayout.headerIconSpacing) {
                headerText
                Spacer(minLength: 0)
                headerIcon
            }
            VStack(alignment: .leading, spacing: WeatherLayout.headerSpacing) {
                headerIcon
                headerText
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(args.headerSummary)
    }

    private var headerText: some View {
        VStack(alignment: .leading, spacing: WeatherLayout.headerSpacing) {
            Text(args.location)
                .font(.subheadline.weight(.semibold))
                .foregroundColor(GenUIStyle.primaryText(isDarkMode))
                .fixedSize(horizontal: false, vertical: true)
            HStack(alignment: .top, spacing: WeatherLayout.unitSpacing) {
                Text(WeatherFormat.degrees(args.current.temperature))
                    .font(.system(.largeTitle, design: .rounded).weight(.semibold))
                    .monospacedDigit()
                    .foregroundColor(GenUIStyle.primaryText(isDarkMode))
                Text(args.unit.symbol)
                    .font(.title3.weight(.medium))
                    .foregroundColor(GenUIStyle.mutedText(isDarkMode))
            }
            Text(args.current.condition)
                .font(.subheadline)
                .foregroundColor(GenUIStyle.primaryText(isDarkMode))
                .fixedSize(horizontal: false, vertical: true)
            if let rangeText {
                Text(rangeText)
                    .font(.caption.monospacedDigit())
                    .foregroundColor(GenUIStyle.mutedText(isDarkMode))
            }
        }
    }

    private var headerIcon: some View {
        Image(systemName: args.current.conditionIcon.symbolName(isDay: args.current.isDay ?? true))
            .font(.largeTitle)
            .imageScale(.large)
            .symbolRenderingMode(.monochrome)
            .foregroundColor(accent.highlight)
    }

    private func detailGrid(_ details: [WeatherDetail]) -> some View {
        LazyVGrid(
            columns: [GridItem(.adaptive(minimum: detailMinimumWidth), spacing: WeatherLayout.detailSpacing)],
            alignment: .leading,
            spacing: WeatherLayout.detailSpacing
        ) {
            ForEach(details, id: \.label) { detail in
                VStack(alignment: .leading, spacing: WeatherLayout.detailLabelSpacing) {
                    HStack(spacing: WeatherLayout.detailIconSpacing) {
                        Image(systemName: detail.symbol)
                            .accessibilityHidden(true)
                        Text(detail.label.uppercased())
                            .tracking(WeatherLayout.sectionLabelTracking)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .font(.caption2.weight(.semibold))
                    .foregroundColor(GenUIStyle.mutedText(isDarkMode))
                    Text(detail.value)
                        .font(.subheadline.weight(.semibold))
                        .monospacedDigit()
                        .foregroundColor(GenUIStyle.primaryText(isDarkMode))
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, WeatherLayout.detailHorizontalPadding)
                .padding(.vertical, WeatherLayout.detailVerticalPadding)
                .background(
                    RoundedRectangle(cornerRadius: GenUIStyle.smallCornerRadius)
                        .fill(GenUIStyle.subtleBackground(isDarkMode))
                )
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("\(detail.label), \(detail.value)")
            }
        }
    }
}

private struct WeatherSectionLabel: View {
    let text: String
    let isDarkMode: Bool

    var body: some View {
        Text(text.uppercased())
            .font(.caption2.weight(.semibold))
            .tracking(WeatherLayout.sectionLabelTracking)
            .foregroundColor(GenUIStyle.mutedText(isDarkMode))
            .accessibilityHidden(true)
    }
}

private struct WeatherHourlyForecast: View {
    let hours: [WeatherWidget.Hour]
    let isDarkMode: Bool
    @Environment(\.accent) private var accent
    @ScaledMetric(relativeTo: .subheadline) private var minimumWidth = WeatherLayout.hourMinimumWidth
    @ScaledMetric(relativeTo: .title3) private var iconHeight = WeatherLayout.hourIconHeight

    var body: some View {
        VStack(alignment: .leading, spacing: WeatherLayout.sectionLabelSpacing) {
            WeatherSectionLabel(text: "Hourly", isDarkMode: isDarkMode)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: WeatherLayout.hourSpacing) {
                    ForEach(Array(hours.enumerated()), id: \.offset) { _, hour in
                        item(hour)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Hourly forecast")
        }
    }

    private func item(_ hour: WeatherWidget.Hour) -> some View {
        VStack(spacing: WeatherLayout.hourContentSpacing) {
            Text(hour.time)
                .font(.caption)
                .foregroundColor(GenUIStyle.mutedText(isDarkMode))
                .lineLimit(1)
                .fixedSize()
            Image(systemName: hour.conditionIcon.symbolName(isDay: hour.isDay ?? true))
                .font(.title3)
                .foregroundColor(GenUIStyle.primaryText(isDarkMode))
                .frame(height: iconHeight)
            Text(WeatherFormat.degrees(hour.temperature))
                .font(.subheadline.weight(.semibold))
                .monospacedDigit()
                .foregroundColor(GenUIStyle.primaryText(isDarkMode))
            if let chance = hour.precipitationChance {
                Text(WeatherFormat.percent(chance))
                    .font(.caption2.weight(.medium))
                    .monospacedDigit()
                    .foregroundColor(accent.highlight)
            }
        }
        .frame(minWidth: minimumWidth, maxHeight: .infinity, alignment: .top)
        .padding(.horizontal, WeatherLayout.hourHorizontalPadding)
        .padding(.vertical, WeatherLayout.hourVerticalPadding)
        .background(
            RoundedRectangle(cornerRadius: GenUIStyle.smallCornerRadius)
                .fill(GenUIStyle.subtleBackground(isDarkMode))
        )
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(hour.summary)
    }
}

private struct WeatherDailyForecast: View {
    let days: [WeatherWidget.Day]
    let isDarkMode: Bool
    @Environment(\.accent) private var accent
    @ScaledMetric(relativeTo: .subheadline) private var labelWidth = WeatherLayout.dayLabelWidth
    @ScaledMetric(relativeTo: .subheadline) private var iconWidth = WeatherLayout.dayIconWidth
    @ScaledMetric(relativeTo: .caption2) private var precipitationWidth = WeatherLayout.dayPrecipitationWidth
    @ScaledMetric(relativeTo: .subheadline) private var temperatureWidth = WeatherLayout.dayTemperatureWidth

    private var floor: Double { days.map { min($0.low, $0.high) }.min() ?? 0 }
    private var ceiling: Double { days.map { max($0.low, $0.high) }.max() ?? 0 }
    private var showsPrecipitation: Bool { days.contains { $0.precipitationChance != nil } }

    var body: some View {
        VStack(alignment: .leading, spacing: WeatherLayout.sectionLabelSpacing) {
            WeatherSectionLabel(text: "Daily", isDarkMode: isDarkMode)
            VStack(spacing: 0) {
                ForEach(Array(days.enumerated()), id: \.offset) { index, day in
                    if index > 0 {
                        Divider()
                            .background(GenUIStyle.borderColor(isDarkMode).opacity(WeatherLayout.dividerOpacity))
                    }
                    row(day)
                        .padding(.vertical, WeatherLayout.dayRowVerticalPadding)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(day.summary)
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Daily forecast")
        }
    }

    private func row(_ day: WeatherWidget.Day) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: WeatherLayout.dayRowSpacing) {
                dayLabel(day)
                    .frame(width: labelWidth, alignment: .leading)
                icon(day)
                    .frame(width: iconWidth)
                if showsPrecipitation {
                    precipitation(day)
                        .frame(width: precipitationWidth, alignment: .leading)
                }
                temperature(day.low, emphasized: false)
                    .frame(width: temperatureWidth, alignment: .trailing)
                rangeBar(day)
                    .frame(minWidth: WeatherLayout.rangeBarMinimumWidth)
                temperature(day.high, emphasized: true)
                    .frame(width: temperatureWidth, alignment: .leading)
            }
            VStack(alignment: .leading, spacing: WeatherLayout.dayStackedSpacing) {
                HStack(spacing: WeatherLayout.dayRowSpacing) {
                    dayLabel(day)
                    Spacer(minLength: 0)
                    icon(day)
                }
                HStack(spacing: WeatherLayout.dayRowSpacing) {
                    precipitation(day)
                    Spacer(minLength: 0)
                    temperature(day.low, emphasized: false)
                    temperature(day.high, emphasized: true)
                }
            }
        }
    }

    private func dayLabel(_ day: WeatherWidget.Day) -> some View {
        Text(day.day)
            .font(.subheadline.weight(.medium))
            .foregroundColor(GenUIStyle.primaryText(isDarkMode))
            .lineLimit(1)
    }

    private func icon(_ day: WeatherWidget.Day) -> some View {
        Image(systemName: day.conditionIcon.symbolName(isDay: true))
            .font(.body)
            .foregroundColor(GenUIStyle.primaryText(isDarkMode))
    }

    @ViewBuilder
    private func precipitation(_ day: WeatherWidget.Day) -> some View {
        if let chance = day.precipitationChance {
            Text(WeatherFormat.percent(chance))
                .font(.caption2.weight(.medium))
                .monospacedDigit()
                .foregroundColor(accent.highlight)
                .lineLimit(1)
        } else {
            Color.clear.frame(width: .zero, height: .zero)
        }
    }

    private func temperature(_ value: Double, emphasized: Bool) -> some View {
        Text(WeatherFormat.degrees(value))
            .font(.subheadline.weight(emphasized ? .medium : .regular))
            .monospacedDigit()
            .foregroundColor(emphasized ? GenUIStyle.primaryText(isDarkMode) : GenUIStyle.mutedText(isDarkMode))
            .lineLimit(1)
    }

    private func rangeBar(_ day: WeatherWidget.Day) -> some View {
        let fill = WeatherFormat.rangeFill(low: day.low, high: day.high, floor: floor, ceiling: ceiling)
        return GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(GenUIStyle.primaryText(isDarkMode).opacity(WeatherLayout.rangeTrackOpacity))
                Capsule()
                    .fill(accent.highlight)
                    .frame(width: proxy.size.width * fill.width)
                    .offset(x: proxy.size.width * fill.start)
            }
        }
        .frame(height: WeatherLayout.rangeBarHeight)
    }
}
