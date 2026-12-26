// Adapted from Multigravity's McpSkillsSheet automation sections.
// See ../Multigravity-LICENSE.txt.
import SwiftUI

struct ScheduleAccess: EnvironmentKey, Equatable {
  let read, manage: Bool
  static let defaultValue = ScheduleAccess(read: false, manage: false)
}
extension EnvironmentValues {
  var scheduleAccess: ScheduleAccess {
    get { self[ScheduleAccess.self] }
    set { self[ScheduleAccess.self] = newValue }
  }
}

struct ScheduleBoard: View {
  let device: Device
  let thread: Snapshot.Chat?
  let search: String
  let revision: Int
  let prepare: (() -> Void)?
  @Environment(\.scheduleAccess) private var access
  @State private var info: ScheduleInfo?
  @State private var selection: ScheduleSelection?
  @State private var feedback: String?
  @State private var error: String?
  @State private var number = 0
  @State private var pending: Heartbeat?
  @State private var busy = false
  var body: some View {
    List {
      if let error { Text(error).font(.footnote).foregroundStyle(.orange) }
      if let feedback {
        Label(feedback, systemImage: "checkmark.circle").font(.footnote).foregroundStyle(.secondary)
      }
      if let info {
        content(info)
      } else if error == nil {
        ProgressView("正在同步定时任务…")
      }
    }
    .task(id: "\(access.read)-\(access.manage)-\(revision)") { await load() }
    .sheet(item: $selection) { target in
      if let info { ScheduleEditor(info: info, selection: target, apply: submit) }
    }
    .alert(
      pending?.active == true ? "暂停此定时任务？" : "启用此定时任务？",
      isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } }),
      presenting: pending
    ) { item in
      Button(item.active ? "确认暂停" : "确认启用") {
        Task {
          do {
            try await submit(
              Mutation(
                kind: item.active ? "pauseSchedule" : "resumeSchedule", thread: item.chat.id,
                entry: item.id, version: item.version ?? ""))
          } catch { self.error = error.localizedDescription }
        }
      }
      Button("取消", role: .cancel) {}
    } message: { item in
      let note =
        item.active
        ? String(localized: "不会中断已经开始的轮次。")
        : String(localized: "启用后会自动执行，可能修改文件并消耗用量。")
      Text("\(item.name)\n\(item.chat.title) · \(item.summary)\n\(item.prompt)\n\(note)")
    }
  }
  @ViewBuilder private func content(_ info: ScheduleInfo) -> some View {
    if let thread, info.available || info.create == true {
      Section {
        HStack(spacing: 10) {
          if let prepare {
            Button {
              UIImpactFeedbackGenerator(style: .medium).impactOccurred()
              prepare()
            } label: {
              HStack(spacing: 6) {
                Image(systemName: "sparkles")
                Text("通过提示词创建").lineLimit(1).minimumScaleFactor(0.85)
              }
              .font(.system(size: 13.5, weight: .semibold)).frame(maxWidth: .infinity).padding(
                .vertical, 9
              ).padding(.horizontal, 10)
              .background(Color.indigo.opacity(0.14), in: RoundedRectangle(cornerRadius: 10))
              .foregroundStyle(.indigo)
            }.accessibilityIdentifier("schedule.prompt")
          }
          Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            selection = ScheduleSelection(item: nil, thread: thread)
          } label: {
            HStack(spacing: 5) {
              Image(systemName: "plus")
              Text("手动新建").lineLimit(1)
            }
            .font(.system(size: 13.5, weight: .medium)).padding(.vertical, 9).padding(
              .horizontal, 12
            )
            .background(Color(uiColor: .tertiarySystemFill), in: RoundedRectangle(cornerRadius: 10))
            .foregroundStyle(.primary)
          }.accessibilityIdentifier("schedule.new")
        }.buttonStyle(.borderless).padding(.vertical, 2).disabled(busy)
      }
    }
    if info.read == true {
      let items = (info.items ?? []).filter { item in
        search.isEmpty
          || [item.name, item.prompt, item.chat.title].contains {
            $0.localizedCaseInsensitiveContains(search)
          }
      }
      if items.isEmpty {
        Section {
          VStack(spacing: 8) {
            Image(systemName: "clock.arrow.2.circlepath").font(.system(size: 32))
            Text(search.isEmpty ? "暂无可见的会话定时任务" : "未找到匹配的任务").font(.system(size: 14))
          }.foregroundStyle(.secondary).frame(maxWidth: .infinity).padding(.vertical, 24)
        }
      }
      group(items.filter(\.active), title: String(localized: "计划运行"))
      group(items.filter { !$0.active }, title: String(localized: "已暂停"))
      Section {
        Text(info.partial == true ? "部分任务记录未能读取，请在电脑上核对。" : "仅列出此账号下可见对话的本地定时任务，采用电脑当地时间。").font(
          .footnote
        ).foregroundStyle(.secondary)
      }
    } else {
      Section { Text("查看已有定时任务需要在 Modex 网关中单独授权。").font(.footnote).foregroundStyle(.secondary) }
    }
    if thread == nil {
      Text("打开要绑定的对话，在「技能 → 定时」中新建任务。").font(.footnote).foregroundStyle(.secondary)
    } else if !info.available && info.create != true {
      Text("当前桌面未提供定时任务创建接口。").font(.footnote).foregroundStyle(.secondary)
    }
  }

  @ViewBuilder private func group(_ items: [Heartbeat], title: String) -> some View {
    if !items.isEmpty {
      Section("\(title) (\(items.count))") {
        ForEach(items) { item in
          HStack(spacing: 8) {
            Button {
              UIImpactFeedbackGenerator(style: .light).impactOccurred()
              selection = ScheduleSelection(item: item, thread: item.chat)
            } label: {
              VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                  Text(item.name).font(.system(size: 15, weight: .semibold)).lineLimit(2)
                  if item.muted {
                    Image(systemName: "bell.slash").font(.caption2).foregroundStyle(.secondary)
                  }
                }
                HStack(spacing: 5) {
                  Image(systemName: "clock").font(.system(size: 10))
                  Text(item.summary).fixedSize()
                  Text("· \(item.chat.title)").lineLimit(1)
                }.font(.system(size: 11.5)).foregroundStyle(.secondary)
                Text(item.prompt).lineLimit(2).font(.system(size: 12)).foregroundStyle(.secondary)
              }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityIdentifier("schedule.row." + item.id)
            if item.version != nil {
              Toggle(
                item.name,
                isOn: Binding(
                  get: { item.active }, set: { if $0 != item.active { pending = item } })
              )
              .labelsHidden().tint(.indigo).accessibilityIdentifier("schedule.toggle." + item.id)
            } else {
              Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
            }
          }.disabled(busy)
        }
      }
    }
  }
  @MainActor private func load() async {
    number += 1
    let ticket = number
    error = nil
    do {
      let updated = try await API.fetch(
        ScheduleInfo.self, device,
        API.path("library", ["kind": "scheduling", "thread": thread?.id ?? ""]))
      if !Task.isCancelled && ticket == number { info = updated }
    } catch {
      if !Task.isCancelled && ticket == number {
        info = nil
        self.error = error.localizedDescription
      }
    }
  }
  @MainActor private func submit(_ req: Mutation) async throws {
    guard !busy else { throw LinkFailure.changed }
    busy = true
    feedback = nil
    defer { busy = false }
    do {
      let r = try await API.mutate(device, req)
      guard r.thread == req.thread else { throw LinkFailure.unknown }
      feedback =
        req.kind == "schedule"
        ? String(localized: "桌面工具已接收草稿请求，请在电脑上核对。") : String(localized: "已在电脑端核对更改。")
      UINotificationFeedbackGenerator().notificationOccurred(.success)
    } catch {
      await load()
      throw error
    }
    await load()
  }
}
