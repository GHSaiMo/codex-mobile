// Adapted from Multigravity's ModelSlidePickerOverlay. See ../Multigravity-LICENSE.txt.
import SwiftUI
import UIKit

@MainActor
@Observable
final class ModelSlidePickerState {
  var isPresented: Bool = false
  var isInteractiveTapMode: Bool = false
  var anchorRect: CGRect = .zero
  var containerSize: CGSize = .zero
  var isRTL = false
  var rows: [ModelPickerRow] = []
  var hoveredRowIndex: Int? = nil
  var hoveredVariantIndex: Int? = nil
  var isInRightColumn: Bool = false
  var hasEnteredMenu: Bool = false
  var activeModelID: String = ""

  private let selectionHaptic = UISelectionFeedbackGenerator()

  enum Layout {
    static let defaultRowHeight: CGFloat = 34
    static let compactRowHeight: CGFloat = 30
    static let minRowHeight: CGFloat = 24
    static let defaultRowSpacing: CGFloat = 3
    static let compactRowSpacing: CGFloat = 2
    static let cardPadding: CGFloat = 5
    static let leftCardCompactMinWidth: CGFloat = 148
    static let leftCardMinWidth: CGFloat = 186
    static let leftCardMaxWidth: CGFloat = 226
    static let rightCardWidth: CGFloat = 104
    static let compactWidthThreshold: CGFloat = 420
    static let gapBetweenButtonAndMenu: CGFloat = 8
    static let gapBetweenColumns: CGFloat = 8
    static let horizontalMargin: CGFloat = 12
    static let topSafeMargin: CGFloat = 12
    static let columnLockHysteresis: CGFloat = 6
  }

  var isCompactWidth: Bool {
    containerSize.width <= 0 || containerSize.width < Layout.compactWidthThreshold
  }

  init() {}

  func open(_ rows: [ModelPickerRow], active: ModelChoice) {
    guard !rows.isEmpty else { return }
    activeModelID = active.id
    self.rows = rows
    self.hoveredRowIndex = nil
    self.hoveredVariantIndex = nil
    self.isInRightColumn = false
    self.hasEnteredMenu = false
    self.isInteractiveTapMode = false
    self.selectionHaptic.prepare()
    withAnimation(.spring(response: 0.22, dampingFraction: 0.85)) {
      self.isPresented = true
    }
    UIImpactFeedbackGenerator(style: .medium).impactOccurred()
  }

  func dismiss() {
    withAnimation(.easeOut(duration: 0.14)) {
      isPresented = false
    }
    isInteractiveTapMode = false
    hoveredRowIndex = nil
    hoveredVariantIndex = nil
    isInRightColumn = false
    hasEnteredMenu = false
  }

  // MARK: - Geometry

  private var availableLeftHeight: CGFloat {
    if anchorRect.minY > Layout.topSafeMargin + Layout.gapBetweenButtonAndMenu + 60 {
      return anchorRect.minY - Layout.gapBetweenButtonAndMenu - Layout.topSafeMargin
    }
    if containerSize.height > 120 {
      return containerSize.height - Layout.topSafeMargin * 2
    }
    return 420
  }

  var leftRowSpacing: CGFloat {
    rows.count > 7 ? Layout.compactRowSpacing : Layout.defaultRowSpacing
  }

  var leftRowHeight: CGFloat {
    let count = max(rows.count, 1)
    let preferred = rows.count > 7 ? Layout.compactRowHeight : Layout.defaultRowHeight
    let fixedOverhead = Layout.cardPadding * 2 + CGFloat(max(0, count - 1)) * leftRowSpacing
    let maxRow = (availableLeftHeight - fixedOverhead) / CGFloat(count)
    return min(preferred, max(Layout.minRowHeight, floor(maxRow)))
  }

  var rightRowHeight: CGFloat { Layout.defaultRowHeight }
  var rightRowSpacing: CGFloat { Layout.defaultRowSpacing }

  var leftContentNeedsScroll: Bool {
    let count = max(rows.count, 1)
    let naturalHeight =
      CGFloat(count) * leftRowHeight
      + CGFloat(max(0, count - 1)) * leftRowSpacing
      + Layout.cardPadding * 2
    return naturalHeight > availableLeftHeight + 1
  }

  var leftCardSize: CGSize {
    let count = max(rows.count, 1)
    let naturalHeight =
      CGFloat(count) * leftRowHeight
      + CGFloat(max(0, count - 1)) * leftRowSpacing
      + Layout.cardPadding * 2
    let height = min(naturalHeight, availableLeftHeight)
    let maxRoomForLeft =
      containerSize.width > 0
      ? containerSize.width - Layout.rightCardWidth - Layout.gapBetweenColumns - Layout
        .horizontalMargin * 2
      : Layout.leftCardMaxWidth
    let minLeft = min(Layout.leftCardMinWidth, max(Layout.leftCardCompactMinWidth, maxRoomForLeft))
    let upperWidth = min(Layout.leftCardMaxWidth, max(minLeft, maxRoomForLeft))
    let preferredWidth = containerSize.width > 0 ? containerSize.width * 0.54 : minLeft
    let width = min(upperWidth, max(minLeft, preferredWidth))
    return CGSize(width: width, height: height)
  }

  var leftCardRect: CGRect {
    let size = leftCardSize
    let minX: CGFloat
    if isRTL {
      let minLeftX = Layout.horizontalMargin + Layout.rightCardWidth + Layout.gapBetweenColumns
      let maxLeftX = max(minLeftX, containerSize.width - size.width - Layout.horizontalMargin)
      let rawMinX = anchorRect.maxX - size.width
      minX =
        containerSize.width > 0
        ? min(max(minLeftX, rawMinX), maxLeftX)
        : max(Layout.horizontalMargin, rawMinX)
    } else {
      let maxLeftX = max(
        Layout.horizontalMargin,
        containerSize.width - size.width - Layout.rightCardWidth - Layout.gapBetweenColumns
          - Layout.horizontalMargin
      )
      minX =
        containerSize.width > 0
        ? min(max(Layout.horizontalMargin, anchorRect.minX), maxLeftX)
        : max(Layout.horizontalMargin, anchorRect.minX)
    }
    let minY = max(
      Layout.topSafeMargin, anchorRect.minY - Layout.gapBetweenButtonAndMenu - size.height)
    return CGRect(x: minX, y: minY, width: size.width, height: size.height)
  }

  func leftRowCenterY(at index: Int) -> CGFloat {
    let rawY =
      leftCardRect.minY + Layout.cardPadding + CGFloat(index) * (leftRowHeight + leftRowSpacing)
      + leftRowHeight / 2
    return min(
      max(leftCardRect.minY + leftRowHeight / 2, rawY), leftCardRect.maxY - leftRowHeight / 2)
  }

  private var availableRightHeight: CGFloat {
    if containerSize.height > Layout.topSafeMargin + 6 + 60 {
      return containerSize.height - Layout.topSafeMargin - 6
    }
    return 420
  }

  func rightContentNeedsScroll(for rowIndex: Int) -> Bool {
    guard rows.indices.contains(rowIndex), rows[rowIndex].hasSubmenu else { return false }
    let count = rows[rowIndex].variantsTopToBottom.count
    guard count > 1 else { return false }
    let naturalHeight =
      CGFloat(count) * rightRowHeight
      + CGFloat(max(0, count - 1)) * rightRowSpacing
      + Layout.cardPadding * 2
    return naturalHeight > availableRightHeight + 1
  }

  func rightCardRect(for rowIndex: Int) -> CGRect? {
    guard rows.indices.contains(rowIndex), rows[rowIndex].hasSubmenu else { return nil }
    let row = rows[rowIndex]
    let count = row.variantsTopToBottom.count
    guard count > 1 else { return nil }

    let naturalHeight =
      CGFloat(count) * rightRowHeight
      + CGFloat(max(0, count - 1)) * rightRowSpacing
      + Layout.cardPadding * 2
    let height = min(naturalHeight, availableRightHeight)
    let anchorIdx = min(max(0, row.defaultVariantIndex), count - 1)
    let anchorOffset =
      Layout.cardPadding + CGFloat(anchorIdx) * (rightRowHeight + rightRowSpacing) + rightRowHeight
      / 2
    let rawMinY = leftRowCenterY(at: rowIndex) - anchorOffset
    let maxMinY =
      containerSize.height > 0
      ? max(Layout.topSafeMargin, containerSize.height - height - 6) : rawMinY
    let minY = min(max(Layout.topSafeMargin, rawMinY), maxMinY)
    let minX =
      isRTL
      ? (leftCardRect.minX - Layout.gapBetweenColumns - Layout.rightCardWidth)
      : (leftCardRect.maxX + Layout.gapBetweenColumns)
    return CGRect(x: minX, y: minY, width: Layout.rightCardWidth, height: height)
  }

  // MARK: - Continuous Drag Hit-Testing

  func updateDrag(at point: CGPoint) {
    guard isPresented, !rows.isEmpty else { return }
    let leftRect = leftCardRect
    let rtl = isRTL

    if isInRightColumn, let rowIdx = hoveredRowIndex, let rightRect = rightCardRect(for: rowIdx) {
      let returnedToPrimary =
        rtl
        ? (point.x > leftRect.minX + Layout.columnLockHysteresis)
        : (point.x < leftRect.maxX - Layout.columnLockHysteresis)
      let outsideSubmenuX =
        rtl
        ? (point.x < rightRect.minX - 64)
        : (point.x > rightRect.maxX + 64)
      if returnedToPrimary {
        isInRightColumn = false
        // Fall through to primary column evaluation
      } else if outsideSubmenuX || point.y < rightRect.minY - 56 || point.y > rightRect.maxY + 56 {
        clearHover()
        return
      } else {
        let count = rows[rowIdx].variantsTopToBottom.count
        let localY = point.y - (rightRect.minY + Layout.cardPadding)
        let step = rightRowHeight + rightRowSpacing
        let vIdx = min(max(0, Int(floor(localY / step))), count - 1)
        if hoveredVariantIndex != vIdx {
          hoveredVariantIndex = vIdx
          selectionHaptic.selectionChanged()
        }
        return
      }
    }

    // Check if finger slid horizontally from an active multi-variant row into the effort column
    // (physically right in LTR, physically left in RTL).
    if let rowIdx = hoveredRowIndex,
      rows[rowIdx].hasSubmenu,
      let rightRect = rightCardRect(for: rowIdx)
    {
      let enteredSubmenuX =
        rtl
        ? (point.x < leftRect.minX - 2 && point.x >= rightRect.minX - 48)
        : (point.x > leftRect.maxX + 2 && point.x <= rightRect.maxX + 48)
      if enteredSubmenuX,
        point.y >= rightRect.minY - 24,
        point.y <= rightRect.maxY + 24
      {
        isInRightColumn = true
        hasEnteredMenu = true
        let count = rows[rowIdx].variantsTopToBottom.count
        let localY = point.y - (rightRect.minY + Layout.cardPadding)
        let step = rightRowHeight + rightRowSpacing
        let vIdx = min(max(0, Int(floor(localY / step))), count - 1)
        if hoveredVariantIndex != vIdx {
          hoveredVariantIndex = vIdx
          selectionHaptic.selectionChanged()
        }
        return
      }
    }

    // Primary column hit zone (generous outer tolerance, tight toward effort submenu side)
    let leftHitRect = CGRect(
      x: leftRect.minX - (rtl ? 12 : 28),
      y: leftRect.minY - 24,
      width: leftRect.width + 40,
      height: leftRect.height + 30
    )
    if leftHitRect.contains(point) {
      hasEnteredMenu = true
      isInRightColumn = false
      let localY = point.y - (leftRect.minY + Layout.cardPadding)
      let step = leftRowHeight + leftRowSpacing
      let idx = min(max(0, Int(floor(localY / step))), rows.count - 1)
      if hoveredRowIndex != idx {
        hoveredRowIndex = idx
        hoveredVariantIndex = rows[idx].defaultVariantIndex
        selectionHaptic.selectionChanged()
      } else if hoveredVariantIndex != rows[idx].defaultVariantIndex {
        hoveredVariantIndex = rows[idx].defaultVariantIndex
      }
      return
    }

    // Finger still on the trigger button: keep hovered nil so lifting enters tap mode
    if anchorRect.insetBy(dx: -16, dy: -12).contains(point) {
      isInRightColumn = false
      clearHover()
      return
    }

    isInRightColumn = false
    clearHover()
  }

  func endDrag(onSelect: (ModelChoice) -> Void) {
    guard isPresented else { return }
    if let rowIdx = hoveredRowIndex, rows.indices.contains(rowIdx) {
      let row = rows[rowIdx]
      let variantIdx: Int
      if let vIdx = hoveredVariantIndex, row.variantsTopToBottom.indices.contains(vIdx) {
        variantIdx = vIdx
      } else {
        variantIdx = min(max(0, row.defaultVariantIndex), row.variantsTopToBottom.count - 1)
      }
      if row.variantsTopToBottom.indices.contains(variantIdx) {
        let chosen = row.variantsTopToBottom[variantIdx]
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        onSelect(chosen)
      }
      dismiss()
      return
    }

    if !hasEnteredMenu {
      // User held and released on the button without sliding up: stay open for tap selection
      isInteractiveTapMode = true
    } else {
      dismiss()
    }
  }

  private func clearHover() {
    if hoveredRowIndex != nil || hoveredVariantIndex != nil {
      hoveredRowIndex = nil
      hoveredVariantIndex = nil
    }
  }
}

struct ModelSlidePickerOverlay: View {
  @Environment(\.layoutDirection) private var layoutDirection
  @Environment(\.scenePhase) private var scenePhase
  @Bindable var state: ModelSlidePickerState
  var isRunning: Bool = false
  let onSelectModel: (ModelChoice) -> Void

  var body: some View {
    if state.isPresented {
      ZStack(alignment: .topLeading) {
        // Keep ZStack origin aligned 1:1 with "chatRoot" (without expanding into safe areas)
        Color.clear
          .frame(maxWidth: .infinity, maxHeight: .infinity)
          .background(
            Color.black.opacity(state.isInteractiveTapMode ? 0.08 : 0.03)
              .ignoresSafeArea()
          )
          .contentShape(Rectangle())
          .onTapGesture {
            state.dismiss()
          }

        // Primary menu in the order provided by the current App Server.
        let isRTL = layoutDirection == .rightToLeft
        let leftRect = state.leftCardRect
        if isRunning {
          HStack(spacing: 5) {
            Image(systemName: "clock.arrow.circlepath")
              .font(.system(size: 10.5, weight: .semibold))
            Text("运行中 · 切换下轮生效")
              .font(.system(size: 11, weight: .medium))
          }
          .environment(\.layoutDirection, layoutDirection)
          .foregroundColor(.orange)
          .padding(.horizontal, 10)
          .padding(.vertical, 4)
          .background(cardSurface(tint: .orange))
          .clipShape(Capsule())
          .overlay(Capsule().stroke(Color.orange.opacity(0.28), lineWidth: 0.8))
          .position(x: leftRect.midX, y: max(18, leftRect.minY - 16))
          .allowsHitTesting(false)
          .transition(.opacity)
        }
        leftColumnCard(size: leftRect.size)
          .environment(\.layoutDirection, layoutDirection)
          .position(x: leftRect.midX, y: leftRect.midY)
          .transition(
            .asymmetric(
              insertion: .opacity.combined(
                with: .scale(scale: 0.94, anchor: isRTL ? .bottomTrailing : .bottomLeading)),
              removal: .opacity
            )
          )

        // Effort column: Thinking intensity None..Ultra (top to bottom)
        if let hoveredIdx = state.hoveredRowIndex,
          state.rows.indices.contains(hoveredIdx),
          let rightRect = state.rightCardRect(for: hoveredIdx)
        {
          let row = state.rows[hoveredIdx]
          rightColumnCard(for: row, rowIndex: hoveredIdx, size: rightRect.size)
            .environment(\.layoutDirection, layoutDirection)
            .position(x: rightRect.midX, y: rightRect.midY)
            .transition(
              .opacity.combined(with: .scale(scale: 0.95, anchor: isRTL ? .trailing : .leading)))
        }
      }
      .environment(\.layoutDirection, .leftToRight)
      .zIndex(500)
    }
  }

  @ViewBuilder
  private func leftColumnCard(size: CGSize) -> some View {
    let content = VStack(alignment: .leading, spacing: state.leftRowSpacing) {
      ForEach(Array(state.rows.enumerated()), id: \.element.id) { index, row in
        let rowColor = Color.indigo
        let isHovered = state.hoveredRowIndex == index
        let isCurrentActive =
          row.variantsTopToBottom.contains(where: {
            $0.id.caseInsensitiveCompare(state.activeModelID) == .orderedSame
          })
          || state.activeModelID.lowercased().hasPrefix(row.id.lowercased() + "\u{1f}")

        Button {
          if !row.hasSubmenu, let only = row.variantsTopToBottom.first {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            onSelectModel(only)
            state.dismiss()
          } else if state.hoveredRowIndex == index {
            // Second tap on same family picks the model default
            let defIdx = min(max(0, row.defaultVariantIndex), row.variantsTopToBottom.count - 1)
            if row.variantsTopToBottom.indices.contains(defIdx) {
              UIImpactFeedbackGenerator(style: .light).impactOccurred()
              onSelectModel(row.variantsTopToBottom[defIdx])
              state.dismiss()
            }
          } else {
            UISelectionFeedbackGenerator().selectionChanged()
            state.hoveredRowIndex = index
            state.hoveredVariantIndex = row.defaultVariantIndex
          }
        } label: {
          HStack(spacing: 6) {
            if isCurrentActive {
              Image(systemName: "checkmark")
                .font(.system(size: 11, weight: .bold))
                .foregroundColor(rowColor)
            }
            let displayTitle = row.title
            Text(displayTitle)
              .font(
                .system(
                  size: state.leftRowHeight < 29 ? 12.5 : 13.5,
                  weight: (isHovered || isCurrentActive) ? .semibold : .medium)
              )
              .foregroundColor(rowColor)
              .lineLimit(1)
              .minimumScaleFactor(0.8)
            Spacer(minLength: 4)
            if row.hasSubmenu {
              Image(systemName: "chevron.right").flipsForRightToLeftLayoutDirection(true)
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundColor(rowColor.opacity(isHovered ? 0.95 : 0.65))
            }
          }
          .padding(.horizontal, 10)
          .frame(maxWidth: .infinity)
          .frame(height: state.leftRowHeight)
          .contentShape(Rectangle())
          .background(
            rowBackground(color: rowColor, isHovered: isHovered, isCurrentActive: isCurrentActive)
          )
          .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
          .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
              .stroke(
                rowBorderColor(
                  color: rowColor, isHovered: isHovered, isCurrentActive: isCurrentActive),
                lineWidth: isHovered ? 1.25 : 1)
          )
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("model.row.\(index)")
      }
    }
    .padding(ModelSlidePickerState.Layout.cardPadding)

    Group {
      if state.leftContentNeedsScroll {
        ScrollView(.vertical, showsIndicators: false) {
          content
        }
      } else {
        content
      }
    }
    .frame(width: size.width, height: size.height)
    .background(cardSurface(tint: nil))
    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    .overlay(
      RoundedRectangle(cornerRadius: 12, style: .continuous)
        .stroke(Color.primary.opacity(0.14), lineWidth: 1)
    )
    .shadow(color: Color.black.opacity(0.14), radius: 14, x: 0, y: 6)
  }

  @ViewBuilder
  private func rightColumnCard(for row: ModelPickerRow, rowIndex: Int, size: CGSize) -> some View {
    let rowColor = Color.indigo
    let needsScroll = state.rightContentNeedsScroll(for: rowIndex)
    let content = VStack(alignment: .leading, spacing: state.rightRowSpacing) {
      ForEach(Array(row.variantsTopToBottom.enumerated()), id: \.element.id) { vIdx, variant in
        let isHovered = state.hoveredRowIndex == rowIndex && state.hoveredVariantIndex == vIdx
        let isCurrentActive = variant.id.caseInsensitiveCompare(state.activeModelID) == .orderedSame
        let label = variant.effortLabel

        Button {
          UIImpactFeedbackGenerator(style: .light).impactOccurred()
          onSelectModel(variant)
          state.dismiss()
        } label: {
          HStack(spacing: 4) {
            Text(label)
              .font(
                .system(size: 13.5, weight: (isHovered || isCurrentActive) ? .semibold : .medium)
              )
              .foregroundColor(rowColor)
              .lineLimit(1)
              .minimumScaleFactor(0.85)
            Spacer(minLength: 2)
            if isCurrentActive {
              Image(systemName: "checkmark")
                .font(.system(size: 10.5, weight: .bold))
                .foregroundColor(rowColor)
            }
          }
          .padding(.horizontal, 10)
          .frame(maxWidth: .infinity)
          .frame(height: state.rightRowHeight)
          .contentShape(Rectangle())
          .background(
            rowBackground(color: rowColor, isHovered: isHovered, isCurrentActive: isCurrentActive)
          )
          .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
          .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
              .stroke(
                rowBorderColor(
                  color: rowColor, isHovered: isHovered, isCurrentActive: isCurrentActive),
                lineWidth: isHovered ? 1.25 : 1)
          )
        }
        .buttonStyle(.plain).accessibilityIdentifier("model.effort." + variant.effort)
      }
    }
    .padding(ModelSlidePickerState.Layout.cardPadding)

    Group {
      if needsScroll {
        ScrollView(.vertical, showsIndicators: false) {
          content
        }
        .frame(width: size.width, height: size.height)
      } else {
        content
          .frame(width: size.width)
      }
    }
    .background(cardSurface(tint: rowColor))
    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    .overlay(
      RoundedRectangle(cornerRadius: 12, style: .continuous)
        .stroke(rowColor.opacity(0.35), lineWidth: 1)
    )
    .shadow(color: Color.black.opacity(0.14), radius: 14, x: 0, y: 6)
  }

  @ViewBuilder
  private func cardSurface(tint: Color?) -> some View {
    ZStack {
      Rectangle().fill(.ultraThinMaterial)
      Color(uiColor: .systemBackground).opacity(0.80)
      if let tint {
        tint.opacity(0.08)
      }
    }
  }

  private func rowBackground(color: Color, isHovered: Bool, isCurrentActive: Bool) -> Color {
    if isHovered {
      return color.opacity(0.24)
    }
    if isCurrentActive {
      return color.opacity(0.11)
    }
    return Color.clear
  }

  private func rowBorderColor(color: Color, isHovered: Bool, isCurrentActive: Bool) -> Color {
    if isHovered {
      return color.opacity(0.80)
    }
    if isCurrentActive {
      return color.opacity(0.42)
    }
    return Color.clear
  }
}

struct ModelChip: View {
  @ObservedObject var chat: Conversation
  @EnvironmentObject private var deck: ModelDeck
  @Environment(ModelSlidePickerState.self) private var picker
  @Environment(\.layoutDirection) private var direction
  @State private var pressing = false
  let enabled: Bool
  let fallback: () -> Void
  var body: some View {
    let active = deck.active(chat)
    let special = ["xhigh", "ultra", "max", "persistent"].contains(active.effort.lowercased())
    let tint = Color.indigo
    Text(verbatim: deck.label(active))
      .font(.system(size: 13, weight: special ? .semibold : .medium)).foregroundColor(tint)
      .lineLimit(1)
      .padding(.horizontal, 11).frame(height: 32).background(tint.opacity(0.1))
      .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
      .overlay {
        RoundedRectangle(cornerRadius: 10, style: .continuous)
          .strokeBorder(
            special
              ? AnyShapeStyle(
                LinearGradient(
                  colors: [
                    Color(red: 0.23, green: 0.51, blue: 0.96),
                    Color(red: 0.02, green: 0.71, blue: 0.83),
                    Color.indigo,
                    Color(red: 0.23, green: 0.51, blue: 0.96),
                  ], startPoint: .topLeading,
                  endPoint: .bottomTrailing)) : AnyShapeStyle(tint.opacity(0.25)),
            lineWidth: special ? 1.5 : 1)
      }
      .scaleEffect(pressing ? 0.96 : 1).animation(.easeOut(duration: 0.12), value: pressing)
      .contentShape(Rectangle())
      .onGeometryChange(for: CGRect.self) {
        $0.frame(in: .named("chatRoot")).integral
      } action: { frame in
        picker.anchorRect = frame
      }
      .overlay {
        if enabled && !chat.busy {
          ChipLongPressSlideGestureOverlay(
            minimumPressDuration: 0.22, anchorRectProvider: { picker.anchorRect },
            onPressingChanged: { pressing = $0 },
            onTap: { toggle(active) },
            onLongPressBegan: { point in
              guard !deck.rows.isEmpty else {
                fallback()
                return
              }
              picker.isRTL = direction == .rightToLeft
              picker.open(deck.rows, active: active)
              picker.updateDrag(at: point)
            },
            onLongPressChanged: { picker.updateDrag(at: $0) },
            onLongPressEnded: { picker.endDrag(onSelect: chat.selectModel) },
            onLongPressCancelled: { picker.dismiss() })
        }
      }
      .accessibilityElement(children: .ignore).accessibilityAddTraits(.isButton)
      .accessibilityIdentifier("model.chip").accessibilityLabel("切换模型，当前 \(deck.label(active))")
      .accessibilityHint("轻点切换常用模型，长按上滑选择模型，向右滑选择推理强度")
      .accessibilityAction { toggle(active) }.accessibilityAction(named: "选择全部模型") {
        if enabled && !chat.busy { fallback() }
      }
  }
  private func toggle(_ active: ModelChoice) {
    guard enabled, !chat.busy else { return }
    if picker.isPresented {
      picker.dismiss()
      return
    }
    guard let next = deck.next(after: active) else {
      fallback()
      return
    }
    UISelectionFeedbackGenerator().selectionChanged()
    chat.selectModel(next)
  }
}

extension Conversation {
  func selectModel(_ choice: ModelChoice) {
    guard !busy, !denied else { return }
    model = choice.model
    effort = choice.effort
  }
}

struct ModelMenu: ViewModifier {
  @ObservedObject var chat: Conversation
  @State private var state = ModelSlidePickerState()
  @Environment(\.scenePhase) private var phase
  func body(content: Content) -> some View {
    content.frame(maxWidth: .infinity, maxHeight: .infinity)
      .environment(state)
      .overlay(alignment: .topLeading) {
        ModelSlidePickerOverlay(state: state, isRunning: chat.live, onSelectModel: chat.selectModel)
      }
      .coordinateSpace(name: "chatRoot")
      .onGeometryChange(for: CGSize.self) {
        $0.size
      } action: {
        state.containerSize = $0
      }
      .onChange(of: phase) { _, value in if value != .active { state.dismiss() } }
      .onChange(of: chat.denied) { _, value in if value { state.dismiss() } }
      .onDisappear { state.dismiss() }
  }
}
