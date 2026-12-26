import SwiftUI

struct ScheduleDraft: Codable, Equatable {
  var name = ""
  var frequency = "weekdays"
  var hour = 9
  var minute = 0
  var weekday = 1
  var interval = 1

  static var days: [String] {
    [
      String(localized: "周一"), String(localized: "周二"), String(localized: "周三"),
      String(localized: "周四"), String(localized: "周五"), String(localized: "周六"),
      String(localized: "周日"),
    ]
  }
  var summary: String {
    let clock = String(format: "%02d:%02d", hour, minute)
    switch frequency {
    case "minutes": return String(localized: "每 \(interval) 分钟")
    case "hourly":
      return minute == 0
        ? String(localized: "每 \(interval) 小时 · 整点")
        : String(localized: "每 \(interval) 小时 · 第 \(minute) 分钟")
    case "daily": return String(localized: "每天 \(clock)")
    case "weekdays": return String(localized: "工作日 \(clock)")
    case "weekly" where (1...7).contains(weekday):
      return String(localized: "每\(Self.days[weekday-1]) \(clock)")
    default: return String(localized: "自定义时间")
    }
  }
}
struct ScheduleInfo: Decodable {
  let available: Bool
  let offset: Int
  let read, create, partial: Bool?
  let items: [Heartbeat]?
}
struct Heartbeat: Decodable, Identifiable {
  let id, name, prompt: String
  let chat: Snapshot.Chat
  let active, muted: Bool
  let timing: ScheduleDraft?
  let version: String?
  var summary: String { timing?.summary ?? String(localized: "自定义时间 · 在电脑查看") }
}
struct ScheduleSelection: Identifiable {
  let item: Heartbeat?
  let thread: Snapshot.Chat
  var id: String { item?.id ?? "new" }
}
enum ScheduleOperation: String, Identifiable {
  case pauseSchedule, resumeSchedule, muteSchedule, unmuteSchedule, editSchedule, createSchedule,
    schedule
  var id: String { rawValue }
  var question: String {
    switch self {
    case .pauseSchedule: String(localized: "暂停此定时任务？")
    case .resumeSchedule: String(localized: "启用此定时任务？")
    case .muteSchedule: String(localized: "仅在执行失败时通知？")
    case .unmuteSchedule: String(localized: "恢复默认通知？")
    case .editSchedule: String(localized: "将更改应用到电脑？")
    case .createSchedule: String(localized: "在电脑上保存为暂停状态？")
    case .schedule: String(localized: "提交到当前电脑的对话中预览？")
    }
  }
  var label: String {
    switch self {
    case .pauseSchedule: String(localized: "确认暂停")
    case .resumeSchedule: String(localized: "确认启用")
    case .muteSchedule, .unmuteSchedule: String(localized: "确认更改")
    case .editSchedule: String(localized: "保存更改")
    case .createSchedule: String(localized: "保存为暂停")
    case .schedule: String(localized: "提交草稿")
    }
  }
  func explanation(active: Bool) -> String {
    switch self {
    case .pauseSchedule: String(localized: "不会中断已经开始的轮次。")
    case .resumeSchedule: String(localized: "Codex 将在绑定的对话中自动执行，可能运行工具、修改文件或消耗用量。")
    case .muteSchedule, .unmuteSchedule: String(localized: "只更改该任务的通知偏好，执行计划保持不变。")
    case .editSchedule:
      active
        ? String(localized: "任务仍处于启用状态，后续将按修改后的内容自动执行，可能消耗用量。")
        : String(localized: "任务会保留暂停状态。")
    case .createSchedule: String(localized: "保存后不会自动执行。可在任务列表中单独启用。")
    case .schedule: String(localized: "提交的是暂停状态的草稿，请在电脑上确认。")
    }
  }
}

struct ScheduleEditor: View {
  let info: ScheduleInfo
  let selection: ScheduleSelection
  let apply: (Mutation) async throws -> Void
  @Environment(\.dismiss) private var dismiss
  @State private var draft: ScheduleDraft
  @State private var prompt: String
  @State private var editing: Bool
  @State private var operation: ScheduleOperation?
  @State private var error: String?
  @State private var stale = false
  @State private var busy = false

  init(
    info: ScheduleInfo, selection: ScheduleSelection,
    apply: @escaping (Mutation) async throws -> Void
  ) {
    self.info = info
    self.selection = selection
    self.apply = apply
    _editing = State(initialValue: selection.item == nil)
    _draft = State(initialValue: selection.item?.timing ?? ScheduleDraft())
    _prompt = State(initialValue: selection.item?.prompt ?? "")
  }
  var body: some View {
    NavigationStack {
      Form {
        if let error { Section { Text(error).font(.footnote).foregroundStyle(.orange) } }
        if let item = selection.item, !editing { detail(item) } else { fields }
      }.disabled(busy || stale)
        .navigationTitle(selection.item == nil ? "新建定时任务" : editing ? "编辑定时任务" : "定时任务详情")
        .navigationBarTitleDisplayMode(.inline)
        .safeAreaInset(edge: .bottom) {
          if busy {
            ProgressView().padding()
          } else if editing && selection.item != nil {
            Button("保存") { operation = .editSchedule }.disabled(
              !valid || stale
                || (draft == selection.item?.timing && prompt == selection.item?.prompt)
            ).accessibilityIdentifier("schedule.save")
              .buttonStyle(.borderedProminent).padding(.bottom, 8)
          }
        }
        .interactiveDismissDisabled(busy)
        .alert(
          operation?.question ?? "",
          isPresented: Binding(get: { operation != nil }, set: { if !$0 { operation = nil } }),
          presenting: operation
        ) { op in
          Button(op.label) { Task { await perform(op) } }
          Button("取消", role: .cancel) {}
        } message: { op in
          Text(
            "\(editing ? draft.name:selection.item?.name ?? "")\n\(selection.thread.title) · \(draft.summary)\n\(op.explanation(active:selection.item?.active==true))"
          )
        }
    }.presentationDragIndicator(.visible)
  }
  private var valid: Bool {
    !draft.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      && !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      && draft.name.utf8.count <= 160 && prompt.utf8.count <= 16000
  }
  @ViewBuilder private func detail(_ item: Heartbeat) -> some View {
    Section {
      Text(item.name).font(.headline)
      LabeledContent("状态", value: item.active ? String(localized: "计划运行") : String(localized: "已暂停"))
      LabeledContent("执行频率", value: item.summary)
      LabeledContent("绑定对话", value: item.chat.title)
      LabeledContent("通知", value: item.muted ? String(localized: "仅失败时") : String(localized: "默认"))
    }
    Section("提示词") { Text(item.prompt).font(.subheadline).textSelection(.enabled) }
    if item.version != nil {
      Section {
        Button {
          editing = true
        } label: {
          Label("编辑任务", systemImage: "pencil")
        }.accessibilityIdentifier("schedule.edit")
        Button {
          operation = item.muted ? .unmuteSchedule : .muteSchedule
        } label: {
          Label(item.muted ? "恢复默认通知" : "仅失败时通知", systemImage: item.muted ? "bell" : "bell.slash")
        }.accessibilityIdentifier(item.muted ? "schedule.unmute" : "schedule.mute")
        Button {
          operation = item.active ? .pauseSchedule : .resumeSchedule
        } label: {
          Label(
            item.active ? "暂停任务" : "启用任务", systemImage: item.active ? "pause.circle" : "play.circle"
          )
        }.accessibilityIdentifier(item.active ? "schedule.pause" : "schedule.resume")
      }
    } else {
      Text("此任务当前只读。管理需要电脑单独授权及兼容的执行频率。").font(.footnote).foregroundStyle(.secondary)
    }
  }
  private var clock: Binding<Date> {
    Binding(
      get: {
        Calendar.current.date(
          bySettingHour: draft.hour, minute: draft.minute, second: 0, of: Date()) ?? Date()
      },
      set: { d in
        draft.hour = Calendar.current.component(.hour, from: d)
        draft.minute = Calendar.current.component(.minute, from: d)
      })
  }
  @ViewBuilder private var fields: some View {
    Section("定时任务") {
      TextField("任务名称", text: $draft.name).accessibilityIdentifier("schedule.name")
      TextField("输入要重复执行的任务…", text: $prompt, axis: .vertical).lineLimit(3...10)
        .accessibilityIdentifier("schedule.bodytext")
      LabeledContent("绑定对话", value: selection.thread.title)
    }
    Section {
      Picker("执行频率", selection: $draft.frequency) {
        Text("每隔几分钟").tag("minutes")
        Text("每小时").tag("hourly")
        Text("每天").tag("daily")
        Text("工作日").tag("weekdays")
        Text("每周").tag("weekly")
      }.onChange(of: draft.frequency) { _, value in
        if value == "minutes" { draft.interval = 30 } else { draft.interval = 1 }
      }
      if draft.frequency == "weekly" {
        Picker("星期", selection: $draft.weekday) {
          ForEach(1...7, id: \.self) { i in Text(ScheduleDraft.days[i - 1]).tag(i) }
        }
      }
      if draft.frequency == "minutes" {
        Stepper("每 \(draft.interval) 分钟", value: $draft.interval, in: 1...1440)
      } else if draft.frequency == "hourly" {
        Stepper("每 \(draft.interval) 小时", value: $draft.interval, in: 1...24)
        Stepper("第 \(draft.minute) 分钟", value: $draft.minute, in: 0...59)
      } else {
        DatePicker("触发时间", selection: clock, displayedComponents: .hourAndMinute)
      }
    } footer: {
      let zone = TimeZone(secondsFromGMT: info.offset)?.abbreviation() ?? String(localized: "本地")
      Text("采用电脑当地时间（\(zone)）。")
    }
    if selection.item == nil {
      Section {
        if info.create == true {
          Button {
            operation = .createSchedule
          } label: {
            Label("保存为暂停", systemImage: "pause.circle")
          }.accessibilityIdentifier("schedule.createnow")
        }
        if info.available {
          Button {
            operation = .schedule
          } label: {
            Label("在电脑上预览", systemImage: "desktopcomputer")
          }.accessibilityIdentifier("schedule.propose")
        }
      }.disabled(!valid)
    }
  }
  @MainActor private func perform(_ op: ScheduleOperation) async {
    guard !busy, !stale else { return }
    let item = selection.item
    busy = true
    defer { busy = false }
    let req = Mutation(
      kind: op.rawValue, thread: selection.thread.id, text: editing ? prompt : "",
      entry: item?.id ?? "", version: item?.version ?? "", schedule: editing ? draft : nil)
    do {
      try await apply(req)
      dismiss()
    } catch {
      stale = true
      self.error = String(localized: "\(error.localizedDescription) 请关闭并重新查看最新任务。")
    }
  }
}
