import AVFoundation
import PhotosUI
import SwiftUI
import Vision

@main struct MobileApp: App {
  var body: some Scene { WindowGroup { MainView().tint(.accentColor) } }
}

struct MainView: View {
  @State private var peer = Keychain.read()
  @State private var snapshot: Snapshot?
  @State private var requestNumber = 0
  @State private var accessEpoch = 0
  @State private var message: String?
  @State private var pairing = false
  @State private var scanning = false
  @State private var settings = false
  @State private var disconnect = false
  @State private var path: [Snapshot.Chat] = []
  @State private var create = false
  @Environment(\.scenePhase) var phase
  var body: some View {
    NavigationStack(path: $path) {
      Group {
        if let peer {
          HomeView(
            device: peer, snapshot: snapshot, error: message, open: { path.append($0) },
            refresh: refresh)
        } else {
          welcome
        }
      }
      .navigationTitle(peer == nil ? "" : "Codex Mobile")
      .navigationDestination(for: Snapshot.Chat.self) { chat in
        if let peer {
          ChatScreen(
            peer, chat, full: snapshot?.full == true,
            openTask: { item in
              guard snapshot?.full == true, path.last?.id == chat.id else { return }
              path.append(item)
            }
          ) { branch in
            guard path.last?.id == chat.id, snapshot?.full == true else { return }
            BranchHints.record(peer, branch.id)
            path.append(branch)
            Task { await refresh() }
          }
        }
      }
      .toolbar {
        if peer != nil {
          ToolbarItem(placement: .topBarLeading) {
            Button {
              settings = true
            } label: {
              Image(systemName: "gearshape").foregroundStyle(Color.indigo)
            }.accessibilityLabel("连接设置")
          }
          ToolbarItem(placement: .topBarTrailing) {
            Button {
              create = true
            } label: {
              Image(systemName: "plus").foregroundStyle(Color.indigo)
            }.accessibilityLabel("新建对话")
          }
        }
      }
    }
    .id(accessEpoch)
    .task(id: phase) {
      guard phase == .active else { return }
      while !Task.isCancelled {
        await refresh()
        try? await Task.sleep(for: .seconds(6))
      }
    }
    .fullScreenCover(isPresented: $scanning) {
      Scanner { text in
        scanning = false
        Task { await pair(text) }
      }
    }
    .sheet(isPresented: $create) {
      if let peer, let snapshot {
        NewChat(device: peer, snapshot: snapshot) { item in
          create = false
          path.append(item)
          Task { await refresh() }
        }
      }
    }
    .sheet(isPresented: $settings) {
      NavigationStack {
        Form {
          if let peer {
            if snapshot?.full == true {
              LibraryLinks(
                device: peer,
                openTask: { item in
                  guard snapshot?.full == true else { return }
                  settings = false
                  path.append(item)
                })
            }
            Section("已配对的 Mac") {
              LabeledContent("主机", value: peer.name)
              LabeledContent("管理会话目标", value: snapshot?.goals == true ? "已授权" : "仅电脑端")
              LabeledContent("启停个人 MCP 服务", value: snapshot?.mcpAdmin == true ? "已授权" : "仅电脑端")
              LabeledContent("MCP 工具详情", value: snapshot?.mcpDetails == true ? "只读" : "仅名称")
              LabeledContent("查看后台命令", value: snapshot?.terminalCommands == true ? "已授权" : "仅电脑端")
              LabeledContent("停止后台任务", value: snapshot?.terminalStop == true ? "已授权" : "仅电脑端")
              LabeledContent("修改全局记忆设置", value: snapshot?.memoryAdmin == true ? "已授权" : "仅电脑端")
              LabeledContent("查看会话定时任务", value: snapshot?.schedules == true ? "已授权" : "仅电脑端")
              LabeledContent("管理定时任务", value: snapshot?.scheduleAdmin == true ? "已授权" : "仅电脑端")
              LabeledContent("账号 Token 历史", value: snapshot?.usageHistory == true ? "已授权" : "仅电脑端")
              LabeledContent("安装与卸载插件", value: snapshot?.pluginLifecycle == true ? "已授权" : "仅电脑端")
              LabeledContent("启停已安装插件", value: snapshot?.pluginAdmin == true ? "已授权" : "仅电脑端")
              LabeledContent("压缩上下文", value: snapshot?.compact == true ? "已授权" : "仅电脑端")
              LabeledContent("管理个人技能", value: snapshot?.skillAdmin == true ? "已授权" : "仅电脑端")
              LabeledContent("搜索代码和预览项目文件", value: snapshot?.workspace == true ? "已授权" : "仅电脑端")
              LabeledContent("搜索项目文件名", value: snapshot?.files == true ? "已授权" : "仅电脑端")
              LabeledContent("一次性文件审批", value: snapshot?.patchApproval == true ? "已授权" : "仅电脑端")
              LabeledContent("文件改动预览", value: snapshot?.changes == true ? "已授权" : "仅电脑端")
              LabeledContent("命令审批与回答", value: snapshot?.review == true ? "已授权" : "仅电脑端")
              LabeledContent("地址", value: peer.host.addresses.first ?? "")
              LabeledContent(
                "访问范围",
                value: snapshot?.full == true
                  ? "全部对话" : (snapshot?.scope ?? "").isEmpty ? "仅概览" : "指定对话")
            }
            Section("证书指纹") {
              Text(peer.host.pin).font(.caption.monospaced()).textSelection(.enabled)
            }
            Section {
              Button("解除配对", role: .destructive) { disconnect = true }
            } footer: {
              Text("移除本机凭据，并尝试撤销 Mac 上的访问权限。若 Mac 离线，请稍后在网关中撤销该设备。")
            }
          }
        }.navigationTitle("连接设置").navigationBarTitleDisplayMode(.inline)
          .toolbar {
            ToolbarItem(placement: .confirmationAction) { Button("完成") { settings = false } }
          }
          .confirmationDialog("确认解除配对？", isPresented: $disconnect) {
            Button("解除配对", role: .destructive) {
              if let previous = peer {
                BranchHints.clear(previous)
                Task { try? await API.remove(previous) }
              }
              settings = false
              Keychain.clear()
              peer = nil
              snapshot = nil
              clearPrivateViews()
              message = nil
            }
          }
      }
    }
    .environment(
      \.pluginPermissions,
      PluginPermissions(
        admin: snapshot?.pluginAdmin == true, packages: snapshot?.pluginLifecycle == true)
    )
    .environment(\.mcpAdmin, snapshot?.mcpAdmin == true)
    .environment(\.memoryAdmin, snapshot?.memoryAdmin == true)
    .environment(
      \.scheduleAccess,
      ScheduleAccess(read: snapshot?.schedules == true, manage: snapshot?.scheduleAdmin == true)
    )
  }
  private var welcome: some View {
    ScrollView {
      VStack(spacing: 22) {
        ZStack {
          Circle().fill(.indigo.opacity(0.07)).frame(width: 202, height: 202)
          Circle().stroke(.indigo.opacity(0.16), lineWidth: 1).frame(width: 164, height: 164)
          Image(systemName: "macbook").font(.system(size: 96, weight: .light)).foregroundStyle(
            .indigo)
          Image(systemName: "terminal.fill").font(.title2).foregroundStyle(.indigo).offset(y: -5)
          Image(systemName: "iphone").font(.system(size: 49, weight: .semibold))
            .symbolRenderingMode(.palette).foregroundStyle(.indigo)
            .background(.background, in: RoundedRectangle(cornerRadius: 7))
            .offset(x: 55, y: 25)
        }.accessibilityHidden(true)
        VStack(spacing: 10) {
          Text("Codex Mobile").font(.largeTitle.bold())
          Text("在 iPhone 上继续 Mac 的 Codex 对话").foregroundStyle(.secondary)
        }
        VStack(alignment: .leading, spacing: 15) {
          Label("在 Mac 打开 Codex Mobile Gateway", systemImage: "laptopcomputer")
          Label("将两台设备连接到同一局域网", systemImage: "wifi")
          Label("在 Mac 生成配对码，用手机扫描", systemImage: "qrcode")
        }.font(.subheadline).frame(maxWidth: .infinity, alignment: .leading)
          .padding(19).background(
            Color(uiColor: .secondarySystemGroupedBackground),
            in: RoundedRectangle(cornerRadius: 20))
        if let message {
          Text(message).font(.callout).foregroundStyle(.orange).multilineTextAlignment(.center)
        }
        Button {
          scanning = true
        } label: {
          Group {
            if pairing {
              ProgressView().tint(.white)
            } else {
              Label("扫码配对", systemImage: "qrcode.viewfinder")
            }
          }
          .font(.headline).frame(maxWidth: .infinity, minHeight: 38)
        }.buttonStyle(.borderedProminent).controlSize(.large).disabled(pairing)
        Text("一次性配对码 · 设备授权保存在钥匙串").font(.footnote).foregroundStyle(.secondary)
      }.padding(24).padding(.top, 12)
    }.background(Color(uiColor: .systemGroupedBackground))
  }
  @MainActor private func pair(_ text: String) async {
    guard !pairing else { return }
    pairing = true
    message = nil
    defer { pairing = false }
    do {
      #if targetEnvironment(simulator)
        let deviceName = "iPhone 模拟器"
      #else
        let deviceName = UIDevice.current.model
      #endif
      let next = try await API.pair(text, name: deviceName)
      do {
        try Keychain.save(next)
      } catch {
        // A credential the device cannot retain should not leave a paired entry.
        try? await API.remove(next)
        throw error
      }
      peer = next
      UINotificationFeedbackGenerator().notificationOccurred(.success)
      await refresh()
    } catch { message = error.localizedDescription }
  }
  @MainActor private func clearPrivateViews() {
    path = []
    settings = false
    create = false
    disconnect = false
    accessEpoch += 1
    MarkdownBlockCache.shared.clearAll()
    CodeSyntaxHighlighter.clearCache()
  }
  @MainActor private func refresh() async {
    guard let device = peer else { return }
    requestNumber += 1
    let ticket = requestNumber
    do {
      let next = try await API.snapshot(device)
      guard ticket == requestNumber && peer?.id == device.id && !Task.isCancelled else { return }
      if (snapshot?.goals == true && next.goals != true)
        || (snapshot?.review == true && next.review != true)
        || (snapshot?.mcpAdmin == true && next.mcpAdmin != true)
        || (snapshot?.mcpDetails == true && next.mcpDetails != true)
        || (snapshot?.terminalCommands == true && next.terminalCommands != true)
        || (snapshot?.terminalStop == true && next.terminalStop != true)
        || (snapshot?.memoryAdmin == true && next.memoryAdmin != true)
        || (snapshot?.schedules == true && next.schedules != true)
        || (snapshot?.scheduleAdmin == true && next.scheduleAdmin != true)
        || (snapshot?.usageHistory == true && next.usageHistory != true)
        || (snapshot?.pluginLifecycle == true && next.pluginLifecycle != true)
        || (snapshot?.pluginAdmin == true && next.pluginAdmin != true)
        || (snapshot?.compact == true && next.compact != true)
        || (snapshot?.skillAdmin == true && next.skillAdmin != true)
        || (snapshot?.workspace == true && next.workspace != true)
        || (snapshot?.files == true && next.files != true)
        || (snapshot?.patchApproval == true && next.patchApproval != true)
        || (snapshot?.changes == true && next.changes != true)
      {
        clearPrivateViews()
      } else if let old = snapshot?.scope, !old.isEmpty, old != next.scope && next.scope != "*" {
        clearPrivateViews()
      }
      snapshot = next
      message = nil

    } catch {
      guard ticket == requestNumber && peer?.id == device.id && !Task.isCancelled else { return }
      if case LinkFailure.revoked = error {
        BranchHints.clear(device)
        Keychain.clear()
        peer = nil
        snapshot = nil
        clearPrivateViews()
      }
      message = error.localizedDescription
    }
  }
}
struct Scanner: View {
  @Environment(\.dismiss) private var dismiss
  @State private var camera: Bool?
  @State private var photo: PhotosPickerItem?
  @State private var hint: String?
  @State private var finished = false
  let onCode: (String) -> Void
  var body: some View {
    ZStack {
      Color.black.ignoresSafeArea()
      if camera == true {
        QRCameraRepresentable(isPaused: finished, onCodeDetected: accept).ignoresSafeArea()
        RoundedRectangle(cornerRadius: 26).stroke(.white, lineWidth: 2).frame(
          width: 260, height: 260)
      } else if camera == false {
        VStack(spacing: 12) {
          Image(systemName: "camera.fill").font(.largeTitle)
          Text("请允许相机访问，或从相册选择配对码。")
          Button("打开设置") {
            UIApplication.shared.open(URL(string: UIApplication.openSettingsURLString)!)
          }
        }.padding()
      }
      VStack {
        HStack {
          Button {
            dismiss()
          } label: {
            Image(systemName: "xmark").font(.headline).padding(12).background(
              .black.opacity(0.55), in: Circle())
          }
          Spacer()
          Text("扫码配对").font(.headline)
          Spacer()
          Color.clear.frame(width: 42, height: 42)
        }
        Spacer()
        VStack(spacing: 18) {
          Text(hint ?? "对准 Mac 网关上的二维码").font(.subheadline)
          PhotosPicker(selection: $photo, matching: .images) {
            Label("从相册选择", systemImage: "photo")
          }.buttonStyle(.bordered)
        }.padding(20).background(.black.opacity(0.64), in: RoundedRectangle(cornerRadius: 22))
      }.padding()
    }.foregroundStyle(.white).tint(.white)
      .task { camera = await AVCaptureDevice.requestAccess(for: .video) }
      .onChange(of: photo) { _, item in
        guard let item else { return }
        Task {
          defer { photo = nil }
          guard let data = try? await item.loadTransferable(type: Data.self),
            let code = await Task.detached(operation: { () -> String? in
              let request = VNDetectBarcodesRequest()
              #if targetEnvironment(simulator)
                // Some simulator runtimes cannot create Vision's default inference context.
                request.revision = VNDetectBarcodesRequestRevision1
              #endif
              request.symbologies = [.qr]
              try? VNImageRequestHandler(data: data).perform([request])
              return request.results?.first?.payloadStringValue
            }).value
          else {
            hint = "未识别到二维码"
            return
          }
          accept(code)
        }
      }
  }
  private func accept(_ code: String) {
    guard !finished else { return }
    finished = true
    onCode(code)
  }
}
