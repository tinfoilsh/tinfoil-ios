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

        #expect(WeatherFormat.whole(args.current.temperature) == "64")
        #expect(args.current.conditionIcon == .partlyCloudy)
        #expect(args.current.conditionIcon.symbolName(isDay: false) != args.current.conditionIcon.symbolName(isDay: true))
        #expect(args.current.details.map(\.value) == ["62°", "72%", "12 mph", "10%"])
        #expect(args.hourly?.count == 2)
        #expect(args.hourly?[0].summary.contains("3 PM") == true)
        #expect(args.hourly?[0].summary.contains("65") == true)
        #expect(args.hourly?[0].summary.contains("20%") == true)
        #expect(args.hourly?[1].summary.contains("%") == false)
        #expect(args.daily?.count == 2)
        #expect(args.daily?[0].summary.contains("Mon") == true)
        #expect(args.daily?[0].summary.contains("68") == true)
        #expect(args.daily?[0].summary.contains("55") == true)
        #expect(args.daily?[0].summary.contains("60%") == true)
        #expect(args.daily?[1].summary.contains("%") == false)
        #expect(args.footer?.contains("weather.gov") == true)
        #expect(args.footer?.contains("Updated 2:15 PM") == true)
    }

    @Test("Leaves out what the search did not find, and draws an unknown condition as cloudy")
    func leavesOutMissingValues() throws {
        let args = try arguments("""
        {"location":"Oslo","unit":"celsius","current":{"temperature":-3.6,"condition":"Hail","icon":"hail"},"source":" "}
        """)

        #expect(WeatherFormat.whole(args.current.temperature) == "-4")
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
