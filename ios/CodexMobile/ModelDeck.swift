// Common model pairs and effort choices adapted from Multigravity. See ../Multigravity-LICENSE.txt.
import SwiftUI

struct ModelChoice: Hashable, Codable, Identifiable {
  let model, effort: String
  var id: String { model + "\u{1f}" + effort }
  var effortLabel: String {
    switch effort {
    case "xhigh": "XHigh"
    case "": "默认"
    default: effort.capitalized
    }
  }
  var label: String {
    let name = model.hasPrefix("gpt-") ? "GPT-" + model.dropFirst(4) : model
    return effort.isEmpty ? name : name + " · " + effortLabel
  }
}
struct ModelPickerRow: Identifiable {
  let id, title: String
  let variantsTopToBottom: [ModelChoice]
  let defaultVariantIndex: Int
  var hasSubmenu: Bool { variantsTopToBottom.count > 1 }
  var preferred: ModelChoice { variantsTopToBottom[defaultVariantIndex] }
  init(_ item: Resource) {
    id = item.id
    title = item.name.isEmpty ? item.id : item.name
    let order = ["none", "minimal", "low", "medium", "high", "xhigh", "max", "ultra"]
    let available = Set(item.options ?? [])
    var levels = order.filter(available.contains)
    if levels.isEmpty { levels = [order.contains(item.preferred ?? "") ? item.preferred! : ""] }
    variantsTopToBottom = levels.map { ModelChoice(model: item.id, effort: $0) }
    defaultVariantIndex = levels.firstIndex(of: item.preferred ?? "") ?? 0
  }
}

@MainActor final class ModelDeck: ObservableObject {
  @Published private(set) var rows: [ModelPickerRow] = []
  @Published private(set) var favorites: [ModelChoice] = []
  @Published private(set) var failure: String?
  private var key = ""
  private var request = UUID()
  func load(_ device: Device?) async {
    let ticket = UUID()
    request = ticket
    let target = device.map { "favorite.models." + $0.id } ?? ""
    if target != key {
      rows = []
      favorites = []
      key = target
    }
    failure = nil
    guard let device else { return }
    do {
      let data = try await API.library(device, "models")
      guard !Task.isCancelled, request == ticket else { return }
      var ids = Set<String>()
      let options = data.filter { !$0.id.isEmpty && ids.insert($0.id).inserted }
      let menu = options.map(ModelPickerRow.init)
      guard !menu.isEmpty else { throw LinkFailure.rejected }
      let all = menu.flatMap(\.variantsTopToBottom)
      let saved =
        UserDefaults.standard.data(forKey: key).flatMap {
          try? JSONDecoder().decode([ModelChoice].self, from: $0)
        } ?? []
      let defaults =
        options.filter(\.enabled).map { ModelPickerRow($0).preferred } + menu.map(\.preferred) + all
      var selected: [ModelChoice] = []
      for c in saved + defaults where all.contains(c) && !selected.contains(c) {
        selected.append(c)
        if selected.count == 2 { break }
      }
      favorites = selected
      rows = menu
    } catch {
      if !Task.isCancelled, request == ticket { failure = error.localizedDescription }
    }
  }
  func save(_ choice: ModelChoice, at index: Int) {
    guard favorites.indices.contains(index), !key.isEmpty else { return }
    var next = favorites
    if let other = next.firstIndex(of: choice) {
      next.swapAt(index, other)
    } else {
      next[index] = choice
    }
    favorites = next
    UserDefaults.standard.set(try? JSONEncoder().encode(next), forKey: key)
  }
  func active(_ chat: Conversation) -> ModelChoice {
    if !chat.model.isEmpty { return ModelChoice(model: chat.model, effort: chat.effort) }
    if chat.chat.localDraft, let first = favorites.first { return first }
    let id = chat.settings?.model.isEmpty == false ? chat.settings!.model : (chat.chat.model ?? "")
    if id.isEmpty { return ModelChoice(model: "默认模型", effort: "") }
    let reported = chat.settings?.effort ?? ""
    return ModelChoice(
      model: id,
      effort: reported.isEmpty ? (rows.first { $0.id == id }?.preferred.effort ?? "") : reported)
  }
  func label(_ choice: ModelChoice) -> String {
    guard let row = rows.first(where: { $0.id == choice.model }) else { return choice.label }
    return choice.effort.isEmpty ? row.title : row.title + " · " + choice.effortLabel
  }
  func next(after current: ModelChoice) -> ModelChoice? {
    guard let first = favorites.first else { return nil }
    return current == first ? favorites.dropFirst().first : first
  }
}

struct FavoriteModels: View {
  let device: Device
  @EnvironmentObject private var deck: ModelDeck
  var body: some View {
    List {
      Section {
        ForEach(Array(deck.favorites.enumerated()), id: \.offset) { i, choice in
          NavigationLink {
            FavoritePicker(index: i)
          } label: {
            LabeledContent(i == 0 ? "首选模型" : "次选模型", value: deck.label(choice))
          }.accessibilityIdentifier("favorite.\(i)")
        }
        if deck.favorites.isEmpty && deck.failure == nil { ProgressView() }
        if let error = deck.failure {
          Text(error).foregroundStyle(.secondary)
          Button("重试") { Task { await deck.load(device) } }
        }
      } footer: {
        Text("新会话默认使用首选模型。轻点输入栏的模型胶囊切换首选和次选，长按上滑选择模型，向右滑动选择推理强度。")
      }
      NavigationLink {
        LibraryScreen(device: device, kind: "models")
      } label: {
        Label("可用模型", systemImage: "cpu")
      }
    }.navigationTitle("常用模型").navigationBarTitleDisplayMode(.inline)
  }
}
private struct FavoritePicker: View {
  let index: Int
  @EnvironmentObject private var deck: ModelDeck
  @Environment(\.dismiss) private var dismiss
  var body: some View {
    List(deck.rows) { row in
      DisclosureGroup {
        ForEach(row.variantsTopToBottom) { c in
          Button {
            deck.save(c, at: index)
            dismiss()
          } label: {
            HStack {
              Text(c.effortLabel)
              Spacer()
              if deck.favorites.indices.contains(index), deck.favorites[index] == c {
                Image(systemName: "checkmark")
              }
            }
          }.accessibilityIdentifier("favorite.effort." + c.effort)
        }
      } label: {
        HStack {
          Text(row.title)
          Spacer()
          if deck.favorites.indices.contains(index), deck.favorites[index].model == row.id {
            Text(deck.favorites[index].effortLabel).foregroundStyle(.indigo)
          }
        }
      }
    }.navigationTitle(index == 0 ? "首选模型" : "次选模型").navigationBarTitleDisplayMode(.inline)
  }
}
