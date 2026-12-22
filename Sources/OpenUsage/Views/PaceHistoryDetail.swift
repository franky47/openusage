import SwiftUI

/// The popover behind a limit's pace text: usage against the pace line over three windows.
struct PaceHistoryDetail: View {
    let title: String
    let graph: PaceHistoryGraph
    /// Reports whether the cursor is inside the popover, so the row can keep it open.
    var onHoverChange: (Bool) -> Void = { _ in }

    static let width: CGFloat = 440
    private static let chartHeight: CGFloat = 170

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(title)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.primary)
                Spacer(minLength: 8)
                Text(graph.summary)
                    .font(.system(size: 11))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            PaceHistoryChart(graph: graph)
                .frame(height: Self.chartHeight)
                .accessibilityHidden(true)
        }
        .padding(12)
        .frame(width: Self.width)
        .onContinuousHover { phase in
            if case .active = phase { onHoverChange(true) } else { onHoverChange(false) }
        }
    }
}

private struct PaceHistoryChart: View {
    let graph: PaceHistoryGraph

    private static let insets = EdgeInsets(top: 16, leading: 32, bottom: 18, trailing: 4)
    private static let labelGap: CGFloat = 3
    private static let unusedWidth: CGFloat = 6

    var body: some View {
        Canvas { context, size in
            let plot = CGRect(
                x: Self.insets.leading, y: Self.insets.top,
                width: size.width - Self.insets.leading - Self.insets.trailing,
                height: size.height - Self.insets.top - Self.insets.bottom
            )
            drawBackground(in: context, plot: plot)
            drawLines(in: context, plot: plot)
            drawVerticals(in: context, plot: plot)
            drawProjection(in: context, plot: plot)
            drawLabels(in: context, plot: plot)
        }
    }

    private func drawBackground(in context: GraphicsContext, plot: CGRect) {
        for value in [0.0, 50, 100] {
            let y = y(value, in: plot)
            context.stroke(
                Path { $0.move(to: .init(x: plot.minX, y: y)); $0.addLine(to: .init(x: plot.maxX, y: y)) },
                with: .style(.separator), lineWidth: 1
            )
            context.draw(
                label("\(Int(value))%"), at: .init(x: plot.minX - 5, y: y), anchor: .trailing
            )
        }
        let now = x(graph.now, in: plot)
        context.fill(
            Path(CGRect(x: now, y: plot.minY, width: plot.maxX - now, height: plot.height)),
            with: .color(.primary.opacity(0.04))
        )
        for tick in graph.ticks {
            context.draw(
                label(graph.tickLabel(tick)), at: .init(x: x(tick, in: plot), y: plot.maxY + 5), anchor: .top
            )
        }
    }

    private func drawLines(in context: GraphicsContext, plot: CGRect) {
        for segment in graph.pace {
            context.stroke(
                path(segment, in: plot), with: .color(.primary.opacity(0.55)),
                style: .init(lineWidth: 1.5, dash: [4, 3])
            )
        }
        for segment in graph.used {
            context.stroke(
                path(segment, in: plot), with: .style(Theme.meterFill(.normal)),
                style: .init(lineWidth: 2, lineCap: .round, lineJoin: .round)
            )
        }
    }

    private func drawVerticals(in context: GraphicsContext, plot: CGRect) {
        for start in graph.windowStarts {
            context.stroke(vertical(at: start, in: plot), with: .color(.primary.opacity(0.3)), lineWidth: 1)
        }
        for reset in graph.bankedResets {
            context.stroke(
                vertical(at: reset.time, in: plot), with: .color(Self.color(of: reset)),
                style: .init(lineWidth: 1.5, dash: [3, 3])
            )
        }
    }

    private func drawProjection(in context: GraphicsContext, plot: CGRect) {
        guard let projection = graph.projection else { return }
        let start = CGPoint(x: x(projection.start.time, in: plot), y: y(projection.start.value, in: plot))
        let end = CGPoint(x: x(projection.end.time, in: plot), y: y(projection.end.value, in: plot))
        if !projection.reachesLimit, projection.unused > 0 {
            context.fill(
                Path(CGRect(x: end.x - Self.unusedWidth, y: plot.minY, width: Self.unusedWidth, height: end.y - plot.minY)),
                with: .style(Theme.meterFill(.normal).opacity(0.25))
            )
        }
        context.stroke(
            Path { $0.move(to: start); $0.addLine(to: end) }, with: .style(Theme.meterFill(.normal)),
            style: .init(lineWidth: 2, lineCap: .round, dash: [0, 4])
        )
        let label = context.resolve(label(PaceHistoryGraph.label(projection), style: Theme.meterFill(.normal)))
        let size = label.measure(in: CGSize(width: CGFloat.infinity, height: .infinity))
        let fitsRight = end.x + Self.labelGap + size.width <= plot.maxX
        context.draw(
            label,
            at: .init(
                x: fitsRight ? end.x + Self.labelGap : end.x - Self.labelGap,
                y: min(max(end.y, plot.minY + size.height / 2), plot.maxY - size.height / 2)
            ),
            anchor: fitsRight ? .leading : .trailing
        )
    }

    private func drawLabels(in context: GraphicsContext, plot: CGRect) {
        let resets = graph.bankedResets.map { context.resolve(label($0.label, style: Self.color(of: $0))) }
        let resetSpaces = PaceHistoryLabels.resets(
            at: graph.bankedResets.map { x($0.time, in: plot) }, widths: resets.map { width(of: $0) },
            in: plot.minX...plot.maxX, gap: Self.labelGap
        )
        for (label, space) in zip(resets, resetSpaces) {
            draw(label, in: space, context: context, plot: plot)
        }

        let quota = context.resolve(label("2 quotas"))
        for start in graph.doubleQuotas {
            let nextStart = graph.windowStarts.first { $0 > start }
            let space = PaceHistoryLabels.quota(
                after: x(start, in: plot), before: nextStart.map { x($0, in: plot) } ?? plot.maxX,
                width: width(of: quota), avoiding: resetSpaces.compactMap { $0 }, gap: Self.labelGap
            )
            draw(quota, in: space, context: context, plot: plot)
        }
    }

    private func draw(
        _ label: GraphicsContext.ResolvedText, in space: ClosedRange<CGFloat>?, context: GraphicsContext, plot: CGRect
    ) {
        guard let space else { return }
        context.draw(label, at: .init(x: space.lowerBound, y: plot.minY - 2), anchor: .bottomLeading)
    }

    private static func color(of reset: PaceHistoryGraph.BankedReset) -> Color {
        reset.use == .used ? .orange : .red
    }

    private func label(_ text: String, style: some ShapeStyle = .secondary) -> Text {
        Text(text).font(.system(size: 10)).monospacedDigit().foregroundStyle(style)
    }

    private func width(of label: GraphicsContext.ResolvedText) -> CGFloat {
        label.measure(in: CGSize(width: CGFloat.infinity, height: .infinity)).width
    }

    private func path(_ segment: PaceHistoryGraph.Segment, in plot: CGRect) -> Path {
        let points = segment.map { CGPoint(x: x($0.time, in: plot), y: y($0.value, in: plot)) }
        return Path { path in
            guard let first = points.first, let last = points.last else { return }
            path.addLines(points)
            if points.count == 1 {
                path.move(to: first)
                path.addLine(to: last)
            }
        }
    }

    private func vertical(at time: Date, in plot: CGRect) -> Path {
        let x = x(time, in: plot)
        return Path { $0.move(to: .init(x: x, y: plot.minY)); $0.addLine(to: .init(x: x, y: plot.maxY)) }
    }

    private func x(_ time: Date, in plot: CGRect) -> CGFloat {
        let length = graph.span.upperBound.timeIntervalSince(graph.span.lowerBound)
        return plot.minX + plot.width * time.timeIntervalSince(graph.span.lowerBound) / length
    }

    private func y(_ value: Double, in plot: CGRect) -> CGFloat {
        plot.maxY - plot.height * value / 100
    }
}
