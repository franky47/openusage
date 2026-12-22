import SwiftUI

/// Hover detail for a rate-limit-resets row (Codex reset credits, Claude reset grants): a vertical
/// timeline of each still-available reset, one node per credit, ordered soonest-expiry first. Each
/// node is a single line — a numbered, severity-colored dot (the number IS the reset number; blue > 7 days, yellow within a week, red
/// within 48 hours — the same `expirySeverity` bands as the row's status dot), the exact expiry time,
/// and the countdown to it on the trailing edge. Replaces the old `HoverTooltip` list. When no credits
/// are available it shows a centered empty state. Mirrors `ModelUsageDetail` / `UsageTrendDetail`'s
/// calm, presented via `.popover` — but deliberately without their title header (an owner call: the
/// timeline is self-explanatory and the header cost a full row of the small popover).
///
/// A node `canClaim` accepts is also claimable: hovering it reveals a "Use" affordance, clicking it
/// expands that node in place into an inline confirm, and confirming runs the claim and shows the outcome.
/// Each credit's claim carries an idempotency key (a UUID minted the first time that credit enters
/// confirm and reused for any retry), so a retried claim can never double-spend — the server answers `already_redeemed`, which counts as success.
struct RateLimitResetsDetail: View {
    /// The row's "N available" count. Only used to disambiguate an empty `resets` list: 0 → genuinely
    /// no credits (empty state); > 0 → credits we have but whose expiry times weren't fetched.
    let count: Int
    let resets: [RateLimitReset]
    /// Reports whether the cursor is inside the popover, so the trigger keeps it open while the cursor
    /// travels from the inline value into the popover, and closes once it leaves both.
    var onHoverChange: (Bool) -> Void
    /// Pins the popover open across the confirm / in-flight steps so a cursor slip can't tear the flow
    /// down mid-claim. `nil` when there's no claim flow (read-only timeline).
    var onPinChange: ((Bool) -> Void)?
    /// Which resets offer "Use".
    var canClaim: (RateLimitReset) -> Bool = { _ in false }
    /// Claims the reset, using the given idempotency key (see the type doc).
    var claim: ((_ reset: RateLimitReset, _ redeemRequestID: String) async -> ResetClaimOutcome)?
    /// The confirm card's explanation line; `nil` keeps the generic one.
    var confirmDetail: String?

    @AppStorage(DensitySetting.key) private var density = DensitySetting.regular

    /// The resets this popover has already claimed, so a claimed node drops out of the timeline when the
    /// post-claim refresh hasn't landed yet. Fresh `resets` replace it.
    @State private var claimedIDs: Set<RateLimitReset.ID> = []
    /// Bumped whenever `resets` changes, so a claim can tell whether the refresh already reconciled
    /// the timeline (then the provider's list is the truth, e.g. Claude spending a different grant).
    @State private var resetsVersion = 0
    /// The node currently in its inline confirm step, or being claimed.
    @State private var confirmingID: RateLimitReset.ID?
    @State private var claimingID: RateLimitReset.ID?
    /// The node the cursor is currently over (drives the "Use" reveal).
    @State private var hoveredID: RateLimitReset.ID?
    /// Per-credit idempotency keys, minted the first time a credit enters confirm and reused for every
    /// retry of that credit — the CLI's double-spend protection, copied exactly.
    @State private var redeemRequestIDs: [RateLimitReset.ID: String] = [:]
    /// The result banner shown above the timeline after a claim resolves.
    @State private var banner: Banner?
    /// True once this popover session learned there's nothing left to reset — either a claim just
    /// reset usage, or the server refused one with `nothing_to_reset` (which spends no credit). The
    /// remaining "Use" buttons disable with a tooltip: another claim right now would be refused the
    /// same way. Deliberately NOT "usage is at 0%" — after a refusal we only know the server's verdict,
    /// not the meter reading. Cleared when the popover closes (fresh @State) — by then real usage may
    /// have resumed, and the server refuses a pointless claim without spending the credit anyway.
    @State private var nothingToReset = false

    private static let width: CGFloat = 250
    private static let typedWidth: CGFloat = 300

    /// A claim in flight or awaiting confirmation — freezes the other nodes so only one claim happens at
    /// a time and the focus stays on the active node.
    private var claimInProgress: Bool { confirmingID != nil || claimingID != nil }

    /// The resets still shown: the supplied ones minus any claimed this session.
    private var visibleResets: [RateLimitReset] {
        resets.filter { !claimedIDs.contains($0.id) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let banner {
                bannerView(banner)
                    // Unfold from the top edge as the claimed node collapses below — one combined motion.
                    .transition(.scale(scale: 0.95, anchor: .top).combined(with: .opacity))
            }
            // The claim's forced refresh can remove the in-flight credit from `resets` a beat before
            // the outcome resolves; keep the "Resetting…" row alive across that gap so the spinner
            // hands off to the banner instead of blinking out. While that detached row shows, only a
            // surviving timeline renders under it — the empty/unknown states are suppressed, because
            // "You have no rate limit resets" under a still-running spinner reads as a contradiction.
            if let claimingID, !visibleResets.contains(where: { $0.id == claimingID }) {
                claimingRow().transition(.opacity)
                if case .timeline(let entries) = Self.content(count: count - claimedIDs.count, resets: visibleResets) {
                    timeline(entries)
                }
            } else {
                switch Self.content(count: count - claimedIDs.count, resets: visibleResets) {
                case .timeline(let entries): timeline(entries)
                case .unknownExpiries(let count): unknownExpiriesState(count)
                case .empty: emptyState
                }
            }
        }
        .padding(14)
        .frame(width: resets.contains { Self.typeLabel($0.type) != nil } ? Self.typedWidth : Self.width)
        // Report the ideal (content-hugging) height as the fixed size, so collapsing the confirm card
        // back to a one-line node shrinks the popover again — without this, NSPopover keeps the largest
        // height it has ever measured (it grows on Use but never scales back on Cancel).
        .fixedSize(horizontal: false, vertical: true)
        .onContinuousHover { phase in
            switch phase {
            case .active: onHoverChange(true)
            case .ended: onHoverChange(false)
            }
        }
        // The credits can change under an open (pinned) popover — a background refresh, or the claim's
        // own forced refresh. If the credit awaiting confirmation vanished, fold the confirm card away
        // (and release the pin) rather than stranding a pinned popover whose active node no longer
        // exists. An in-flight claim is left alone: its outcome handler owns the state.
        .onChange(of: resets) { _, newValue in
            resetsVersion += 1
            claimedIDs = []
            if let confirmingID, !newValue.contains(where: { $0.id == confirmingID }) {
                cancelConfirm()
            }
        }
    }

    /// Centered "no resets" state — an invitation-free statement, not an apology, matching the app's
    /// other empty copy.
    private var emptyState: some View {
        VStack(spacing: 8) {
            Image(systemName: "clock.badge.xmark")
                .font(.system(size: 20))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Text("You have no rate limit resets")
                .font(.system(size: density.supportingPointSize))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
    }

    /// Shown when the row has credits but their per-credit expiry list wasn't fetched (the usage-body
    /// count fallback): state the count so the popover never contradicts the row's "N available", and
    /// say plainly that the expiry times aren't available rather than implying there are none.
    private func unknownExpiriesState(_ count: Int) -> some View {
        VStack(spacing: 8) {
            Image(systemName: "clock.badge.questionmark")
                .font(.system(size: 20))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Text("\(count) available")
                .font(.system(size: density.supportingPointSize))
                .foregroundStyle(.primary)
            Text("Expiry times unavailable")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
    }

    /// The nodes, connected top-to-bottom by a hairline rail so the credits read as a soonest-first
    /// sequence. The numbered dot always lives in the left rail column — never inside a node's content —
    /// so an expanded node (the confirm card) keeps its dot on the rail, top-aligned with its first line,
    /// and the connector runs unbroken down to the next node.
    private func timeline(_ entries: [Entry]) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            // Identity by reset, not positional index: after a claim removes a node the others renumber,
            // and index identity would read as "every row replaced" instead of one row leaving.
            ForEach(entries) { entry in
                let isFirst = entry.number == 1
                let isLast = entry.number == entries.count
                HStack(alignment: .top, spacing: 10) {
                    rail(for: entry, isFirst: isFirst, isLast: isLast, dotCenterY: dotCenterY(for: entry))
                    node(entry)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }

    /// Where the dot's center sits from the top of the row, so the rail can place the dot and route the
    /// connector through it. A single-line node centers the dot on its one line; the confirm card aligns
    /// it with the card's first line ("Use this reset?") rather than the card's middle.
    private func dotCenterY(for entry: Entry) -> CGFloat {
        confirmingID == entry.id ? confirmCardPadding + 9 : nodeHeight / 2
    }

    /// The connector rail: a hairline in two segments — a fixed-height top segment (row top → dot
    /// center) and a stretchy bottom segment (dot center → row bottom) — so it runs unbroken through the
    /// dot and, on a tall confirm node, all the way down to the next node. The first node hides its top
    /// segment and the last its bottom (nothing to connect to beyond the ends). Segments, not a
    /// GeometryReader path: `maxHeight: .infinity` rectangles reliably stretch to the row's full height
    /// inside the HStack, where a GeometryReader collapses to its 10pt default and cuts the line short.
    private func rail(for entry: Entry, isFirst: Bool, isLast: Bool, dotCenterY: CGFloat) -> some View {
        ZStack(alignment: .top) {
            VStack(spacing: 0) {
                Rectangle().fill(.quaternary).frame(width: 1.5).frame(height: dotCenterY)
                    .opacity(isFirst ? 0 : 1)
                Rectangle().fill(.quaternary).frame(width: 1.5).frame(maxHeight: .infinity)
                    .opacity(isLast ? 0 : 1)
            }
            numberedDot(entry).padding(.top, dotCenterY - 9)
        }
        .frame(width: 18)
        .accessibilityHidden(true)
    }

    private func numberedDot(_ entry: Entry) -> some View {
        ZStack {
            Circle().fill(Theme.meterFill(entry.severity)).frame(width: 18, height: 18)
            Text("\(entry.number)")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(Self.numberColor(entry.severity))
        }
    }

    /// The number sits on a saturated system fill, so it takes the fill's paired foreground: dark on the
    /// bright yellow, white on the blue and red.
    private static func numberColor(_ severity: WidgetData.MeterSeverity) -> Color {
        severity == .warning ? .black : .white
    }

    /// One timeline node's content (no dot — that lives on the rail): the read-only/claimable line, or,
    /// when it's the active node, the inline confirm or in-flight treatment.
    @ViewBuilder
    private func node(_ entry: Entry) -> some View {
        if confirmingID == entry.id {
            confirmRow(entry)
                // Grow out of / collapse back into the one-line node it replaces: anchored at the top so
                // the first line (which the rail dot aligns to) stays put while the card unfolds below it.
                .transition(.scale(scale: 0.95, anchor: .top).combined(with: .opacity))
        } else if claimingID == entry.id {
            claimingRow()
                .transition(.opacity)
        } else {
            row(entry)
                // Freeze and fade the other nodes while a claim is being confirmed or run, so only the
                // active node reads as live.
                .opacity(claimInProgress ? 0.45 : 1)
                .allowsHitTesting(!claimInProgress)
                .transition(.opacity)
        }
    }

    /// Fixed height for a resting/claimable node so swapping the trailing countdown for the "Use"
    /// button on hover can't change the row's height (which made the rows jump). The confirm node is
    /// deliberately taller — that's a click away, not a hover.
    private var nodeHeight: CGFloat { density.supportingPointSize + 18 }
    /// Inner padding of the confirm card, shared with `dotCenterY` so the rail dot lines up with the
    /// card's first line.
    private let confirmCardPadding: CGFloat = 10

    private func row(_ entry: Entry) -> some View {
        HStack(spacing: 8) {
            Text(entry.time)
                .font(.system(size: density.supportingPointSize))
                .foregroundStyle(.primary)
                .lineLimit(1)
            if let typeLabel = entry.typeLabel {
                Text(typeLabel)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .fixedSize()
            }
            Spacer(minLength: 8)
            trailing(entry)
        }
        .frame(height: nodeHeight)
        .contentShape(Rectangle())
        .onHover { inside in
            if inside { hoveredID = entry.id }
            else if hoveredID == entry.id { hoveredID = nil }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(entry.accessibilityLabel)
    }

    /// The trailing control on a resting node: the "Use" button when the row is claimable and hovered,
    /// otherwise the countdown. When usage is already at 0% the button is present but disabled, with the
    /// reason in its tooltip rather than as inline text. Native small bordered button — no accent fill.
    @ViewBuilder
    private func trailing(_ entry: Entry) -> some View {
        // A quick crossfade between the countdown and the Use button (both transitions are opacity-only;
        // the animation rides `hoveredID`), so the reveal reads as a fade, not a pop.
        Group {
            if canClaim(entry.reset), hoveredID == entry.id, !claimInProgress {
                Button("Use") { beginConfirm(entry.id) }
                    .controlSize(.small)
                    .disabled(nothingToReset)
                    .hoverTooltip(nothingToReset ? "Nothing to reset right now" : nil)
                    .transition(.opacity)
            } else if let countdown = entry.countdown {
                Text(countdown)
                    .font(.system(size: density.supportingPointSize))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                    .fixedSize(horizontal: true, vertical: false)
                    .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.12), value: hoveredID)
    }

    /// The active node's inline confirm: a short scope-aware question and Reset / Cancel. The numbered
    /// dot stays on the rail (top-aligned with the question), so this is just the card body — no modal,
    /// the claim stays inside the popover.
    private func confirmRow(_ entry: Entry) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Use this reset?")
                .font(.system(size: density.supportingPointSize, weight: .medium))
                .foregroundStyle(.primary)
            Text(confirmDetail ?? "Immediately reset your usage limits. This can't be undone.")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                Button { runClaim(entry.reset) } label: {
                    Text("Reset").frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                Button { cancelConfirm() } label: {
                    Text("Cancel").frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        }
        .padding(confirmCardPadding)
        .background {
            RoundedRectangle(cornerRadius: 8, style: .continuous).fill(.quaternary.opacity(0.5))
        }
        .padding(.vertical, 4)
    }

    /// The active node while the claim runs — the dot stays on the rail; the content reads "Resetting…"
    /// with a trailing spinner.
    private func claimingRow() -> some View {
        HStack(spacing: 8) {
            Text("Resetting your usage…")
                .font(.system(size: density.supportingPointSize))
                .foregroundStyle(.secondary)
            Spacer(minLength: 8)
            MotionAwareProgressView(controlSize: .small)
        }
        .frame(height: nodeHeight)
    }

    /// The result banner: a leading icon and a short line, tinted by outcome (green success, blue info,
    /// amber/red for the unavailable and failure cases).
    private func bannerView(_ banner: Banner) -> some View {
        HStack(spacing: 8) {
            Image(systemName: banner.icon)
                .font(.system(size: 14))
                .foregroundStyle(banner.tint)
                .accessibilityHidden(true)
            Text(banner.text)
                .font(.system(size: density.supportingPointSize, weight: .medium))
                .foregroundStyle(banner.tint)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(9)
        .background {
            RoundedRectangle(cornerRadius: 8, style: .continuous).fill(banner.tint.opacity(0.12))
        }
    }

    // MARK: - Claim flow actions

    /// One clock for every claim-flow layout change (card expand/collapse, node swap, banner, credit
    /// removal), so the rail, the rows, and the popover height all move together.
    private static let flowAnimation: Animation = .snappy(duration: 0.25)

    private func beginConfirm(_ id: RateLimitReset.ID) {
        if redeemRequestIDs[id] == nil {
            redeemRequestIDs[id] = UUID().uuidString
        }
        withAnimation(Self.flowAnimation) {
            banner = nil
            hoveredID = nil
            confirmingID = id
        }
        onPinChange?(true)
    }

    private func cancelConfirm() {
        withAnimation(Self.flowAnimation) {
            confirmingID = nil
        }
        onPinChange?(false)
    }

    private func runClaim(_ reset: RateLimitReset) {
        guard let claim else { return }
        // Reuse the key minted at confirm time; minting here as a fallback covers only a state loss
        // between confirm and click (popover teardown re-runs confirm first).
        let redeemRequestID = redeemRequestIDs[reset.id] ?? UUID().uuidString
        withAnimation(Self.flowAnimation) {
            confirmingID = nil
            claimingID = reset.id
        }
        let versionAtClaim = resetsVersion
        Task {
            let outcome = await claim(reset, redeemRequestID)
            withAnimation(Self.flowAnimation) {
                claimingID = nil
                apply(outcome, for: reset.id, refreshed: resetsVersion != versionAtClaim)
            }
            onPinChange?(false)
        }
    }

    private func apply(_ outcome: ResetClaimOutcome, for id: RateLimitReset.ID, refreshed: Bool) {
        switch outcome {
        case .success:
            if !refreshed { claimedIDs.insert(id) }
            nothingToReset = true
            banner = .init(text: "Reset claimed. Enjoy!", icon: "checkmark.circle.fill", tint: .green)
        case .nothingToReset:
            nothingToReset = true
            banner = .init(text: "Your usage doesn't need a reset yet", icon: "info.circle.fill", tint: .accentColor)
        case .noCredit:
            if !refreshed { claimedIDs.insert(id) }
            banner = .init(text: "That reset is no longer available", icon: "exclamationmark.triangle.fill", tint: .orange)
        case .unconfirmed:
            banner = .init(text: "Your reset may still be going through. Check again in a minute.", icon: "clock.fill", tint: .accentColor)
        case .unavailableNow(let until):
            let wait = until.flatMap { Formatters.whenLabel(at: $0, mode: .relative) }
                .map { $0 == Formatters.imminent ? " Try again soon." : " Try again in \($0)." } ?? ""
            banner = .init(text: "Resets can't be used right now.\(wait)", icon: "exclamationmark.triangle.fill", tint: .orange)
        case .notNext:
            banner = .init(text: "You can't use that reset right now", icon: "exclamationmark.triangle.fill", tint: .orange)
        case .failed:
            banner = .init(text: "Couldn't reset usage. Please try again.", icon: "xmark.circle.fill", tint: .red)
        }
    }

    /// The tint + glyph for a result banner.
    struct Banner: Equatable {
        let text: String
        let icon: String
        let tint: Color
    }
}
