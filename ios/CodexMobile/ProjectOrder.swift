// Local workspace ordering adapted from Multigravity's ConversationManualOrder.
// See ../Multigravity-LICENSE.txt. A filtered list only moves visible peers.
import Foundation

struct ProjectOrder: Codable, Equatable {
  private var pinned = Set<String>()
  private var order = [String]()
  var customized: Bool { !order.isEmpty }

  private static func key(_ device: Device) -> String {
    "home.projectOrder." + BranchHints.digest(device.id)
  }
  static func load(_ device: Device) -> Self {
    guard let data = UserDefaults.standard.data(forKey: key(device)),
      let stored = try? JSONDecoder().decode(Self.self, from: data)
    else { return .init() }
    return stored
  }
  func save(_ device: Device) {
    UserDefaults.standard.set(try? JSONEncoder().encode(self), forKey: Self.key(device))
  }
  static func clear(_ device: Device) {
    UserDefaults.standard.removeObject(forKey: key(device))
  }

  func contains(_ project: String) -> Bool { pinned.contains(BranchHints.digest(project)) }
  mutating func toggle(_ project: String) {
    let key = BranchHints.digest(project)
    if !pinned.insert(key).inserted { pinned.remove(key) }
  }
  mutating func resetOrder() { order = [] }

  func sorted<Item>(_ items: [Item], by id: (Item) -> String) -> [Item] {
    var rank: [String: Int] = [:]
    for (index, key) in order.enumerated() { rank[key] = index }
    return items.map { item in
      let key = BranchHints.digest(id(item))
      return (item, pinned.contains(key), rank[key] ?? Int.max)
    }.sorted { a, b in
      if a.1 != b.1 { return a.1 }
      return a.2 < b.2
    }.map(\.0)
  }

  func canMove(_ project: String, by offset: Int, in visible: [String]) -> Bool {
    guard let i = visible.firstIndex(of: project), offset == -1 || offset == 1,
      visible.indices.contains(i + offset)
    else { return false }
    return contains(project) == contains(visible[i + offset])
  }
  mutating func move(_ project: String, by offset: Int, in visible: [String]) {
    guard canMove(project, by: offset, in: visible),
      let i = visible.firstIndex(of: project)
    else { return }
    var keys = visible.map(BranchHints.digest)
    keys.swapAt(i, i + offset)
    let present = Set(keys)
    var next = keys.makeIterator()
    order = order.map { key in
      if present.contains(key), let updated = next.next() { return updated }
      return key
    }
    order.append(contentsOf: next)
  }
}
