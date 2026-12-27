// Adapted from Multigravity for iOS. See ../Multigravity-LICENSE.txt.
import SwiftUI

// MARK: - Below-Header Clipped Accordion Reveal Container

/// Clips expandable accordion content strictly below its header using an animatable
/// height-reveal `Layout` (avoiding SwiftUI `VStack` conditional-removal drift over
/// or above the header row), while keeping collapsed content lazily unmounted.
private struct AccordionRevealLayout: Layout {
  var progress: CGFloat

  var animatableData: CGFloat {
    get { progress }
    set { progress = newValue }
  }

  func sizeThatFits(
    proposal: ProposedViewSize,
    subviews: Subviews,
    cache: inout ()
  ) -> CGSize {
    let clamped = min(max(progress, 0), 1)
    guard let subview = subviews.first else {
      return CGSize(width: proposal.width ?? 0, height: 0)
    }
    if clamped <= 0.0001, let width = proposal.width {
      return CGSize(width: width, height: 0)
    }
    let ideal = subview.sizeThatFits(
      ProposedViewSize(width: proposal.width, height: nil)
    )
    return CGSize(
      width: proposal.width ?? ideal.width,
      height: ideal.height * clamped
    )
  }

  func placeSubviews(
    in bounds: CGRect,
    proposal: ProposedViewSize,
    subviews: Subviews,
    cache: inout ()
  ) {
    guard let subview = subviews.first else { return }
    subview.place(
      at: CGPoint(x: bounds.minX, y: bounds.minY),
      anchor: .topLeading,
      proposal: ProposedViewSize(width: bounds.width, height: nil)
    )
  }
}

struct AccordionRevealContainer<Content: View>: View {
  let isExpanded: Bool
  let topSpacing: CGFloat
  let animation: Animation
  @ViewBuilder let content: () -> Content

  @State private var isMounted: Bool
  @State private var revealProgress: CGFloat
  @State private var transitionGen: Int = 0
  @State private var pendingRevealWork: DispatchWorkItem? = nil
  @State private var unmountTask: Task<Void, Never>? = nil

  init(
    isExpanded: Bool,
    topSpacing: CGFloat = 0,
    animation: Animation = .spring(response: 0.26, dampingFraction: 1.0),
    @ViewBuilder content: @escaping () -> Content
  ) {
    self.isExpanded = isExpanded
    self.topSpacing = topSpacing
    self.animation = animation
    self.content = content
    self._isMounted = State(initialValue: isExpanded)
    self._revealProgress = State(initialValue: isExpanded ? 1 : 0)
  }

  var body: some View {
    Group {
      if isMounted {
        AccordionRevealLayout(progress: revealProgress) {
          content()
            .padding(.top, topSpacing)
            .frame(maxWidth: .infinity, alignment: .topLeading)
        }
        .opacity(Double(min(max(revealProgress * 1.35, 0), 1)))
        .clipped()
        .allowsHitTesting(isExpanded)
      }
    }
    .onAppear {
      guard transitionGen == 0 else { return }
      var tx = Transaction()
      tx.disablesAnimations = true
      withTransaction(tx) {
        if isExpanded {
          if !isMounted { isMounted = true }
          if revealProgress != 1 { revealProgress = 1 }
        } else {
          if revealProgress != 0 { revealProgress = 0 }
          if isMounted { isMounted = false }
        }
      }
    }
    .onChange(of: isExpanded) { _, expanded in
      transitionGen &+= 1
      let gen = transitionGen
      pendingRevealWork?.cancel()
      pendingRevealWork = nil
      unmountTask?.cancel()
      unmountTask = nil

      if expanded {
        if !isMounted {
          var tx = Transaction()
          tx.disablesAnimations = true
          withTransaction(tx) {
            isMounted = true
            revealProgress = 0
          }
          let work = DispatchWorkItem {
            guard gen == transitionGen else { return }
            withAnimation(animation) {
              revealProgress = 1
            }
          }
          pendingRevealWork = work
          DispatchQueue.main.async(execute: work)
        } else {
          withAnimation(animation) {
            revealProgress = 1
          }
        }
      } else {
        withAnimation(animation) {
          revealProgress = 0
        }
        unmountTask = Task { @MainActor in
          try? await Task.sleep(nanoseconds: 340_000_000)
          guard !Task.isCancelled, gen == transitionGen else { return }
          var tx = Transaction()
          tx.disablesAnimations = true
          withTransaction(tx) {
            isMounted = false
          }
        }
      }
    }
    .onDisappear {
      pendingRevealWork?.cancel()
      pendingRevealWork = nil
      unmountTask?.cancel()
      unmountTask = nil
    }
  }
}

// MARK: - 2×2 Pulsing 4-Dot Spinner (Matches Desktop Antigravity `$vc`)

struct StepPlanDotSpinner: View {
  var size: CGFloat = 15
  private let dotOffsets: [Double] = [0.0, 0.2, 0.4, 0.6]
  private let period: Double = 1.4

  init(size: CGFloat = 15) {
    self.size = size
  }

  var body: some View {
    let dotSize = max(3.0, (size / 4.0).rounded())
    let gap = max(2.0, (size / 7.5).rounded())
    TimelineView(.animation(minimumInterval: 1.0 / 15.0)) { context in
      let t = context.date.timeIntervalSinceReferenceDate
      VStack(spacing: gap) {
        HStack(spacing: gap) {
          dotView(time: t, offset: dotOffsets[0], dotSize: dotSize)
          dotView(time: t, offset: dotOffsets[1], dotSize: dotSize)
        }
        HStack(spacing: gap) {
          dotView(time: t, offset: dotOffsets[2], dotSize: dotSize)
          dotView(time: t, offset: dotOffsets[3], dotSize: dotSize)
        }
      }
      .frame(width: size, height: size)
    }
  }

  private func dotView(time: TimeInterval, offset: Double, dotSize: CGFloat) -> some View {
    let phase =
      ((time - offset).truncatingRemainder(dividingBy: period) + period)
      .truncatingRemainder(dividingBy: period) / period
    // Smooth ease-in-out pulse matching CSS agentStateDot
    let wave = 0.5 - 0.5 * cos(phase * 2.0 * .pi)
    let alpha = 0.26 + 0.62 * wave
    return Circle()
      .fill(Color.primary.opacity(alpha))
      .frame(width: dotSize, height: dotSize)
  }
}

// MARK: - Compact Circular Progress Ring (Matches Desktop Antigravity `lSc`)

struct StepPlanProgressRing: View {
  let done: Int
  let total: Int
  var size: CGFloat = 13

  init(done: Int, total: Int, size: CGFloat = 13) {
    self.done = done
    self.total = total
    self.size = size
  }

  private var ratio: CGFloat {
    guard total > 0 else { return 0 }
    return min(1, max(0, CGFloat(done) / CGFloat(total)))
  }

  var body: some View {
    ZStack {
      Circle()
        .stroke(Color.secondary.opacity(0.25), lineWidth: 1.8)
      Circle()
        .trim(from: 0, to: ratio)
        .stroke(
          Color.secondary,
          style: StrokeStyle(lineWidth: 1.8, lineCap: .round)
        )
        .rotationEffect(.degrees(-90))
    }
    .frame(width: size, height: size)
  }
}

struct PlanStep: Codable, Equatable {
  let step, status: String
  var title: String { step }
}
struct StepPlanCardView: View {
  let steps: [PlanStep]
  let running: Bool
  @State private var override: Bool?
  var active: Bool { running && steps.contains { $0.status != "completed" } }
  var hasInProgressStep: Bool { steps.contains { $0.status == "inProgress" } }
  var isCardExpanded: Bool { override ?? active }
  var chipLabel: String {
    String(localized: "\(steps.filter { $0.status == "completed" }.count)/\(steps.count) 步")
  }
  func togglePlanExpanded() {
    UIImpactFeedbackGenerator(style: .light).impactOccurred()
    withAnimation(.spring(response: 0.28, dampingFraction: 1)) { override = !isCardExpanded }
  }
  var body: some View {
    let expanded = isCardExpanded
    let showRunningSpinner = active && hasInProgressStep
    VStack(alignment: .leading, spacing: 0) {
      Button(action: togglePlanExpanded) {
        HStack(spacing: 6) {
          if showRunningSpinner {
            StepPlanDotSpinner(size: 13)
          } else {
            StepPlanProgressRing(
              done: steps.filter { $0.status == "completed" }.count, total: steps.count)
          }
          Text(chipLabel)
            .font(.system(size: 12.5, weight: .medium).monospacedDigit())
            .foregroundColor(expanded ? .primary : .secondary)
          Image(systemName: expanded ? "chevron.up" : "chevron.down").font(
            .system(size: 9.5, weight: .semibold)
          )
          .foregroundColor(.secondary.opacity(0.7))
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5.5)
        .background(Color(uiColor: .tertiarySystemBackground))
        .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        .overlay(
          RoundedRectangle(cornerRadius: 9, style: .continuous)
            .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.7)
        )
      }
      .buttonStyle(.plain).accessibilityIdentifier("review.expandplan")
      .zIndex(2)

      AccordionRevealContainer(isExpanded: expanded, topSpacing: 6) {
        checklistCard(isRunning: showRunningSpinner)
      }
      .zIndex(1)
    }
    .frame(maxWidth: .infinity, alignment: .topLeading)
    .onChange(of: active) { _, _ in override = nil }
  }
  private func checklistCard(isRunning: Bool) -> some View {
    VStack(alignment: .leading, spacing: 9) {
      ForEach(Array(steps.enumerated()), id: \.offset) { _, item in
        HStack(alignment: .top, spacing: 10) {
          statusIcon(for: item.status, isRunning: isRunning)
            .frame(width: 16, height: 18, alignment: .center)

          Text(verbatim: item.title)
            .font(.system(size: 13.5, weight: item.status == "inProgress" ? .medium : .regular))
            .foregroundColor(titleColor(for: item.status))
            .strikethrough(item.status == "skipped", color: .secondary)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
      }
    }
    .padding(.horizontal, 14)
    .padding(.vertical, 11)
    .background(Color(uiColor: .secondarySystemBackground).opacity(0.75))
    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    .overlay(
      RoundedRectangle(cornerRadius: 12, style: .continuous)
        .strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.9)
    )
  }

  @ViewBuilder
  private func statusIcon(for status: String, isRunning: Bool) -> some View {
    switch status {
    case "completed":
      Image(systemName: "checkmark.circle")
        .font(.system(size: 14.5, weight: .regular))
        .foregroundColor(.secondary)
    case "failed":
      Image(systemName: "exclamationmark.circle")
        .font(.system(size: 14.5, weight: .medium))
        .foregroundColor(.red)
    case "inProgress":
      if isRunning {
        StepPlanDotSpinner(size: 14)
      } else {
        Image(systemName: "pause.circle")
          .font(.system(size: 14, weight: .regular))
          .foregroundColor(.secondary)
      }
    case "skipped":
      Image(systemName: "circle.dashed")
        .font(.system(size: 14.5, weight: .regular))
        .foregroundColor(.secondary.opacity(0.6))
    default:
      Image(systemName: "circle")
        .font(.system(size: 14.5, weight: .regular))
        .foregroundColor(.secondary.opacity(0.75))
    }
  }

  private func titleColor(for status: String) -> Color {
    switch status {
    case "completed", "skipped":
      return .secondary
    case "pending":
      return .primary.opacity(0.85)
    default:
      return .primary
    }
  }
}
