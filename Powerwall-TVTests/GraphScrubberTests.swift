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

    @Test func graphPointReadingMatchesTheHomePowerwallLine() {
        #expect(graphPointReading(kilowatts: 1.234, chargePercent: 80.04, showLessPrecision: false) == "1.234 kW · 80.0%")
        #expect(graphPointReading(kilowatts: -1.234, chargePercent: 80, showLessPrecision: false) == "-1.234 kW · 80.0%")
        #expect(graphPointReading(kilowatts: -1.234, chargePercent: 80, showLessPrecision: true) == "1.2 kW · 80.0%")
        #expect(graphPointReading(kilowatts: 1.2, chargePercent: nil, showLessPrecision: false) == "1.200 kW")
    }
}
