// Adapted from Multigravity's OnboardingGuideView. See ../Multigravity-LICENSE.txt.
import SwiftUI

struct OnboardingGuide: View {
  let pairing: Bool
  let message: String?
  let scan: () -> Void
  let accept: (String) -> Void
  @State private var manual = false
  @State private var showLink = false
  @State private var link = ""
  @State private var copied: String?
  private let prompt =
    "请阅读 https://modex.page/install.md 并在这台电脑上安装 Modex 网关，设为登录后自动运行，验证已连接 Codex 共享桌面，然后在本机打开配对二维码。"
  private let command =
    "git clone https://github.com/GHSaiMo/codex-mobile.git && cd codex-mobile && ./host/install-macos.sh && export PATH=\"$HOME/.local/bin:$PATH\" && modex"

  var body: some View {
    ScrollView(showsIndicators: false) {
      VStack(spacing: 18) {
        VStack(spacing: 10) {
          Image("AppLogo").resizable().scaledToFit().frame(width: 68, height: 68)
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(
              RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(
                .primary.opacity(0.08), lineWidth: 1)
            )
            .shadow(color: .black.opacity(0.15), radius: 10, y: 5).accessibilityHidden(true)
          Text("欢迎使用 Modex").font(.system(size: 23, weight: .bold))
          Text("Codex 的原生移动伴侣\n在 iPhone 上继续电脑上的对话，查看并分享结果")
            .font(.system(size: 13.5)).foregroundStyle(.secondary).multilineTextAlignment(.center)
            .lineSpacing(4)
        }.padding(.top, 4)
        step(1, "在电脑上启动网关", .blue) {
          hint("先在电脑上登录 Codex，再把下面的指令发给本机 AI 助手。支持 macOS 和 Windows 11 x64（预览版），无需安装 Go。")
          VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 5) {
              Image(systemName: "sparkles").foregroundStyle(.indigo)
              Text("发给电脑上的 AI 助手")
              Text("推荐").font(.system(size: 10, weight: .semibold)).foregroundStyle(.indigo)
                .padding(.horizontal, 5).padding(.vertical, 2).background(
                  .indigo.opacity(0.1), in: Capsule())
              Spacer(minLength: 3)
              copyButton(prompt)
            }.font(.system(size: 12, weight: .semibold))
            Button {
              copy(prompt)
            } label: {
              Text(prompt).font(.system(size: 12)).multilineTextAlignment(.leading).lineSpacing(3.5)
                .frame(maxWidth: .infinity, alignment: .leading).fixedSize(
                  horizontal: false, vertical: true
                )
                .padding(10).background(
                  Color(uiColor: .tertiarySystemBackground), in: RoundedRectangle(cornerRadius: 8))
            }.buttonStyle(.plain)
            Button {
              withAnimation(.easeInOut(duration: 0.22)) { manual.toggle() }
            } label: {
              HStack {
                Label("Mac 手动安装命令", systemImage: "terminal")
                Spacer()
                Image(systemName: manual ? "chevron.up" : "chevron.down").font(.caption2)
              }.contentShape(Rectangle())
            }.buttonStyle(.plain).font(.system(size: 12.5, weight: .medium))
              .accessibilityIdentifier("setup.manual")
            if manual {
              HStack {
                Text("源码安装 · 需要 Git 和 Go 1.26.9+").font(.caption.weight(.medium))
                Spacer()
                copyButton(command)
              }
              ScrollView(.horizontal, showsIndicators: false) {
                Text(command).font(.system(size: 11.5, design: .monospaced)).textSelection(.enabled)
                  .padding(9)
              }.background(
                Color(uiColor: .tertiarySystemBackground), in: RoundedRectangle(cornerRadius: 8))
              hint("已有源码时，在仓库根目录执行 ./host/install-macos.sh。若提示找不到命令，请运行 ~/.local/bin/modex。")
            }
            HStack(spacing: 6) {
              Text("Mac 已安装？在终端运行").foregroundStyle(.secondary)
              Button {
                copy("modex")
              } label: {
                HStack(spacing: 5) {
                  Text("modex").font(.system(size: 12.5, weight: .semibold, design: .monospaced))
                  Image(systemName: copied == "modex" ? "checkmark" : "doc.on.doc").font(
                    .system(size: 10))
                }.padding(.horizontal, 8).padding(.vertical, 4)
                  .background(
                    Color(uiColor: .tertiarySystemBackground), in: RoundedRectangle(cornerRadius: 6)
                  )
              }.tint(.indigo).accessibilityLabel("复制 modex 命令")
            }.font(.system(size: 12))
          }.padding(12).background(
            Color(uiColor: .tertiarySystemFill).opacity(0.5), in: RoundedRectangle(cornerRadius: 12)
          )
        }
        step(2, "扫码配对", .indigo) {
          hint("让手机和电脑连入同一局域网，扫描网关生成的二维码。在电脑上选择对话并保存权限，再回到手机下拉刷新。")
          if let message {
            Label(message, systemImage: "exclamationmark.circle").font(.footnote).foregroundStyle(
              .orange)
          }
          Button(action: scan) {
            Group {
              if pairing {
                ProgressView().tint(.white)
              } else {
                Label("扫描电脑端配对二维码", systemImage: "qrcode.viewfinder")
              }
            }.font(.system(size: 15.5, weight: .semibold)).frame(maxWidth: .infinity, minHeight: 20)
              .padding(.vertical, 14).foregroundStyle(.white)
              .background(
                LinearGradient(
                  colors: [.indigo, .blue], startPoint: .leading, endPoint: .trailing),
                in: RoundedRectangle(cornerRadius: 12)
              )
              .shadow(color: .indigo.opacity(0.25), radius: 6, y: 3)
          }.buttonStyle(.plain).accessibilityLabel("扫码配对").disabled(pairing)
          Button {
            showLink = true
          } label: {
            Label("粘贴配对链接或手动输入", systemImage: "link").font(.system(size: 13.5, weight: .medium))
              .frame(maxWidth: .infinity).padding(.vertical, 10)
              .background(
                Color(uiColor: .tertiarySystemFill).opacity(0.7),
                in: RoundedRectangle(cornerRadius: 10))
          }.buttonStyle(.plain).disabled(pairing).accessibilityIdentifier("setup.link")
        }
        Link(
          destination: URL(
            string: "https://github.com/GHSaiMo/codex-mobile/blob/main/README_ZH.md#快速开始")!
        ) {
          HStack {
            Label("查看 GitHub 部署指南", systemImage: "arrow.down.circle.fill")
            Spacer()
            Image(systemName: "arrow.up.right")
          }.font(.system(size: 13.5, weight: .medium)).padding(.horizontal, 14).padding(
            .vertical, 10
          )
          .background(.blue.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
        }.tint(.blue)
      }.padding(.horizontal, 18).padding(.top, 16).padding(.bottom, 24)
    }.toolbar(.hidden, for: .navigationBar)
      .task(id: copied) {
        guard copied != nil else { return }
        try? await Task.sleep(for: .seconds(2))
        if !Task.isCancelled { copied = nil }
      }
      .sheet(isPresented: $showLink, onDismiss: { link = "" }) {
        VStack(alignment: .leading, spacing: 18) {
          Text("输入配对链接").font(.headline)
          Text("在 Mac 终端运行 modex link，复制完整链接。链接一次有效，请勿分享给他人。")
            .font(.subheadline).foregroundStyle(.secondary)
          SecureField("codexmobile://pair?…", text: $link)
            .textInputAutocapitalization(.never).autocorrectionDisabled().textFieldStyle(
              .roundedBorder
            )
            .privacySensitive()
          if !link.isEmpty && (try? Host.parse(link)) == nil {
            Text("链接不完整，请重新复制。").foregroundStyle(.orange).font(.footnote)
          }
          Button {
            let input = link
            showLink = false
            link = ""
            accept(input)
          } label: {
            Text("配对这台电脑").frame(maxWidth: .infinity)
          }
          .buttonStyle(.borderedProminent).controlSize(.large).disabled(
            (try? Host.parse(link)) == nil || pairing)
          Spacer()
        }.padding(22).padding(.top, 10).presentationDetents([.medium, .large])
          .presentationDragIndicator(.visible)
      }
  }

  private func hint(_ text: String) -> some View {
    Text(text).font(.system(size: 12.5)).foregroundStyle(.secondary).lineSpacing(3.5)
      .fixedSize(horizontal: false, vertical: true)
  }
  private func step<Content: View>(
    _ number: Int, _ title: String, _ color: Color, @ViewBuilder content: () -> Content
  ) -> some View {
    VStack(alignment: .leading, spacing: 12) {
      HStack(spacing: 9) {
        Text(String(number)).font(.system(size: 13.5, weight: .bold)).foregroundStyle(color)
          .frame(width: 26, height: 26).background(color.opacity(0.15), in: Circle())
        Text(title).font(.system(size: 16, weight: .semibold))
      }
      content()
    }.padding(16).frame(maxWidth: .infinity, alignment: .leading)
      .background(
        Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 16))
  }
  private func copyButton(_ value: String) -> some View {
    Button {
      copy(value)
    } label: {
      Label(
        copied == value ? "已复制" : "复制", systemImage: copied == value ? "checkmark" : "doc.on.doc"
      )
      .font(.system(size: 11.5, weight: .semibold)).foregroundStyle(.indigo)
      .padding(.horizontal, 8).padding(.vertical, 5).background(
        .indigo.opacity(0.1), in: RoundedRectangle(cornerRadius: 7))
    }.buttonStyle(.plain)
  }
  private func copy(_ value: String) {
    UIPasteboard.general.string = value
    copied = value
    UINotificationFeedbackGenerator().notificationOccurred(.success)
  }
}
