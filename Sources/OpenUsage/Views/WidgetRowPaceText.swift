import SwiftUI

/// The pace slot right of a limit's name, escalating with the `MeterState`. Spent: a flame + "Limit
/// reached". Running out: a flame + projected run-out time, which flips the global countdown/exact mode on
/// click. Close to the limit: a quiet "~3% spare". Healthy with Always Show Pacing: the projection.
/// Otherwise the pace itself, for a limit with a window. Hovering any of them opens the pace history graph.
///
/// Only the flame carries the severity color: tint on glass is reserved for the symbol while copy stays
/// secondary like the row's other supporting text.
struct WidgetRowPaceText: View {
    let data: WidgetData
    let state: WidgetData.MeterState
    /// `nil` in static contexts (drag previews, share renders), which show the text only.
    var history: (() -> PaceHistoryGraph?)?
    var onToggleResetDisplay: (() -> Void)?

    @AppStorage(DensitySetting.key) private var density = DensitySetting.regular
    @Environment(\.reduceAnimations) private var reduceAnimations
    @State private var hover = HoverPopoverState()

    var body: some View {
        if let content {
            HStack(spacing: 0) {
                Spacer(minLength: 8)
                if let history, data.paceText() != nil {
                    interactive(label(content), history: history)
                } else {
                    label(content).hoverTooltip(content.tooltip)
                }
            }
        }
    }

    private struct Content {
        var text: String?
        var hasFlame = false
        var tooltip: String?
        var action: (() -> Void)?
        var accessibility: String?
    }

    private var content: Content? {
        let note = data.projectionNote(for: state)
        switch state {
        case .spent:
            return Content(text: "Limit reached", hasFlame: true, tooltip: note)
        case .runningOut(let eta, _):
            // Without a run-out time the flame stands alone rather than printing a misleading one.
            return Content(
                text: eta, hasFlame: true, tooltip: note, action: eta == nil ? nil : onToggleResetDisplay,
                accessibility: eta ?? "Will reach limit"
            )
        case .closeToLimit(let spare, _):
            return Content(text: spare, tooltip: note)
        case .healthy where data.alwaysShowPacing:
            return note.map { Content(text: $0) }
        case .noData, .healthy, .level:
            return data.paceText().map { Content(text: $0) }
        }
    }

    @ViewBuilder
    private func label(_ content: Content) -> some View {
        let label = HStack(spacing: 3) {
            if content.hasFlame {
                Image(systemName: "flame.fill")
                    .font(.system(size: density.supportingPointSize - 1))
                    .foregroundStyle(Theme.meterFill(.critical))
                    .accessibilityHidden(true)
            }
            if let text = content.text {
                Text(text)
                    .font(.system(size: density.supportingPointSize, weight: .regular))
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
            }
        }
        .foregroundStyle(.secondary)
        .accessibilityLabel(content.accessibility ?? content.text ?? "")

        if let action = content.action {
            Button(action: action) { label }.buttonStyle(.plain)
        } else {
            label
        }
    }

    private func interactive(_ label: some View, history: @escaping () -> PaceHistoryGraph?) -> some View {
        label
            .background {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(.quaternary)
                    .padding(.horizontal, -7)
                    .padding(.vertical, -4)
                    .opacity(isHighlighted ? 1 : 0)
            }
            .animation(.easeOut(duration: 0.12), value: isHighlighted)
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                if case .active = phase { hover.inlineHover(true) } else { hover.inlineHover(false) }
            }
            // A click outside removes the popover without an `.ended` hover event, so reset the whole state.
            .motionAwareHoverPopover(
                isPresented: Binding(get: { hover.isPresented }, set: { if !$0 { hover.dismiss() } }),
                reduceAnimations: reduceAnimations
            ) {
                if let graph = history() {
                    PaceHistoryDetail(title: data.title, graph: graph) { hover.detailHover($0) }
                }
            }
            .onDisappear { hover.dismiss() }
    }

    private var isHighlighted: Bool { hover.overInline || hover.isPresented }
}
