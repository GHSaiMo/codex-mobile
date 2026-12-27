// Common model pairs and effort choices adapted from Multigravity. See ../Multigravity-LICENSE.txt.
import SwiftUI

struct ModelChoice: Hashable, Codable, Identifiable {
  let model, effort: String
  var id: String { model + "\u{1f}" + effort }
  var effortLabel: String {
    switch effort.lowercased() {
    case "xhigh": "XHigh"
    case "persistent": "Persistent"
    case "": String(localized: "默认")
    default: effort.capitalized
    }
  }
  static func formatModelName(_ raw: String) -> String {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return trimmed }
    if trimmed.lowercased().hasPrefix("gpt-") {
      let body = trimmed.dropFirst(4)
      let parts = body.split(separator: "-", omittingEmptySubsequences: false)
      if parts.count >= 2 {
        let head = String(parts[0])
        let rest = parts.dropFirst().map { seg -> String in
          let s = String(seg)
          if s.lowercased() == "codex" { return "Codex" }
          if s.lowercased() == "mini" { return "Mini" }
          if s.lowercased() == "max" { return "Max" }
          if s.allSatisfy(\.isNumber) { return s }
          return s.prefix(1).uppercased() + s.dropFirst()
        }.joined(separator: " ")
        return "GPT-\(head) \(rest)"
      }
      return "GPT-" + body
    }
    return trimmed
  }
  var label: String {
    let name = Self.formatModelName(model)
    return effort.isEmpty ? name : name + " · " + effortLabel
  }
}
struct ModelPickerRow: Identifiable {
  let id, title: String
  let images: Bool?
  let speeds: [SpeedTier]
  let variantsTopToBottom: [ModelChoice]
  let defaultVariantIndex: Int
  var hasSubmenu: Bool { variantsTopToBottom.count > 1 }
  var preferred: ModelChoice { variantsTopToBottom[defaultVariantIndex] }
  init(_ item: Resource) {
    id = item.id
    let rawTitle = item.name.isEmpty ? item.id : item.name
    title = ModelChoice.formatModelName(rawTitle)
    images = item.images
    speeds = SpeedTier.allCases.filter {
      $0 != .standard && item.speeds?.contains($0.rawValue) == true
    }
    let order = ["none", "minimal", "low", "medium", "high", "xhigh", "max", "ultra", "persistent"]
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
  private var grantVersion: String?
  private var request = UUID()
  func load(_ device: Device?) async {
    let ticket = UUID()
    request = ticket
    let target = device.map { "favorite.models." + $0.id } ?? ""
    if target != key || device?.grantVersion != grantVersion {
      rows = []
      favorites = []
      key = target
      grantVersion = device?.grantVersion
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
    if id.isEmpty { return ModelChoice(model: String(localized: "默认模型"), effort: "") }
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

struct FavoriteModelSection: View {
  let device: Device
  @EnvironmentObject private var deck: ModelDeck
  var body: some View {
    Section {
      ForEach(Array(deck.favorites.enumerated()), id: \.offset) { i, choice in
        Menu {
          ForEach(deck.rows) { row in
            if row.hasSubmenu {
              Menu {
                ForEach(row.variantsTopToBottom) { variant in
                  option(i, variant, label: variant.effortLabel, current: choice)
                }
              } label: {
                if row.id == choice.model {
                  Label(row.title, systemImage: "checkmark")
                } else {
                  Text(row.title)
                }
              }
            } else {
              option(i, row.preferred, label: row.title, current: choice)
            }
          }
        } label: {
          HStack(spacing: 6) {
            Text(i == 0 ? "首选模型" : "次选模型").foregroundStyle(.primary).layoutPriority(1)
            Spacer()
            Text(deck.label(choice)).font(.subheadline).lineLimit(1).minimumScaleFactor(0.75)
              .foregroundStyle(.indigo)
            Image(systemName: "chevron.up.chevron.down").font(.caption).foregroundStyle(.indigo)
          }.contentShape(Rectangle())
        }.tint(.primary).accessibilityIdentifier("favorite.\(i)")
      }
      if deck.favorites.isEmpty && deck.failure == nil { ProgressView() }
      if let error = deck.failure {
        Text(error).font(.footnote).foregroundStyle(.secondary)
        Button("重试") { Task { await deck.load(device) } }
      }
      NavigationLink("可用模型") {
        LibraryScreen(device: device, kind: "models")
      }.accessibilityIdentifier("settings.models")
    } header: {
      Text("模型")
    } footer: {
      Text("新会话默认使用首选模型。轻点底部胶囊切换常用模型，长按上滑选模型，右滑选推理强度。")
    }
  }

  private func option(_ index: Int, _ variant: ModelChoice, label: String, current: ModelChoice)
    -> some View
  {
    Button {
      deck.save(variant, at: index)
      UISelectionFeedbackGenerator().selectionChanged()
    } label: {
      if current == variant { Label(label, systemImage: "checkmark") } else { Text(label) }
    }.accessibilityIdentifier("favorite.effort." + variant.effort)
  }
}
