// Based on Multigravity's ConversationListView+ListContent & ConversationListView+Cards.
// See ../Multigravity-LICENSE.txt.
import SwiftUI

enum ConversationGrouping: String, CaseIterable, Identifiable {
  case none = "不分组"
  case project = "项目"
  case state = "状态"
  var id: Self { self }
  var displayName: String {
    switch self {
    case .none: return String(localized: "不分组")
    case .project: return String(localized: "项目")
    case .state: return String(localized: "状态")
    }
  }
}

enum ConversationFilter: String, CaseIterable, Identifiable {
  case all = "全部"
  case running = "运行中"
  case attention = "待处理"
  case error = "异常"
  case unread = "未读"
  case idle = "空闲"
  var id: Self { self }
  var displayName: String {
    switch self {
    case .all: return String(localized: "全部")
    case .running: return String(localized: "运行中")
    case .attention: return String(localized: "待处理")
    case .error: return String(localized: "异常")
    case .unread: return String(localized: "未读")
    case .idle: return String(localized: "空闲")
    }
  }
  var tint: Color {
    switch self {
    case .running: return .green
    case .attention, .unread: return .blue
    case .error: return .red
    default: return .secondary
    }
  }
  func includes(_ chat: Snapshot.Chat) -> Bool {
    switch self {
    case .all: return true
    case .unread: return chat.unread == true
    default: return chat.category == self
    }
  }
}

extension Snapshot.ThreadSection {
  /// Maps Codex section color labels onto Modex's approved accent palette
  /// (Indigo, Blue, Teal/Cyan, Amber/Orange, Emerald/Green, Slate — never purple/pink/magenta).
  var displayTint: Color {
    switch color?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
    case "blue", "sky":
      return .blue
    case "teal", "cyan", "mint":
      return .teal
    case "green", "emerald":
      return .green
    case "orange", "amber", "yellow":
      return .orange
    case "red":
      return .red
    case "gray", "grey", "slate":
      return Color(red: 0.39, green: 0.45, blue: 0.55)
    default:
      return .indigo
    }
  }
}

extension Snapshot.Chat {
  // A running conversation can have several questions. Show it once in
  // Attention without changing the underlying task or approval state.
  private var listState: String? {
    if active, pendingQuestionIDs?.isEmpty == false, state != "approval", state != "error" {
      return "question"
    }
    return state
  }

  var category: ConversationFilter {
    switch listState {
    case "question", "approval": return .attention
    case "error": return .error
    default: return active ? .running : .idle
    }
  }
  var badge: String? {
    switch listState {
    case "question": return String(localized: "待回答")
    case "approval": return String(localized: "待审批")
    case "error": return String(localized: "异常")
    default:
      return active
        ? (runningCommand == true ? String(localized: "执行命令") : String(localized: "运行中"))
        : nil
    }
  }
}

struct ConversationFilterBar: View {
  let chats: [Snapshot.Chat]
  @Binding var selection: ConversationFilter
  let full: Bool
  let more: Bool

  private var visibleFilters: [ConversationFilter] {
    ConversationFilter.allCases.filter { full || [.all, .running, .idle].contains($0) }
  }

  private func filterChip(_ filter: ConversationFilter) -> some View {
    let selected = selection == filter
    let count = chats.lazy.filter(filter.includes).count
    let fgColor: Color = selected ? .white : Color.primary.opacity(0.78)
    let bgColor: Color = selected ? .indigo : Color(uiColor: .secondarySystemBackground)
    let borderColor: Color = selected ? Color.white.opacity(0.16) : Color.primary.opacity(0.06)
    let countText = more && filter == .all ? "\(count)+" : "\(count)"
    return Button {
      UIImpactFeedbackGenerator(style: .light).impactOccurred()
      withAnimation(.snappy(duration: 0.22, extraBounce: 0)) {
        selection = selected ? .all : filter
      }
    } label: {
      HStack(spacing: 4.5) {
        if filter != .idle && filter != .all && count > 0 {
          Circle().fill(selected ? Color.white : filter.tint).frame(width: 5.5, height: 5.5)
        }
        Text(filter.displayName).font(.system(size: 12, weight: selected ? .semibold : .medium))
        if count > 0 || filter == .all {
          Text(countText)
            .font(.system(size: 11, weight: .semibold).monospacedDigit())
            .opacity(selected ? 0.92 : 0.58)
        }
      }
      .lineLimit(1)
      .padding(.horizontal, 10)
      .padding(.vertical, 5.5)
      .foregroundStyle(fgColor)
      .background(Capsule().fill(bgColor))
      .overlay(Capsule().stroke(borderColor, lineWidth: 0.7))
      .contentShape(Capsule())
    }
    .buttonStyle(.plain)
    .accessibilityAddTraits(selected ? .isSelected : [])
    .accessibilityValue("已加载 \(count) 条")
    .accessibilityIdentifier("home.status." + filter.rawValue)
  }

  var body: some View {
    ScrollView(.horizontal, showsIndicators: false) {
      HStack(spacing: 6) {
        ForEach(visibleFilters) { filter in
          filterChip(filter)
        }
      }
    }
    .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
  }
}

struct ConversationGroup: Identifiable {
  let id: String
  let title: String
  let chats: [Snapshot.Chat]
  var project: String { chats.first?.project ?? "" }
  var primaryCategory: ConversationFilter { chats.first?.category ?? .idle }

  static func sections(
    _ chats: [Snapshot.Chat], by mode: ConversationGrouping, name: (Snapshot.Chat) -> String
  ) -> [Self] {
    guard mode != .none else { return [] }
    var ids: [String] = []
    var rows: [String: [Snapshot.Chat]] = [:]
    for chat in chats {
      let key = mode == .project ? "project:" + chat.project : "state:" + chat.category.rawValue
      if rows[key] == nil { ids.append(key) }
      rows[key, default: []].append(chat)
    }
    return ids.compactMap { key in
      guard let items = rows[key], let first = items.first else { return nil }
      return Self(
        id: key, title: mode == .project ? name(first) : first.category.displayName, chats: items)
    }
  }
}

// One stable row per chat, even when a refreshed project directory moves
// the chat into another section. Nested lazy stacks can retain the old cells.
enum ConversationRow: Identifiable {
  case group(ConversationGroup)
  case chat(Snapshot.Chat)
  case overflow(ConversationGroup, hiddenChats: [Snapshot.Chat], isExpanded: Bool)

  var id: String {
    switch self {
    case .group(let group): return group.id
    case .chat(let chat): return "chat:" + chat.id
    case .overflow(let group, _, _): return "overflow:" + group.id
    }
  }

  static let defaultProjectRowLimit = 5

  static func display(
    _ chats: [Snapshot.Chat],
    groups: [ConversationGroup],
    grouping: ConversationGrouping = .none,
    collapsed: Set<String>,
    expandedOverflow: Set<String> = [],
    maxProjectRows: Int = defaultProjectRowLimit
  ) -> [Self] {
    guard !groups.isEmpty else { return chats.map(Self.chat) }
    var rows = [Self]()
    rows.reserveCapacity(groups.count + chats.count)
    for group in groups {
      rows.append(.group(group))
      if !collapsed.contains(group.id) {
        if grouping == .project && group.chats.count > maxProjectRows {
          let isExpanded = expandedOverflow.contains(group.id)
          if isExpanded {
            rows.append(contentsOf: group.chats.map(Self.chat))
            rows.append(.overflow(group, hiddenChats: [], isExpanded: true))
          } else {
            let visible = Array(group.chats.prefix(maxProjectRows))
            let hidden = Array(group.chats.dropFirst(maxProjectRows))
            rows.append(contentsOf: visible.map(Self.chat))
            rows.append(.overflow(group, hiddenChats: hidden, isExpanded: false))
          }
        } else {
          rows.append(contentsOf: group.chats.map(Self.chat))
        }
      }
    }
    return rows
  }
}

struct ConversationGroupHeader: View {
  let group: ConversationGroup
  let grouping: ConversationGrouping
  @Binding var collapsed: Set<String>
  @Binding var order: ProjectOrder
  let visible: [String]
  let allGroupIDs: [String]
  @Binding var currentFilter: String?
  let isHighlighted: Bool
  let canManageProjects: Bool
  let onMovedFolder: ((String) -> Void)?
  let onReorderProject: ((_ projectId: String, _ beforeProjectId: String) -> Void)?
  let onRenameProject: ((_ projectId: String, _ currentName: String) -> Void)?
  let add: (() -> Void)?

  init(
    group: ConversationGroup,
    grouping: ConversationGrouping,
    collapsed: Binding<Set<String>>,
    order: Binding<ProjectOrder>,
    visible: [String],
    allGroupIDs: [String] = [],
    currentFilter: Binding<String?>,
    isHighlighted: Bool = false,
    canManageProjects: Bool = false,
    onMovedFolder: ((String) -> Void)? = nil,
    onReorderProject: ((_ projectId: String, _ beforeProjectId: String) -> Void)? = nil,
    onRenameProject: ((_ projectId: String, _ currentName: String) -> Void)? = nil,
    add: (() -> Void)?
  ) {
    self.group = group
    self.grouping = grouping
    self._collapsed = collapsed
    self._order = order
    self.visible = visible
    self.allGroupIDs = allGroupIDs
    self._currentFilter = currentFilter
    self.isHighlighted = isHighlighted
    self.canManageProjects = canManageProjects
    self.onMovedFolder = onMovedFolder
    self.onReorderProject = onReorderProject
    self.onRenameProject = onRenameProject
    self.add = add
  }

  private var pinned: Bool { grouping == .project && order.contains(group.project) }
  private var closed: Bool { collapsed.contains(group.id) }
  private var allCollapsed: Bool {
    !allGroupIDs.isEmpty && allGroupIDs.allSatisfy { collapsed.contains($0) }
  }

  private var headerIconName: String {
    if grouping == .state {
      switch group.primaryCategory {
      case .attention: return "exclamationmark.circle.fill"
      case .running: return "bolt.circle.fill"
      case .error: return "exclamationmark.triangle.fill"
      case .unread: return "envelope.badge.fill"
      case .idle, .all: return "circle.dotted"
      }
    }
    return group.project.isEmpty ? "bubble.left.and.bubble.right.fill" : "folder.fill"
  }

  private var headerIconColor: Color {
    if grouping == .state {
      switch group.primaryCategory {
      case .attention, .unread: return .blue
      case .running: return .green
      case .error: return .red
      case .idle, .all: return .secondary
      }
    }
    return pinned ? .orange : .indigo
  }

  var body: some View {
    HStack(spacing: 8) {
      Button {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        withAnimation(.snappy(duration: 0.25, extraBounce: 0)) {
          if closed { collapsed.remove(group.id) } else { collapsed.insert(group.id) }
        }
      } label: {
        HStack(spacing: 6) {
          Image(systemName: "chevron.right").font(.caption2.bold()).foregroundStyle(.secondary)
            .frame(width: 12).rotationEffect(.degrees(closed ? 0 : 90))
          Image(systemName: headerIconName)
            .font(.system(size: 12.5, weight: .semibold))
            .foregroundStyle(headerIconColor)
          if pinned {
            Image(systemName: "pin.fill").font(.system(size: 9.5, weight: .bold)).foregroundStyle(
              .orange)
          }
          Text(group.title).font(.system(size: 13.5, weight: .semibold)).lineLimit(1)
          Text("\(group.chats.count)").font(.system(size: 11, weight: .semibold).monospacedDigit())
            .foregroundStyle(.secondary).padding(.horizontal, 6).padding(.vertical, 1.5)
            .background(Color(uiColor: .tertiarySystemFill), in: Capsule()).fixedSize()
          Spacer(minLength: 4)
          if closed { summary(for: group.chats) }
        }.frame(minHeight: 34).contentShape(Rectangle())
      }.buttonStyle(.plain).accessibilityValue(closed ? "已收起" : "已展开")
        .accessibilityIdentifier("home.group." + group.id)
      if grouping == .project, let add {
        Button(action: add) {
          Image(systemName: "plus").font(.system(size: 12, weight: .bold)).foregroundStyle(
            .secondary
          )
          .frame(width: 26, height: 26)
          .background(Color(uiColor: .tertiarySystemFill).opacity(0.85), in: Circle())
          .frame(width: 34, height: 34).contentShape(Rectangle())
        }
        .buttonStyle(.borderless).accessibilityLabel("在 \(group.title) 新建会话")
        .accessibilityIdentifier("home.group.new." + group.project)
      }
    }
    .padding(.leading, 10)
    .padding(.trailing, 6)
    .padding(.vertical, 2)
    .background(
      closed
        ? Color(uiColor: .secondarySystemBackground).opacity(0.88)
        : Color.primary.opacity(0.035),
      in: RoundedRectangle(cornerRadius: 11, style: .continuous)
    )
    .overlay(
      RoundedRectangle(cornerRadius: 11, style: .continuous)
        .stroke(isHighlighted ? Color.indigo.opacity(0.65) : .clear, lineWidth: 1.4)
    )
    .animation(.easeOut(duration: 0.28), value: isHighlighted)
    .contextMenu { menu }
  }

  @ViewBuilder private func summary(for chats: [Snapshot.Chat]) -> some View {
    ConversationGroupSummaryBadge(chats: chats)
  }

  @ViewBuilder private var menu: some View {
    if grouping == .project {
      if let add {
        Button("在此工作区新建会话", systemImage: "plus.bubble", action: add)
      }
      Button("仅看此工作区", systemImage: "line.3.horizontal.decrease.circle") {
        currentFilter = group.project
      }
      if canManageProjects && !group.project.isEmpty {
        Button("重命名项目", systemImage: "pencil") {
          onRenameProject?(group.project, group.title)
        }
        .accessibilityIdentifier("workspace.rename")
      }
      Divider()
      Button(pinned ? "取消置顶工作区" : "置顶工作区", systemImage: pinned ? "pin.slash" : "pin") {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        withAnimation(.snappy(duration: 0.26)) { order.toggle(group.project) }
      }.accessibilityIdentifier("workspace.pin")
      ForEach([-1, 1], id: \.self) { offset in
        if order.canMove(group.project, by: offset, in: visible) {
          Button(offset < 0 ? "上移工作区" : "下移工作区", systemImage: offset < 0 ? "arrow.up" : "arrow.down")
          {
            let realProjects = visible.filter { !$0.isEmpty }
            let serverBeforeProjectID: String? = {
              guard canManageProjects, !group.project.isEmpty,
                let realIndex = realProjects.firstIndex(of: group.project)
              else { return nil }
              if offset < 0 {
                guard realIndex > 0 else { return nil }
                return realProjects[realIndex - 1]
              } else {
                guard realIndex + 1 < realProjects.count else { return nil }
                return realIndex + 2 < realProjects.count ? realProjects[realIndex + 2] : ""
              }
            }()
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            withAnimation(.snappy(duration: 0.26)) {
              order.move(group.project, by: offset, in: visible)
            }
            onMovedFolder?(group.id)
            if let beforeId = serverBeforeProjectID {
              onReorderProject?(group.project, beforeId)
            }
          }.accessibilityIdentifier(offset < 0 ? "workspace.up" : "workspace.down")
        }
      }
      if order.customized {
        Button("恢复默认顺序", systemImage: "arrow.counterclockwise") {
          UIImpactFeedbackGenerator(style: .light).impactOccurred()
          withAnimation(.snappy(duration: 0.26)) { order.resetOrder() }
        }.accessibilityIdentifier("workspace.reset")
      }
    }
    if allGroupIDs.count > 1 {
      if grouping == .project { Divider() }
      Button(
        allCollapsed ? "展开全部分组" : "折叠全部分组",
        systemImage: allCollapsed ? "rectangle.expand.vertical" : "rectangle.compress.vertical"
      ) {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        withAnimation(.snappy(duration: 0.26, extraBounce: 0)) {
          collapsed = allCollapsed ? [] : Set(allGroupIDs)
        }
      }
      .accessibilityIdentifier("workspace.toggleAll")
    }
  }
}

struct ConversationGroupSummaryBadge: View {
  let chats: [Snapshot.Chat]

  var body: some View {
    let attentionCount = chats.filter { $0.category == .attention }.count
    let errorCount = chats.filter { $0.category == .error }.count
    let workingCount = chats.filter { $0.category == .running }.count
    let unreadCount = chats.filter { $0.unread == true }.count
    if attentionCount > 0 {
      Text("待确认")
        .font(.system(size: 10, weight: .bold))
        .foregroundStyle(.blue)
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
        .background(Color.blue.opacity(0.15), in: Capsule())
    } else if errorCount > 0 {
      Text("异常")
        .font(.system(size: 10, weight: .bold))
        .foregroundStyle(.red)
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
        .background(Color.red.opacity(0.15), in: Capsule())
    } else if workingCount > 0 {
      HStack(spacing: 3.5) {
        ProgressView()
          .controlSize(.mini)
          .tint(.green)
        Text(workingCount > 1 ? "\(workingCount)" : "运行中")
          .lineLimit(1)
      }
      .font(.system(size: 10, weight: .bold))
      .foregroundStyle(.green)
      .padding(.horizontal, 6)
      .padding(.vertical, 2)
      .background(Color.green.opacity(0.15), in: Capsule())
    } else if unreadCount > 0 {
      HStack(spacing: 4) {
        Circle()
          .fill(Color.blue)
          .frame(width: 6, height: 6)
        if unreadCount > 1 {
          Text("\(unreadCount)")
            .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
            .foregroundStyle(.blue)
        }
      }
      .padding(.horizontal, unreadCount > 1 ? 5.5 : 3)
      .padding(.vertical, 2)
      .background(Color.blue.opacity(unreadCount > 1 ? 0.12 : 0), in: Capsule())
    }
  }
}

/// Stacked 5-row overflow toggle drawer aligned with Multigravity's `workspaceOverflowRow`.
struct ConversationOverflowRow: View {
  @Environment(\.colorScheme) private var colorScheme
  let hiddenChats: [Snapshot.Chat]
  let isExpanded: Bool
  let toggle: () -> Void

  var body: some View {
    let topLayerShape = UnevenRoundedRectangle(
      topLeadingRadius: 0,
      bottomLeadingRadius: 11,
      bottomTrailingRadius: 11,
      topTrailingRadius: 0,
      style: .continuous
    )
    let secondLayerShape = UnevenRoundedRectangle(
      topLeadingRadius: 0,
      bottomLeadingRadius: 9,
      bottomTrailingRadius: 9,
      topTrailingRadius: 0,
      style: .continuous
    )
    let drawerBg =
      colorScheme == .dark
      ? Color(uiColor: .tertiarySystemBackground).opacity(0.92)
      : Color(uiColor: .secondarySystemBackground).opacity(0.92)
    let stackPeekBg =
      colorScheme == .dark
      ? Color(uiColor: .tertiarySystemBackground).opacity(0.50)
      : Color(uiColor: .secondarySystemBackground).opacity(0.55)
    let hairline = Color.primary.opacity(colorScheme == .dark ? 0.10 : 0.08)

    Button {
      UIImpactFeedbackGenerator(style: .light).impactOccurred()
      withAnimation(.snappy(duration: 0.25, extraBounce: 0)) {
        toggle()
      }
    } label: {
      if isExpanded {
        HStack(spacing: 6) {
          Image(systemName: "chevron.up")
            .font(.system(size: 10.5, weight: .semibold))
            .foregroundStyle(.secondary)
          Text("收起较早会话（默认显示前 5 条）")
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(.secondary)
            .lineLimit(1)
          Spacer(minLength: 4)
        }
        .padding(.horizontal, 13)
        .padding(.vertical, 8.5)
        .background(
          RoundedRectangle(cornerRadius: 10, style: .continuous)
            .fill(Color(uiColor: .secondarySystemBackground).opacity(0.68))
            .overlay(
              RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(hairline, lineWidth: 0.7)
            )
        )
        .contentShape(Rectangle())
      } else {
        VStack(spacing: 0) {
          HStack(spacing: 7) {
            Image(systemName: "rectangle.stack")
              .font(.system(size: 11, weight: .semibold))
              .foregroundStyle(.secondary)
            Text("展开其余 \(hiddenChats.count) 个会话")
              .font(.system(size: 12, weight: .medium))
              .foregroundStyle(.primary.opacity(0.76))
              .lineLimit(1)
            ConversationGroupSummaryBadge(chats: hiddenChats)
            Spacer(minLength: 4)
            Image(systemName: "chevron.down")
              .font(.system(size: 10, weight: .semibold))
              .foregroundStyle(.secondary.opacity(0.8))
          }
          .padding(.horizontal, 13)
          .padding(.vertical, 8)
          .background(drawerBg, in: topLayerShape)
          .overlay(topLayerShape.stroke(hairline, lineWidth: 0.75))
          .overlay(alignment: .top) {
            Rectangle()
              .fill(Color.primary.opacity(colorScheme == .dark ? 0.14 : 0.08))
              .frame(height: 0.5)
          }

          if hiddenChats.count >= 2 {
            secondLayerShape
              .fill(stackPeekBg)
              .overlay(secondLayerShape.stroke(hairline.opacity(0.8), lineWidth: 0.65))
              .frame(height: 5)
              .padding(.horizontal, 10)
          }
        }
        .contentShape(Rectangle())
      }
    }
    .buttonStyle(.plain)
  }
}
