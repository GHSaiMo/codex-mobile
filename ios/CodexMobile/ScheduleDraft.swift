import SwiftUI

struct ScheduleDraft: Encodable {
  var name = ""
  var frequency = "weekdays"
  var hour = 9
  var minute = 0
  var weekday = 1
  var interval = 1
}

struct ScheduleProposal: View {
  struct Support: Decodable {
    let available: Bool
    let offset: Int
  }
  let device: Device
  let thread: Snapshot.Chat
  @State private var support: Support?
  @State private var draft = ScheduleDraft()
  @State private var prompt = ""
  @State private var time =
    Calendar.current.date(bySettingHour: 9, minute: 0, second: 0, of: Date()) ?? Date()
  @State private var busy = false
  @State private var submitted = false
  @State private var error: String?
  @State private var confirming = false
  var body: some View {
    Group {
      if let support, support.available {
        if submitted {
          ContentUnavailableView(
            "已提交到桌面", systemImage: "desktopcomputer",
            description: Text("在电脑端查看并确认定时任务卡片。草稿默认暂停，保存后请按需启用。"))
        } else {
          fields(support)
        }
      } else if support != nil {
        ContentUnavailableView("当前桌面不支持定时任务草稿", systemImage: "clock.badge.exclamationmark")
      } else if let error {
        Text(error).foregroundStyle(.secondary)
      } else {
        ProgressView()
      }
    }
    .task {
      do { support = try await API.fetch(Support.self, device, "library?kind=scheduling") } catch {
        if !Task.isCancelled { self.error = error.localizedDescription }
      }
    }
    .confirmationDialog("提交到当前电脑的对话中预览？", isPresented: $confirming, titleVisibility: .visible) {
      Button("提交草稿") { Task { await submit() } }
      Button("取消", role: .cancel) {}
    } message: {
      Text("电脑确认前不会启动定时任务。")
    }
  }
  @ViewBuilder func fields(_ support: Support) -> some View {
    Section("定时任务") {
      TextField("任务名称", text: $draft.name)
      TextField("输入要重复执行的任务…", text: $prompt, axis: .vertical).lineLimit(3...10)
      LabeledContent("绑定对话", value: thread.title)
    }
    Section {
      Picker("执行频率", selection: $draft.frequency) {
        Text("每小时").tag("hourly")
        Text("每天").tag("daily")
        Text("工作日").tag("weekdays")
        Text("每周").tag("weekly")
      }
      if draft.frequency == "weekly" {
        Picker("星期", selection: $draft.weekday) {
          ForEach(1...7, id: \.self) { day in
            Text(["周一", "周二", "周三", "周四", "周五", "周六", "周日"][day - 1]).tag(day)
          }
        }
      }
      if draft.frequency == "hourly" {
        Stepper("每 \(draft.interval) 小时", value: $draft.interval, in: 1...24)
        Stepper("第 \(draft.minute) 分钟", value: $draft.minute, in: 0...59)
      } else {
        DatePicker("触发时间", selection: $time, displayedComponents: .hourAndMinute)
      }
    } footer: {
      let zone = TimeZone(secondsFromGMT: support.offset)?.abbreviation() ?? "本地"
      Text("采用电脑当地时间（\(zone)）。提交后请在电脑上确认，草稿默认暂停。")
    }
    if let error { Text(error).foregroundStyle(.orange) }
    Button {
      confirming = true
    } label: {
      if busy { ProgressView() } else { Label("在电脑上预览", systemImage: "desktopcomputer") }
    }.disabled(
      busy || draft.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        || prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        || draft.name.utf8.count > 160 || prompt.utf8.count > 16000)
  }
  func submit() async {
    guard !busy else { return }
    busy = true
    defer { busy = false }
    var next = draft
    if draft.frequency != "hourly" {
      next.hour = Calendar.current.component(.hour, from: time)
      next.minute = Calendar.current.component(.minute, from: time)
    }
    do {
      let r = try await API.mutate(
        device, Mutation(kind: "schedule", thread: thread.id, text: prompt, schedule: next))
      guard r.thread == thread.id else { throw LinkFailure.unknown }
      submitted = true
    } catch { self.error = error.localizedDescription }
  }
}
