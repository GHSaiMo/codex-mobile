// Board layout and search adapted from Multigravity's McpSkillsSheet.
// See ../Multigravity-LICENSE.txt.
import SwiftUI

struct LibraryScreen: View {
  let device: Device
  @State var kind = "mcp"
  var thread: Snapshot.Chat?
  var openTask: ((Snapshot.Chat) -> Void)?
  var prepareSchedule: (() -> Void)?
  @State private var scheduleRevision = 0
  @Environment(\.scheduleAccess) private var scheduleAccess
  @Environment(\.mcpAdmin) private var mcpAdmin
  @State private var mcpTarget: Resource?
  @State private var mcpBusy = false
  @State private var mcpSuccess = false
  @State private var mcpNotice: String?
  @State private var taskReport: TerminalReport?
  @State private var taskUnavailable = false
  @State private var taskRevision = 0
  var onDisabled: ((String) -> Void)?
  var pick: ((Resource) -> Void)?
  @State private var skillDetail: Resource?
  @Environment(\.pluginPermissions) private var pluginPermissions
  @State private var resources: [Resource]?
  @State private var error: String?
  @State private var search = ""
  private var title: String {
    switch kind {
    case "mcp": return "MCP"
    case "skills": return String(localized: "技能")
    case "tasks": return String(localized: "运行中的对话")
    case "models": return String(localized: "可用模型")
    case "schedule": return String(localized: "定时任务")
    default: return String(localized: "已安装插件")
    }
  }
  var board: Bool { ["mcp", "skills", "plugins", "tasks", "schedule"].contains(kind) }
  var prompt: String {
    switch kind {
    case "mcp": return String(localized: "搜索 MCP 服务或工具名称")
    case "skills": return String(localized: "搜索技能名称或描述")
    case "plugins": return String(localized: "搜索插件名称或描述")
    case "schedule": return String(localized: "搜索定时任务或提示词")
    case "tasks": return String(localized: "搜索命令或会话标题")
    case "models": return String(localized: "搜索模型名称或描述")
    default: return String(localized: "搜索")
    }
  }
  var body: some View {
    VStack(spacing: 0) {
      if board {
        Picker("能力", selection: $kind) {
          Text("MCP").tag("mcp")
          Text("技能").tag("skills")
          Text("插件").tag("plugins")
          Text("定时").tag("schedule")
          Text("任务").tag("tasks")
        }.pickerStyle(.segmented).padding(.horizontal, 16).padding(.top, 10).padding(.bottom, 8)
      }
      if kind == "schedule", thread == nil && !scheduleAccess.read {
        ContentUnavailableView(
          "定时任务未授权", systemImage: "clock.badge.exclamationmark",
          description: Text("在电脑的 Modex 网关为此设备开启「允许查看会话定时任务及提示词」。也可以进入对话，在「技能 → 定时」中拟定任务。"))
      } else if kind == "schedule" {
        ScheduleBoard(
          device: device, thread: thread, search: search, revision: scheduleRevision,
          prepare: prepareSchedule)
      } else if let error {
        VStack(spacing: 12) {
          Image(systemName: "exclamationmark.triangle").font(.system(size: 40))
            .foregroundStyle(.orange)
          Text("未能载入\(title)").font(.headline)
          Text(error).font(.footnote).foregroundStyle(.secondary)
          Button("重试") { Task { await load() } }.buttonStyle(.borderedProminent)
            .padding(.top, 8)
        }
        .padding(.horizontal, 32).multilineTextAlignment(.center)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
      } else if resources == nil && (kind != "tasks" || taskReport == nil) {
        ProgressView("正在读取\(title)…").font(.subheadline).foregroundStyle(.secondary)
          .frame(maxWidth: .infinity, maxHeight: .infinity)
      } else {
        List {
          if kind == "mcp", let mcpNotice {
            Label(
              mcpNotice, systemImage: mcpSuccess ? "checkmark.circle" : "exclamationmark.triangle"
            )
            .font(.footnote).foregroundStyle(mcpSuccess ? Color.secondary : .orange)
          }
          if kind == "skills" && search.isEmpty { MemoryLink(device: device) }
          if kind == "tasks", let taskReport {
            TerminalBoard(
              device: device, report: taskReport, current: thread?.id, search: search,
              open: openTask,
              refresh: { await load(preserve: true) })
          } else if let resources {
            let matches = resources.filter {
              search.isEmpty || $0.name.localizedCaseInsensitiveContains(search)
                || $0.detail.localizedCaseInsensitiveContains(search)
                || (kind == "models" && $0.id.localizedCaseInsensitiveContains(search))
                || ($0.options?.contains(where: { $0.localizedCaseInsensitiveContains(search) })
                  == true)
            }
            if kind == "plugins" {
              PluginBoard(
                device: device, installed: resources, search: search,
                refresh: { await load(preserve: true) })
            } else if kind == "mcp" {
              if matches.isEmpty {
                empty("暂未检测到 MCP 服务", "未找到匹配的 MCP 服务或工具", "wrench.and.screwdriver")
              }
              ForEach(matches) { r in
                MCPServerSection(item: r, search: search, busy: mcpBusy) { mcpTarget = r }
              }
            } else if kind == "skills" {
              if matches.isEmpty { empty("当前没有可用技能", "未找到匹配的技能", "wand.and.stars") }
              ForEach(matches) { r in
                Section {
                  Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    skillDetail = r
                  } label: {
                    SkillRow(skill: r)
                  }
                  .buttonStyle(.plain).accessibilityIdentifier("skill." + r.name)
                }
              }
            } else if kind == "models" {
              if matches.isEmpty {
                empty("当前没有可用模型", "未找到匹配的模型", "cpu")
              } else {
                Section("桌面模型列表 · \(matches.count)") {
                  ForEach(matches) { item in ModelInformation(item: item) }
                }
              }
            } else {
              if kind == "tasks" && taskUnavailable {
                Text("未能读取后台终端，以下仅列出运行中的对话。").font(.footnote).foregroundStyle(.secondary)
              }
              Section("\(title) · \(matches.count)") {
                if matches.isEmpty {
                  Text(search.isEmpty && kind == "tasks" ? "最近的对话中没有运行中的任务" : "没有匹配的内容")
                    .foregroundStyle(
                      .secondary)
                }
                ForEach(matches) { r in row(r) }
              }
            }
          }
        }.listStyle(.insetGrouped)
      }
    }
    .background {
      if board {
        BoardRefreshBridge().frame(width: 0, height: 0).accessibilityHidden(true)
      }
    }
    .presentationDragIndicator(.visible)
    .navigationTitle(board ? String(localized: "工具与任务看板") : title)
    .navigationBarTitleDisplayMode(.inline)
    .modifier(
      BoardSearch(
        enabled: kind != "schedule" || scheduleAccess.read, search: $search, prompt: prompt)
    )
    .onChange(of: kind) { _, _ in
      search = ""
      mcpNotice = nil
      taskReport = nil
      error = nil
      resources = nil
      UISelectionFeedbackGenerator().selectionChanged()
    }
    .environment(\.mcpDevice, device)
    .modifier(
      MCPConfirmation(
        target: $mcpTarget,
        isMCPTab: kind == "mcp",
        onReloaded: {
          if kind == "mcp" { await load(preserve: true) }
        }
      ) { item in
        Task { await configure(item) }
      }
    )
    .refreshable {
      if kind == "schedule" { scheduleRevision += 1 } else { await load(preserve: true) }
    }
    .task(
      id: kind + (kind == "plugins" ? pluginPermissions.key : kind == "mcp" ? String(mcpAdmin) : "")
    ) {
      await load()
      while kind == "tasks" && !Task.isCancelled && taskReport != nil {
        do { try await Task.sleep(for: .seconds(6)) } catch { return }
        if kind == "tasks" && !Task.isCancelled { await load(preserve: true) }
      }
    }
    .sheet(item: $skillDetail) { item in
      SkillDetail(
        device: device, thread: thread?.id ?? "", skill: item, canPick: pick != nil,
        select: { chosen in
          skillDetail = nil
          pick?(chosen)
        },
        refresh: {
          await load(preserve: true)
          return resources?.first(where: { $0.id == item.id })
        }, onDisabled: { onDisabled?($0) }
      ).modexPage()
    }
  }
  private func empty(
    _ noItems: LocalizedStringKey, _ noMatches: LocalizedStringKey, _ icon: String
  ) -> some View {
    Section {
      VStack(spacing: 8) {
        Image(systemName: search.isEmpty ? icon : "magnifyingglass").font(.system(size: 32))
        Text(search.isEmpty ? noItems : noMatches).font(.system(size: 14))
      }.foregroundStyle(.secondary).frame(maxWidth: .infinity).padding(.vertical, 24)
    }
  }
  @MainActor private func configure(_ item: Resource) async {
    guard mcpAdmin, !mcpBusy, kind == "mcp", let original = item.server?.configured,
      let version = item.version
    else { return }
    mcpBusy = true
    mcpSuccess = false
    mcpNotice = nil
    defer { mcpBusy = false }
    do {
      _ = try await API.mutate(
        device,
        Mutation(
          kind: original ? "disableMCP" : "enableMCP", thread: thread?.id ?? "", entry: item.id,
          version: version))
      mcpSuccess = true
      mcpNotice =
        original
        ? String(localized: "已在电脑的个人配置中停用 \(item.name)。已打开的对话可能需要重新打开。")
        : String(localized: "已在电脑的个人配置中启用 \(item.name)。已打开的对话可能需要重新打开。")
      UINotificationFeedbackGenerator().notificationOccurred(.success)
    } catch LinkFailure.changed {
      mcpNotice = String(localized: "电脑上的配置已变化，请核对后再操作。")
    } catch LinkFailure.denied {
      mcpNotice = String(localized: "请在电脑端确认 MCP 服务管理权限。")
    } catch {
      mcpNotice = String(localized: "暂时无法确认修改结果，请先在电脑上核对配置。")
    }
    if kind == "mcp" { await load(preserve: true) }
  }
  private func load(preserve: Bool = false) async {
    let key = kind
    if key == "schedule" { return }
    error = nil
    if !preserve {
      resources = nil
      taskReport = nil
    }
    taskRevision += 1
    let revision = taskRevision
    if key == "tasks" {
      do {
        let report = try await API.fetch(
          TerminalReport.self, device,
          API.path("library", ["kind": "terminals", "thread": thread?.id ?? ""]))
        if !Task.isCancelled && key == kind && revision == taskRevision {
          taskReport = report
          taskUnavailable = false
        }
        return
      } catch {
        guard !Task.isCancelled && key == kind && revision == taskRevision else { return }
        taskReport = nil
        taskUnavailable = true
        // Older gateways can still show running conversations.
      }
    }
    do {
      let result: [Resource]
      if let thread, ["skills", "mcp"].contains(key) {
        result = try await API.fetch(
          [Resource].self, device, API.path("library", ["kind": key, "thread": thread.id]))
      } else {
        result = try await API.library(device, key)
      }
      if !Task.isCancelled && key == kind && revision == taskRevision { resources = result }
    } catch {
      if !Task.isCancelled && key == kind && revision == taskRevision {
        resources = nil
        self.error = error.localizedDescription
      }
    }
  }
  func row(_ r: Resource) -> some View {
    VStack(alignment: .leading, spacing: 6) {
      HStack {
        Text(r.name).font(.headline)
        Spacer()
        if kind != "models" || r.enabled {
          Text(kind == "models" ? "默认" : kind == "tasks" ? "运行中" : r.enabled ? "可用" : "未启用").font(
            .caption
          ).foregroundStyle(
            r.enabled ? Color.green : .secondary)
        }
      }
      if !r.detail.isEmpty {
        Text(r.detail).font(.footnote).foregroundStyle(.secondary).lineLimit(4)
      }
    }.padding(.vertical, 3)
  }
}
// A catalog entry describes what the provider advertises. Local favorites
// and per-turn overrides are separate from the provider's own defaults.
private struct ModelInformation: View {
  let item: Resource
  @Environment(\.canChooseSpeed) private var canChooseSpeed
  var body: some View {
    let row = ModelPickerRow(item)
    DisclosureGroup {
      if item.id != row.title {
        Text(item.id).font(.footnote.monospaced()).textSelection(.enabled)
      }
      if let images = row.images {
        LabeledContent(
          "输入", value: images ? String(localized: "文字、图片") : String(localized: "文字"))
      }
      if let choices = item.options, !choices.isEmpty {
        VStack(alignment: .leading, spacing: 6) {
          Text("推理强度").foregroundStyle(.secondary)
          ForEach(row.variantsTopToBottom) { option in
            HStack {
              Text(option.effortLabel)
              Spacer()
              if option.effort == item.preferred {
                Text("模型默认").font(.caption).foregroundStyle(.secondary)
              }
            }
          }
        }
      }
      if !row.speeds.isEmpty {
        LabeledContent(
          "单轮速度",
          value: ([SpeedTier.standard] + row.speeds).map(\.title).joined(
            separator: String(localized: "、")))
        if !canChooseSpeed {
          Text("如需为下一轮选择速度，请在电脑的 Modex 网关为此设备单独开启。")
            .font(.footnote).foregroundStyle(.secondary)
        }
      }
      if row.images == nil && row.speeds.isEmpty && item.options?.isEmpty != false
        && item.id == row.title
      {
        Text("当前桌面未返回更多模型信息。").font(.footnote).foregroundStyle(.secondary)
      }
    } label: {
      VStack(alignment: .leading, spacing: 4) {
        HStack {
          Text(row.title).font(.headline)
          if item.enabled {
            Text("默认").font(.caption.bold()).foregroundStyle(.green)
          }
        }
        if !item.detail.isEmpty {
          Text(item.detail).font(.footnote).foregroundStyle(.secondary).lineLimit(3)
        }
      }.padding(.vertical, 3)
    }.font(.subheadline).accessibilityIdentifier("model.entry." + row.id)
  }
}

struct ModelSelector: View {
  let device: Device
  @Binding var model: String
  @Binding var effort: String
  @Environment(\.dismiss) private var dismiss
  @State private var items: [Resource]?
  @State private var error: String?
  @State private var search = ""

  private var filteredItems: [Resource] {
    guard let items else { return [] }
    let q = search.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !q.isEmpty else { return items }
    return items.filter { item in
      let row = ModelPickerRow(item)
      return row.title.localizedCaseInsensitiveContains(q)
        || item.id.localizedCaseInsensitiveContains(q)
        || item.name.localizedCaseInsensitiveContains(q)
        || item.detail.localizedCaseInsensitiveContains(q)
    }
  }

  var body: some View {
    NavigationStack {
      List {
        if search.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
          Section {
            Button {
              model = ""
              effort = ""
              dismiss()
            } label: {
              HStack {
                Label("沿用当前会话", systemImage: "arrow.uturn.backward.circle")
                  .foregroundStyle(.primary)
                Spacer()
                if model.isEmpty {
                  Image(systemName: "checkmark")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(.indigo)
                }
              }
            }
          }
        }

        if let error {
          Section {
            VStack(alignment: .leading, spacing: 8) {
              Text(error).font(.footnote).foregroundStyle(.orange)
              Button("重试") {
                Task { await loadModels() }
              }.buttonStyle(.borderedProminent).tint(.indigo)
            }.padding(.vertical, 4)
          }
        } else if items != nil {
          let matches = filteredItems
          if matches.isEmpty {
            ContentUnavailableView.search(text: search)
          } else {
            Section("可用模型 · \(matches.count)") {
              ForEach(matches) { item in
                let row = ModelPickerRow(item)
                let isSelectedModel = model == item.id
                DisclosureGroup {
                  ForEach(row.variantsTopToBottom) { option in
                    Button {
                      UIImpactFeedbackGenerator(style: .light).impactOccurred()
                      model = item.id
                      effort = option.effort
                      dismiss()
                    } label: {
                      HStack {
                        Text(option.effortLabel)
                          .foregroundStyle(.primary)
                        if option.effort == item.preferred {
                          Text("推荐")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.indigo)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1.5)
                            .background(Color.indigo.opacity(0.12), in: Capsule())
                        }
                        Spacer()
                        if model == item.id && effort == option.effort {
                          Image(systemName: "checkmark")
                            .font(.system(size: 13, weight: .bold))
                            .foregroundStyle(.indigo)
                        }
                      }
                    }
                  }
                } label: {
                  VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 6) {
                      Text(row.title)
                        .font(.system(size: 15.5, weight: .semibold))
                        .foregroundStyle(isSelectedModel ? Color.indigo : Color.primary)
                        .lineLimit(1)
                      if item.enabled {
                        capabilityBadge(String(localized: "默认"), icon: "checkmark.seal.fill", color: .green)
                      }
                    }
                    HStack(spacing: 5) {
                      if row.images == true {
                        capabilityBadge(String(localized: "识图"), icon: "photo", color: .teal)
                      } else if row.images == false {
                        capabilityBadge(String(localized: "纯文本"), icon: "text.alignleft", color: .secondary)
                      }
                      if !row.speeds.isEmpty {
                        capabilityBadge(String(localized: "多档加速"), icon: "bolt.fill", color: .orange)
                      }
                      if row.hasSubmenu {
                        capabilityBadge(
                          String(localized: "\(row.variantsTopToBottom.count) 档推理"),
                          icon: "slider.horizontal.3",
                          color: .indigo
                        )
                      }
                    }
                    if !item.detail.isEmpty {
                      Text(item.detail)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                    }
                  }
                  .padding(.vertical, 3)
                }
              }
            }
          }
        } else {
          Section {
            HStack {
              Spacer()
              ProgressView("正在加载模型列表…")
              Spacer()
            }
            .padding(.vertical, 16)
          }
        }
      }
      .listStyle(.insetGrouped)
      .searchable(
        text: $search,
        placement: .navigationBarDrawer(displayMode: .always),
        prompt: "搜索模型名称或能力"
      )
      .navigationTitle("选择模型")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .topBarTrailing) {
          Button("关闭") { dismiss() }
        }
      }
      .presentationDragIndicator(.visible)
    }.modexPage().task {
      await loadModels()
    }
  }

  private func loadModels() async {
    error = nil
    do { items = try await API.library(device, "models") } catch {
      self.error = error.localizedDescription
    }
  }

  private func capabilityBadge(_ text: String, icon: String, color: Color) -> some View {
    HStack(spacing: 3) {
      Image(systemName: icon)
        .font(.system(size: 9, weight: .semibold))
      Text(text)
        .font(.system(size: 10, weight: .semibold))
    }
    .foregroundStyle(color)
    .padding(.horizontal, 6)
    .padding(.vertical, 2)
    .background(color.opacity(0.12), in: Capsule())
    .fixedSize()
  }
}
struct BoardSearch: ViewModifier {
  let enabled: Bool
  @Binding var search: String
  let prompt: String
  func body(content: Content) -> some View {
    if enabled, #available(iOS 26.0, *) {
      content.searchable(text: $search, prompt: prompt)
    } else if enabled {
      content.searchable(
        text: $search, placement: .navigationBarDrawer(displayMode: .always), prompt: prompt)
    } else {
      content
    }
  }
}

// Keep pull-to-refresh below the pinned tabs, without moving the search bar.
private struct BoardRefreshBridge: UIViewControllerRepresentable {

  final class DetachViewController: UIViewController {
    private var didDetachTopScrollView = false

    override func didMove(toParent parent: UIViewController?) {
      super.didMove(toParent: parent)
      detachTopContentScrollViewIfNeeded()
    }

    override func viewWillAppear(_ animated: Bool) {
      super.viewWillAppear(animated)
      detachTopContentScrollViewIfNeeded()
    }

    override func viewDidAppear(_ animated: Bool) {
      super.viewDidAppear(animated)
      detachTopContentScrollViewIfNeeded()
    }

    override func viewDidLayoutSubviews() {
      super.viewDidLayoutSubviews()
      detachTopContentScrollViewIfNeeded()
    }

    func detachTopContentScrollViewIfNeeded() {
      var cursor = parent
      while let hostVC = cursor {
        if let nav = hostVC.navigationController, nav.viewControllers.contains(hostVC) {
          if !didDetachTopScrollView || hostVC.contentScrollView(for: .top) != nil {
            hostVC.setContentScrollView(nil, for: .top)
            didDetachTopScrollView = true
          }
          break
        }
        cursor = hostVC.parent
      }
    }
  }

  func makeUIViewController(context: Context) -> DetachViewController {
    let vc = DetachViewController()
    vc.view.isUserInteractionEnabled = false
    vc.view.backgroundColor = .clear
    return vc
  }

  func updateUIViewController(_ uiViewController: DetachViewController, context: Context) {
    uiViewController.detachTopContentScrollViewIfNeeded()
    DispatchQueue.main.async { [weak uiViewController] in
      uiViewController?.detachTopContentScrollViewIfNeeded()
    }
  }
}
