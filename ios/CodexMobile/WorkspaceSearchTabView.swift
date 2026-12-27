// Adapted from Multigravity's WorkspaceSearchTabView. See ../Multigravity-LICENSE.txt.
import SwiftUI
import UIKit

private struct WorkspaceHit: Decodable, Identifiable {
  let relativePath, uri: String
  let lineNumber: Int?
  let snippet: String?
  var id: String { uri + ":" + String(lineNumber ?? 0) }
}
private struct WorkspacePage: Decodable {
  let items: [WorkspaceHit]
  let partial: Bool
}
private struct WorkspaceFile: Decodable {
  let relativePath, content: String
}

struct WorkspaceSearchTabView: View {
  enum Mode: String { case code, files }
  @ObservedObject var chat: Conversation
  let mode: Mode
  @State private var request: UUID?
  @State private var hits: [WorkspaceHit] = []
  @State private var names: [String] = []
  @State private var partial = false
  @State private var searched = false
  @State private var previewData: WorkspaceHit?
  @State private var errorMessage: String?
  @State private var query = ""
  @State private var isRegex = false
  @State private var caseSensitive = false
  @State private var isSearching = false
  private var term: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }
  private var valid: Bool {
    !isSearching && term.utf8.count <= 128
      && (!term.isEmpty || (mode == .files && chat.canReadWorkspace))
  }
  @FocusState private var focused: Bool

  var body: some View {
    VStack(spacing: 0) {
      VStack(spacing: 8) {
        HStack(spacing: 8) {
          Image(systemName: "magnifyingglass")
            .foregroundColor(.secondary)
          TextField(
            mode == .code ? String(localized: "搜索项目代码关键词...") : String(localized: "按路径或文件名搜索..."),
            text: $query
          )
          .font(.system(size: 14))
          .textInputAutocapitalization(.never)
          .autocorrectionDisabled()
          .submitLabel(.search).focused($focused).accessibilityIdentifier("workspace.query")
          .onSubmit { runSearch() }
          if !query.isEmpty {
            Button {
              query = ""

            } label: {
              Image(systemName: "xmark.circle.fill").foregroundColor(.secondary)
            }
          }
          Button("搜索") { runSearch() }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
            .tint(.indigo)
            .disabled(!valid).accessibilityIdentifier("workspace.search")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(Color(uiColor: .secondarySystemBackground))
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))

        if mode == .code {
          HStack(spacing: 12) {
            Toggle("正则", isOn: $isRegex)
              .toggleStyle(.button)
              .controlSize(.mini)
            Toggle("区分大小写", isOn: $caseSensitive)
              .toggleStyle(.button)
              .controlSize(.mini)
            Spacer()
            if !hits.isEmpty {
              Text("\(hits.count) 条命中")
                .font(.system(size: 11.5))
                .foregroundColor(.secondary)
            }
          }
        }
      }
      .padding(.horizontal, 14)
      .padding(.vertical, 10)

      Divider()
      if partial {
        Text("已达到检索上限，结果不完整。请缩小范围。").font(.footnote).foregroundStyle(.secondary).padding(8)
      } else if term.utf8.count > 128 {
        Text("关键词过长，请缩短后重试。").font(.footnote).foregroundStyle(.secondary).padding(8)
      } else if !chat.canReadWorkspace {
        Text("仅能搜索文件名。可长按选择路径，更新电脑端网关后可预览正文。").font(.footnote).foregroundStyle(.secondary).padding(
          8)
      }

      if isSearching {
        VStack(spacing: 10) {
          ProgressView()
          Text("正在检索工作区...")
            .font(.system(size: 13))
            .foregroundColor(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
      } else if let err = errorMessage {
        VStack(spacing: 8) {
          Image(systemName: "exclamationmark.triangle.fill").foregroundColor(.orange)
          Text(err).font(.system(size: 13)).foregroundColor(.secondary).multilineTextAlignment(
            .center)
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
      } else if mode == .code {
        if hits.isEmpty {
          emptyHint(!searched ? String(localized: "输入关键词检索工作区代码") : String(localized: "未找到匹配代码"))
        } else {
          List(hits) { hit in
            Button {
              previewData = hit
            } label: {
              VStack(alignment: .leading, spacing: 4) {
                HStack {
                  Text(hit.relativePath)
                    .font(.system(size: 12.5, weight: .semibold, design: .monospaced))
                    .foregroundColor(.indigo)
                    .lineLimit(1)
                    .truncationMode(.middle)
                  Spacer()
                  Text("L\(hit.lineNumber ?? 0)")
                    .font(.system(size: 11, weight: .bold, design: .monospaced))
                    .foregroundColor(.secondary)
                }
                Text((hit.snippet ?? "").trimmingCharacters(in: .whitespaces))
                  .font(.system(size: 12, design: .monospaced))
                  .foregroundColor(.primary)
                  .lineLimit(2)
              }
              .padding(.vertical, 2)
              .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
            }
            .buttonStyle(.plain).accessibilityIdentifier("workspace.hit")
          }
          .listStyle(.plain)
        }
      } else {
        if !chat.canReadWorkspace && !names.isEmpty {
          List(names, id: \.self) { name in
            Label {
              Text(verbatim: name).font(.system(size: 13, design: .monospaced)).textSelection(
                .enabled)
            } icon: {
              Image(systemName: "doc.text").foregroundStyle(.indigo)
            }
          }.listStyle(.plain)
        } else if hits.isEmpty {
          emptyHint(
            !searched
              ? (chat.canReadWorkspace
                ? String(localized: "点击搜索浏览或按文件名定位")
                : String(localized: "输入路径或文件名搜索"))
              : String(localized: "未找到匹配文件"))
        } else {
          List(hits) { hit in
            Button {
              previewData = hit
            } label: {
              HStack(spacing: 8) {
                Image(systemName: "doc.text")
                  .foregroundColor(.indigo)
                Text(hit.relativePath)
                  .font(.system(size: 13, design: .monospaced))
                  .foregroundColor(.primary)
                  .lineLimit(1)
                  .truncationMode(.middle)
              }
              .frame(maxWidth: .infinity, minHeight: 34, alignment: .leading).contentShape(
                Rectangle())
            }
            .buttonStyle(.plain).accessibilityIdentifier("workspace.hit")
          }
          .listStyle(.plain)
        }
      }
    }
    .onChange(of: query) { reset() }
    .onChange(of: isRegex) { reset() }
    .onChange(of: caseSensitive) { reset() }
    .task(id: request) {
      guard let request else { return }
      await search(request)
    }
    .sheet(item: $previewData) { item in
      WorkspaceFilePreviewSheet(chat: chat, item: item)
    }
  }
  private func emptyHint(_ text: String) -> some View {
    VStack(spacing: 8) {
      Image(systemName: mode == .code ? "doc.text.magnifyingglass" : "folder.badge.questionmark")
        .font(.system(size: 28))
        .foregroundColor(.secondary)
      Text(text).font(.system(size: 13.5)).foregroundColor(.secondary)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
  }

  private func reset() {
    request = nil
    isSearching = false
    errorMessage = nil
    hits = []
    names = []
    searched = false
    partial = false
  }
  private func runSearch() {
    guard valid else { return }
    focused = false
    reset()
    isSearching = true
    request = UUID()
  }
  private func search(_ id: UUID) async {
    guard chat.canSearchFiles, !chat.denied else { return }
    defer { if request == id { isSearching = false } }
    do {
      let path = ["thread": chat.chat.id, "q": term]
      if !chat.canReadWorkspace {
        guard mode == .files else { throw LinkFailure.denied }
        let list = try await API.fetch([String].self, chat.device, API.path("files", path))
        guard !Task.isCancelled, request == id else { return }
        names = list
      } else {
        var fields = path
        fields["kind"] = mode.rawValue
        if mode == .code {
          if isRegex { fields["regex"] = "1" }
          if caseSensitive { fields["case"] = "1" }
        }
        let page = try await API.fetch(
          WorkspacePage.self, chat.device, API.path("workspace", fields))
        guard !Task.isCancelled, request == id, chat.canReadWorkspace else { return }
        hits = page.items
        partial = page.partial
      }
      searched = true
    } catch {
      guard !Task.isCancelled, request == id else { return }
      switch error {
      case LinkFailure.rejected where isRegex:
        errorMessage = String(localized: "无法搜索，请检查正则表达式和 Git 工作区。")
      case LinkFailure.rejected:
        errorMessage = String(localized: "无法搜索，请在电脑上检查项目与 Git 工作区。")
      case LinkFailure.changed:
        errorMessage = String(localized: "工作区正在更新或检索中，请稍后重试。")
      default: errorMessage = error.localizedDescription
      }
    }
  }
}

struct WorkspaceFilePreviewSheet: View {
  @ObservedObject var chat: Conversation
  private let item: WorkspaceHit
  private let reply: ChatItem?
  private var isReply: Bool { reply != nil }
  private var link: DocumentReference?
  private var canRead: Bool {
    guard !chat.denied else { return false }
    if let link {
      return link.canPreview(documents: chat.canReadDocuments, workspace: chat.canReadWorkspace)
    }
    return isReply || chat.canReadWorkspace
  }
  @State private var images: [String: UIImage] = [:]
  @State private var nestedLink: DocumentReference?
  @State private var showRawSource: Bool
  @State private var isLoading = true
  @State private var error: String?
  @State private var content = ""
  private var title: String { (item.relativePath as NSString).lastPathComponent }
  private var highlightLine: Int? { item.lineNumber }
  private var isMarkdownFile: Bool {
    ["md", "mdx", "markdown", "rmd"].contains((title as NSString).pathExtension.lowercased())
  }
  fileprivate init(chat: Conversation, item: WorkspaceHit) {
    self.chat = chat
    self.item = item
    reply = nil
    _showRawSource = State(initialValue: item.lineNumber != nil)
  }
  init(chat: Conversation, link: DocumentReference) {
    self.init(
      chat: chat,
      item: WorkspaceHit(relativePath: link.path, uri: "", lineNumber: link.line, snippet: nil))
    self.link = link
  }
  init(chat: Conversation, reply: ChatItem) {
    self.chat = chat
    self.reply = reply
    item = WorkspaceHit(relativePath: "Modex.md", uri: "", lineNumber: nil, snippet: nil)
    _showRawSource = State(initialValue: false)
    _content = State(initialValue: reply.text)
    _isLoading = State(initialValue: false)
  }

  private func resolvedNestedReference(_ ref: DocumentReference) -> DocumentReference {
    if isReply || ref.path.hasPrefix("/")
      || ref.path.range(of: #"^[A-Za-z]:/"#, options: .regularExpression) != nil
    {
      return ref
    }
    let dir = (item.relativePath as NSString).deletingLastPathComponent
    guard !dir.isEmpty && dir != "." else { return ref }
    let joined = ((dir as NSString).appendingPathComponent(ref.path) as NSString).standardizingPath
    let clean = joined.hasPrefix("./") ? String(joined.dropFirst(2)) : joined
    if let line = ref.line, let resolved = DocumentReference(raw: "\(clean)#L\(line)") {
      return resolved
    }
    return DocumentReference(raw: clean) ?? ref
  }

  private func fetch() async {
    guard !isReply else { return }
    isLoading = true
    error = nil
    defer { isLoading = false }
    do {
      guard canRead else { return }
      var linkedDocumentFailed = false
      if let link, link.textDocument, chat.canReadDocuments {
        do {
          let file = try await chat.linkedFile(link)
          guard let text = String(data: file.data, encoding: .utf8) else {
            throw LinkFailure.changed
          }
          content = text
          return
        } catch LinkFailure.rejected where chat.canReadWorkspace {
          // Document link came from inside another Markdown file (e.g. sibling README link);
          // fall through to workspace resolve + preview when workspace preview is available.
        } catch LinkFailure.changed {
          self.error = String(localized: "无法读取此文件。请确认文件仍在电脑上，且为不超过 128 KiB 的 UTF-8 文档。")
          return
        } catch LinkFailure.gitUnavailable {
          error = LinkFailure.gitUnavailable.localizedDescription
          return
        } catch LinkFailure.offline {
          error = LinkFailure.offline.localizedDescription
          return
        } catch {
          linkedDocumentFailed = true
          if !chat.canReadWorkspace {
            self.error = String(localized: "请核对原始回复和文件位置。仅支持不超过 128 KiB 的 UTF-8 文档。")
            return
          }
        }
      }
      guard chat.canReadWorkspace else { return }
      var hit = item
      if item.uri.isEmpty {
        let matches: WorkspacePage
        do {
          matches = try await API.fetch(
            WorkspacePage.self, chat.device,
            API.path(
              "workspace", ["thread": chat.chat.id, "kind": "resolve", "q": item.relativePath]))
        } catch LinkFailure.denied where linkedDocumentFailed {
          self.error = String(localized: "无法读取此文件。请确认文件仍在电脑上，且为不超过 128 KiB 的 UTF-8 文档。")
          return
        }
        guard !Task.isCancelled, chat.canReadWorkspace, !chat.denied else { return }
        guard matches.items.count == 1, let match = matches.items.first else {
          error = String(localized: "无法在当前 Git 工作目录中预览此文件。请确认路径、文件类型和大小，或在电脑上打开。")
          return
        }
        hit = match
      }
      let page = try await API.fetch(
        WorkspaceFile.self, chat.device,
        API.path("workspace", ["thread": chat.chat.id, "kind": "preview", "entry": hit.uri]))
      guard !Task.isCancelled, chat.canReadWorkspace, !chat.denied else { return }
      guard page.relativePath == hit.relativePath else { throw LinkFailure.changed }
      content = page.content
    } catch LinkFailure.changed { error = String(localized: "文件内容或路径已变化，请重新搜索。") } catch {
      self.error = error.localizedDescription
    }
  }

  var body: some View {
    NavigationStack {
      Group {
        if chat.denied {
          ContentUnavailableView("当前对话已不可用", systemImage: "doc")
        } else if !canRead {
          ContentUnavailableView(
            "暂时无法预览", systemImage: "doc",
            description: Text("请更新电脑上的 Modex 网关，再重新打开此对话。"))
        } else if isLoading {
          ProgressView("正在读取文件...")
        } else if let err = error {
          ContentUnavailableView {
            Label("无法打开文档", systemImage: "doc.badge.ellipsis")
          } description: {
            Text(err)
          } actions: {
            Button("重新加载") { Task { await fetch() } }
          }
        } else if isMarkdownFile && !showRawSource {
          ScrollView(.vertical, showsIndicators: true) {
            ChatMarkdown(
              source: content, streaming: false,
              openDocument: (isReply || chat.canReadWorkspace)
                ? { nestedLink = resolvedNestedReference($0) } : nil,
              images: chat.canReadDocuments ? images : [:]
            )
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 16)
            .padding(.vertical, 14)
          }
        } else {
          GeometryReader { geometry in
            ScrollViewReader { reader in
              ScrollView([.vertical, .horizontal]) {
                LazyVStack(alignment: .leading, spacing: 2) {
                  let normalized =
                    content.contains("\r")
                    ? content.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(
                      of: "\r", with: "\n")
                    : content
                  let lines = normalized.components(separatedBy: "\n")
                  ForEach(Array(lines.enumerated()), id: \.offset) { idx, line in
                    let lineNo = idx + 1
                    let isTarget = highlightLine == lineNo
                    HStack(alignment: .top, spacing: 10) {
                      Text("\(lineNo)")
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundColor(isTarget ? .orange : .secondary)
                        .frame(width: 36, alignment: .trailing)
                      Text(line.isEmpty ? " " : line)
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundColor(.primary)
                        .fixedSize(horizontal: true, vertical: true)
                        .textSelection(.enabled)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 1)
                    .frame(minWidth: geometry.size.width, alignment: .leading)
                    .background(isTarget ? Color.orange.opacity(0.16) : Color.clear).id(lineNo)
                  }
                }
                .padding(.vertical, 10)
              }.task(id: highlightLine) {
                if let highlightLine {
                  await Task.yield()
                  reader.scrollTo(highlightLine, anchor: UnitPoint(x: 0, y: 0.5))
                }
              }
            }
          }
        }
      }
      .task { await fetch() }
      .task(id: chat.canReadDocuments) {
        if let reply {
          let loaded = await chat.inlineImages(reply)
          if !Task.isCancelled { images = loaded }
        }
      }
      .navigationTitle(title)
      .navigationBarTitleDisplayMode(.inline)
      .presentationDragIndicator(.visible)
      .sheet(item: $nestedLink) { link in LinkedDocumentSheet(chat: chat, ref: link) }
      .toolbar {
        if !isLoading && error == nil && canRead {
          ToolbarItemGroup(placement: .topBarTrailing) {
            if isMarkdownFile {
              Button {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                showRawSource.toggle()
              } label: {
                Label(
                  showRawSource ? "文档详情" : "查看源码",
                  systemImage: showRawSource
                    ? "doc.richtext" : "chevron.left.forwardslash.chevron.right")
              }.accessibilityIdentifier("workspace.source")
            }
            ShareDocumentButton(
              name: title,
              warnAboutPaths: isReply
                && DocumentReference.links(in: content).contains(where: { $0.path.hasPrefix("/") })
            ) { Data(content.utf8) }
          }
        }
      }
    }
  }
}
