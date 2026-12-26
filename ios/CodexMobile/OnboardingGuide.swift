// Adapted from Multigravity's OnboardingGuideView and DesktopGatewaySetupSheet.
// See ../Multigravity-LICENSE.txt.
import SwiftUI

private enum SetupPlatform: String, CaseIterable {
  case mac = "macOS"
  case windows = "Windows"

  var terminal: String { self == .mac ? String(localized: "终端") : "PowerShell" }
  var launch: String {
    switch self {
    case .mac: return "~/.local/bin/modex"
    case .windows: return #"& "$HOME\.codex-mobile\bin\modex.exe""#
    }
  }
  var install: String {
    let clone = "git clone https://github.com/GHSaiMo/codex-mobile.git"
    switch self {
    case .mac: return clone + " && cd codex-mobile && ./host/install-macos.sh && " + launch
    case .windows:
      return clone + #"; if ($LASTEXITCODE -eq 0) { & ".\codex-mobile\host\install-windows.ps1" }"#
    }
  }
}

private struct SetupButtonStyle: ButtonStyle {
  func makeBody(configuration: Configuration) -> some View {
    configuration.label.scaleEffect(configuration.isPressed ? 0.98 : 1)
      .opacity(configuration.isPressed ? 0.88 : 1)
      .animation(.easeOut(duration: 0.13), value: configuration.isPressed)
  }
}

struct OnboardingGuide: View {
  let pairing: Bool
  let message: String?
  let accept: (String) -> Void
  @Environment(\.colorScheme) private var scheme
  @State private var manual = false
  @State private var scanWhenReady = false
  @State private var scanning = false
  @State private var showLinkAfterScan = false
  @State private var showLink = false
  @State private var platform = SetupPlatform.mac
  @State private var link = ""
  @State private var pasteFailed = false
  @State private var copied: String?
  private var prompt: String {
    String(
      localized:
        "请阅读 https://modex.page/install.md 并在这台电脑上安装 Modex 网关，设为登录后自动运行，验证已连接 Codex 共享桌面，然后在本机打开配对二维码。"
    )
  }
  private let guide = URL(
    string: "https://github.com/GHSaiMo/codex-mobile/blob/main/README_ZH.md#快速开始")!
  private var dark: Bool { scheme == .dark }
  private var brand: Color {
    dark ? Color(red: 0.31, green: 0.34, blue: 0.86) : Color(red: 0.29, green: 0.31, blue: 0.85)
  }
  private var accent: Color { dark ? Color(red: 0.54, green: 0.58, blue: 0.98) : brand }
  private var surface: Color { Color(uiColor: .secondarySystemBackground).opacity(dark ? 1 : 0.88) }

  var body: some View {
    GeometryReader { frame in
      ScrollView(showsIndicators: false) {
        VStack(spacing: 0) {
          Spacer(minLength: 10)
          header
          Spacer(minLength: 20)
          installCard
          Spacer(minLength: 20)
          pairActions
        }
        .padding(.horizontal, 20).frame(maxWidth: 460)
        .frame(maxWidth: .infinity, minHeight: frame.size.height)
      }
      .background {
        RadialGradient(
          colors: [
            .indigo.opacity(dark ? 0.16 : 0.065), .cyan.opacity(dark ? 0.055 : 0.02), .clear,
          ],
          center: UnitPoint(x: 0.5, y: 0.10), startRadius: 8,
          endRadius: min(frame.size.width, 460) * 0.85
        )
        .background(Color(uiColor: .systemBackground)).ignoresSafeArea()
      }
    }
    .toolbar(.hidden, for: .navigationBar)
    .task(id: copied) {
      guard copied != nil else { return }
      try? await Task.sleep(for: .seconds(2))
      if !Task.isCancelled { copied = nil }
    }
    .sheet(isPresented: $manual, onDismiss: finishManual) { manualSheet }
    .sheet(isPresented: $showLink, onDismiss: clearLink) { linkSheet }
    .fullScreenCover(isPresented: $scanning, onDismiss: finishScan) {
      PairingScanner(
        enterLink: {
          showLinkAfterScan = true
          scanning = false
        },
        onCode: { text in
          scanning = false
          accept(text)
        })
    }
  }

  private var logoBadge: some View {
    ZStack {
      RoundedRectangle(cornerRadius: 19, style: .continuous)
        .fill(dark ? Color(white: 0.11) : Color.white)
        .frame(width: 68, height: 68)
        .overlay(
          RoundedRectangle(cornerRadius: 19, style: .continuous)
            .strokeBorder(
              LinearGradient(
                colors: dark
                  ? [Color.white.opacity(0.20), Color.white.opacity(0.05)]
                  : [Color.black.opacity(0.04), Color.black.opacity(0.09)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
              ),
              lineWidth: 1
            )
        )
        .shadow(
          color: dark ? Color.indigo.opacity(0.24) : .black.opacity(0.09),
          radius: 14,
          y: 6
        )
      Image("AppLogo")
        .resizable()
        .scaledToFit()
        .frame(width: 56, height: 56)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
    .accessibilityHidden(true)
  }

  private var header: some View {
    VStack(spacing: 11) {
      logoBadge
      VStack(spacing: 5) {
        Text("Modex").font(.system(size: 27, weight: .bold)).tracking(-0.4)
        Text("Codex 电脑端开源移动伴侣")
          .font(.system(size: 14, weight: .medium)).foregroundStyle(.secondary)
      }
      HStack(spacing: 7) {
        Image(systemName: "desktopcomputer").foregroundStyle(accent)
        Text("电脑端网关")
        Image(systemName: "lock.fill").font(.system(size: 9)).foregroundStyle(.teal)
        Image(systemName: "iphone").foregroundStyle(accent)
        Text("手机远程操控")
      }
      .font(.system(size: 11.5, weight: .medium))
      .padding(.horizontal, 12).padding(.vertical, 5.5).background(surface, in: Capsule())
      .overlay(Capsule().stroke(.primary.opacity(0.08), lineWidth: 0.8))
    }
  }

  private var installCard: some View {
    VStack(spacing: 11) {
      HStack(spacing: 6) {
        Image(systemName: "sparkles").font(.system(size: 12.5, weight: .semibold)).foregroundStyle(
          accent)
        Text("发给电脑 AI 一键安装网关").font(.system(size: 14, weight: .semibold))
          .lineLimit(1).minimumScaleFactor(0.82)
        Text("推荐").font(.system(size: 10, weight: .semibold)).foregroundStyle(accent)
          .fixedSize().padding(.horizontal, 6).padding(.vertical, 2)
          .background(brand.opacity(dark ? 0.22 : 0.10), in: Capsule())
        Spacer(minLength: 4)
        Button {
          UIImpactFeedbackGenerator(style: .light).impactOccurred()
          manual = true
        } label: {
          HStack(spacing: 2.5) {
            Text("手动命令").font(.system(size: 12, weight: .medium)).fixedSize()
            Image(systemName: "chevron.right").font(.system(size: 9.5, weight: .semibold))
          }.foregroundStyle(.secondary).padding(.vertical, 3).contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityIdentifier("setup.manual")
      }
      commandCard(prompt, isPrompt: true)
      Text("支持 macOS 和 Windows 11 x64（预览） · 无需安装 Go")
        .multilineTextAlignment(.center).font(.system(size: 11.5)).foregroundStyle(.secondary)
    }
    .padding(14).background(surface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(.primary.opacity(0.06)))
  }

  private var pairActions: some View {
    VStack(spacing: 11) {
      if let message {
        Label(message, systemImage: "exclamationmark.circle").font(.footnote).foregroundStyle(
          .orange
        )
        .fixedSize(horizontal: false, vertical: true)
      }
      HStack(spacing: 5) {
        Image(systemName: "checkmark.shield.fill").foregroundStyle(.teal)
        Text("同一局域网扫码直连 · 在电脑上授权对话").foregroundStyle(.secondary)
      }.font(.system(size: 12)).multilineTextAlignment(.center)
      scanButton("扫描电脑端配对二维码", action: scan).accessibilityLabel("扫码配对")
      HStack(spacing: 6) {
        Button {
          showLink = true
        } label: {
          Label("粘贴配对链接或手动输入", systemImage: "link")
            .padding(.vertical, 9).contentShape(Rectangle())
        }.buttonStyle(.plain).disabled(pairing).accessibilityIdentifier("setup.link")
        Text("·")
        Link(destination: guide) {
          HStack(spacing: 3) {
            Text("GitHub 指南")
            Image(systemName: "arrow.up.right")
          }.padding(.vertical, 9)
        }
      }.font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary)
        .lineLimit(1).minimumScaleFactor(0.8)
    }.padding(.bottom, 14)
  }

  private func scanButton(_ title: LocalizedStringKey, action: @escaping () -> Void) -> some View {
    Button(action: action) {
      HStack(spacing: 8) {
        if pairing { ProgressView().tint(.white) } else { Image(systemName: "qrcode.viewfinder") }
        Text(pairing ? "正在配对…" : title)
      }.font(.system(size: 16, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.85)
        .frame(maxWidth: .infinity).frame(height: 52).foregroundStyle(.white)
        .background(brand, in: RoundedRectangle(cornerRadius: 15, style: .continuous))
        .overlay(
          RoundedRectangle(cornerRadius: 15, style: .continuous)
            .strokeBorder(
              LinearGradient(
                colors: [Color.white.opacity(0.22), Color.white.opacity(0.02)],
                startPoint: .top,
                endPoint: .bottom
              ),
              lineWidth: 0.75
            )
        )
        .shadow(color: brand.opacity(dark ? 0.26 : 0.18), radius: 10, y: 4)
    }.buttonStyle(SetupButtonStyle()).disabled(pairing)
  }

  private func copy(_ text: String) {
    UIPasteboard.general.string = text
    UINotificationFeedbackGenerator().notificationOccurred(.success)
    copied = text
  }

  private func commandCard(_ text: String, isPrompt: Bool = false) -> some View {
    let done = copied == text
    return VStack(spacing: 10) {
      Button {
        copy(text)
      } label: {
        Text(verbatim: text).font(.system(size: 12.5, design: isPrompt ? .default : .monospaced))
          .lineSpacing(3.5).multilineTextAlignment(.leading).fixedSize(
            horizontal: false, vertical: true
          )
          .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 12).padding(
            .vertical, 10
          )
          .background(
            Color(uiColor: dark ? .tertiarySystemBackground : .white),
            in: RoundedRectangle(cornerRadius: 11)
          )
          .overlay(
            RoundedRectangle(cornerRadius: 11).stroke(
              done ? Color.green.opacity(0.45) : brand.opacity(dark ? 0.24 : 0.14), lineWidth: 0.9))
      }.buttonStyle(.plain)
      HStack(spacing: 9) {
        Button {
          copy(text)
        } label: {
          Label(
            done ? "已复制" : isPrompt ? "一键复制" : "复制命令",
            systemImage: done ? "checkmark" : "doc.on.doc"
          )
          .foregroundStyle(done ? Color.green : accent)
          .frame(maxWidth: .infinity, minHeight: 37)
          .background(
            (done ? .green : brand).opacity(dark ? 0.18 : 0.10),
            in: RoundedRectangle(cornerRadius: 10))
        }.buttonStyle(.plain).accessibilityIdentifier("setup.copy")
        ShareLink(item: text) {
          Label("发送到电脑", systemImage: "square.and.arrow.up").foregroundStyle(.primary)
            .frame(maxWidth: .infinity, minHeight: 37)
            .background(Color(uiColor: .tertiarySystemFill), in: RoundedRectangle(cornerRadius: 10))
        }.buttonStyle(.plain).accessibilityIdentifier("setup.share")
      }.font(.system(size: 13, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.85)
    }
  }

  private var platforms: some View {
    Picker("电脑系统", selection: $platform) {
      ForEach(SetupPlatform.allCases, id: \.self) { system in Text(system.rawValue).tag(system) }
    }.pickerStyle(.segmented)
  }

  private func finishManual() {
    if scanWhenReady {
      scanWhenReady = false
      if !pairing { scan() }
    }
  }

  private func scan() { scanning = true }
  private func finishScan() {
    if showLinkAfterScan {
      showLinkAfterScan = false
      if !pairing { showLink = true }
    }
  }

  private var manualSheet: some View {
    NavigationStack {
      ScrollView {
        VStack(alignment: .leading, spacing: 12) {
          platforms
          Text("在\(platform.terminal)中从源码安装，需要 Git 和 Go 1.26.9 或更高版本。")
            .font(.footnote).foregroundStyle(.secondary)
          commandCard(platform.install)
          HStack {
            Text("已安装？运行以下命令打开配对页。")
            Spacer(minLength: 0)
            Link("GitHub ↗", destination: guide)
          }.font(.caption).foregroundStyle(.secondary)
          inlineCommand(platform.launch)
        }.padding(.horizontal, 20).padding(.vertical, 12)
      }
      .safeAreaInset(edge: .bottom) {
        scanButton("电脑已出码？立即扫码配对") {
          scanWhenReady = true
          manual = false
        }.padding(.horizontal, 20).padding(.vertical, 8)
      }
      .navigationTitle("手动终端安装").navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .topBarTrailing) {
          Button("完成") { manual = false }
            .fontWeight(.semibold)
            .accessibilityIdentifier("setup.manual.done")
        }
      }
    }.presentationDetents([.fraction(0.56), .large]).presentationDragIndicator(.visible)
      .presentationBackground(Color(uiColor: .systemBackground))
  }

  private func inlineCommand(_ command: String) -> some View {
    Button {
      copy(command)
    } label: {
      HStack(spacing: 8) {
        Text(verbatim: command).font(.system(size: 12, design: .monospaced))
          .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
        Spacer(minLength: 0)
        Image(systemName: copied == command ? "checkmark" : "doc.on.doc")
          .font(.system(size: 13, weight: .medium))
      }.padding(10).foregroundStyle(accent)
        .background(brand.opacity(0.1), in: RoundedRectangle(cornerRadius: 9))
    }.buttonStyle(.plain).accessibilityIdentifier("setup.terminal")
  }

  private func clearLink() {
    link = ""
    pasteFailed = false
  }
  private var pasteRow: some View {
    HStack(spacing: 12) {
      Image(systemName: "doc.on.clipboard.fill").foregroundStyle(accent)
      VStack(alignment: .leading, spacing: 2) {
        Text("粘贴配对链接").font(.system(size: 13.5, weight: .semibold))
        Text("导入后请确认电脑地址").font(.system(size: 11.5)).foregroundStyle(.secondary)
      }
      Spacer(minLength: 4)
      PasteButton(payloadType: String.self) { strings in
        guard showLink, !pairing else { return }
        guard let invitation = Host.pastedLink(strings) else {
          link = ""
          pasteFailed = true
          return
        }
        pasteFailed = false
        link = invitation
      }.buttonBorderShape(.capsule).controlSize(.small).tint(.indigo)
        .accessibilityIdentifier("setup.paste")
    }
    .padding(.horizontal, 14).padding(.vertical, 12)
    .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14))
    .overlay(RoundedRectangle(cornerRadius: 14).stroke(.indigo.opacity(0.35)))
  }
  private var linkSheet: some View {
    let target = try? Host.parse(link).0
    return NavigationStack {
      ScrollView {
        VStack(alignment: .leading, spacing: 16) {
          pasteRow
          platforms
          Text("在电脑的\(platform.terminal)中运行下方命令，复制完整的一次性链接。请勿转发。")
            .font(.subheadline).foregroundStyle(.secondary)
          inlineCommand(platform.launch + " link")
          SecureField("codexmobile://pair?…", text: $link).textInputAutocapitalization(.never)
            .autocorrectionDisabled().textFieldStyle(.roundedBorder).privacySensitive()
            .accessibilityIdentifier("setup.invitation")
            .onChange(of: link) { _, text in
              if !text.isEmpty { pasteFailed = false }
            }
          if let target {
            Label(
              target.addresses.isEmpty
                ? String(localized: "E2EE 中继 \(target.relayHost ?? "")")
                : String(
                  localized: "电脑地址 \(target.addresses.joined(separator: "、")) · 端口 \(String(target.port))"
                ),
              systemImage: "desktopcomputer"
            )
            .font(.footnote).foregroundStyle(.secondary).privacySensitive()
          } else if !link.isEmpty || pasteFailed {
            Text("请只粘贴一条完整的 Modex 配对链接。").foregroundStyle(.orange).font(.footnote)
          }
          Button {
            let input = link
            showLink = false
            link = ""
            accept(input)
          } label: {
            Text("配对这台电脑").frame(maxWidth: .infinity)
          }.buttonStyle(.borderedProminent).controlSize(.large)
            .disabled(target == nil || pairing)
        }.padding(22).padding(.top, 4)
      }
      .navigationTitle("输入配对链接")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .topBarTrailing) {
          Button("完成") { showLink = false }
            .fontWeight(.semibold)
            .accessibilityIdentifier("setup.link.done")
        }
      }
    }
    .presentationDetents([.fraction(0.72), .large]).presentationDragIndicator(.visible)
    .presentationBackground(Color(uiColor: .systemBackground))
  }
}
