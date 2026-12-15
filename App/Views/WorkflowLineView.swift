import SwiftUI

/// The workflow drawn as one line: stations as dots, ways in as orange lines from above, paths back
/// dashed below. When the workflow runs as a team, a station it may split is drawn as parallel
/// tracks that join again. A station can be clicked when `select` is set. A panel too narrow for every
/// station scrolls the line sideways.
struct WorkflowLineView: View {
    let workflow: Workflow
    var selected: String?
    /// Stations to ring in gold, such as the new ones in a preview.
    var marked: Set<String> = []
    var select: ((String) -> Void)?

    @State private var width: CGFloat = 900
    @State private var hovered: String?

    var body: some View {
        let layout = WorkflowLineLayout(workflow, width: width)
        ScrollView(.horizontal, showsIndicators: layout.width > width + 1) {
            ZStack(alignment: .topLeading) {
                Canvas { context, _ in draw(layout, in: &context) }
                    .accessibilityHidden(true)
                ForEach(Array(workflow.stations.enumerated()), id: \.element.id) { index, station in
                    stationButton(station, at: layout.x(index), layout: layout)
                }
            }
            .frame(width: layout.width, height: layout.height)
        }
        .frame(height: layout.height)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = max($0, 1) }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("The workflow as one line of stations")
    }

    // MARK: Stations

    @ViewBuilder
    private func stationButton(_ station: WorkflowStation, at x: CGFloat, layout: WorkflowLineLayout) -> some View {
        let isSelected = station.id == selected
        let splits = layout.splits(station)
        let box = splits ? WorkflowLineLayout.splitBox : WorkflowLineLayout.stationBox
        let y = layout.lineY - WorkflowLineLayout.dot / 2 - (splits ? WorkflowLineLayout.branch : 0) + box / 2
        let label = stationLabel(station, width: layout.labelWidth, isSelected: isSelected, splits: splits)
        // A preview can't be clicked, and is drawn as it is rather than greyed out as disabled.
        if let select {
            Button { select(station.id) } label: { label }
                .buttonStyle(.plain)
                .onHover { inside in hovered = inside ? station.id : (hovered == station.id ? nil : hovered) }
                .position(x: x, y: y)
                .accessibilityLabel(station.name)
                .accessibilityHint(splits ? "\(station.job) A team may split it: \(station.split.short)." : station.job)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
        } else {
            label
                .position(x: x, y: y)
                .accessibilityElement(children: .combine)
        }
    }

    /// "4 steps · 1 skill" under a station, or nil when it has neither.
    static func counts(_ station: WorkflowStation) -> String? {
        var parts: [String] = []
        if !station.steps.isEmpty { parts.append("\(station.steps.count) step\(station.steps.count == 1 ? "" : "s")") }
        if !station.skills.isEmpty { parts.append("\(station.skills.count) skill\(station.skills.count == 1 ? "" : "s")") }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private func stationLabel(_ station: WorkflowStation, width: CGFloat, isSelected: Bool, splits: Bool) -> some View {
        let isMarked = marked.contains(station.id)
        let isHovered = hovered == station.id && select != nil
        let ring = isSelected || isMarked ? Palette.gold : Color.white.opacity(isHovered ? 1 : 0.9)
        return VStack(spacing: 6) {
            if splits {
                // A worker on each track. The lead is the line before and after them.
                VStack(spacing: WorkflowLineLayout.branch - WorkflowLineLayout.workerDot) {
                    ForEach(0..<3, id: \.self) { _ in
                        Circle()
                            .fill(Palette.panel)
                            .overlay(Circle().strokeBorder(Palette.gold.opacity(isSelected || isMarked || isHovered ? 1 : 0.85), lineWidth: 2.5))
                            .frame(width: WorkflowLineLayout.workerDot, height: WorkflowLineLayout.workerDot)
                            .shadow(color: isSelected || isMarked ? Palette.gold.opacity(0.6) : .clear, radius: 6)
                    }
                }
                .frame(height: WorkflowLineLayout.dot + WorkflowLineLayout.branch * 2)
            } else {
                Circle()
                    .fill(Palette.panel)
                    .overlay(Circle().strokeBorder(ring, lineWidth: 3))
                    .frame(width: WorkflowLineLayout.dot, height: WorkflowLineLayout.dot)
                    .shadow(color: isSelected || isMarked ? Palette.gold.opacity(0.6) : .clear, radius: 6)
            }
            Text(station.name.isEmpty ? "Untitled" : station.name)
                .font(.callout.weight(.semibold))
                .foregroundStyle(isSelected || isMarked ? Palette.gold : station.name.isEmpty ? .secondary : .primary)
                .multilineTextAlignment(.center)
                .lineLimit(2)
                .frame(width: width)
            if splits {
                Text(station.split.short).font(.caption).foregroundStyle(Palette.gold)
            }
            if let counts = Self.counts(station) {
                Text(counts)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 2)
                    .overlay(Capsule().strokeBorder(Color.white.opacity(0.25)))
            }
        }
        .frame(width: width, height: splits ? WorkflowLineLayout.splitBox : WorkflowLineLayout.stationBox, alignment: .top)
        .contentShape(Rectangle())
    }

    // MARK: Lines

    private func draw(_ layout: WorkflowLineLayout, in context: inout GraphicsContext) {
        guard !workflow.stations.isEmpty else { return }
        let lineColor = Color.white.opacity(0.85)
        // A little line shows before the first station and after the last, past their tracks if they split.
        let last = workflow.stations.count - 1
        let left = layout.x(0) - (layout.splits(workflow.stations[0]) ? 54 : 18)
        let right = layout.x(last) + (layout.splits(workflow.stations[last]) ? 54 : 18)
        var line = Path()
        line.move(to: CGPoint(x: left, y: layout.lineY))
        for (index, station) in workflow.stations.enumerated() where layout.splits(station) {
            let x = layout.x(index), y = layout.lineY
            line.addLine(to: CGPoint(x: x - 44, y: y))
            line.move(to: CGPoint(x: x + 44, y: y))
            var tracks = Path()
            for offset in [-WorkflowLineLayout.branch, 0, WorkflowLineLayout.branch] {
                tracks.move(to: CGPoint(x: x - 44, y: y))
                tracks.addCurve(to: CGPoint(x: x - 12, y: y + offset), control1: CGPoint(x: x - 28, y: y), control2: CGPoint(x: x - 32, y: y + offset))
                tracks.addLine(to: CGPoint(x: x + 12, y: y + offset))
                tracks.addCurve(to: CGPoint(x: x + 44, y: y), control1: CGPoint(x: x + 32, y: y + offset), control2: CGPoint(x: x + 28, y: y))
            }
            context.stroke(tracks, with: .color(Palette.gold.opacity(0.85)), style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
        }
        line.addLine(to: CGPoint(x: right, y: layout.lineY))
        context.stroke(line, with: .color(lineColor), style: StrokeStyle(lineWidth: 4, lineCap: .round))

        // Ways in: the names above, an orange line down and across to the station.
        for group in layout.entryGroups {
            let stationX = layout.x(group.index)
            // A split station's top track is where the orange line ends.
            let stationY = layout.lineY - (layout.splits(workflow.stations[group.index]) ? WorkflowLineLayout.branch : 0)
            for (row, name) in group.names.enumerated() {
                let text = Text(name).font(.callout.weight(.medium)).foregroundStyle(Color.white.opacity(0.92))
                context.draw(text, at: CGPoint(x: group.left, y: group.top + CGFloat(row) * WorkflowLineLayout.labelLine), anchor: .topLeading)
            }
            // The orange line always starts just left of its station, under its names.
            let start = CGPoint(x: stationX - 30, y: group.bottom + 6)
            var path = Path()
            path.move(to: start)
            path.addLine(to: CGPoint(x: start.x, y: stationY - 26))
            path.addLine(to: CGPoint(x: stationX - 6, y: stationY - 7))
            context.stroke(path, with: .color(Palette.coral), style: StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round))
            context.fill(Path(ellipseIn: CGRect(x: start.x - 4, y: start.y - 4, width: 8, height: 8)), with: .color(Palette.coral))
        }

        // Paths back: dashed, under the stations, with an arrow up into the station they return to.
        let dashed = StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round, dash: [5, 4])
        let returnColor = Color.white.opacity(0.4)
        for path in layout.returnPaths {
            let y = path.y
            var shape = Path()
            shape.move(to: CGPoint(x: path.fromX, y: y - 14))
            shape.addLine(to: CGPoint(x: path.fromX, y: y))
            shape.addLine(to: CGPoint(x: path.toX, y: y))
            shape.addLine(to: CGPoint(x: path.toX, y: y - 12))
            context.stroke(shape, with: .color(returnColor), style: dashed)
            var arrow = Path()
            arrow.move(to: CGPoint(x: path.toX, y: y - 19))
            arrow.addLine(to: CGPoint(x: path.toX - 5, y: y - 11))
            arrow.addLine(to: CGPoint(x: path.toX + 5, y: y - 11))
            arrow.closeSubpath()
            context.fill(arrow, with: .color(Color.white.opacity(0.55)))
            if !path.label.isEmpty {
                let label = Text(path.label).font(.caption).foregroundStyle(Color.white.opacity(0.6))
                context.draw(label, at: CGPoint(x: (path.fromX + path.toX) / 2, y: y - 4), anchor: .bottom)
            }
        }
    }
}

/// Where everything on the line goes, for one width.
struct WorkflowLineLayout {
    static let dot: CGFloat = 18
    static let stationBox: CGFloat = 76
    /// How far a split station's outer tracks are from the line.
    static let branch: CGFloat = 24
    static let workerDot: CGFloat = 13
    /// A split station's box: its tracks, and a line saying how it splits.
    static let splitBox: CGFloat = stationBox + branch * 2 + 22
    static let labelLine: CGFloat = 17
    static let margin: CGFloat = 60
    static let minSpacing: CGFloat = 96

    struct EntryGroup {
        let index: Int
        let names: [String]
        let left: CGFloat
        let top: CGFloat
        var bottom: CGFloat { top + CGFloat(names.count) * WorkflowLineLayout.labelLine }
    }

    struct ReturnPath {
        let fromX: CGFloat
        let toX: CGFloat
        let y: CGFloat
        let label: String
    }

    let width: CGFloat
    let spacing: CGFloat
    let count: Int
    let lineY: CGFloat
    let height: CGFloat
    let entryGroups: [EntryGroup]
    let returnPaths: [ReturnPath]
    private let isTeam: Bool

    /// Whether a station is drawn as parallel tracks.
    func splits(_ station: WorkflowStation) -> Bool { isTeam && station.split != .never }

    var labelWidth: CGFloat { max(72, min(spacing - 8, 140)) }

    func x(_ index: Int) -> CGFloat {
        count == 1 ? width / 2 : Self.margin + CGFloat(index) * spacing
    }

    init(_ workflow: Workflow, width available: CGFloat) {
        count = workflow.stations.count
        isTeam = workflow.team.isOn
        let hasSplit = workflow.team.isOn && !workflow.splitStations.isEmpty
        let needed = Self.margin * 2 + CGFloat(max(count - 1, 0)) * Self.minSpacing
        width = max(available, needed)
        spacing = count > 1 ? (width - Self.margin * 2) / CGFloat(count - 1) : 0
        let x: (Int) -> CGFloat = { [width, spacing, count] index in
            count == 1 ? width / 2 : Self.margin + CGFloat(index) * spacing
        }

        // Ways in, grouped by station, on two rows so neighbours' names don't overlap.
        var rowEnds: [CGFloat] = [-.infinity, -.infinity]
        var placed: [(index: Int, names: [String], left: CGFloat, row: Int)] = []
        for (index, station) in workflow.stations.enumerated() {
            let names = workflow.entries(at: station.id).map(\.name).filter { !$0.isEmpty }
            guard !names.isEmpty else { continue }
            // Names start just left of the station, and shift left near the end so they stay on the canvas.
            let labelWidth = names.map { Self.estimatedWidth($0) }.max() ?? 0
            let left = max(8, min(x(index) - 34, width - 8 - labelWidth))
            let right = left + labelWidth
            let row = left > rowEnds[0] + 14 ? 0 : left > rowEnds[1] + 14 ? 1 : 0
            rowEnds[row] = max(rowEnds[row], right)
            placed.append((index, names, left, row))
        }
        let firstRowLines = placed.filter { $0.row == 0 }.map(\.names.count).max() ?? 0
        let secondTop = 8 + CGFloat(firstRowLines) * Self.labelLine + 12
        entryGroups = placed.map { EntryGroup(index: $0.index, names: $0.names, left: $0.left, top: $0.row == 0 ? 8 : secondTop) }
        let labelsBottom = entryGroups.map(\.bottom).max()
        lineY = (labelsBottom.map { $0 + 46 } ?? 22) + (hasSplit ? Self.branch : 0)

        // Paths back, each on the first lane where it doesn't overlap another.
        let below = hasSplit ? Self.splitBox - Self.branch : Self.stationBox
        let lanesTop = lineY + below + 14
        var lanes: [[ClosedRange<CGFloat>]] = []
        var paths: [ReturnPath] = []
        for path in workflow.returns {
            guard let from = workflow.index(of: path.from), let to = workflow.index(of: path.to), from != to else { continue }
            let fromX = x(from), toX = x(to)
            let span = min(fromX, toX) - 10 ... max(fromX, toX) + 10
            let lane = lanes.firstIndex { taken in !taken.contains { $0.overlaps(span) } } ?? lanes.count
            if lane == lanes.count { lanes.append([]) }
            lanes[lane].append(span)
            paths.append(ReturnPath(fromX: fromX, toX: toX, y: lanesTop + CGFloat(lane) * 30, label: path.label))
        }
        returnPaths = paths
        height = lanes.isEmpty ? lineY + below : lanesTop + CGFloat(lanes.count - 1) * 30 + 10
    }

    /// A rough width for a way in's name, to keep two names on one row apart.
    static func estimatedWidth(_ text: String) -> CGFloat {
        CGFloat(text.count) * 7.4 + 10
    }
}
