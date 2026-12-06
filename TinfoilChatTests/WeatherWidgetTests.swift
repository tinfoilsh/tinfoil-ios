import Foundation
import Testing
@testable import TinfoilChat

@Suite("Weather Widget Tests")
@MainActor
struct WeatherWidgetTests {
    private static let tolerance = 1e-9

    private func arguments(_ json: String) throws -> WeatherWidget.Args {
        let data = Data(json.utf8)
        let widget = try #require(GenUIRegistry.widget(named: "render_weather"))
        #expect(widget.canRender(rawArgs: data))
        return try JSONDecoder().decode(WeatherWidget.Args.self, from: data)
    }

    @Test("Shows a call's conditions and forecast in whole degrees")
    func showsConditionsAndForecast() throws {
        let args = try arguments("""
        {"location":"San Francisco, CA","unit":"fahrenheit",
         "current":{"temperature":63.6,"condition":"Partly cloudy","icon":"partly_cloudy","isDay":false,
                    "feelsLike":61.5,"humidity":72,"windSpeed":12,"windUnit":"mph","precipitationChance":10},
         "high":68,"low":55,
         "hourly":[{"time":"3 PM","temperature":65,"icon":"cloudy","precipitationChance":20},
                   {"time":"4 PM","temperature":62,"icon":"clear","isDay":false}],
         "daily":[{"day":"Mon","high":68,"low":55,"icon":"rain","precipitationChance":60},
                  {"day":"Tue","high":71,"low":57,"icon":"sleet"}],
         "asOf":"Updated 2:15 PM","source":"weather.gov","theme":"dark"}
        """)

        #expect(args.headerSummary == "San Francisco, CA, 64 degrees Fahrenheit, Partly cloudy, high 68, low 55")
        #expect(args.current.conditionIcon.symbolName(isDay: args.current.isDay ?? true) == "cloud.moon")
        #expect(args.current.details == [
            WeatherDetail(label: "Feels like", value: "62°", symbol: WeatherDetailSymbol.feelsLike),
            WeatherDetail(label: "Humidity", value: "72%", symbol: WeatherDetailSymbol.humidity),
            WeatherDetail(label: "Wind", value: "12 mph", symbol: WeatherDetailSymbol.wind),
            WeatherDetail(label: "Precipitation", value: "10%", symbol: WeatherDetailSymbol.precipitation),
        ])
        #expect(args.hourly?.map(\.summary) == [
            "3 PM, 65 degrees, Cloudy, 20% chance of precipitation",
            "4 PM, 62 degrees, Clear",
        ])
        #expect(args.daily?.map(\.summary) == [
            "Mon, Rain, low 55, high 68, 60% chance of precipitation",
            "Tue, Sleet, low 57, high 71",
        ])
        #expect(args.footer == "Source: weather.gov · Updated 2:15 PM")
    }

    @Test("Leaves out what the search did not find, and draws an unknown condition as cloudy")
    func leavesOutMissingValues() throws {
        let args = try arguments("""
        {"location":"Oslo","unit":"celsius","current":{"temperature":-3.6,"condition":"Hail","icon":"hail"},"source":" "}
        """)

        #expect(args.headerSummary == "Oslo, -4 degrees Celsius, Hail")
        #expect(args.current.conditionIcon == .cloudy)
        #expect(args.current.details.isEmpty)
        #expect(args.footer == nil)
    }

    @Test("Places each day's range on a track spanning the week")
    func placesRangesOnTheWeeksTrack() {
        let warm = WeatherFormat.rangeFill(low: 55, high: 68, floor: 38, ceiling: 71)
        #expect(abs(warm.start - 17.0 / 33.0) < Self.tolerance)
        #expect(abs(warm.width - 13.0 / 33.0) < Self.tolerance)

        let flatAtTheTop = WeatherFormat.rangeFill(low: 71, high: 71, floor: 38, ceiling: 71)
        #expect(flatAtTheTop.width == Constants.UI.WeatherCard.minimumRangeFill)
        #expect(abs(flatAtTheTop.start + flatAtTheTop.width - 1) < Self.tolerance)
    }
}
