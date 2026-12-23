import SwiftUI

struct QueuePreview: View {
  @ObservedObject var chat: Conversation
  let queue: PendingQueue
  let item: QueueItem
  let expected: String
  @Environment(\.dismiss) private var dismiss
  @State private var selected = ""
  @State private var originalOrder: String?
  @State private var originalTurn: String?
  private var index: Int? {
    queue.items.firstIndex { $0.id == (selected.isEmpty ? item.id : selected) }
  }
  var body: some View {
    NavigationStack {
      VStack(spacing: 16) {
        if let index {
          let current = queue.items[index]
          HStack {
            Button {
              selected = queue.items[index - 1].id
            } label: {
              Image(systemName: "chevron.left")
            }
            .accessibilityLabel("上一条").disabled(index == 0)
            Spacer()
            Text("\(index+1) / \(queue.items.count)").font(.subheadline.monospacedDigit())
              .foregroundStyle(.secondary)
            Spacer()
            Button {
              selected = queue.items[index + 1].id
            } label: {
              Image(systemName: "chevron.right")
            }
            .accessibilityLabel("下一条").disabled(index + 1 == queue.items.count)
          }.padding(.horizontal, 6)
          ScrollView {
            Text(current.text).font(.body).textSelection(.enabled).lineSpacing(4).frame(
              maxWidth: .infinity, alignment: .leading
            ).padding(14)
          }.background(
            Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 14))
          if let order = queue.order, queue.items.count > 1 {
            HStack(spacing: 14) {
              Button("上移一位", systemImage: "arrow.up") { move(current, up: true, order: order) }
                .disabled(index == 0)
                .accessibilityIdentifier("queue.up")
              Button("下移一位", systemImage: "arrow.down") { move(current, up: false, order: order) }
                .disabled(index + 1 == queue.items.count)
                .accessibilityIdentifier("queue.down")
            }.buttonStyle(.bordered).tint(.indigo)
              .disabled(
                !chat.streaming || chat.busy || order != originalOrder || expected != originalTurn)
          }
        } else {
          Text("队列已更新，请重新打开消息。").foregroundStyle(.secondary)
        }
      }.padding(16)
        .navigationTitle("队列消息").navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } } }
    }.presentationDetents([.medium, .large]).presentationDragIndicator(.visible)
      .onAppear {
        originalOrder = queue.order
        originalTurn = expected
      }
      .onChange(of: chat.queue?.order) { _, _ in dismiss() }
      .onChange(of: chat.current) { _, _ in dismiss() }
  }

  private func move(_ current: QueueItem, up: Bool, order: String) {
    guard let turn = originalTurn, originalOrder == order else { return }
    dismiss()
    Task {
      await chat.changeQueue(
        up ? "moveQueuedUp" : "moveQueuedDown", expected: turn, entry: current, order: order)
    }
  }
}
