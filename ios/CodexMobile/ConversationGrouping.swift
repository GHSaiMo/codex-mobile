// Based on Multigravity's ConversationListView+ListContent. See ../Multigravity-LICENSE.txt.
import SwiftUI

enum ConversationGrouping: String, CaseIterable, Identifiable {
  case none = "不分组"
  case project = "项目"
  case state = "状态"
  var id: Self { self }
}

enum ConversationFilter: String, CaseIterable, Identifiable {
  case all = "全部"
  case running = "运行中"
  case attention = "待处理"
  case error = "异常"
  case unread = "未读"
  case idle = "空闲"
  var id: Self { self }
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

extension Snapshot.Chat {
  var category: ConversationFilter {
    switch state {
    case "question", "approval": return .attention
    case "error": return .error
    default: return active ? .running : .idle
    }
  }
  var badge: String? {
    switch state {
    case "question": return "待回答"
    case "approval": return "待审批"
    case "error": return "异常"
    default: return active ? "运行中" : nil
    }
  }
}

struct ConversationFilterBar: View {
  let chats: [Snapshot.Chat]
  @Binding var selection: ConversationFilter
  let full: Bool
  let more: Bool

  var body: some View {
    ScrollView(.horizontal, showsIndicators: false) {
      HStack(spacing: 6) {
        ForEach(
          ConversationFilter.allCases.filter { full || [.all, .running, .idle].contains($0) }
        ) {
          filter in
          let selected = selection == filter
          let count = chats.lazy.filter(filter.includes).count
          let fgColor: Color = selected ? .white : Color.primary.opacity(0.78)
          let bgColor: Color = selected ? .indigo : Color(uiColor: .secondarySystemBackground)
          let borderColor: Color = selected ? Color.white.opacity(0.16) : Color.primary.opacity(0.06)
          Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            withAnimation(.snappy(duration: 0.22, extraBounce: 0)) {
              selection = selected ? .all : filter
            }
          } label: {
            HStack(spacing: 4.5) {
              if filter != .idle && filter != .all && count > 0 {
                Circle().fill(selected ? Color.white : filter.tint).frame(width: 5.5, height: 5.5)
              }
              Text(filter.rawValue).font(.system(size: 12, weight: selected ? .semibold : .medium))
              if count > 0 || filter == .all {
                Text(more && filter == .all ? "\(count)+" : "\(count)")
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
          }.buttonStyle(.plain)
            .accessibilityAddTraits(selected ? .isSelected : [])
            .accessibilityValue("已加载 \(count) 条")
            .accessibilityIdentifier("home.status." + filter.rawValue)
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
        id: key, title: mode == .project ? name(first) : first.category.rawValue, chats: items)
    }
  }
}

// One stable row per chat, even when a refreshed project directory moves
// the chat into another section. Nested lazy stacks can retain the old cells.
enum ConversationRow: Identifiable {
  case group(ConversationGroup)
  case chat(Snapshot.Chat)
  var id: String {
    switch self {
    case .group(let group): return group.id
    case .chat(let chat): return "chat:" + chat.id
    }
  }

  static func display(
    _ chats: [Snapshot.Chat], groups: [ConversationGroup], collapsed: Set<String>
  ) -> [Self] {
    guard !groups.isEmpty else { return chats.map(Self.chat) }
    var rows = [Self]()
    rows.reserveCapacity(groups.count + chats.count)
    for group in groups {
      rows.append(.group(group))
      if !collapsed.contains(group.id) {
        rows.append(contentsOf: group.chats.map(Self.chat))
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
  @Binding var currentFilter: String?
  let add: (() -> Void)?
  private var pinned: Bool { grouping == .project && order.contains(group.project) }
  private var closed: Bool { collapsed.contains(group.id) }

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
          Image(
            systemName: grouping == .state
              ? "circle.dotted"
              : group.project.isEmpty ? "bubble.left.and.bubble.right.fill" : "folder.fill"
          )
          .font(.system(size: 12.5, weight: .semibold)).foregroundStyle(.indigo)
          if pinned {
            Image(systemName: "pin.fill").font(.system(size: 9.5, weight: .bold)).foregroundStyle(
              .orange)
          }
          Text(group.title).font(.system(size: 13.5, weight: .semibold)).lineLimit(1)
          Text("\(group.chats.count)").font(.system(size: 11, weight: .semibold).monospacedDigit())
            .foregroundStyle(.secondary).padding(.horizontal, 6).padding(.vertical, 1.5)
            .background(Color(uiColor: .tertiarySystemFill), in: Capsule()).fixedSize()
          Spacer(minLength: 4)
          if closed { summary }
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
    }.padding(.leading, 10).padding(.trailing, 6).padding(.vertical, 2)
      .background(
        closed
          ? Color(uiColor: .secondarySystemBackground).opacity(0.88)
          : Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 11, style: .continuous)
      )
      .contextMenu { if grouping == .project { menu } }
  }

  @ViewBuilder private var summary: some View {
    let attentionCount = group.chats.filter { $0.category == .attention }.count
    let errorCount = group.chats.filter { $0.category == .error }.count
    let workingCount = group.chats.filter { $0.category == .running }.count
    let unreadCount = group.chats.filter { $0.unread == true }.count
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
  @ViewBuilder private var menu: some View {
    if let add {
      Button("在此工作区新建会话", systemImage: "plus.bubble", action: add)
    }
    Button("仅看此工作区", systemImage: "line.3.horizontal.decrease.circle") {
      currentFilter = group.project
    }
    Divider()
    Button(pinned ? "取消置顶工作区" : "置顶工作区", systemImage: pinned ? "pin.slash" : "pin") {
      withAnimation(.snappy(duration: 0.26)) { order.toggle(group.project) }
    }.accessibilityIdentifier("workspace.pin")
    ForEach([-1, 1], id: \.self) { offset in
      if order.canMove(group.project, by: offset, in: visible) {
        Button(offset < 0 ? "上移工作区" : "下移工作区", systemImage: offset < 0 ? "arrow.up" : "arrow.down")
        {
          withAnimation(.snappy(duration: 0.26)) {
            order.move(group.project, by: offset, in: visible)
          }
        }.accessibilityIdentifier(offset < 0 ? "workspace.up" : "workspace.down")
      }
    }
    if order.customized {
      Button("恢复默认顺序", systemImage: "arrow.counterclockwise") {
        withAnimation(.snappy(duration: 0.26)) { order.resetOrder() }
      }.accessibilityIdentifier("workspace.reset")
    }
  }
}
