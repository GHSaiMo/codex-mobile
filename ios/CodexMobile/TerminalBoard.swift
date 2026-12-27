// Background task rows adapted from Multigravity's McpSkillsSheet.
// See ../Multigravity-LICENSE.txt.
import SwiftUI

struct BackgroundTask: Decodable {
  let id, thread, command, version: String?
  var tag: String { id.map { "#" + $0.prefix(6).uppercased() } ?? "" }
  let cpu: Double?
  let rss: Int?
}
struct TerminalReport: Decodable {
  struct Group: Decodable, Identifiable {
    let chat: Snapshot.Chat
    let tasks: [BackgroundTask]
    var id: String { chat.id }
  }
  let sections: [Group]
  let partial: Bool
}

struct TerminalBoard: View {
  let device: Device
  let report: TerminalReport
  let current: String?
  let search: String
  let open: ((Snapshot.Chat) -> Void)?
  let refresh: () async -> Void
  @State private var confirmStopAll = false
  @State private var stoppingAll = false
  @State private var batchError: String?
  private func matches(_ title: String) -> Bool {
    search.isEmpty || title.localizedCaseInsensitiveContains(search)
  }
  var body: some View {
    let active = report.sections.filter { $0.chat.active && matches($0.chat.title) }
    let groups = report.sections.compactMap { g -> TerminalReport.Group? in
      let tasks = g.tasks.filter { matches(g.chat.title) || matches($0.command ?? "") }
      return tasks.isEmpty ? nil : .init(chat: g.chat, tasks: tasks)
    }
    let stoppable: [(chat: Snapshot.Chat, task: BackgroundTask)] = groups.flatMap { group in
      group.tasks.compactMap { task in
        guard task.version != nil, task.id != nil, task.thread == group.chat.id else { return nil }
        return (group.chat, task)
      }
    }
    if report.partial {
      Text("仅显示已读取的任务。可在对应会话中查看后台终端。").font(.footnote).foregroundStyle(.secondary)
    }
    if let batchError {
      Text(batchError).font(.footnote).foregroundStyle(.orange)
    }
    if active.isEmpty && groups.isEmpty {
      Section {
        VStack(spacing: 10) {
          Image(systemName: "terminal").font(.system(size: 32))
          Text(!search.isEmpty ? "未找到匹配的后台任务" : report.partial ? "已读取的会话中没有后台任务" : "当前没有正在运行的后台任务")
            .font(.system(size: 14, weight: .medium))
          if search.isEmpty {
            Text("汇总当前账号已加载会话中的后台命令和运行中的对话。").font(.system(size: 12)).multilineTextAlignment(
              .center
            ).padding(.horizontal, 24)
          }
        }.foregroundStyle(.secondary).frame(maxWidth: .infinity).padding(.vertical, 28)
      }
    }
    if stoppable.count >= 2 {
      Section {
        Button(role: .destructive) {
          UIImpactFeedbackGenerator(style: .medium).impactOccurred()
          confirmStopAll = true
        } label: {
          HStack(spacing: 8) {
            if stoppingAll {
              ProgressView().controlSize(.small)
              Text("正在停止后台任务…")
            } else {
              Image(systemName: "stop.circle.fill")
              Text("全部停止后台任务 (\(stoppable.count))").fontWeight(.medium)
            }
          }
        }
        .disabled(stoppingAll)
        .accessibilityIdentifier("terminal.stopAll")
        .alert("停止全部 \(stoppable.count) 个后台任务？", isPresented: $confirmStopAll) {
          Button("全部停止", role: .destructive) {
            Task { await stopAll(stoppable) }
          }
          Button("取消", role: .cancel) {}
        } message: {
          Text("将逐一停止当前列出的 \(stoppable.count) 个后台终端命令，未保存的运行结果可能丢失。")
        }
      }
    }
    if let group = groups.first(where: { $0.id == current }) {
      Section("当前会话任务 (\(group.tasks.count))") { rows(group) }
    }
    let others = groups.filter { $0.id != current }
    if !others.isEmpty {
      let count = others.reduce(0) { $0 + $1.tasks.count }
      Section(current == nil ? "正在运行的后台任务 (\(count))" : "其他会话任务 (\(count))") {
        ForEach(others) { group in rows(group) }
      }
    }
    if !active.isEmpty {
      Section("运行中的对话 (\(active.count))") {
        ForEach(active) { group in
          Button {
            open?(group.chat)
          } label: {
            HStack {
              Image(systemName: "bolt.fill").foregroundStyle(.green)
              Text(group.chat.title).lineLimit(2)
              Spacer()
              if group.id != current {
                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
              }
            }
          }.buttonStyle(.plain).disabled(open == nil || group.id == current)
        }
      }
    }
  }
  @MainActor private func stopAll(_ items: [(chat: Snapshot.Chat, task: BackgroundTask)]) async {
    guard !stoppingAll else { return }
    stoppingAll = true
    batchError = nil
    defer { stoppingAll = false }
    var failed = 0
    for item in items {
      guard let id = item.task.id, let version = item.task.version else { continue }
      do {
        _ = try await API.mutate(
          device,
          Mutation(kind: "stopTerminal", thread: item.chat.id, entry: id, version: version))
      } catch {
        failed += 1
      }
    }
    if failed > 0 {
      batchError = String(localized: "有 \(failed) 个任务未能确认停止，请下拉刷新核对。")
      UINotificationFeedbackGenerator().notificationOccurred(.warning)
    } else {
      UINotificationFeedbackGenerator().notificationOccurred(.success)
    }
    await refresh()
  }
  @ViewBuilder private func rows(_ group: TerminalReport.Group) -> some View {
    ForEach(Array(group.tasks.enumerated()), id: \.offset) { index, t in
      TerminalRow(
        device: device, chat: group.chat, task: t, index: index, current: group.id == current,
        open: open, refresh: refresh
      )
      .id(t.id ?? String(index))
    }
  }
}

struct TerminalRow: View {
  let device: Device
  let chat: Snapshot.Chat
  let task: BackgroundTask
  let index: Int
  var current = true
  var open: ((Snapshot.Chat) -> Void)?
  let refresh: () async -> Void
  @State private var pending: BackgroundTask?
  @State private var busy = false
  @State private var error: String?
  @State private var copied = false

  private var session: some View {
    HStack(spacing: 5) {
      Image(systemName: current ? "bubble.left.fill" : "folder.fill").font(.system(size: 11))
        .foregroundStyle(.indigo)
      Text(chat.title).font(.system(size: 12)).foregroundStyle(Color(uiColor: .secondaryLabel))
        .lineLimit(1)
      Spacer()
      if !current && open != nil {
        Text("跳转会话").font(.system(size: 11, weight: .medium))
        Image(systemName: "chevron.right").font(.system(size: 10))
      }
    }.foregroundStyle(.indigo).padding(.horizontal, 8).padding(.vertical, 5).background(
      Color.indigo.opacity(0.06), in: RoundedRectangle(cornerRadius: 7))
  }
  private var title: String {
    let name =
      task.command?.split(whereSeparator: \.isWhitespace).first.map {
        ($0.description as NSString).lastPathComponent
      } ?? ""
    return name.isEmpty ? String(localized: "后台终端 \(index+1)") : String(localized: "运行 \(name)")
  }
  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack(spacing: 6) {
        Text("后台命令").font(.system(size: 10.5, weight: .semibold))
          .foregroundStyle(.indigo).padding(.horizontal, 6).padding(.vertical, 2).background(
            Color.indigo.opacity(0.12), in: Capsule())
        Text(title).font(.system(size: 14, weight: .semibold)).lineLimit(1)
        if !task.tag.isEmpty {
          Text(task.tag).font(.system(size: 11, weight: .medium, design: .monospaced)).lineLimit(1)
            .fixedSize().foregroundStyle(.secondary).padding(.horizontal, 6).padding(.vertical, 2)
            .background(Color(uiColor: .tertiarySystemFill), in: Capsule())
        }
        Spacer()
        if let cpu = task.cpu {
          Text("CPU \(cpu.formatted(.number.precision(.fractionLength(0...1))))%").font(
            .caption2.monospaced())
        }
        if let rss = task.rss { Text("\(rss/1024) MB").font(.caption2.monospaced()) }
        if task.version != nil && task.thread == chat.id {
          Button {
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            pending = task
          } label: {
            if busy {
              ProgressView().controlSize(.small)
            } else {
              Image(systemName: "stop.circle.fill").font(.system(size: 20)).foregroundStyle(
                .red.opacity(0.9)
              ).frame(width: 34, height: 32)
            }
          }.buttonStyle(.plain).accessibilityLabel("停止任务 \(title) \(task.tag)")
            .accessibilityIdentifier(
              "terminal.stop"
            ).disabled(busy)
        }
      }
      if let open, !current {
        Button {
          open(chat)
        } label: {
          session
        }.buttonStyle(.plain).accessibilityIdentifier("terminal.jump")
      } else {
        session
      }
      if let command = task.command {
        Text(command).font(.system(size: 12, design: .monospaced)).textSelection(.enabled)
          .frame(maxWidth: .infinity, alignment: .leading).padding(8)
          .background(Color(uiColor: .tertiarySystemFill), in: RoundedRectangle(cornerRadius: 8))
        Button {
          UIPasteboard.general.setItems(
            [["public.utf8-plain-text": command]],
            options: [.localOnly: true, .expirationDate: Date().addingTimeInterval(120)])
          copied = true
        } label: {
          Label(copied ? "已复制" : "复制命令", systemImage: copied ? "checkmark" : "doc.on.doc").font(
            .system(size: 12)
          ).foregroundStyle(.secondary)
        }
        .buttonStyle(.plain).accessibilityIdentifier("terminal.copy")
        .task(id: copied) {
          if copied {
            try? await Task.sleep(for: .seconds(2))
            copied = false
          }
        }
      }
      if let error { Text(error).font(.footnote).foregroundStyle(.orange) }
    }.padding(.vertical, 4)
      .alert(
        "停止后台任务？", isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } }),
        presenting: pending
      ) { request in
        Button("停止任务", role: .destructive) { Task { await stop(request) } }
        Button("取消", role: .cancel) {}
      } message: { request in
        Text("\(chat.title) · \(request.tag)\n\(request.command ?? "")\n只停止所选命令，未保存的结果可能丢失。")
      }
  }
  @MainActor private func stop(_ request: BackgroundTask) async {
    guard !busy, request.thread == chat.id, let id = request.id, let version = request.version,
      id == task.id, version == task.version
    else {
      error = LinkFailure.changed.localizedDescription
      return
    }
    busy = true
    error = nil
    defer { busy = false }
    do {
      let reply = try await API.mutate(
        device, Mutation(kind: "stopTerminal", thread: chat.id, entry: id, version: version))
      guard reply.thread == chat.id else { throw LinkFailure.unknown }
      UINotificationFeedbackGenerator().notificationOccurred(.success)
    } catch { self.error = error.localizedDescription }
    await refresh()
  }
}
