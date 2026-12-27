// Adapted from Multigravity's QRScannerView. See ../Multigravity-LICENSE.txt.
import AVFoundation
import PhotosUI
import SwiftUI

struct PairingScanner: View {
  let enterLink: () -> Void
  let onCode: (String) -> Void
  private enum Camera { case checking, ready, missing, denied, restricted }
  @Environment(\.dismiss) private var dismiss
  @Environment(\.scenePhase) private var scene
  @State private var camera: Camera = .checking
  @State private var picker = false
  @State private var image: PhotosPickerItem?
  @State private var hint: String?
  @State private var finished = false

  private var busy: Bool { picker || image != nil || finished }
  var body: some View {
    NavigationStack {
      ZStack {
        Color.black.ignoresSafeArea()
        if camera == .checking {
          ProgressView()
        } else if camera == .ready {
          QRCameraRepresentable(isPaused: busy || scene != .active) { result in
            guard !busy, scene == .active else { return }
            received(result)
          }.ignoresSafeArea()
          liveOverlay
        } else {
          noCamera
        }
        if image != nil && !finished {
          VStack(spacing: 14) {
            ProgressView()
            Text("正在识别…").font(.subheadline)
          }.padding(22).background(.black.opacity(0.8), in: RoundedRectangle(cornerRadius: 16))
        }
      }
      .navigationTitle("扫码配对").navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button("取消") {
            finished = true
            dismiss()
          }
        }
        if camera == .ready {
          ToolbarItem(placement: .primaryAction) {
            Button(action: choosePhoto) {
              Image(systemName: "photo.on.rectangle")
            }.accessibilityLabel("从相册选择").disabled(busy)
          }
        }
      }
    }
    .preferredColorScheme(.dark).tint(.white)
    .photosPicker(isPresented: $picker, selection: $image, matching: .images)
    .task(id: scene) {
      guard scene == .active else { return }
      guard AVCaptureDevice.default(for: .video) != nil else {
        camera = .missing
        return
      }
      if AVCaptureDevice.authorizationStatus(for: .video) == .notDetermined {
        _ = await AVCaptureDevice.requestAccess(for: .video)
      }
      guard !Task.isCancelled else { return }
      switch AVCaptureDevice.authorizationStatus(for: .video) {
      case .authorized: camera = .ready
      case .restricted: camera = .restricted
      default: camera = .denied
      }
    }
    .task(id: image) {
      guard let selected = image, !finished else { return }
      let result = await decode(selected)
      guard !Task.isCancelled, !finished, selected == image else { return }
      image = nil
      received(result)
    }
  }

  private var liveOverlay: some View {
    GeometryReader { frame in
      let size = min(250, max(100, min(frame.size.width - 64, frame.size.height - 170)))
      VStack(spacing: 20) {
        Spacer(minLength: 0)
        RoundedRectangle(cornerRadius: 16).stroke(.indigo, lineWidth: 5)
          .frame(width: size, height: size)
        Text(hint ?? String(localized: "对准电脑上的 Modex 配对二维码"))
          .font(.system(size: 14, weight: .medium)).shadow(radius: 4)
          .multilineTextAlignment(.center).padding(.horizontal, 18)
        Spacer(minLength: 0)
        manual.padding(.horizontal, 28).padding(.bottom, 24)
      }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }
  }

  private var noCamera: some View {
    GeometryReader { frame in
      ScrollView {
        VStack(spacing: 16) {
          Image(systemName: "video.slash.fill").font(.system(size: 48)).foregroundStyle(.gray)
          Text(
            camera == .denied
              ? "需要相机权限以扫描配对二维码" : camera == .restricted ? "相机已被设备策略限制" : "当前设备没有可用相机"
          )
          .font(.headline)
          Text(hint ?? String(localized: "可从相册选择配对二维码，或粘贴电脑上的配对链接。"))
            .font(.subheadline).foregroundStyle(hint == nil ? Color.secondary : .orange)
          Button(action: choosePhoto) {
            action("从相册选择", icon: "photo.on.rectangle")
          }.disabled(busy)
          manual
          if camera == .denied {
            Button("打开系统设置") {
              UIApplication.shared.open(URL(string: UIApplication.openSettingsURLString)!)
            }.font(.subheadline).disabled(busy)
          }
        }.buttonStyle(.plain).multilineTextAlignment(.center)
          .frame(maxWidth: 410, minHeight: frame.size.height)
          .padding(.horizontal, 28).frame(maxWidth: .infinity)
      }
    }
  }

  private func action(_ title: LocalizedStringKey, icon: String) -> some View {
    Label(title, systemImage: icon).font(.system(size: 14.5, weight: .semibold))
      .frame(maxWidth: .infinity).padding(.vertical, 13)
      .background(.white.opacity(0.16), in: RoundedRectangle(cornerRadius: 12))
      .overlay(RoundedRectangle(cornerRadius: 12).stroke(.white.opacity(0.2)))
  }
  private var manual: some View {
    Button {
      finished = true
      enterLink()
    } label: {
      action("手动输入或粘贴配对链接", icon: "keyboard")
    }.buttonStyle(.plain).disabled(busy).accessibilityIdentifier("scanner.link")
  }

  private func choosePhoto() {
    hint = nil
    picker = true
  }

  private func decode(_ item: PhotosPickerItem) async -> PairingCode {
    guard let data = try? await item.loadTransferable(type: Data.self), !Task.isCancelled else {
      return .unreadable
    }
    let job = Task.detached(priority: .userInitiated) { QRImageDecoder.decode(data) }
    return await withTaskCancellationHandler {
      await job.value
    } onCancel: {
      job.cancel()
    }
  }

  private func received(_ result: PairingCode) {
    guard !finished else { return }
    switch result {
    case .invitation(let text):
      finished = true
      UINotificationFeedbackGenerator().notificationOccurred(.success)
      onCode(text)
    case .unreadable: hint = String(localized: "无法读取图片，请重新选择。")
    case .missing: hint = String(localized: "未识别到二维码，请试试清晰的原图。")
    case .unrelated: hint = String(localized: "请使用 Modex 网关生成的配对二维码。")
    case .multiple: hint = String(localized: "检测到多个配对码，请只保留目标电脑的二维码。")
    }
  }
}
