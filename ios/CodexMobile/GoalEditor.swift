import SwiftUI

struct GoalMutation: Encodable {
  let operation, version: String
  var objective: String?
  var budget: Int?
  var question: String {
    switch operation {
    case "clear": "移除电脑上的会话目标和预算？聊天记录将保留。"
    case "activate": "启动后，Codex 可能持续运行、使用工具并消耗用量。确认启动？"
    default: "暂停会话目标？正在运行的任务可能仍需单独中断。"
    }
  }
}
struct GoalDraft: Identifiable {
  let id = UUID()
  let goal: ChatDetails.Goal?
  let version: String
}
struct GoalControls: View {
  let goal: ChatDetails.Goal?
  let version: String
  @Binding var draft: GoalDraft?
  @Binding var decision: GoalMutation?
  var body: some View {
    if let goal {
      let editable = ["paused", "blocked", "usageLimited", "budgetLimited"].contains(goal.status)
      if editable {
        Button("编辑目标和预算", systemImage: "pencil") { draft = GoalDraft(goal: goal, version: version) }
          .accessibilityIdentifier("goal.edittarget")
        if let cap = goal.tokenBudget, cap <= goal.tokensUsed {
          Text("已达到预算上限，请先调整预算。").font(.footnote).foregroundStyle(.secondary)
        } else {
          if goal.status == "budgetLimited" {
            Text("预算已调整，确认启动后继续执行。").font(.footnote).foregroundStyle(.secondary)
          }
          Button("启动目标", systemImage: "play.fill") {
            decision = GoalMutation(operation: "activate", version: version)
          }.accessibilityIdentifier("goal.activategoal")
        }
      } else if goal.status == "active" {
        Button("暂停目标", systemImage: "pause.fill") {
          decision = GoalMutation(operation: "pause", version: version)
        }.accessibilityIdentifier("goal.pausegoal")
      }
      if editable || goal.status == "complete" {
        Button("移除目标", systemImage: "trash", role: .destructive) {
          decision = GoalMutation(operation: "clear", version: version)
        }.accessibilityIdentifier("goal.removegoal")
      }
    } else {
      Button("新建目标", systemImage: "plus.circle") { draft = GoalDraft(goal: nil, version: version) }
        .accessibilityIdentifier("goal.newgoal")
    }
  }
}

struct GoalEditor: View {
  @Environment(\.dismiss) private var dismiss
  let draft: GoalDraft
  let save: (GoalMutation) async throws -> Void
  @State private var objective: String
  @State private var budget: String
  @State private var submitting = false
  @State private var locked = false
  @State private var message: String?
  init(draft: GoalDraft, save: @escaping (GoalMutation) async throws -> Void) {
    self.draft = draft
    self.save = save
    _objective = State(initialValue: draft.goal?.objective ?? "")
    _budget = State(initialValue: draft.goal?.tokenBudget.map(String.init) ?? "")
  }
  private var text: String { objective.trimmingCharacters(in: .whitespacesAndNewlines) }
  private var valid: Bool {
    !text.isEmpty && objective.utf8.count <= 16000 && (budget.isEmpty || (Int(budget) ?? 0) > 0)
  }
  var body: some View {
    NavigationStack {
      Form {
        Section("会话目标") {
          TextField("描述希望 Codex 持续完成的任务", text: $objective, axis: .vertical).lineLimit(4...14)
            .accessibilityIdentifier("goal.objective")
          if objective.utf8.count > 16000 { Text("目标过长，请精简后再试。").foregroundStyle(.red) }
        }
        Section {
          TextField("留空表示不限制", text: $budget).keyboardType(.numberPad).accessibilityIdentifier(
            "goal.budget")
          if !budget.isEmpty && (Int(budget) ?? 0) < 1 { Text("请输入正整数。").foregroundStyle(.red) }
        } header: {
          Text("Token 预算")
        } footer: {
          Text("保存不会启动目标。确认启动后，电脑可能持续执行任务并消耗用量。预算按服务回报的用量结算，实际用量可能略高于设定值。")
        }
        if let message { Text(message).foregroundStyle(.orange) }
      }.disabled(submitting || locked)
        .navigationTitle(draft.goal == nil ? "新建目标" : "编辑目标").navigationBarTitleDisplayMode(.inline)
        .toolbar {
          ToolbarItem(placement: .cancellationAction) {
            Button("取消") { dismiss() }.disabled(submitting)
          }
          ToolbarItem(placement: .confirmationAction) {
            Button("保存") {
              let request = GoalMutation(
                operation: "save", version: draft.version, objective: text, budget: Int(budget))
              submitting = true
              Task {
                defer { submitting = false }
                do {
                  try await save(request)
                  dismiss()
                } catch {
                  message = error.localizedDescription
                  locked = true
                }
              }
            }.disabled(!valid || submitting || locked).accessibilityIdentifier("goal.savetarget")
          }
        }
    }.interactiveDismissDisabled(submitting)
  }
}
