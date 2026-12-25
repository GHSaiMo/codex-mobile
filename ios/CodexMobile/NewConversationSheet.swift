// Adapted from Multigravity's NewConversationSheet. See ../Multigravity-LICENSE.txt.
import PhotosUI
import SwiftUI

extension Snapshot.Project {
  static var independent: Self { .init(id: "", name: "独立会话") }
}
struct NewConversationSheet: View {
  let snapshot: Snapshot
  let projects: [Snapshot.Project]
  let counts: [String: Int]
  let partial: Bool
  let choose: (Snapshot.Project) -> Void
  var body: some View {
    NavigationStack {
      VStack(spacing: 0) {
        HStack(spacing: 8) {
          Text("选择模式、项目或工作区发起新会话").font(.system(size: 13, weight: .medium)).lineLimit(1)
            .minimumScaleFactor(0.85)
          Spacer(minLength: 4)
          Text(
            snapshot.projectsPartial == true ? "已载入 \(projects.count) 个项目" : "\(projects.count) 个项目"
          )
          .font(.system(size: 12)).fixedSize()
        }.foregroundStyle(.secondary).padding(.horizontal, 20).padding(.top, 14).padding(.bottom, 8)
        ScrollView {
          LazyVStack(spacing: 9) {
            card(.independent)
            if snapshot.projectsPartial == true {
              Text("项目列表未完整载入。可先发起独立会话，或回到列表下拉刷新。")
                .font(.footnote).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 4)
            }
            ForEach(projects) { item in card(item) }
          }.padding(.horizontal, 16).padding(.top, 4).padding(.bottom, 24)
        }
      }.navigationTitle("新建会话").navigationBarTitleDisplayMode(.inline)
    }
  }
  private func card(_ project: Snapshot.Project) -> some View {
    let independent = project.id.isEmpty
    let color = independent ? Color.indigo : Color.accentColor
    let count = independent && snapshot.projectsPartial == true ? 0 : counts[project.id, default: 0]
    return Button {
      UIImpactFeedbackGenerator(style: .light).impactOccurred()
      choose(project)
    } label: {
      HStack(spacing: 14) {
        Image(systemName: independent ? "bubble.left.and.bubble.right.fill" : "folder.fill")
          .font(.system(size: independent ? 16 : 17, weight: .semibold)).foregroundStyle(color)
          .frame(width: 42, height: 42).background(
            color.opacity(independent ? 0.14 : 0.12), in: Circle())
        VStack(alignment: .leading, spacing: 3) {
          HStack(spacing: 6) {
            Text(project.name).font(.system(size: 15.5, weight: .semibold)).foregroundStyle(
              .primary
            )
            .lineLimit(1).minimumScaleFactor(0.85).truncationMode(.tail)
            if count > 0 || independent {
              Text(count > 0 ? "\(count)\(partial ? "+" : "") 会话" : "新对话")
                .font(.system(size: 10.5, weight: .semibold)).foregroundColor(
                  independent ? .indigo : .secondary
                )
                .padding(.horizontal, 6).padding(.vertical, 2)
                .background(
                  (independent ? Color.indigo : Color.secondary).opacity(0.12), in: Capsule()
                ).fixedSize()
            }
          }
          Text(independent ? "不关联任何工作区" : project.unavailable == true ? "暂时无法在此项目新建会话" : "本机工作区")
            .font(.system(size: 11.5)).foregroundStyle(.secondary)
        }
        Spacer()
        Image(systemName: project.unavailable == true ? "lock" : "chevron.right").font(
          .system(size: 12.5, weight: .semibold)
        )
        .foregroundColor(Color(uiColor: .tertiaryLabel))
      }.padding(.horizontal, 14).padding(.vertical, 12)
        .background(
          Color(uiColor: .secondarySystemBackground),
          in: RoundedRectangle(cornerRadius: 14, style: .continuous)
        )
        .overlay(
          RoundedRectangle(cornerRadius: 14, style: .continuous)
            .stroke(Color.primary.opacity(0.05), lineWidth: 0.5)
        )
        .contentShape(Rectangle())
    }.buttonStyle(.plain).disabled(project.unavailable == true)
      .accessibilityIdentifier(independent ? "new.independent" : "new.project")
  }
}

struct DraftConversation: View {
  @StateObject private var chat: Conversation
  @EnvironmentObject private var deck: ModelDeck
  @State private var choose = false
  @State private var expanded = false
  @State private var photos = false
  @State private var selected: [PhotosPickerItem] = []
  let authorized: Bool
  let onCreated: (Snapshot.Chat) -> Void
  init(
    device: Device, target: Snapshot.Chat, authorized: Bool,
    onCreated: @escaping (Snapshot.Chat) -> Void
  ) {
    _chat = StateObject(wrappedValue: Conversation(device, target))
    self.authorized = authorized
    self.onCreated = onCreated
  }
  var body: some View {
    VStack(spacing: 0) {
      if !expanded {
        VStack(spacing: 12) {
          Image(systemName: chat.chat.project.isEmpty ? "bubble.left.and.bubble.right" : "folder")
            .font(.system(size: 32, weight: .medium)).foregroundStyle(.indigo)
          Text(chat.chat.title).font(.title3.weight(.semibold)).lineLimit(2)
          Text(chat.chat.project.isEmpty ? "不关联任何工作区" : "在此工作区开始新会话").font(.subheadline)
            .foregroundStyle(.secondary)
        }.multilineTextAlignment(.center).padding().frame(maxWidth: .infinity, maxHeight: .infinity)
          .contentShape(Rectangle()).onTapGesture {
            UIApplication.shared.sendAction(
              #selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
          }
      }
      ChatComposer(chat: chat, full: authorized, expanded: $expanded, follow: .constant(true)) {
        action in
        if action == .model { choose = true }
        if action == .photos { photos = true }
      }
    }
    .modifier(ModelMenu(chat: chat))
    .navigationTitle("新建会话").navigationBarTitleDisplayMode(.inline)
    .toolbar(expanded ? .hidden : .visible, for: .navigationBar)
    .navigationBarBackButtonHidden(chat.busy)
    .onAppear {
      chat.streaming = authorized
      chat.onCreated = onCreated
    }
    .onChange(of: authorized) { _, value in chat.streaming = value }
    .onChange(of: deck.favorites, initial: true) { _, choices in chat.draftDefault = choices.first }
    .photosPicker(
      isPresented: $photos, selection: $selected, maxSelectionCount: max(1, 3 - chat.photos.count),
      matching: .images
    )
    .onChange(of: selected) { _, items in
      if !items.isEmpty {
        selected = []
        Task { await chat.addPhotos(items) }
      }
    }
    .sheet(isPresented: $choose) {
      ModelSelector(device: chat.device, model: $chat.model, effort: $chat.effort)
    }
  }
}
