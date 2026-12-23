import SwiftUI

struct LibraryLinks: View {
  let device: Device
  let openTask: (Snapshot.Chat) -> Void
  var body: some View {
    Section("工具与能力") {
      NavigationLink {
        LibraryScreen(device: device, openTask: openTask)
      } label: {
        Label("MCP 与技能 · 工具与任务看板", systemImage: "square.grid.2x2")
      }
      NavigationLink {
        LibraryScreen(device: device, kind: "plugins", openTask: openTask)
      } label: {
        Label("已安装插件", systemImage: "puzzlepiece.extension")
      }
      NavigationLink {
        MemorySettings(device: device)
      } label: {
        Label("全局记忆", systemImage: "brain.head.profile")
      }
      NavigationLink {
        LibraryScreen(device: device, kind: "models")
      } label: {
        Label("可用模型", systemImage: "cpu")
      }
    }
  }
}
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
    case "skills": return "技能"
    case "tasks": return "运行中的对话"
    case "models": return "模型"
    default: return "已安装插件"
    }
  }
  var board: Bool { ["mcp", "skills", "plugins", "tasks", "schedule"].contains(kind) }
  var prompt: String {
    switch kind {
    case "mcp": return "搜索 MCP 服务或工具名称"
    case "skills": return "搜索技能名称或描述"
    case "plugins": return "搜索插件名称或描述"
    case "schedule": return "搜索定时任务或提示词"
    case "tasks": return "搜索命令或会话标题"
    default: return "搜索"
    }
  }
  var body: some View {
    VStack(spacing: 0) {
      if board {
        Picker("能力", selection: $kind) {
          Text("MCP").tag("mcp")
          Text("技能").tag("skills")
          Text("插件").tag("plugins")
          if thread != nil || scheduleAccess.read { Text("定时").tag("schedule") }
          Text("任务").tag("tasks")
        }.pickerStyle(.segmented).padding(.horizontal, 16).padding(.top, 10).padding(.bottom, 8)
      }
      if kind == "schedule" {
        ScheduleBoard(
          device: device, thread: thread, search: search, revision: scheduleRevision,
          prepare: prepareSchedule)
      } else {
        List {
          if kind == "mcp", let mcpNotice {
            Label(
              mcpNotice, systemImage: mcpSuccess ? "checkmark.circle" : "exclamationmark.triangle"
            )
            .font(.footnote).foregroundStyle(mcpSuccess ? Color.secondary : .orange)
          }
          if kind == "skills" && search.isEmpty { MemoryLink(device: device) }
          if let error {
            Text(error).foregroundStyle(.secondary)
          } else if kind == "tasks", let taskReport {
            TerminalBoard(
              device: device, report: taskReport, current: thread?.id, search: search,
              open: openTask,
              refresh: { await load(preserve: true) })
          } else if let resources {
            let matches = resources.filter {
              search.isEmpty || $0.name.localizedCaseInsensitiveContains(search)
                || $0.detail.localizedCaseInsensitiveContains(search)
                || ($0.options?.contains(where: { $0.localizedCaseInsensitiveContains(search) })
                  == true)
            }
            if kind == "plugins" {
              PluginBoard(
                device: device, installed: resources, search: search,
                refresh: { await load(preserve: true) })
            } else if kind == "mcp" {
              if matches.isEmpty {
                Section {
                  VStack(spacing: 8) {
                    Image(systemName: "magnifyingglass").font(.system(size: 32)).foregroundColor(
                      .secondary)
                    Text("未找到匹配的 MCP 服务或工具").font(.system(size: 14)).foregroundColor(.secondary)
                  }.frame(maxWidth: .infinity).padding(.vertical, 24)
                }
              }
              ForEach(matches) { r in
                MCPServerSection(item: r, search: search, busy: mcpBusy) { mcpTarget = r }
              }
            } else if kind == "skills", !matches.isEmpty {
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
                ForEach(matches) { r in
                  if let options = r.options, !options.isEmpty {
                    DisclosureGroup {
                      ForEach(options, id: \.self) {
                        Text($0).font(.footnote.monospaced()).textSelection(.enabled)
                      }
                    } label: {
                      row(r)
                    }
                  } else {
                    row(r)
                  }
                }
              }
            }
          } else {
            ProgressView()
          }
        }
      }
    }
    .presentationDragIndicator(.visible)
    .navigationTitle(board ? "工具与任务看板" : title).navigationBarTitleDisplayMode(.inline)
    .modifier(
      BoardSearch(
        enabled: kind != "schedule" || scheduleAccess.read, search: $search, prompt: prompt)
    )
    .onChange(of: kind) { _, _ in
      search = ""
      mcpNotice = nil
    }
    .modifier(MCPConfirmation(target: $mcpTarget) { item in Task { await configure(item) } })
    .refreshable { if kind == "schedule" { scheduleRevision += 1 } else { await load() } }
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
        }, onDisabled: { onDisabled?($0) })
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
      mcpNotice = "已在电脑的个人配置中\(original ? "停用" : "启用") \(item.name)。已打开的对话可能需要重新打开。"
      UINotificationFeedbackGenerator().notificationOccurred(.success)
    } catch LinkFailure.changed {
      mcpNotice = "电脑上的配置已变化，请核对后再操作。"
    } catch LinkFailure.denied {
      mcpNotice = "请在电脑端确认 MCP 服务管理权限。"
    } catch {
      mcpNotice = "暂时无法确认修改结果，请先在电脑上核对配置。"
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
struct ModelSelector: View {
  let device: Device
  @Binding var model: String
  @Binding var effort: String
  @Environment(\.dismiss) private var dismiss
  @State private var items: [Resource]?
  @State private var error: String?
  var body: some View {
    NavigationStack {
      List {
        Button("沿用当前会话") {
          model = ""
          effort = ""
          dismiss()
        }
        if let error {
          Text(error)
        } else if let items {
          ForEach(items) { item in
            DisclosureGroup {
              ForEach(item.options ?? [item.preferred ?? ""], id: \.self) { o in
                Button {
                  model = item.id
                  effort = o
                  dismiss()
                } label: {
                  HStack {
                    Text(o.isEmpty ? "默认" : o)
                    Spacer()
                    if model == item.id && effort == o { Image(systemName: "checkmark") }
                  }
                }
              }
            } label: {
              VStack(alignment: .leading) {
                Text(item.name).font(.headline)
                Text(item.detail).font(.footnote).foregroundStyle(.secondary).lineLimit(2)
              }
            }
          }
        } else {
          ProgressView()
        }
      }.navigationTitle("选择模型").navigationBarTitleDisplayMode(.inline).toolbar {
        Button("完成") { dismiss() }
      }
    }.task {
      do { items = try await API.library(device, "models") } catch {
        self.error = error.localizedDescription
      }
    }
  }
}
struct NewChat: View {
  let device: Device
  let snapshot: Snapshot
  let created: (Snapshot.Chat) -> Void
  @State private var project = ""
  @State private var text = ""
  @State private var model = ""
  @State private var effort = ""
  @State private var choose = false
  @State private var error: String?
  @State private var busy = false
  @Environment(\.dismiss) private var dismiss
  var body: some View {
    NavigationStack {
      Form {
        if snapshot.full {
          Section("工作区") {
            ForEach(snapshot.projects) { p in
              Button {
                project = p.id
              } label: {
                HStack {
                  Label(p.name, systemImage: "folder")
                  Spacer()
                  if project == p.id { Image(systemName: "checkmark") }
                }
              }
            }
          }
          Section {
            Button {
              choose = true
            } label: {
              Label(model.isEmpty ? "默认模型" : model + " · " + effort, systemImage: "cpu")
            }
            TextField("发送给 Agent 的指令…", text: $text, axis: .vertical).lineLimit(4...12)
          }
          if let error { Text(error).foregroundStyle(.orange) }
        } else {
          Text("新建对话需要在 Mac 网关中为这台设备选择「对话控制 · 全部」。")
        }
      }.navigationTitle("新建对话").navigationBarTitleDisplayMode(.inline)
        .toolbar {
          ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() }.disabled(busy) }
          ToolbarItem(placement: .confirmationAction) {
            Button("发送") { Task { await submit() } }.disabled(
              busy || project.isEmpty
                || text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
          }
        }
        .sheet(isPresented: $choose) {
          ModelSelector(device: device, model: $model, effort: $effort)
        }
    }.interactiveDismissDisabled(busy)
  }
  func submit() async {
    busy = true
    defer { busy = false }
    do {
      let receipt = try await API.mutate(
        device, Mutation(kind: "create", text: text, model: model, effort: effort, project: project)
      )
      created(
        .init(
          id: receipt.thread, title: String(text.prefix(48)), project: project, active: true,
          updated: Int(Date().timeIntervalSince1970), model: model))
    } catch { self.error = error.localizedDescription }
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
