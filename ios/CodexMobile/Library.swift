import SwiftUI

struct LibraryLinks: View {
  let device: Device
  var body: some View {
    Section("工具与能力") {
      NavigationLink {
        LibraryScreen(device: device)
      } label: {
        Label("MCP 与技能", systemImage: "square.grid.2x2")
      }
      NavigationLink {
        LibraryScreen(device: device, kind: "plugins")
      } label: {
        Label("本地插件", systemImage: "puzzlepiece.extension")
      }
      NavigationLink {
        LibraryScreen(device: device, kind: "memory")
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
  var pick: ((Resource) -> Void)?
  @State private var resources: [Resource]?
  @State private var error: String?
  @State private var search = ""
  @Environment(\.dismiss) private var dismiss
  private var title: String {
    switch kind {
    case "mcp": return "MCP"
    case "skills": return "技能"
    case "memory": return "全局记忆"
    case "models": return "模型"
    default: return "本地插件"
    }
  }
  var body: some View {
    List {
      if kind == "mcp" || kind == "skills" {
        Picker("能力", selection: $kind) {
          Text("MCP").tag("mcp")
          Text("技能").tag("skills")
        }.pickerStyle(.segmented).listRowBackground(Color.clear)
      }
      if let error {
        Text(error).foregroundStyle(.secondary)
      } else if let resources {
        let matches = resources.filter {
          search.isEmpty || $0.name.localizedCaseInsensitiveContains(search)
            || $0.detail.localizedCaseInsensitiveContains(search)
        }
        Section("\(title) · \(matches.count)") {
          ForEach(matches) { r in
            if let pick, kind == "skills", r.enabled {
              Button {
                pick(r)
                dismiss()
              } label: {
                row(r)
              }.buttonStyle(.plain)
            } else if let options = r.options, !options.isEmpty {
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
      } else {
        ProgressView()
      }
    }
    .navigationTitle(title).navigationBarTitleDisplayMode(.inline)
    .searchable(text: $search, prompt: "搜索")
    .task(id: kind) {
      let key = kind
      error = nil
      resources = nil
      do {
        let result = try await API.library(device, key)
        if !Task.isCancelled { resources = result }
      } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
    }
  }
  func row(_ r: Resource) -> some View {
    VStack(alignment: .leading, spacing: 6) {
      HStack {
        Text(r.name).font(.headline)
        Spacer()
        if kind != "models" || r.enabled {
          Text(kind == "models" ? "默认" : r.enabled ? "可用" : "未启用").font(.caption).foregroundStyle(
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
