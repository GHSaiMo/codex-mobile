// Offline checks. Build with ios/CodexMobile/NewChatDrafts.swift.
@main
struct NewChatDraftChecks {
  @MainActor
  static func main() {
    func key(_ project: String, device: String = "phone", grant: String? = "one") -> NewChatDrafts.Key {
      .init(deviceID: device, grantVersion: grant, project: project)
    }

    let drafts = NewChatDrafts()
    let first = drafts.open(key("a"))
    first.text = "  写到一半 👋\n下一行 "
    first.needsConfirmation = true
    precondition(drafts.open(key("b")).text.isEmpty)
    drafts.open(key("b")).text = "B"
    let independent = drafts.open(key(""))
    precondition(independent.text.isEmpty)
    independent.text = "Independent"
    precondition(!drafts.hasDraft(for: key("a", device: "other")))
    precondition(!drafts.hasDraft(for: key("a", grant: "two")))
    precondition(!drafts.hasDraft(for: key("a", grant: nil)))

    let reopened = drafts.open(key("a"))
    precondition(reopened.text == first.text && reopened.needsConfirmation)
    reopened.text += "继续"
    first.text = ""  // Old editor finishes sending after this one has opened.
    precondition(drafts.open(key("a")).text == "  写到一半 👋\n下一行 继续")
    drafts.open(key("a")).text = ""
    precondition(!drafts.hasDraft(for: key("a")))
    precondition(!drafts.open(key("a")).needsConfirmation)
    precondition(drafts.open(key("b")).text == "B")
    precondition(drafts.open(key("")).text == "Independent")
    precondition(!NewChatDrafts().hasDraft(for: key("")))

    let full = NewChatDrafts()
    for i in 0..<8 {
      full.open(key(String(i))).text = "draft \(i)"
    }
    full.open(key("blank")).text = " \n "
    precondition(!full.hasDraft(for: key("blank")))
    precondition(full.open(key("0")).text == "draft 0")
    full.open(key("extra")).text = "extra"
    precondition(!full.hasDraft(for: key("1")))
    precondition(full.hasDraft(for: key("0")) && full.hasDraft(for: key("extra")))
    print("New chat draft checks passed")
  }
}
