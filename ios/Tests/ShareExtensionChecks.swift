// Offline checks for Modex ShareExtension handoff, WeChat ZIP detection, and AttachmentRules.
// Build & run with ShareExtensionHandoff.swift + AttachmentFile.swift.
import Foundation

@main
struct ShareExtensionChecks {
  static func main() throws {
    checkHandoffContract()
    checkUploadLimits()
    checkWeChatAndBlockParsing()
    checkPathContainment()
    checkAttachmentPathSegmentValidation()
    checkPreviewTempStoreAndFilenameSanitization()
    checkDraftFileStore()
    print("ShareExtension & Attachment checks passed")
  }

  static func checkHandoffContract() {
    let url = ShareExtensionHandoff.deepLinkURL(batchId: "batch-123")
    precondition(url?.absoluteString == "modex://share?batch=batch-123")

    let manifest = ShareExtensionHandoff.Manifest(
      id: "batch-123",
      createdAt: Date(),
      text: "请总结这份聊天记录",
      files: [
        .init(
          storedName: "f0-聊天记录.zip",
          originalName: "聊天记录.zip",
          isImage: false,
          oversizedBytes: nil
        )
      ]
    )
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601
    let data = try! encoder.encode(manifest)
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    let decoded = try! decoder.decode(ShareExtensionHandoff.Manifest.self, from: data)
    precondition(decoded.id == "batch-123")
    precondition(decoded.text == "请总结这份聊天记录")
    precondition(decoded.files.count == 1)
    precondition(decoded.files[0].originalName == "聊天记录.zip")
  }

  static func checkUploadLimits() {
    precondition(ShareExtensionHandoff.normalizedMaxUploadMB(5) == ShareExtensionHandoff.minMaxUploadMB)
    precondition(ShareExtensionHandoff.normalizedMaxUploadMB(99999) == ShareExtensionHandoff.maxConfigurableUploadMB)
    precondition(ShareExtensionHandoff.normalizedMaxUploadMB(200) == 200)

    precondition(ShareExtensionHandoff.normalizedRelayMaxUploadMB(0) == 64)
    precondition(ShareExtensionHandoff.normalizedRelayMaxUploadMB(3) == 10)
    precondition(ShareExtensionHandoff.normalizedRelayMaxUploadMB(200) == 200)
    precondition(ShareExtensionHandoff.normalizedRelayMaxUploadMB(999) == 256)
    precondition(ShareExtensionHandoff.normalizedRelayMaxUploadMB(200, officialHost: true) == 64)

    ShareExtensionHandoff.saveConfiguredMaxUploadMB(200)
    ShareExtensionHandoff.saveConfiguredRelayMaxUploadMB(64)
    precondition(AttachmentRules.maxFileBytes(isRelay: true) == AttachmentRules.maxRelayFileBytes)
    precondition(AttachmentRules.validate(name: "", size: 10, existing: []) != nil)
    precondition(AttachmentRules.validate(name: "empty.zip", size: 0, existing: []) != nil)
    precondition(
      AttachmentRules.validate(name: "big.zip", size: 70 * 1024 * 1024, existing: [], isRelay: true) != nil
    )
    precondition(
      AttachmentRules.validate(name: "聊天记录.zip", size: 4 * 1024 * 1024, existing: [], isRelay: true) == nil
    )

    AttachmentRules.syncUploadLimits(maxUploadMB: 256, relayMaxUploadMB: 200, officialRelayHost: false)
    precondition(AttachmentRules.maxFileBytes(isRelay: true) == 200 * 1024 * 1024)
    AttachmentRules.syncUploadLimits(maxUploadMB: 256, relayMaxUploadMB: 200, officialRelayHost: true)
    precondition(AttachmentRules.maxFileBytes(isRelay: true) == 64 * 1024 * 1024)
    ShareExtensionHandoff.saveConfiguredMaxUploadMB(ShareExtensionHandoff.defaultMaxUploadMB)
    ShareExtensionHandoff.saveConfiguredRelayMaxUploadMB(ShareExtensionHandoff.defaultRelayMaxUploadMB)
  }

  static func checkWeChatAndBlockParsing() {
    precondition(AttachmentRules.isWeChatChatArchive("聊天记录.zip"))
    precondition(AttachmentRules.isWeChatChatArchive("聊天记录(2026-12-26).ZIP"))
    precondition(!AttachmentRules.isWeChatChatArchive("archive.zip"))
    precondition(AttachmentRules.isZipName("聊天记录.zip"))
    precondition(AttachmentRules.isImageName("photo.HEIC"))
    precondition(!AttachmentRules.isImageName("聊天记录.zip"))

    let msg = """
    请帮我整理关键待办

    📎 附件（已上传到本机，可直接读取）：
    - ~/Modex/Inbox/2026-12/0123456789abcdef-聊天记录.zip (zip, 2.4 MB)
    - ~/Modex/Inbox/2026-12/fedcba9876543210-设计稿.pdf (pdf, 512 KB)
    """
    let parsed = AttachmentRules.parseBlock(msg)
    precondition(parsed.body == "请帮我整理关键待办")
    precondition(parsed.files.count == 2)
    precondition(parsed.files[0].attachmentId == "0123456789abcdef")
    precondition(parsed.files[0].name == "聊天记录.zip")
    precondition(parsed.files[0].ext == "zip")
    precondition(parsed.files[0].sizeLabel == "2.4 MB")
    precondition(parsed.files[1].attachmentId == "fedcba9876543210")
    precondition(parsed.files[1].name == "设计稿.pdf")

    // English gateway header round-trip
    let enMsg = "Summarize\n\n📎 Attachments (uploaded locally, ready to read):\n- ~/Modex/Inbox/2026-12/0123456789abcdef-chat.zip (zip, 1.0 MB)"
    let parsedEn = AttachmentRules.parseBlock(enMsg)
    precondition(parsedEn.body == "Summarize")
    precondition(parsedEn.files.count == 1 && parsedEn.files[0].attachmentId == "0123456789abcdef")
  }

  static func checkPathContainment() {
    let fm = FileManager.default
    let base = fm.temporaryDirectory.appendingPathComponent("modex-check-\(UUID().uuidString)", isDirectory: true)
    let inside = base.appendingPathComponent("files/a.zip")
    let escaped = base.appendingPathComponent("../outside.zip")
    precondition(ShareExtensionHandoff.isPathContained(inside, inside: base, resolveSymlinks: false))
    precondition(!ShareExtensionHandoff.isPathContained(escaped, inside: base, resolveSymlinks: false))

    // B7: removeContainedParentDirectory removes staged subdir inside root, never root itself or outside dirs
    let root = base.appendingPathComponent("pending_share", isDirectory: true)
    let stagedSubdir = root.appendingPathComponent("batch-1", isDirectory: true)
    let stagedFile = stagedSubdir.appendingPathComponent("doc.pdf")
    let rootDirectFile = root.appendingPathComponent("direct.pdf")
    let outsideSubdir = base.appendingPathComponent("keep_dir", isDirectory: true)
    let outsideFile = outsideSubdir.appendingPathComponent("keep.txt")
    try! fm.createDirectory(at: stagedSubdir, withIntermediateDirectories: true)
    try! fm.createDirectory(at: outsideSubdir, withIntermediateDirectories: true)
    try! Data("staged".utf8).write(to: stagedFile)
    try! Data("direct".utf8).write(to: rootDirectFile)
    try! Data("keep".utf8).write(to: outsideFile)
    defer { try? fm.removeItem(at: base) }

    precondition(ShareExtensionHandoff.removeContainedParentDirectory(of: stagedFile, inside: root))
    precondition(!fm.fileExists(atPath: stagedSubdir.path))
    precondition(!ShareExtensionHandoff.removeContainedParentDirectory(of: rootDirectFile, inside: root))
    precondition(fm.fileExists(atPath: rootDirectFile.path))
    precondition(!ShareExtensionHandoff.removeContainedParentDirectory(of: outsideFile, inside: root))
    precondition(fm.fileExists(atPath: outsideFile.path))
  }

  static func checkAttachmentPathSegmentValidation() {
    precondition(AttachmentRules.validatedAttachmentPathSegment("0123456789abcdef") == "0123456789abcdef")
    precondition(AttachmentRules.validatedAttachmentPathSegment("demo_att-1") == "demo_att-1")
    for invalid in [
      "",
      " ",
      " 0123456789abcdef",
      "../state",
      "..",
      ".",
      "abc/def",
      "abc\\def",
      "abc?x=1",
      "abc#frag",
      "abc%2fdef",
      "abc def",
      "abc\n123",
      String(repeating: "a", count: 129),
    ] {
      precondition(
        AttachmentRules.validatedAttachmentPathSegment(invalid) == nil,
        "Expected invalid attachmentId to be rejected: \(invalid)")
    }
  }

  static func checkPreviewTempStoreAndFilenameSanitization() {
    precondition(AttachmentRules.sanitizedPreviewFilename("../../etc/passwd") == "passwd")
    precondition(AttachmentRules.sanitizedPreviewFilename("..\\..\\secret.pdf") == "secret.pdf")
    precondition(AttachmentRules.sanitizedPreviewFilename("..") == "attachment")
    precondition(AttachmentRules.sanitizedPreviewFilename(".", fallback: "Modex.md") == "Modex.md")
    precondition(AttachmentRules.sanitizedPreviewFilename("...") == "attachment")
    precondition(AttachmentRules.sanitizedPreviewFilename("   ") == "attachment")
    precondition(AttachmentRules.sanitizedPreviewFilename(".hidden") == "hidden")
    precondition(AttachmentRules.sanitizedPreviewFilename("foo:bar\u{0000}\u{0007}baz.txt") == "foo_bar__baz.txt")
    precondition(AttachmentRules.sanitizedPreviewFilename("聊天记录(2026-12-26).zip") == "聊天记录(2026-12-26).zip")
    let longName = String(repeating: "a", count: 220) + ".pdf"
    let shortened = AttachmentRules.sanitizedPreviewFilename(longName)
    precondition(shortened.utf8.count <= 160 && shortened.hasSuffix(".pdf"))

    let fm = FileManager.default
    let sandbox = fm.temporaryDirectory.appendingPathComponent(
      "modex-preview-test-\(UUID().uuidString)", isDirectory: true)
    try! fm.createDirectory(at: sandbox, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: sandbox) }

    let written = try! AttachmentPreviewTempStore.writeProtectedPreviewFile(
      data: Data("preview-bytes".utf8),
      name: "../../evil:report.pdf",
      baseTempDir: sandbox)
    let previewRoot = AttachmentPreviewTempStore.previewRootURL(baseTempDir: sandbox)
    precondition(fm.fileExists(atPath: written.path))
    precondition(written.lastPathComponent == "evil_report.pdf")
    precondition(
      ShareExtensionHandoff.isPathContained(written, inside: previewRoot, resolveSymlinks: false))
    precondition((try? Data(contentsOf: written)) == Data("preview-bytes".utf8))

    // removePreviewFile cleans up both the file and its unique parent directory
    let uniqueDir = written.deletingLastPathComponent()
    AttachmentPreviewTempStore.removePreviewFile(written, baseTempDir: sandbox)
    precondition(!fm.fileExists(atPath: written.path))
    precondition(!fm.fileExists(atPath: uniqueDir.path))

    // removePreviewFile refuses to delete files outside modex_preview
    let outsideFile = sandbox.appendingPathComponent("keep.txt")
    try! Data("keep".utf8).write(to: outsideFile)
    AttachmentPreviewTempStore.removePreviewFile(outsideFile, baseTempDir: sandbox)
    precondition(fm.fileExists(atPath: outsideFile.path))

    // clearAllPreviewFiles wipes the entire modex_preview subtree
    let second = try! AttachmentPreviewTempStore.writeProtectedPreviewFile(
      data: Data("more".utf8), name: "doc.txt", baseTempDir: sandbox)
    precondition(fm.fileExists(atPath: second.path))
    AttachmentPreviewTempStore.clearAllPreviewFiles(baseTempDir: sandbox)
    precondition(!fm.fileExists(atPath: previewRoot.path))
    precondition(fm.fileExists(atPath: outsideFile.path))
  }

  static func checkDraftFileStore() {
    let key = "test_\(UUID().uuidString)"
    let src = FileManager.default.temporaryDirectory.appendingPathComponent("modex-src-\(UUID().uuidString).zip")
    try! Data("PK\u{03}\u{04}test".utf8).write(to: src)
    defer {
      try? FileManager.default.removeItem(at: src)
      DraftFileStore.shared.clearDraft(key: key)
    }
    let copied = DraftFileStore.shared.copyIntoDraft(from: src, displayName: "聊天记录.zip", key: key)
    precondition(copied != nil && copied!.size == 8)
    let f = DraftFile(name: "聊天记录.zip", size: copied!.size, fileName: copied!.fileName, state: .pending)
    DraftFileStore.shared.saveMetadata([f], key: key, confirm: false)
    let restored = DraftFileStore.shared.loadMetadata(key: key)
    precondition(restored.count == 1 && restored[0].name == "聊天记录.zip")
    precondition(restored[0].needsPermissionConfirmation == nil)

    // Restore solely from the attachment cache after the text draft has been evicted.
    var uploaded = f
    uploaded.state = .done
    uploaded.attachmentId = "0123456789abcdef"
    DraftFileStore.shared.saveMetadata([uploaded], key: key, confirm: true)
    DraftFileStore.shared.removeFile(uploaded, key: key)
    let guarded = DraftFileStore.shared.loadMetadata(key: key)
    precondition(guarded.count == 1 && guarded[0].needsPermissionConfirmation == true)

    // Explicitly inheriting permissions clears even a previously restored marker.
    DraftFileStore.shared.saveMetadata(guarded, key: key, confirm: false)
    let inherited = DraftFileStore.shared.loadMetadata(key: key)
    precondition(inherited.count == 1 && inherited[0].needsPermissionConfirmation == nil)
  }
}
