// Adapted from Multigravity for iOS. See ../Multigravity-LICENSE.txt.
import AVFoundation
import SwiftUI
import UIKit

@MainActor
@Observable
final class HostPickerState {
  var isPresented: Bool = false
  var isInteractiveTapMode: Bool = false
  /// Anchor rect of the Hero title in the overlay's own coordinate space (top-left origin).
  var anchorRect: CGRect = .zero
  var containerSize: CGSize = .zero
  var columnRect: CGRect? = nil
  /// Explicit alignment hint from caller (e.g. collapsed centered inline title, including iPad split sidebar).
  var preferCenteredAnchor: Bool = false
  /// 0..<profiles.count = host row, profiles.count = "+ 添加主机" row
  var hoveredRowIndex: Int? = nil
  var hasEnteredMenu: Bool = false

  private let selectionHaptic = UISelectionFeedbackGenerator()

  enum Layout {
    static let hostRowHeight: CGFloat = 46
    static let addRowHeight: CGFloat = 42
    static let rowSpacing: CGFloat = 4
    static let dividerBlockHeight: CGFloat = 9
    static let cardPadding: CGFloat = 6
    static let cardMinWidth: CGFloat = 272
    static let cardMaxWidth: CGFloat = 340
    static let horizontalMargin: CGFloat = 14
    static let gapBelowTitle: CGFloat = 8
    static let bottomSafeMargin: CGFloat = 28
  }

  init() {}

  var isCenteredAnchor: Bool {
    if preferCenteredAnchor {
      return true
    }
    return containerSize.width > 0
      && abs(anchorRect.midX - containerSize.width / 2) < 48
      && anchorRect.minX > 44
  }

  func open(anchorRect: CGRect, centered: Bool = true, columnRect: CGRect? = nil) {
    self.anchorRect = anchorRect
    self.columnRect = columnRect
    self.preferCenteredAnchor = centered
    self.hoveredRowIndex = nil
    self.hasEnteredMenu = false
    self.isInteractiveTapMode = false
    self.selectionHaptic.prepare()
    withAnimation(.spring(response: 0.22, dampingFraction: 0.85)) {
      self.isPresented = true
    }
    UIImpactFeedbackGenerator(style: .medium).impactOccurred()

  }

  func openInteractive(
    anchorRect: CGRect, containerSize: CGSize? = nil, centered: Bool = true,
    columnRect: CGRect? = nil
  ) {
    if let containerSize, containerSize.width > 0, containerSize.height > 0 {
      self.containerSize = containerSize
    }
    self.anchorRect = anchorRect
    self.columnRect = columnRect
    self.preferCenteredAnchor = centered
    self.hoveredRowIndex = nil
    self.hasEnteredMenu = false
    self.isInteractiveTapMode = true
    withAnimation(.spring(response: 0.22, dampingFraction: 0.85)) {
      self.isPresented = true
    }
    UIImpactFeedbackGenerator(style: .light).impactOccurred()

  }

  func dismiss() {
    withAnimation(.easeOut(duration: 0.14)) {
      isPresented = false
    }
    isInteractiveTapMode = false
    hoveredRowIndex = nil
    hasEnteredMenu = false
  }

  func cardWidth() -> CGFloat {
    let refWidth: CGFloat
    if let col = columnRect, col.width > 0 {
      refWidth = col.width
    } else if containerSize.width > 0 {
      refWidth = containerSize.width
    } else {
      return Layout.cardMaxWidth
    }
    let available = max(180, refWidth - Layout.horizontalMargin * 2)
    return min(
      Layout.cardMaxWidth, max(min(Layout.cardMinWidth, available), min(available, refWidth * 0.85))
    )
  }

  func cardHeight(profileCount: Int) -> CGFloat {
    let hostCount = max(0, profileCount)
    let hostsHeight =
      CGFloat(hostCount) * Layout.hostRowHeight
      + CGFloat(max(0, hostCount - 1)) * Layout.rowSpacing
    let dividerPart = hostCount > 0 ? Layout.dividerBlockHeight : 0
    let natural = Layout.cardPadding * 2 + hostsHeight + dividerPart + Layout.addRowHeight
    let maxAvail =
      containerSize.height > 160
      ? max(
        160,
        containerSize.height - (anchorRect.maxY + Layout.gapBelowTitle) - Layout.bottomSafeMargin)
      : 440
    return min(natural, maxAvail)
  }

  func cardRect(profileCount: Int) -> CGRect {
    let width = cardWidth()
    let height = cardHeight(profileCount: profileCount)

    let boundsMinX: CGFloat
    let boundsMaxX: CGFloat
    let centerX: CGFloat
    if let col = columnRect, col.width > 0 {
      boundsMinX = col.minX + Layout.horizontalMargin
      boundsMaxX = max(boundsMinX, col.maxX - width - Layout.horizontalMargin)
      centerX = col.midX
    } else {
      boundsMinX = Layout.horizontalMargin
      boundsMaxX =
        containerSize.width > 0
        ? max(Layout.horizontalMargin, containerSize.width - width - Layout.horizontalMargin)
        : boundsMinX
      centerX =
        isCenteredAnchor
        ? anchorRect.midX
        : (containerSize.width > 0 ? containerSize.width / 2 : anchorRect.midX)
    }
    let rawMinX = centerX - width / 2
    let minX = min(max(boundsMinX, rawMinX), boundsMaxX)

    let preferredY = max(54, anchorRect.maxY + Layout.gapBelowTitle)
    let maxMinY =
      containerSize.height > 0
      ? max(54, containerSize.height - height - Layout.bottomSafeMargin)
      : preferredY
    let minY = min(preferredY, maxMinY)

    return CGRect(x: minX, y: minY, width: width, height: height)
  }

  func updateDrag(at point: CGPoint, profileCount: Int) {
    guard isPresented else { return }
    let rect = cardRect(profileCount: profileCount)

    // Match rows purely by vertical height even when the finger slides outside the card
    // horizontally, so one-handed slide-down never obscures host names.
    let verticalTop = max(anchorRect.maxY + 4, rect.minY - 2)
    let verticalBottom = rect.maxY + 20

    // Finger still resting on/above the title trigger or moved outside the vertical menu band
    guard point.y >= verticalTop && point.y <= verticalBottom else {
      if hoveredRowIndex != nil {
        hoveredRowIndex = nil
      }
      return
    }

    hasEnteredMenu = true
    let localY = point.y - (rect.minY + Layout.cardPadding)
    let hostCount = max(0, profileCount)
    let hostsTotalHeight =
      CGFloat(hostCount) * Layout.hostRowHeight
      + CGFloat(max(0, hostCount - 1)) * Layout.rowSpacing

    let targetIdx: Int
    if hostCount == 0 {
      targetIdx = 0
    } else if localY < hostsTotalHeight + Layout.dividerBlockHeight * 0.45 {
      let step = Layout.hostRowHeight + Layout.rowSpacing
      targetIdx = min(max(0, Int(floor(max(0, localY) / step))), hostCount - 1)
    } else {
      targetIdx = hostCount
    }

    if hoveredRowIndex != targetIdx {
      hoveredRowIndex = targetIdx
      selectionHaptic.selectionChanged()
    }
  }

  func endDrag(
    profiles: [Device],
    onSelectProfile: (Device) -> Void,
    onAddGateway: () -> Void
  ) {
    guard isPresented else { return }
    if let idx = hoveredRowIndex {
      UIImpactFeedbackGenerator(style: .light).impactOccurred()
      if idx == profiles.count {
        dismiss()
        onAddGateway()
        return
      } else if profiles.indices.contains(idx) {
        let target = profiles[idx]
        dismiss()
        onSelectProfile(target)
        return
      }
    }

    if !hasEnteredMenu {
      isInteractiveTapMode = true
    } else {
      dismiss()
    }
  }
}

struct HostSlidePicker: View {
  let state: HostPickerState
  let hosts: PairedHosts
  let actions: HostActions
  let current: Snapshot?
  @ObservedObject private var summaryCache = HostSummaryCache.shared
  @State private var edit = HostEdits()
  @State private var lastActiveID: String?
  @State private var switchBannerText: String?
  @State private var switchBannerTask: Task<Void, Never>?

  var body: some View {
    ZStack {
      if state.isPresented {
        let profiles = hosts.devices
        let rect = state.cardRect(profileCount: profiles.count)

        ZStack(alignment: .topLeading) {
          Color.black
            .opacity(state.isInteractiveTapMode ? 0.10 : 0.04)
            .ignoresSafeArea()
            .contentShape(Rectangle())
            .onTapGesture {
              state.dismiss()
            }

          popoverCard(profiles: profiles, size: rect.size)
            .allowsHitTesting(state.isInteractiveTapMode)
            .transition(
              .asymmetric(
                insertion: .opacity.combined(
                  with: .scale(scale: 0.94, anchor: .top)
                ),
                removal: .opacity
              )
            )
            .offset(x: rect.minX, y: rect.minY)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .ignoresSafeArea()
        .allowsHitTesting(state.isPresented)
        .accessibilityAddTraits(.isModal)
        .accessibilityAction(.escape) { state.dismiss() }
        .zIndex(550)
      }

      if let banner = switchBannerText {
        VStack {
          HStack(spacing: 6) {
            Image(systemName: "checkmark.circle.fill")
              .font(.system(size: 13, weight: .semibold))
              .foregroundStyle(.indigo)
            Text(banner)
              .font(.system(size: 13, weight: .semibold))
              .foregroundStyle(.primary)
              .lineLimit(1)
          }
          .padding(.horizontal, 14)
          .padding(.vertical, 8)
          .mgyGlassCapsule(interactive: false)
          .shadow(color: Color.black.opacity(0.14), radius: 10, x: 0, y: 4)
          .padding(.top, 10)
          Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .allowsHitTesting(false)
        .transition(.move(edge: .top).combined(with: .opacity))
        .zIndex(560)
      }
    }
    .animation(.spring(response: 0.28, dampingFraction: 0.86), value: switchBannerText)
    .onAppear {
      lastActiveID = hosts.activeID
      if let current, let activeID = hosts.activeID {
        summaryCache.record(current, for: activeID)
      }
    }
    .onChange(of: current) { _, next in
      if let next, let activeID = hosts.activeID {
        summaryCache.record(next, for: activeID)
      }
    }
    .onChange(of: state.isPresented) { _, presented in
      if presented {
        Task { await summaryCache.refreshInactive(hosts: hosts, force: true) }
      }
    }
    .onChange(of: hosts.activeID) { _, nextID in
      defer { lastActiveID = nextID }
      guard let prev = lastActiveID, let nextID, prev != nextID,
        let device = hosts.devices.first(where: { $0.id == nextID })
      else { return }
      switchBannerTask?.cancel()
      switchBannerText = String(localized: "已切换至 \(device.displayName)")
      switchBannerTask = Task {
        try? await Task.sleep(for: .milliseconds(1800))
        guard !Task.isCancelled else { return }
        switchBannerText = nil
      }
    }
    .onDisappear {
      switchBannerTask?.cancel()
      switchBannerTask = nil
    }
    .modifier(HostDialogs(actions: actions, edit: $edit))
  }

  @ViewBuilder
  private func popoverCard(profiles: [Device], size: CGSize) -> some View {
    let hostCount = profiles.count
    let naturalHeight =
      HostPickerState.Layout.cardPadding * 2
      + CGFloat(hostCount) * HostPickerState.Layout.hostRowHeight
      + CGFloat(max(0, hostCount - 1)) * HostPickerState.Layout.rowSpacing
      + (hostCount > 0 ? HostPickerState.Layout.dividerBlockHeight : 0)
      + HostPickerState.Layout.addRowHeight
    let needsScroll = naturalHeight > size.height + 1

    let content = VStack(alignment: .leading, spacing: 0) {
      VStack(alignment: .leading, spacing: HostPickerState.Layout.rowSpacing) {
        ForEach(Array(profiles.enumerated()), id: \.element.id) { index, profile in
          hostRow(profile: profile, index: index)
        }
      }

      if !profiles.isEmpty {
        Rectangle()
          .fill(Color.primary.opacity(0.09))
          .frame(height: 0.75)
          .padding(.horizontal, 6)
          .padding(.vertical, 4)
      }

      addGatewayRow(index: profiles.count)
    }
    .padding(HostPickerState.Layout.cardPadding)

    Group {
      if needsScroll {
        ScrollView(.vertical, showsIndicators: false) {
          content
        }
      } else {
        content
      }
    }
    .frame(width: size.width, height: size.height)
    .background(cardSurface)
    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    .overlay(
      RoundedRectangle(cornerRadius: 14, style: .continuous)
        .stroke(Color.primary.opacity(0.14), lineWidth: 1)
    )
    .shadow(color: Color.black.opacity(0.16), radius: 16, x: 0, y: 8)
  }

  @ViewBuilder
  private func hostRow(profile: Device, index: Int) -> some View {
    let isActive = hosts.activeID == profile.id
    let isHovered = state.hoveredRowIndex == index
    let platform =
      isActive
      ? (current?.platform ?? summaryCache.summary(for: profile.id)?.platform)
      : summaryCache.summary(for: profile.id)?.platform
    let iconName = HostSummaryCache.platformIconName(for: platform)

    HStack(spacing: 6) {
      Button {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        state.dismiss()
        actions.select(profile)
      } label: {
        HStack(spacing: 8) {
          ZStack {
            RoundedRectangle(cornerRadius: 7, style: .continuous)
              .fill(
                (isActive || isHovered) ? Color.indigo.opacity(0.16) : Color.primary.opacity(0.06)
              )
              .frame(width: 26, height: 26)
            Image(systemName: iconName)
              .font(.system(size: 12.5, weight: .semibold))
              .foregroundColor((isActive || isHovered) ? .indigo : .secondary)
          }

          VStack(alignment: .leading, spacing: 1.5) {
            HStack(spacing: 4) {
              Text(profile.displayName)
                .font(.system(size: 13.5, weight: (isActive || isHovered) ? .semibold : .medium))
                .foregroundColor(.primary)
                .lineLimit(1)
                .minimumScaleFactor(0.9)
                .truncationMode(.tail)
              if isActive {
                Image(systemName: "checkmark")
                  .font(.system(size: 10, weight: .bold))
                  .foregroundColor(.indigo)
                  .fixedSize()
              }
            }
          }
          .layoutPriority(0.5)

          Spacer(minLength: 4)

          HostStatus(device: profile, selected: isActive, activeSnapshot: current)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .accessibilityIdentifier("picker.host." + String(index))
      .frame(maxWidth: .infinity, alignment: .leading)

      // Render the visible ellipsis purely in SwiftUI and overlay the Menu hit-target.
      // On iOS 18, SwiftUI's UIKit-backed Menu label inside an HStack/animated overlay can
      // shift horizontally left and overlap the trailing status label ("空闲").
      Image(systemName: "ellipsis")
        .font(.system(size: 12, weight: .semibold))
        .foregroundColor(.secondary)
        .frame(width: 26, height: 28)
        .accessibilityHidden(true)
        .overlay {
          Menu {
            Button {
              state.dismiss()
              edit.rename(profile)
            } label: {
              Label(String(localized: "重命名主机"), systemImage: "pencil")
            }
            Button(role: .destructive) {
              state.dismiss()
              edit.removing = profile
            } label: {
              Label(String(localized: "移除此主机"), systemImage: "trash")
            }
          } label: {
            Color.primary.opacity(0.001)
              .frame(width: 26, height: 28)
              .contentShape(Rectangle())
          }
          .buttonStyle(.plain)
          .frame(width: 26, height: 28)
          .accessibilityLabel(String(localized: "更多操作"))
        }
        .frame(width: 26, height: 28)
        .fixedSize()
        .layoutPriority(1)
    }
    .padding(.leading, 9)
    .padding(.trailing, 5)
    .frame(maxWidth: .infinity)
    .frame(height: HostPickerState.Layout.hostRowHeight)
    .background(rowBackground(isHovered: isHovered, isActive: isActive))
    .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
    .overlay(
      RoundedRectangle(cornerRadius: 9, style: .continuous)
        .stroke(
          rowBorderColor(isHovered: isHovered, isActive: isActive), lineWidth: isHovered ? 1.25 : 1)
    )
  }

  @ViewBuilder
  private func addGatewayRow(index: Int) -> some View {
    let isHovered = state.hoveredRowIndex == index
    let cameraRestricted = AVCaptureDevice.authorizationStatus(for: .video) == .restricted
    Button {
      UIImpactFeedbackGenerator(style: .light).impactOccurred()
      state.dismiss()
      actions.add()
    } label: {
      HStack(spacing: 8) {
        Image(systemName: "plus.circle.fill")
          .font(.system(size: 15, weight: .semibold))
          .foregroundColor(.indigo)
          .frame(width: 26, height: 26)
        Text(String(localized: "添加主机"))
          .font(.system(size: 13.5, weight: isHovered ? .semibold : .medium))
          .foregroundColor(.indigo)
          .lineLimit(1)
          .minimumScaleFactor(0.8)
          .allowsTightening(true)
          .layoutPriority(1)
        Spacer(minLength: 6)
        Text(cameraRestricted ? String(localized: "链接配对") : String(localized: "扫码配对"))
          .font(.system(size: 11, weight: .medium))
          .foregroundColor(.secondary)
          .lineLimit(1)
          .minimumScaleFactor(0.78)
          .allowsTightening(true)
      }
      .padding(.horizontal, 9)
      .frame(maxWidth: .infinity)
      .frame(height: HostPickerState.Layout.addRowHeight)
      .background(isHovered ? Color.indigo.opacity(0.18) : Color.clear)
      .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
      .overlay(
        RoundedRectangle(cornerRadius: 9, style: .continuous)
          .stroke(isHovered ? Color.indigo.opacity(0.75) : Color.clear, lineWidth: 1.2)
      )
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityIdentifier("picker.add")
  }

  @ViewBuilder
  private var cardSurface: some View {
    ZStack {
      Rectangle().fill(.ultraThinMaterial)
      Color(uiColor: .systemBackground).opacity(0.82)
    }
  }

  private func rowBackground(isHovered: Bool, isActive: Bool) -> Color {
    if isHovered {
      return Color.indigo.opacity(0.22)
    }
    if isActive {
      return Color.indigo.opacity(0.10)
    }
    return Color.clear
  }

  private func rowBorderColor(isHovered: Bool, isActive: Bool) -> Color {
    if isHovered {
      return Color.indigo.opacity(0.75)
    }
    if isActive {
      return Color.indigo.opacity(0.36)
    }
    return Color.clear
  }
}
