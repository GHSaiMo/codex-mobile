// Adapted from Multigravity's NewConversationSheet & NewChatLaunchpadView.
// See ../Multigravity-LICENSE.txt.
import PhotosUI
import SwiftUI

extension Snapshot.Project {
  static var independent: Self { .init(id: "", name: String(localized: "独立会话")) }
}

/// Local-only workspace remark aliases stored in UserDefaults (zero host path exposure).
@MainActor
final class WorkspaceAliasStore: ObservableObject {
  static let shared = WorkspaceAliasStore()
  @Published private(set) var revision = 0

  private init() {}

  private func storageKey(for projectID: String) -> String {
    "home.workspaceAlias." + BranchHints.digest(projectID)
  }

  func alias(for projectID: String) -> String? {
    guard !projectID.isEmpty else { return nil }
    let raw = UserDefaults.standard.string(forKey: storageKey(for: projectID))?
      .trimmingCharacters(in: .whitespacesAndNewlines)
    guard let raw, !raw.isEmpty else { return nil }
    return raw
  }

  func setAlias(_ value: String?, for projectID: String) {
    guard !projectID.isEmpty else { return }
    let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    if trimmed.isEmpty {
      UserDefaults.standard.removeObject(forKey: storageKey(for: projectID))
    } else {
      UserDefaults.standard.set(String(trimmed.prefix(40)), forKey: storageKey(for: projectID))
    }
    revision += 1
  }
}

/// Lightweight in-memory cache of a host's available projects so DraftConversation can switch
/// workspaces in-place even when pushed via MainView's NavigationStack without extra arguments.
@MainActor
final class DraftWorkspaceCache: ObservableObject {
  static let shared = DraftWorkspaceCache()
  @Published private var projectsByDevice: [String: [Snapshot.Project]] = [:]
  private var partialByDevice: [String: Bool] = [:]

  private init() {}

  func update(projects: [Snapshot.Project], partial: Bool, for deviceID: String) {
    if projectsByDevice[deviceID] != projects {
      projectsByDevice[deviceID] = projects
    }
    partialByDevice[deviceID] = partial
  }

  func projects(for deviceID: String) -> [Snapshot.Project] {
    projectsByDevice[deviceID] ?? []
  }

  func isPartial(for deviceID: String) -> Bool {
    partialByDevice[deviceID] ?? false
  }
}

struct NewConversationSheet: View {
  @Environment(\.dismiss) private var dismiss
  @ObservedObject private var aliases = WorkspaceAliasStore.shared
  let snapshot: Snapshot
  let projects: [Snapshot.Project]
  let counts: [String: Int]
  let partial: Bool
  let choose: (Snapshot.Project) -> Void

  @State private var editingAliasProject: Snapshot.Project?
  @State private var aliasDraft = ""
  @State private var showAliasAlert = false

  var body: some View {
    let _ = aliases.revision
    NavigationStack {
      VStack(spacing: 0) {
        HStack(spacing: 8) {
          Text("选择模式、项目或工作区发起新会话")
            .font(.system(size: 13, weight: .medium))
            .lineLimit(1)
            .minimumScaleFactor(0.85)
          Spacer(minLength: 4)
          Text(
            snapshot.projectsPartial == true ? "已载入 \(projects.count) 个项目" : "\(projects.count) 个项目"
          )
          .font(.system(size: 12))
          .fixedSize()
        }
        .foregroundStyle(.secondary)
        .padding(.horizontal, 20)
        .padding(.top, 14)
        .padding(.bottom, 8)

        ScrollView {
          LazyVStack(spacing: 9) {
            card(.independent)
            if snapshot.projectsPartial == true {
              Text("项目列表未完整载入。可先发起独立会话，或回到列表下拉刷新。")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 4)
            }
            ForEach(projects) { item in card(item) }
          }
          .padding(.horizontal, 16)
          .padding(.top, 4)
          .padding(.bottom, 24)
        }
      }
      .navigationTitle("新建会话")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .topBarTrailing) {
          Button("完成") { dismiss() }
            .fontWeight(.semibold)
            .accessibilityIdentifier("new.done")
        }
      }
      .alert("设置工作区备注", isPresented: $showAliasAlert) {
        TextField("输入备注（仅本机可见）", text: $aliasDraft)
        Button("取消", role: .cancel) {
          editingAliasProject = nil
        }
        Button("保存") {
          if let target = editingAliasProject {
            aliases.setAlias(aliasDraft, for: target.id)
          }
          editingAliasProject = nil
        }
      } message: {
        if let target = editingAliasProject {
          Text("为「\(target.name)」添加仅保存在本机的备注说明，留空可清除。")
        }
      }
    }
  }

  private func card(_ project: Snapshot.Project) -> some View {
    let independent = project.id.isEmpty
    let color = independent ? Color.indigo : Color.accentColor
    let count = independent && snapshot.projectsPartial == true ? 0 : counts[project.id, default: 0]
    let remark = independent ? nil : aliases.alias(for: project.id)
    let subtitle: String = {
      if independent { return String(localized: "不关联任何工作区") }
      if project.unavailable == true { return String(localized: "暂时无法在此项目新建会话") }
      if let remark { return remark }
      return String(localized: "本机工作区")
    }()

    return Button {
      UIImpactFeedbackGenerator(style: .light).impactOccurred()
      choose(project)
    } label: {
      HStack(spacing: 14) {
        Image(systemName: independent ? "bubble.left.and.bubble.right.fill" : "folder.fill")
          .font(.system(size: independent ? 16 : 17, weight: .semibold))
          .foregroundStyle(color)
          .frame(width: 42, height: 42)
          .background(color.opacity(independent ? 0.14 : 0.12), in: Circle())
        VStack(alignment: .leading, spacing: 3) {
          HStack(spacing: 6) {
            Text(project.name)
              .font(.system(size: 15.5, weight: .semibold))
              .foregroundStyle(.primary)
              .lineLimit(1)
              .minimumScaleFactor(0.85)
              .truncationMode(.tail)
            if count > 0 || independent {
              Text(count > 0 ? "\(count)\(partial ? "+" : "") 会话" : "新对话")
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(independent ? Color.indigo : Color.secondary)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(
                  (independent ? Color.indigo : Color.secondary).opacity(0.12), in: Capsule()
                )
                .fixedSize()
            }
          }
          HStack(spacing: 4) {
            if remark != nil && project.unavailable != true {
              Image(systemName: "tag.fill")
                .font(.system(size: 9.5))
                .foregroundStyle(.indigo.opacity(0.75))
            }
            Text(subtitle)
              .font(.system(size: 11.5))
              .foregroundStyle(remark != nil && project.unavailable != true ? Color.indigo : Color.secondary)
              .lineLimit(1)
          }
        }
        Spacer()
        Image(systemName: project.unavailable == true ? "lock" : "chevron.right")
          .font(.system(size: 12.5, weight: .semibold))
          .foregroundStyle(Color(uiColor: .tertiaryLabel))
      }
      .padding(.horizontal, 14)
      .padding(.vertical, 12)
      .background(
        Color(uiColor: .secondarySystemBackground),
        in: RoundedRectangle(cornerRadius: 14, style: .continuous)
      )
      .overlay(
        RoundedRectangle(cornerRadius: 14, style: .continuous)
          .stroke(
            independent ? Color.indigo.opacity(0.2) : Color.primary.opacity(0.05),
            lineWidth: independent ? 1 : 0.5
          )
      )
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .disabled(project.unavailable == true)
    .contextMenu {
      if !independent {
        Button {
          editingAliasProject = project
          aliasDraft = aliases.alias(for: project.id) ?? ""
          showAliasAlert = true
        } label: {
          Label(remark == nil ? "设置工作区备注" : "编辑工作区备注", systemImage: "pencil")
        }
        if remark != nil {
          Button(role: .destructive) {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            aliases.setAlias(nil, for: project.id)
          } label: {
            Label("清除工作区备注", systemImage: "xmark.circle")
          }
        }
      }
    }
    .accessibilityIdentifier(independent ? "new.independent" : "new.project")
  }
}

private struct LaunchpadPromptTile: Identifiable {
  let id: String
  let title: String
  let subtitle: String
  let icon: String
  let tint: Color
  let starter: String

  static var items: [Self] {
    [
      Self(
        id: "review",
        title: String(localized: "代码审查"),
        subtitle: String(localized: "检查改动与潜在缺陷"),
        icon: "checklist.checked",
        tint: .indigo,
        starter: String(localized: "请帮我审查当前改动，重点关注边界条件、并发安全与潜在回归风险：\n")
      ),
      Self(
        id: "debug",
        title: String(localized: "定位修复"),
        subtitle: String(localized: "排查报错并给最小修复"),
        icon: "wrench.and.screwdriver.fill",
        tint: .orange,
        starter: String(localized: "请帮我排查以下问题，定位根因并给出最小可验证的修复方案：\n")
      ),
      Self(
        id: "architecture",
        title: String(localized: "架构拆解"),
        subtitle: String(localized: "梳理模块边界与调用链"),
        icon: "square.3.layers.3d",
        tint: .blue,
        starter: String(localized: "请帮我梳理这部分代码的模块边界、核心数据流与关键调用链：\n")
      ),
      Self(
        id: "qa",
        title: String(localized: "快速问答"),
        subtitle: String(localized: "方案对比与底层权衡"),
        icon: "sparkles",
        tint: .teal,
        starter: String(localized: "请对比以下方案的底层权衡、适用前提与主要风险：\n")
      ),
    ]
  }
}

private extension NewChatDrafts.Key {
  init(_ device: Device, project: String) {
    self.init(deviceID: device.id, grantVersion: device.grantVersion, project: project)
  }
}

@MainActor
private final class DraftSessionHolder: ObservableObject {
  @Published var chat: Conversation
  let device: Device
  private let drafts: NewChatDrafts

  init(device: Device, target: Snapshot.Chat, drafts: NewChatDrafts) {
    self.device = device
    self.drafts = drafts
    let draft = drafts.open(.init(device, project: target.project))
    self.chat = Conversation(device, target, newChatDraft: draft)
  }

  func switchWorkspace(
    to project: Snapshot.Project,
    authorized: Bool,
    draftDefault: ModelChoice?,
    onCreated: @escaping (Snapshot.Chat) -> Void
  ) {
    guard project.id != chat.chat.project, !chat.busy, !chat.importing else { return }
    let old = chat
    let key = NewChatDrafts.Key(device, project: project.id)
    if drafts.hasDraft(for: key), !old.photos.isEmpty || !old.files.isEmpty || !old.quotes.isEmpty {
      old.error = String(localized: "目标工作区已有草稿。请先发送或移除当前附件和引用，再切换工作区。")
      return
    }
    if !project.id.isEmpty {
      UserDefaults.standard.set(project.id, forKey: "home.lastProjectID")
    }
    let nextTarget = Snapshot.Chat(
      id: UUID().uuidString,
      title: project.name,
      project: project.id,
      active: false,
      updated: nil,
      model: nil,
      localDraft: true
    )
    let replacement = Conversation(device, nextTarget, newChatDraft: drafts.open(key))
    // Retarget the current message as before, unless that would overwrite another draft.
    if replacement.draft.isEmpty {
      replacement.draft = old.draft
      old.draft = ""
      replacement.photos = old.photos
      replacement.quotes = old.quotes
      replacement.model = old.model
      replacement.effort = old.effort
      replacement.nextSpeed = old.nextSpeed
      if old.permissionDraft != .inherit { replacement.permissionDraft = .expired }
      replacement.adoptDraftFiles(from: old)
    }
    replacement.streaming = authorized
    replacement.draftDefault = draftDefault
    replacement.onCreated = onCreated
    chat = replacement
  }
}

struct DraftConversation: View {
  @StateObject private var holder: DraftSessionHolder
  let authorized: Bool
  let onCreated: (Snapshot.Chat) -> Void

  init(
    device: Device, target: Snapshot.Chat, drafts: NewChatDrafts, authorized: Bool,
    onCreated: @escaping (Snapshot.Chat) -> Void
  ) {
    _holder = StateObject(
      wrappedValue: DraftSessionHolder(device: device, target: target, drafts: drafts))
    self.authorized = authorized
    self.onCreated = onCreated
  }

  var body: some View {
    DraftConversationContent(
      holder: holder,
      chat: holder.chat,
      authorized: authorized,
      onCreated: onCreated
    )
  }
}

private struct DraftConversationContent: View {
  @ObservedObject var holder: DraftSessionHolder
  @ObservedObject var chat: Conversation
  @EnvironmentObject private var deck: ModelDeck
  @ObservedObject private var workspaceCache = DraftWorkspaceCache.shared
  @ObservedObject private var aliases = WorkspaceAliasStore.shared
  @AppStorage("chat.launchpad") private var showLaunchpad = true
  @State private var choose = false
  @State private var expanded = false
  @State private var photos = false
  @State private var selected: [PhotosPickerItem] = []
  let authorized: Bool
  let onCreated: (Snapshot.Chat) -> Void

  private var availableProjects: [Snapshot.Project] {
    workspaceCache.projects(for: chat.device.id).filter { $0.unavailable != true }
  }

  private var currentProjectRemark: String? {
    guard !chat.chat.project.isEmpty else { return nil }
    return aliases.alias(for: chat.chat.project)
  }

  private var resolvedWorkspaceTitle: String {
    guard !chat.chat.project.isEmpty else { return String(localized: "独立会话") }
    if let matched = workspaceCache.projects(for: chat.device.id).first(where: {
      $0.id == chat.chat.project
    }) {
      return matched.name
    }
    return chat.chat.title
  }

  var body: some View {
    let _ = aliases.revision
    VStack(spacing: 0) {
      if !expanded {
        ScrollView {
          VStack(spacing: 18) {
            workspaceSwitcherPill
              .padding(.top, 14)

            if showLaunchpad {
              launchpadSection
            } else {
              VStack(spacing: 10) {
                Image(
                  systemName: chat.chat.project.isEmpty
                    ? "bubble.left.and.bubble.right" : "folder"
                )
                .font(.system(size: 32, weight: .medium))
                .foregroundStyle(.indigo)
                Text(resolvedWorkspaceTitle)
                  .font(.title3.weight(.semibold))
                  .lineLimit(2)
                Text(
                  chat.chat.project.isEmpty
                    ? String(localized: "不关联任何工作区")
                    : (currentProjectRemark ?? String(localized: "在此工作区开始新会话"))
                )
                .font(.subheadline)
                .foregroundStyle(.secondary)
              }
              .multilineTextAlignment(.center)
              .padding(.top, 44)
              .padding(.horizontal, 20)
            }
          }
          .frame(maxWidth: .infinity)
          .padding(.bottom, 20)
        }
        .scrollDismissesKeyboard(.interactively)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
        .onTapGesture {
          UIApplication.shared.sendAction(
            #selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        }
      }

      ChatComposer(chat: chat, full: authorized, expanded: $expanded, follow: .constant(true)) {
        action in
        if action == .model { choose = true }
        if action == .photos { photos = true }
        if action == .plan { chat.changeMode() }
      }
      .layoutPriority(1)
    }
    .id(chat.chat.id)
    .modifier(ModelMenu(chat: chat))
    .modexComposerPopoverHost()
    .navigationTitle("新建会话")
    .navigationBarTitleDisplayMode(.inline)
    .toolbar(expanded ? .hidden : .visible, for: .navigationBar)
    .navigationBarBackButtonHidden(chat.busy)
    .onAppear {
      chat.streaming = authorized
      chat.onCreated = onCreated
      consumeSharedFiles()
    }
    .onChange(of: ShareInbox.shared.deliveryTick) { _, _ in
      consumeSharedFiles()
    }
    .task(id: chat.device.id) {
      if workspaceCache.projects(for: chat.device.id).isEmpty,
        let snap = try? await API.snapshot(chat.device)
      {
        workspaceCache.update(
          projects: snap.projects, partial: snap.projectsPartial == true, for: chat.device.id)
      }
    }
    .onChange(of: authorized) { _, value in chat.streaming = value }
    .onChange(of: deck.favorites, initial: true) { _, choices in chat.draftDefault = choices.first }
    .photosPicker(
      isPresented: $photos,
      selection: $selected,
      maxSelectionCount: max(1, 6 - chat.photos.count),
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

  private var workspaceSwitcherPill: some View {
    let isIndependent = chat.chat.project.isEmpty
    return Menu {
      Button {
        selectProject(.independent)
      } label: {
        if isIndependent {
          Label("独立会话", systemImage: "checkmark")
        } else {
          Label("独立会话", systemImage: "bubble.left.and.bubble.right")
        }
      }
      if !availableProjects.isEmpty {
        Divider()
        ForEach(availableProjects) { item in
          let isCurrent = item.id == chat.chat.project
          let remark = aliases.alias(for: item.id)
          let labelText = remark.map { "\(item.name) · \($0)" } ?? item.name
          Button {
            selectProject(item)
          } label: {
            if isCurrent {
              Label(labelText, systemImage: "checkmark")
            } else {
              Label(labelText, systemImage: "folder")
            }
          }
        }
      }
    } label: {
      HStack(spacing: 7) {
        Image(systemName: isIndependent ? "bubble.left.and.bubble.right.fill" : "folder.fill")
          .font(.system(size: 12, weight: .semibold))
          .foregroundStyle(.indigo)
        VStack(alignment: .leading, spacing: 1) {
          Text(resolvedWorkspaceTitle)
            .font(
              .system(
                size: 13.5, weight: .semibold, design: isIndependent ? .default : .monospaced)
            )
            .foregroundStyle(.primary)
            .lineLimit(1)
          if let remark = currentProjectRemark {
            Text(remark)
              .font(.system(size: 10.5))
              .foregroundStyle(.secondary)
              .lineLimit(1)
          }
        }
        Image(systemName: "chevron.up.chevron.down")
          .font(.system(size: 10, weight: .semibold))
          .foregroundStyle(.secondary)
      }
      .padding(.horizontal, 13)
      .padding(.vertical, 8)
      .background(Color(uiColor: .secondarySystemBackground), in: Capsule())
      .overlay(Capsule().stroke(Color.indigo.opacity(0.24), lineWidth: 0.9))
    }
    .disabled(chat.busy || chat.importing)
    .accessibilityLabel("切换目标工作区")
    .accessibilityIdentifier("draft.workspaceSwitcher")
  }

  private var launchpadSection: some View {
    let columns = [
      GridItem(.flexible(), spacing: 10),
      GridItem(.flexible(), spacing: 10),
    ]
    return VStack(alignment: .leading, spacing: 12) {
      VStack(spacing: 4) {
        Text(chat.chat.project.isEmpty ? "开始一段新对话" : "在「\(resolvedWorkspaceTitle)」开始新会话")
          .font(.system(size: 18, weight: .semibold))
          .foregroundStyle(.primary)
          .lineLimit(2)
          .multilineTextAlignment(.center)
        Text("选择下方快捷起点，或直接在底部输入需求")
          .font(.system(size: 12.5))
          .foregroundStyle(.secondary)
          .multilineTextAlignment(.center)
      }
      .frame(maxWidth: .infinity)
      .padding(.top, 6)

      LazyVGrid(columns: columns, spacing: 10) {
        ForEach(LaunchpadPromptTile.items) { tile in
          Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            applyStarter(tile.starter)
          } label: {
            VStack(alignment: .leading, spacing: 8) {
              ZStack {
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                  .fill(tile.tint.opacity(0.14))
                  .frame(width: 32, height: 32)
                Image(systemName: tile.icon)
                  .font(.system(size: 14, weight: .semibold))
                  .foregroundStyle(tile.tint)
              }
              VStack(alignment: .leading, spacing: 2.5) {
                Text(tile.title)
                  .font(.system(size: 14, weight: .semibold))
                  .foregroundStyle(.primary)
                  .lineLimit(1)
                Text(tile.subtitle)
                  .font(.system(size: 11.5))
                  .foregroundStyle(.secondary)
                  .lineLimit(2)
                  .multilineTextAlignment(.leading)
              }
            }
            .frame(maxWidth: .infinity, minHeight: 96, alignment: .topLeading)
            .padding(12)
            .background(
              Color(uiColor: .secondarySystemBackground),
              in: RoundedRectangle(cornerRadius: 14, style: .continuous)
            )
            .overlay(
              RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(Color.primary.opacity(0.06), lineWidth: 0.7)
            )
          }
          .buttonStyle(.plain)
          .disabled(chat.busy)
          .accessibilityIdentifier("draft.launchpad." + tile.id)
        }
      }
      .padding(.horizontal, 16)
    }
    .frame(maxWidth: 460)
  }

  private func selectProject(_ project: Snapshot.Project) {
    UIImpactFeedbackGenerator(style: .light).impactOccurred()
    holder.switchWorkspace(
      to: project,
      authorized: authorized,
      draftDefault: deck.favorites.first,
      onCreated: onCreated
    )
  }

  private func consumeSharedFiles() {
    let targetID = chat.chat.id
    if let sharedText = ShareInbox.shared.takeTextDelivery(for: targetID) {
      let existing = chat.draft.trimmingCharacters(in: .whitespacesAndNewlines)
      chat.draft = existing.isEmpty ? sharedText : (chat.draft + "\n\n" + sharedText)
    }
    let delivered = ShareInbox.shared.takeDelivery(for: targetID)
    guard !delivered.isEmpty else { return }
    let imageFiles = delivered.filter(\.isImage)
    var otherFiles = delivered.filter { !$0.isImage }
    let activeModel = deck.active(chat).model
    let allowsImgs = !authorized || deck.rows.first(where: { $0.id == activeModel })?.images != false
    if !imageFiles.isEmpty {
      let remaining = allowsImgs ? max(0, PhotoDraft.maxPhotos - chat.photos.count) : 0
      let asPhotos = Array(imageFiles.prefix(remaining))
      let overflow = Array(imageFiles.dropFirst(remaining))
      otherFiles.append(contentsOf: overflow)
      if !asPhotos.isEmpty {
        Task {
          let loaded: [UIImage] = await Task.detached(priority: .userInitiated) {
            asPhotos.compactMap { file -> UIImage? in
              defer {
                try? FileManager.default.removeItem(at: file.url.deletingLastPathComponent())
              }
              guard let data = try? Data(contentsOf: file.url) else { return nil }
              return UIImage(data: data)
            }
          }.value
          if !loaded.isEmpty {
            await chat.addImages(loaded)
          }
        }
      }
    }
    if !otherFiles.isEmpty {
      let dirsToClean = otherFiles.map { $0.url.deletingLastPathComponent() }
      chat.addFiles(from: otherFiles.map(\.url)) { _ in
        Task.detached(priority: .utility) {
          for dir in dirsToClean {
            try? FileManager.default.removeItem(at: dir)
          }
        }
      }
    }
  }

  private func applyStarter(_ starter: String) {
    let trimmed = chat.draft.trimmingCharacters(in: .whitespacesAndNewlines)
    if trimmed.isEmpty {
      chat.draft = starter
    } else if !chat.draft.hasPrefix(starter) {
      chat.draft = starter + chat.draft
    }
  }
}
