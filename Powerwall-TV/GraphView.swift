//
//  GraphView.swift
//  Powerwall-TV
//
//  Created by Simon Loffler on 26/3/2025.
//


import SwiftUI
import Charts

var valuetoKw: Double = 84

struct GraphView: View {
    @ObservedObject var viewModel: PowerwallViewModel
    @FocusState private var isGraphFocused: Bool
    @State private var selectedGraph: GraphType
    @State private var animateFigures = false
    @State private var selection: GraphSelection?
    @Environment(\.dismiss) private var dismiss

    init(viewModel: PowerwallViewModel, initialGraph: GraphType = .battery) {
        self.viewModel = viewModel
        _selectedGraph = State(initialValue: initialGraph)
    }

#if os(macOS)
    private let maxChartHeight = (NSScreen.main?.visibleFrame.height ?? 600) / 2
#else
    private let maxChartHeight: CGFloat = 600
#endif

    enum GraphType: Int, CaseIterable {
        case battery
        case solar
        case home
        case grid

        var title: String {
            switch self {
            case .battery:
                return "Powerwall"
            case .solar:
                return "Solar"
            case .home:
                return "Home"
            case .grid:
                return "Grid"
            }
        }

        var subtitle: String {
            switch self {
            case .battery:
                return "ENERGY FLOW"
            case .solar:
                return "SOLAR POWER"
            case .home:
                return "HOME POWER"
            case .grid:
                return "GRID POWER"
            }
        }

        var color: Color {
            switch self {
            case .battery:
                return .blue
            case .solar:
                return .yellow
            case .home:
                return .orange
            case .grid:
                return .gray
            }
        }
    }

    private var powerHistory: [HistoricalDataPoint] {
        switch selectedGraph {
        case .battery:
            return viewModel.batteryPowerHistory
        case .solar:
            return viewModel.solarPowerHistory
        case .home:
            return viewModel.homePowerHistory
        case .grid:
            return viewModel.gridPowerHistory
        }
    }

    private var selectedEnergyTotalKWh: Double {
        powerHistory.reduce(0) { $0 + $1.value } / 1000
    }

    private var latestBatteryPercentage: Double? {
        viewModel.batteryPercentageHistory.max(by: { $0.date < $1.date })?.value ?? viewModel.batteryPercentage?.percentage
    }

    private var selectedEnergyTotalLabel: String {
        formatEnergyTotal(selectedEnergyTotalKWh)
    }

    private var latestBatteryPercentageLabel: String {
        guard let latestBatteryPercentage else { return "--" }
        return formatPercentage(latestBatteryPercentage)
    }

    private func colorForPoint(_ point: HistoricalDataPoint, graph: GraphType) -> Color {
        switch graph {
        case .battery:
            if point.value >= 0 {
                if point.to == PowerTo.grid {
                    return .gray
                }
                return .blue
            } else if point.from == PowerFrom.solar {
                return .yellow
            } else {
                return .gray
            }
        case .solar:
            return graph.color
        case .home:
            switch point.source {
            case .battery:
                return .green
            case .solar:
                return .yellow
            case .grid:
                return .gray
            case .none:
                return .gray
            }
        case .grid:
            if point.value >= 0 {
                return .gray
            }
            switch point.source {
            case .solar:
                return .yellow
            case .battery:
                return .green
            case .grid, .none:
                return .gray
            }
        }
    }

    private func cycleGraph(_ delta: Int) {
        let graphs = GraphType.allCases
        guard let index = graphs.firstIndex(of: selectedGraph) else { return }
        let next = (index + delta + graphs.count) % graphs.count
        selectedGraph = graphs[next]
    }

    private func handleSwipe(translation: CGSize, predictedEnd: CGSize) {
        if GraphDaySwipe.changesDay(translation: translation, predictedEnd: predictedEnd) {
            if translation.width < 0 {
                viewModel.goToNextDay()
            } else {
                viewModel.goToPreviousDay()
            }
            return
        }
        if GraphDaySwipe.changesGraph(translation: translation, predictedEnd: predictedEnd) {
            cycleGraph(translation.height < 0 ? -1 : 1)
        }
    }

    private func projectedPoint(proxy: ChartProxy, plotOrigin: CGPoint, date: Date, value: Double) -> CGPoint? {
        guard let point = proxy.position(for: (x: date, y: value)) else {
            return nil
        }
        return CGPoint(x: point.x + plotOrigin.x, y: point.y + plotOrigin.y)
    }

    private func chartHeights(containerSize: CGSize, safeAreaInsets: EdgeInsets) -> (primary: CGFloat, secondary: CGFloat) {
#if os(iOS)
        let safeHeight = max(0, containerSize.height - safeAreaInsets.top - safeAreaInsets.bottom)
        let reservedForHeaderAndControls: CGFloat = 230
        let chartBudget = max(180, safeHeight - reservedForHeaderAndControls)

        var primary = chartBudget * 0.72
        var secondary = chartBudget * 0.28

        primary = max(120, primary)
        secondary = max(70, secondary)

        let combined = primary + secondary
        if combined > chartBudget {
            let scale = chartBudget / combined
            primary *= scale
            secondary *= scale
        }

        return (primary, secondary)
#else
        return (maxChartHeight, maxChartHeight / 3)
#endif
    }

    private func graphBody(
        primaryChartHeight: CGFloat,
        secondaryChartHeight: CGFloat,
        iOSTopPadding: CGFloat = 0
    ) -> some View {
        VStack(spacing: 20) {
            if viewModel.isDemoMode {
                Text("Demo · Sample energy data").font(.caption).foregroundStyle(.secondary)
            }
            // Battery Power Flow Chart
            Text(selectedGraph.title)
                .font(.title)
                .accessibilityIdentifier("selectedGraphTitle")
            HStack(spacing: 4) {
                Text("\(viewModel.currentDateLabel) · \(selectedGraph.subtitle) ·")
                Text(selectedEnergyTotalLabel)
                    .contentTransition(.numericText())
                    .animation(animateFigures ? .snappy(duration: 0.65) : nil, value: selectedEnergyTotalLabel)
                Text("kWh")
            }
            .opacity(0.6)
            .fontWeight(.bold)
            .font(.footnote)
            Chart {
                // Define data points with invisible PointMarks to set the chart's scale
                ForEach(powerHistory, id: \.date) { point in
                    PointMark(
                        x: .value("Time", point.date),
                        y: .value("Power (kW)", point.value / valuetoKw)
                    )
                    .opacity(0) // Hide the points
                }
            }
            .frame(height: primaryChartHeight)
            .chartOverlay { proxy in
                GeometryReader { geometry in
                    let plotFrame = geometry[proxy.plotAreaFrame]
                    let plotOrigin = plotFrame.origin

                    ZStack {
                        if powerHistory.count >= 2,
                           let firstDate = powerHistory.first?.date,
                           let baselinePoint = proxy.position(for: (x: firstDate, y: 0)) {
                            let baselineY = baselinePoint.y + plotOrigin.y

                            ForEach(0..<powerHistory.count - 1, id: \.self) { index in
                                let start = powerHistory[index]
                                let end = powerHistory[index + 1]

                                if (start.value >= 0 && end.value < 0) || (start.value < 0 && end.value >= 0) {
                                    let zeroCrossing = interpolateZeroCrossing(start: start, end: end)

                                    // First segment: start to zeroCrossing
                                    if let startPoint = projectedPoint(proxy: proxy, plotOrigin: plotOrigin, date: start.date, value: start.value / valuetoKw),
                                       let zeroPoint = projectedPoint(proxy: proxy, plotOrigin: plotOrigin, date: zeroCrossing.date, value: zeroCrossing.value / 100) {
                                        let color = colorForPoint(start, graph: selectedGraph)
                                        let isPositive = start.value >= 0
                                        let areaPath = Path { p in
                                            p.move(to: startPoint)
                                            p.addLine(to: zeroPoint)
                                            p.addLine(to: CGPoint(x: zeroPoint.x, y: baselineY))
                                            p.addLine(to: CGPoint(x: startPoint.x, y: baselineY))
                                            p.closeSubpath()
                                        }
                                        let gradient = LinearGradient(
                                            gradient: Gradient(stops: [
                                                .init(color: color.opacity(0.3), location: 0),
                                                .init(color: color.opacity(0.1), location: 1)
                                            ]),
                                            startPoint: isPositive ? .top : .bottom,
                                            endPoint: isPositive ? .bottom : .top
                                        )
                                        areaPath
                                            .fill(gradient)

                                        let linePath = Path { p in
                                            p.move(to: startPoint)
                                            p.addLine(to: zeroPoint)
                                        }
                                        linePath
                                            .stroke(color, lineWidth: 2)
                                    }

                                    // Second segment: zeroCrossing to end
                                    if let zeroPoint = projectedPoint(proxy: proxy, plotOrigin: plotOrigin, date: zeroCrossing.date, value: zeroCrossing.value / 100),
                                       let endPoint = projectedPoint(proxy: proxy, plotOrigin: plotOrigin, date: end.date, value: end.value / valuetoKw) {
                                        let color = colorForPoint(end, graph: selectedGraph)
                                        let isPositive = end.value >= 0
                                        let areaPath = Path { p in
                                            p.move(to: zeroPoint)
                                            p.addLine(to: endPoint)
                                            p.addLine(to: CGPoint(x: endPoint.x, y: baselineY))
                                            p.addLine(to: CGPoint(x: zeroPoint.x, y: baselineY))
                                            p.closeSubpath()
                                        }
                                        let gradient = LinearGradient(
                                            gradient: Gradient(stops: [
                                                .init(color: color.opacity(0.3), location: 0),
                                                .init(color: color.opacity(0.1), location: 1)
                                            ]),
                                            startPoint: isPositive ? .top : .bottom,
                                            endPoint: isPositive ? .bottom : .top
                                        )
                                        areaPath
                                            .fill(gradient)

                                        let linePath = Path { p in
                                            p.move(to: zeroPoint)
                                            p.addLine(to: endPoint)
                                        }
                                        linePath
                                            .stroke(color, lineWidth: 2)
                                    }
                                } else {
                                    // No zero crossing, draw the full segment
                                    if let startPoint = projectedPoint(proxy: proxy, plotOrigin: plotOrigin, date: start.date, value: start.value / valuetoKw),
                                       let endPoint = projectedPoint(proxy: proxy, plotOrigin: plotOrigin, date: end.date, value: end.value / valuetoKw) {
                                        let color = colorForPoint(start, graph: selectedGraph)
                                        let isPositive = start.value >= 0
                                        let areaPath = Path { p in
                                            p.move(to: startPoint)
                                            p.addLine(to: endPoint)
                                            p.addLine(to: CGPoint(x: endPoint.x, y: baselineY))
                                            p.addLine(to: CGPoint(x: startPoint.x, y: baselineY))
                                            p.closeSubpath()
                                        }
                                        let gradient = LinearGradient(
                                            gradient: Gradient(stops: [
                                                .init(color: color.opacity(0.3), location: 0),
                                                .init(color: color.opacity(0.1), location: 1)
                                            ]),
                                            startPoint: isPositive ? .top : .bottom,
                                            endPoint: isPositive ? .bottom : .top
                                        )
                                        areaPath
                                            .fill(gradient)
                                        
                                        let linePath = Path { p in
                                            p.move(to: startPoint)
                                            p.addLine(to: endPoint)
                                        }
                                        linePath
                                            .stroke(color, lineWidth: 2)
                                    }
                                }
                            }
                        }
                        if let selection {
                            graphSelectionMarks(
                                selection: selection,
                                proxy: proxy,
                                plotOrigin: plotOrigin
                            )
                        }
                        if let endpoint = GraphEndpoint.latest(in: powerHistory, on: viewModel.currentEndDate),
                           selection?.date != endpoint.date,
                           let point = projectedPoint(
                            proxy: proxy,
                            plotOrigin: plotOrigin,
                            date: endpoint.date,
                            value: endpoint.value / valuetoKw
                           ) {
                            GraphBeacon(color: colorForPoint(endpoint, graph: selectedGraph))
                                .position(point)
                        }
                    }
                    .contentShape(Rectangle())
                    #if !os(tvOS)
                    .gesture(graphScrub(proxy: proxy, plotOrigin: plotOrigin, origin: .power))
                    #endif
                    #if os(macOS)
                    .onContinuousHover { phase in
                        hoverGraph(phase, proxy: proxy, plotOrigin: plotOrigin, origin: .power)
                    }
                    #endif
                    .overlay {
                        graphCalloutAnchor(
                            proxy: proxy,
                            plotOrigin: plotOrigin,
                            origin: .power,
                            value: (selection?.power.value ?? 0) / valuetoKw
                        )
                    }
                }
            }
            .modifier(TodayChartDomain(date: viewModel.currentEndDate))
            .chartXAxis {
                AxisMarks(values: .stride(by: .hour, count: 3)) { value in
                    AxisGridLine()
                    AxisTick()
                    if let date = value.as(Date.self) {
                        AxisValueLabel {
                            Text(date, format: .dateTime.hour())
                        }
                    }
                }
            }
            .chartYAxis {
                AxisMarks(position: .leading)
            }

            // Battery Percentage Chart
            HStack(spacing: 4) {
                Text("CHARGE LEVEL ·")
                Text(latestBatteryPercentageLabel)
                    .contentTransition(.numericText())
                    .animation(animateFigures ? .snappy(duration: 0.65) : nil, value: latestBatteryPercentageLabel)
                Text("%")
            }
            .opacity(0.6)
            .fontWeight(.bold)
            .font(.footnote)
            if (viewModel.data == nil), let errorMessage = viewModel.errorMessage {
                Text("Error: \(errorMessage)")
                    .opacity(0.6)
                    .fontWeight(.bold)
                    .font(.footnote)
            }
            Chart {
                ForEach(viewModel.batteryPercentageHistory, id: \.date) { point in
                    LineMark(
                        x: .value("Time", point.date),
                        y: .value("Percentage (%)", point.value)
                    )
                    AreaMark(
                        x: .value("Time", point.date),
                        y: .value("Percentage (%)", point.value)
                    )
                    .foregroundStyle(
                        LinearGradient(
                            gradient: Gradient(stops: [
                                .init(color: .green.opacity(0.3), location: 0.0),
                                .init(color: .green.opacity(0.1), location: 1.0)
                            ]),
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                }
                if let selection {
                    RuleMark(x: .value("Time", selection.date))
                        .foregroundStyle(.green.opacity(0.45))
                }
            }
            .frame(height: secondaryChartHeight)
            .chartOverlay { proxy in
                GeometryReader { geometry in
                    let plotOrigin = geometry[proxy.plotAreaFrame].origin
                    ZStack {
                        if let endpoint = GraphEndpoint.latest(in: viewModel.batteryPercentageHistory, on: viewModel.currentEndDate),
                           selection?.date != endpoint.date,
                           let point = projectedPoint(proxy: proxy, plotOrigin: plotOrigin, date: endpoint.date, value: endpoint.value) {
                            GraphBeacon(color: .green)
                                .position(point)
                        }
                        if let selection, let charge = selection.charge,
                           let point = projectedPoint(proxy: proxy, plotOrigin: plotOrigin, date: selection.date, value: charge.value) {
                            GraphBeacon(color: .green)
                                .position(point)
                        }
                        Color.clear
                            .contentShape(Rectangle())
                    }
                        #if !os(tvOS)
                        .gesture(graphScrub(proxy: proxy, plotOrigin: plotOrigin, origin: .charge))
                        #endif
                        #if os(macOS)
                        .onContinuousHover { phase in
                            hoverGraph(phase, proxy: proxy, plotOrigin: plotOrigin, origin: .charge)
                        }
                        #endif
                        .overlay {
                            graphCalloutAnchor(
                                proxy: proxy,
                                plotOrigin: plotOrigin,
                                origin: .charge,
                                value: selection?.charge?.value ?? 0
                            )
                        }
                }
            }
            .foregroundColor(.green)
            .modifier(TodayChartDomain(date: viewModel.currentEndDate))
            .chartXAxis {
                AxisMarks(values: .stride(by: .hour, count: 3)) { _ in
                    AxisGridLine()
                    AxisTick()
                    AxisValueLabel(format: .dateTime.hour())
                }
            }
            .chartYAxis {
                AxisMarks(position: .leading, values: [0, 50, 100])
            }
        }
#if os(iOS)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .padding(.horizontal, 16)
        .padding(.bottom, 0)
        .padding(.top, iOSTopPadding)
#else
        .padding()
#endif
        .onAppear {
            animateFigures = GraphFigureAnimation.shouldAnimate(lastBackground: viewModel.lastEnteredBackground)
            if viewModel.isDemoMode || viewModel.loginMode == .fleetAPI {
                viewModel.fetchFleetAPIHistory()
            }
            isGraphFocused = true
        }
        .onChange(of: selectedGraph) { _ in
            selection = nil
        }
        .onChange(of: viewModel.currentDateLabel) { _ in
            selection = nil
            animateFigures = false
        }
        .focusable() // Still needed to make it focusable
        .focused($isGraphFocused) // Bind focus state
#if os(iOS)
        .simultaneousGesture(
            DragGesture(minimumDistance: 20)
                .onEnded { value in
                    handleSwipe(translation: value.translation, predictedEnd: value.predictedEndTranslation)
                }
        )
#endif
#if !os(iOS)
        .onMoveCommand { direction in
            if direction == .left {
                viewModel.goToPreviousDay()
            }
            if direction == .right {
                viewModel.goToNextDay()
            }
            if direction == .up {
                cycleGraph(-1)
            }
            if direction == .down {
                cycleGraph(1)
            }
        }
#endif
#if os(macOS)
        .frame(minWidth: 1000)
        .onKeyPress(.escape, phases: .down) { _ in
            dismiss()
            return .handled
        }
        .onKeyPress(.upArrow, phases: .down) { _ in
            cycleGraph(-1)
            return .handled
        }
        .onKeyPress(.downArrow, phases: .down) { _ in
            cycleGraph(1)
            return .handled
        }
#endif
    }

    #if os(iOS)
    private func graphScrub(proxy: ChartProxy, plotOrigin: CGPoint, origin: GraphSelectionOrigin) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in
                guard GraphDaySwipe.showsTooltip(predictedEnd: value.predictedEndTranslation) else { return }
                selectGraph(at: value.location, proxy: proxy, plotOrigin: plotOrigin, origin: origin)
            }
            .onEnded { value in
                if GraphDaySwipe.changesDay(translation: value.translation, predictedEnd: value.predictedEndTranslation)
                    || GraphDaySwipe.changesGraph(translation: value.translation, predictedEnd: value.predictedEndTranslation) {
                    selection = nil
                    return
                }
                selectGraph(at: value.location, proxy: proxy, plotOrigin: plotOrigin, origin: origin)
            }
    }
    #elseif !os(tvOS)
    private func graphScrub(proxy: ChartProxy, plotOrigin: CGPoint, origin: GraphSelectionOrigin) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in
                selectGraph(at: value.location, proxy: proxy, plotOrigin: plotOrigin, origin: origin)
            }
    }
    #endif

    #if os(macOS)
    private func hoverGraph(_ phase: HoverPhase, proxy: ChartProxy, plotOrigin: CGPoint, origin: GraphSelectionOrigin) {
        switch phase {
        case .active(let location):
            selectGraph(at: location, proxy: proxy, plotOrigin: plotOrigin, origin: origin)
        case .ended:
            if selection?.origin == origin {
                selection = nil
            }
        }
    }
    #endif

    private func selectGraph(at location: CGPoint, proxy: ChartProxy, plotOrigin: CGPoint, origin: GraphSelectionOrigin) {
        let x = location.x - plotOrigin.x
        guard let date = proxy.value(atX: x, as: Date.self) else { return }
        let series = origin == .power ? powerHistory : viewModel.batteryPercentageHistory
        guard let touched = GraphScrubber.nearest(in: series, to: date) else { return }
        let power = origin == .power ? touched : GraphScrubber.nearest(in: powerHistory, to: touched.date)
        guard let power else { return }
        let charge = origin == .charge ? touched : GraphScrubber.nearest(in: viewModel.batteryPercentageHistory, to: touched.date)
        selection = GraphSelection(date: touched.date, power: power, charge: charge, origin: origin)
    }

    @ViewBuilder
    private func graphSelectionMarks(selection: GraphSelection, proxy: ChartProxy, plotOrigin: CGPoint) -> some View {
        if let point = projectedPoint(
            proxy: proxy,
            plotOrigin: plotOrigin,
            date: selection.date,
            value: selection.power.value / valuetoKw
        ) {
            Path { path in
                path.move(to: CGPoint(x: point.x, y: plotOrigin.y))
                path.addLine(to: CGPoint(x: point.x, y: point.y))
            }
            .stroke(colorForPoint(selection.power, graph: selectedGraph).opacity(0.7), lineWidth: 1)
            GraphBeacon(color: colorForPoint(selection.power, graph: selectedGraph))
                .position(point)
        }
    }

    @ViewBuilder
    private func graphCalloutAnchor(proxy: ChartProxy, plotOrigin: CGPoint, origin: GraphSelectionOrigin, value: Double) -> some View {
        if let selection, selection.origin == origin,
           let point = projectedPoint(proxy: proxy, plotOrigin: plotOrigin, date: selection.date, value: value) {
            // Spacers put the anchor in the layout at the sample. `.position` draws it there
            // but the popover still attaches to the unplaced frame.
            VStack(spacing: 0) {
                Color.clear.frame(height: max(point.y, 0))
                HStack(spacing: 0) {
                    Color.clear.frame(width: max(point.x, 0))
                    Color.clear
                        .frame(width: 1, height: 1)
                        #if !os(tvOS)
                        .popover(
                            isPresented: calloutPresented(for: origin),
                            attachmentAnchor: .point(.center),
                            arrowEdge: .bottom
                        ) {
                            GraphPointCallout(
                                selection: selection,
                                showLessPrecision: viewModel.showLessPrecision
                            )
                            .presentationCompactAdaptation(.popover)
                        }
                        #endif
                    Spacer(minLength: 0)
                }
                Spacer(minLength: 0)
            }
            .allowsHitTesting(false)
        }
    }

    #if !os(tvOS)
    private func calloutPresented(for origin: GraphSelectionOrigin) -> Binding<Bool> {
        Binding(
            get: { selection?.origin == origin },
            set: { isPresented in
                if !isPresented, selection?.origin == origin {
                    selection = nil
                }
            }
        )
    }
    #endif

    var body: some View {
        Group {
#if os(iOS)
        GeometryReader { geometry in
            let dynamicHeights = chartHeights(containerSize: geometry.size, safeAreaInsets: geometry.safeAreaInsets)
            graphBody(
                primaryChartHeight: dynamicHeights.primary,
                secondaryChartHeight: dynamicHeights.secondary,
                iOSTopPadding: max(64, geometry.safeAreaInsets.top + 12)
            )
        }
#else
        graphBody(
            primaryChartHeight: maxChartHeight,
            secondaryChartHeight: maxChartHeight / 3
        )
#endif
        }
#if os(iOS) || os(macOS)
        .overlay(alignment: .topTrailing) {
            Button { dismiss() } label: {
                OverlayCloseButtonLabel()
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Close")
            .accessibilityIdentifier("graphCloseButton")
#if os(macOS)
            .focusable(false)
#endif
            .padding(.top, 12)
            .padding(.trailing, 16)
        }
#endif
#if os(macOS)
        .defaultFocus($isGraphFocused, true, priority: .userInitiated)
#endif
        .preferredColorScheme(.dark)
    }
}

private struct GraphBeacon: View {
    var color: Color
    @State private var pulse = false

    var body: some View {
        ZStack {
            Circle()
                .stroke(color.opacity(0.85), lineWidth: 2)
                .frame(width: pulse ? 26 : 8, height: pulse ? 26 : 8)
                .opacity(pulse ? 0 : 0.9)
            Circle()
                .fill(color)
                .frame(width: 8, height: 8)
        }
        .allowsHitTesting(false)
        .onAppear {
            withAnimation(.easeOut(duration: 1.4).repeatForever(autoreverses: false)) {
                pulse = true
            }
        }
    }
}

enum GraphEndpoint {
    /// The latest sample when the chart is Today. Past days have no live end.
    static func latest(in points: [HistoricalDataPoint], on date: Date, now: Date = Date(), calendar: Calendar = .current) -> HistoricalDataPoint? {
        guard GraphDayRange.fullDay(containing: date, now: now, calendar: calendar) != nil else { return nil }
        return points.max { $0.date < $1.date }
    }
}

enum GraphDaySwipe {
    /// A horizontal flick moves the day. `predictedEndTranslation` is SwiftUI's own flick estimate.
    static func changesDay(translation: CGSize, predictedEnd: CGSize) -> Bool {
        isFlick(travel: translation.width, cross: translation.height, predicted: predictedEnd.width, predictedCross: predictedEnd.height)
    }

    /// A vertical flick changes graph. A slow drag stays on the chart.
    static func changesGraph(translation: CGSize, predictedEnd: CGSize) -> Bool {
        isFlick(travel: translation.height, cross: translation.width, predicted: predictedEnd.height, predictedCross: predictedEnd.width)
    }

    static func showsTooltip(predictedEnd: CGSize) -> Bool {
        let horizontal = abs(predictedEnd.width) > 220 && abs(predictedEnd.width) > abs(predictedEnd.height)
        let vertical = abs(predictedEnd.height) > 220 && abs(predictedEnd.height) > abs(predictedEnd.width)
        return !horizontal && !vertical
    }

    private static func isFlick(travel: CGFloat, cross: CGFloat, predicted: CGFloat, predictedCross: CGFloat) -> Bool {
        let distance = abs(travel)
        guard distance >= 36, distance > abs(cross) else { return false }
        return abs(predicted) > distance + 60 && abs(predicted) > abs(predictedCross)
    }
}

enum GraphDayRange {
    /// Today is drawn from midnight to the next midnight, including hours that have not happened yet.
    static func fullDay(containing date: Date, now: Date = Date(), calendar: Calendar = .current) -> ClosedRange<Date>? {
        guard calendar.isDate(date, inSameDayAs: now) else { return nil }
        let start = calendar.startOfDay(for: date)
        guard let end = calendar.date(byAdding: .day, value: 1, to: start) else { return nil }
        return start...end
    }
}

private struct TodayChartDomain: ViewModifier {
    let date: Date

    func body(content: Content) -> some View {
        if let domain = GraphDayRange.fullDay(containing: date) {
            content.chartXScale(domain: domain)
        } else {
            content
        }
    }
}

enum GraphFigureAnimation {
    /// Reopening the graph after the app has been away at least this long animates the new totals.
    static let minimumAway: TimeInterval = 60

    static func shouldAnimate(lastBackground: Date?, now: Date = Date()) -> Bool {
        guard let lastBackground else { return false }
        return now.timeIntervalSince(lastBackground) >= minimumAway
    }
}

enum GraphSelectionOrigin {
    case power
    case charge
}

struct GraphSelection: Identifiable {
    var id: Date { date }
    let date: Date
    let power: HistoricalDataPoint
    let charge: HistoricalDataPoint?
    let origin: GraphSelectionOrigin
}

enum GraphScrubber {
    static func nearest(in points: [HistoricalDataPoint], to date: Date) -> HistoricalDataPoint? {
        points.min { lhs, rhs in
            abs(lhs.date.timeIntervalSince(date)) < abs(rhs.date.timeIntervalSince(date))
        }
    }
}

private struct GraphPointCallout: View {
    let selection: GraphSelection
    let showLessPrecision: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(selection.date, format: .dateTime.hour().minute())
                .font(.headline)
                .lineLimit(1)
            Text(graphPointReading(
                kilowatts: selection.power.value / valuetoKw,
                chargePercent: selection.charge?.value,
                showLessPrecision: showLessPrecision
            ))
            .lineLimit(1)
        }
        .fixedSize(horizontal: true, vertical: true)
        .frame(minWidth: 220, alignment: .leading)
        .padding(12)
        .foregroundStyle(.primary)
    }
}

/// Same reading as the home Powerwall line: kW at the display precision, then ` · ` and the charge.
func graphPointReading(kilowatts: Double, chargePercent: Double?, showLessPrecision: Bool) -> String {
    let precision = showLessPrecision ? "%.1f" : "%.3f"
    let power = formatPowerValue(kilowatts, precision: precision, showLessPrecision: showLessPrecision)
    guard let chargePercent else { return "\(power) kW" }
    return "\(power) kW · \(String(format: "%.1f", chargePercent))%"
}

// Helper function to interpolate zero crossing
func interpolateZeroCrossing(start: HistoricalDataPoint, end: HistoricalDataPoint) -> HistoricalDataPoint {
    let startTime = start.date.timeIntervalSince1970
    let endTime = end.date.timeIntervalSince1970
    let startValue = start.value / valuetoKw // Convert to kW
    let endValue = end.value / valuetoKw

    let ratio = startValue / (startValue - endValue)
    let crossingTime = startTime + ratio * (endTime - startTime)
    let crossingDate = Date(timeIntervalSince1970: crossingTime)

    return HistoricalDataPoint(date: crossingDate, value: 0, from: start.from, to: start.to, source: start.source)
}

func formatEnergyTotal(_ value: Double) -> String {
    let absoluteValue = abs(value)
    let specifier = absoluteValue < 100 ? "%.1f" : "%.0f"
    return String(format: specifier, value)
}

func formatPercentage(_ value: Double) -> String {
    String(format: "%.0f", value.rounded())
}

// Sample data generation functions
func generateSampleData() -> [HistoricalDataPoint] {
    let now = Date()
    let calendar = Calendar.current
    var dataPoints: [HistoricalDataPoint] = []
    for i in 0..<48 {
        let date = calendar.date(byAdding: .hour, value: -i, to: now)!
        let value = Double.random(in: -1000...1000) // Random power in watts
        let from = ((i % 2) == 0) ? PowerFrom.solar : PowerFrom.grid
        let to = ((i % 2) == 0) ? PowerTo.grid : PowerTo.home
        dataPoints.append(HistoricalDataPoint(date: date, value: value, from: from, to: to, source: nil))
    }
    return dataPoints
}

func generateSamplePercentageData() -> [HistoricalDataPoint] {
    let now = Date()
    let calendar = Calendar.current
    var dataPoints: [HistoricalDataPoint] = []
    for i in 0..<48 {
        let date = calendar.date(byAdding: .hour, value: -i, to: now)!
        let value = Double.random(in: 0...100) // Random percentage between 0% and 100%
        dataPoints.append(HistoricalDataPoint(date: date, value: value, from: nil, to: nil, source: nil))
    }
    return dataPoints
}

// Mock view model
class MockPowerwallViewModel: PowerwallViewModel {
    override init() {
        super.init()
        self.batteryPowerHistory = generateSampleData()
        self.batteryPercentageHistory = generateSamplePercentageData()
        self.solarPowerHistory = generateSampleData()
        self.homePowerHistory = generateSampleData()
        self.gridPowerHistory = generateSampleData()
    }
}

// Preview provider
struct GraphView_Previews: PreviewProvider {
    static var previews: some View {
        GraphView(viewModel: MockPowerwallViewModel())
    }
}
