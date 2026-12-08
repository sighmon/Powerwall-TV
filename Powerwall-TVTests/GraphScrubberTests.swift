import Foundation
import Testing
@testable import Powerwall_TV

struct GraphScrubberTests {
    @Test func nearestSampleWins() {
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        let points = [0, 300, 900].map { offset in
            HistoricalDataPoint(
                date: start.addingTimeInterval(TimeInterval(offset)),
                value: Double(offset),
                from: nil,
                to: nil,
                source: nil
            )
        }
        #expect(GraphScrubber.nearest(in: points, to: start.addingTimeInterval(100))?.value == 0)
        #expect(GraphScrubber.nearest(in: points, to: start.addingTimeInterval(700))?.value == 900)
        #expect(GraphScrubber.nearest(in: [], to: start) == nil)
    }

    @Test func figuresAnimateOnlyAfterTheAppHasBeenAway() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        #expect(!GraphFigureAnimation.shouldAnimate(lastBackground: nil, now: now))
        #expect(!GraphFigureAnimation.shouldAnimate(lastBackground: now.addingTimeInterval(-30), now: now))
        #expect(GraphFigureAnimation.shouldAnimate(lastBackground: now.addingTimeInterval(-60), now: now))
        #expect(GraphFigureAnimation.shouldAnimate(lastBackground: now.addingTimeInterval(-3600), now: now))
    }

    @Test func todayGraphIncludesTheHoursStillToCome() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let start = calendar.date(from: DateComponents(year: 2026, month: 11, day: 30))!
        let now = start.addingTimeInterval(15 * 3600)
        let domain = GraphDayRange.fullDay(containing: now, now: now, calendar: calendar)
        #expect(domain?.lowerBound == start)
        #expect(domain?.upperBound == start.addingTimeInterval(24 * 3600))
        let yesterday = start.addingTimeInterval(-3600)
        #expect(GraphDayRange.fullDay(containing: yesterday, now: now, calendar: calendar) == nil)
    }

    @Test func aFlickChangesTheDayAndADragShowsTheTooltip() {
        let flick = CGSize(width: -80, height: 8)
        let flickEnd = CGSize(width: -280, height: 12)
        #expect(GraphDaySwipe.changesDay(translation: flick, predictedEnd: flickEnd))
        #expect(!GraphDaySwipe.showsTooltip(predictedEnd: flickEnd))

        let drag = CGSize(width: -90, height: 10)
        let dragEnd = CGSize(width: -100, height: 12)
        #expect(!GraphDaySwipe.changesDay(translation: drag, predictedEnd: dragEnd))
        #expect(GraphDaySwipe.showsTooltip(predictedEnd: dragEnd))

        let tap = CGSize(width: 4, height: 2)
        #expect(!GraphDaySwipe.changesDay(translation: tap, predictedEnd: tap))
        #expect(GraphDaySwipe.showsTooltip(predictedEnd: tap))

        let verticalFlick = CGSize(width: 8, height: -80)
        let verticalEnd = CGSize(width: 12, height: -280)
        #expect(GraphDaySwipe.changesGraph(translation: verticalFlick, predictedEnd: verticalEnd))
        #expect(!GraphDaySwipe.changesDay(translation: verticalFlick, predictedEnd: verticalEnd))
        #expect(!GraphDaySwipe.showsTooltip(predictedEnd: verticalEnd))

        let verticalDrag = CGSize(width: 6, height: -90)
        let verticalDragEnd = CGSize(width: 8, height: -100)
        #expect(!GraphDaySwipe.changesGraph(translation: verticalDrag, predictedEnd: verticalDragEnd))
        #expect(GraphDaySwipe.showsTooltip(predictedEnd: verticalDragEnd))
    }

    @Test func todayBeaconSitsOnTheLatestSample() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let start = calendar.date(from: DateComponents(year: 2026, month: 11, day: 30))!
        let now = start.addingTimeInterval(15 * 3600)
        let points = [0, 6, 14].map { hour in
            HistoricalDataPoint(
                date: start.addingTimeInterval(TimeInterval(hour) * 3600),
                value: Double(hour),
                from: nil,
                to: nil,
                source: nil
            )
        }
        #expect(GraphEndpoint.latest(in: points, on: now, now: now, calendar: calendar)?.value == 14)
        #expect(GraphEndpoint.latest(in: points, on: start.addingTimeInterval(-3600), now: now, calendar: calendar) == nil)
    }

    @Test func graphPointReadingMatchesTheHomePowerwallLine() {
        #expect(graphPointReading(kilowatts: 1.234, chargePercent: 80.04, showLessPrecision: false) == "1.234 kW · 80.0%")
        #expect(graphPointReading(kilowatts: -1.234, chargePercent: 80, showLessPrecision: false) == "-1.234 kW · 80.0%")
        #expect(graphPointReading(kilowatts: -1.234, chargePercent: 80, showLessPrecision: true) == "1.2 kW · 80.0%")
        #expect(graphPointReading(kilowatts: 1.2, chargePercent: nil, showLessPrecision: false) == "1.200 kW")
    }
}
