import SwiftUI
import UIKit
import AVFoundation

/// 拍照插入入口：真机直接拉起全屏 iPadOS 原生系统相机（`UIImagePickerController`），
/// `#if DEBUG` 下保留 `-fakeCamera` 供自动化测试使用。
struct PhotoCamera: View {
    let take: (Data) -> Void
    let done: () -> Void

    static var isAvailable: Bool {
        #if DEBUG
        if LaunchOptions.arguments.contains("-fakeCamera") { return true }
        #endif
        return hasCamera
    }

    nonisolated private static let hasCamera = AVCaptureDevice.default(for: .video) != nil

    /// 提前在后台探测摄像头可用性，避免首次进入编辑器卡顿主线程。
    nonisolated static func lookForCamera() { _ = hasCamera }

    var body: some View {
        #if DEBUG
        if LaunchOptions.arguments.contains("-fakeCamera") {
            FakeCameraTestView(take: take, done: done)
        } else {
            systemCameraBody
        }
        #else
        systemCameraBody
        #endif
    }

    @ViewBuilder
    private var systemCameraBody: some View {
        if UIImagePickerController.isSourceTypeAvailable(.camera) {
            NativeSystemCameraPicker(take: take, done: done)
                .ignoresSafeArea()
                .background(Color.black.ignoresSafeArea())
        } else {
            VStack(spacing: 14) {
                Text("当前设备暂不支持相机")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(.white)
                Text("请在配备摄像头的 iPad 上使用拍照插入功能。")
                    .font(.system(size: 13.5))
                    .foregroundStyle(.white.opacity(0.72))
                    .multilineTextAlignment(.center)
                Button("关闭", action: done)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 22)
                    .frame(height: 38)
                    .background(Capsule().fill(Color(red: 0.22, green: 0.52, blue: 0.98)))
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("camera.done")
            }
            .padding(28)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.black.ignoresSafeArea())
        }
    }
}

// MARK: - iPadOS 原生系统相机包装

private struct NativeSystemCameraPicker: UIViewControllerRepresentable {
    let take: (Data) -> Void
    let done: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(take: take, done: done)
    }

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = .camera
        picker.cameraCaptureMode = .photo
        picker.allowsEditing = false
        picker.modalPresentationStyle = .fullScreen
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ uiViewController: UIImagePickerController, context: Context) {}

    final class Coordinator: NSObject, UINavigationControllerDelegate, UIImagePickerControllerDelegate {
        let take: (Data) -> Void
        let done: () -> Void

        init(take: @escaping (Data) -> Void, done: @escaping () -> Void) {
            self.take = take
            self.done = done
        }

        func imagePickerController(
            _ picker: UIImagePickerController,
            didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]
        ) {
            if let image = info[.originalImage] as? UIImage {
                let normalized = Self.normalizedUprightImage(image)
                if let jpegData = normalized.jpegData(compressionQuality: 0.92) {
                    take(jpegData)
                }
            }
            done()
        }

        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
            done()
        }

        private static func normalizedUprightImage(_ image: UIImage) -> UIImage {
            guard image.imageOrientation != .up else { return image }
            let format = UIGraphicsImageRendererFormat()
            format.scale = image.scale
            format.opaque = true
            return UIGraphicsImageRenderer(size: image.size, format: format).image { _ in
                image.draw(in: CGRect(origin: .zero, size: image.size))
            }
        }
    }
}

// MARK: - 仅限 DEBUG 自动化测试使用的模拟相机（-fakeCamera）

#if DEBUG
private struct FakeCameraTestView: View {
    let take: (Data) -> Void
    let done: () -> Void
    @State private var taken = 0

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            VStack(spacing: 18) {
                Image(uiImage: FakeCamera.frame(taken + 1))
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                HStack(spacing: 28) {
                    Button("完成", action: done)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 20)
                        .frame(height: 40)
                        .background(Capsule().fill(Color.white.opacity(0.18)))
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("camera.done")

                    Button {
                        taken += 1
                        take(FakeCamera.photo(taken))
                    } label: {
                        Circle()
                            .fill(Color.white)
                            .frame(width: 60, height: 60)
                            .overlay(Circle().stroke(Color.white.opacity(0.5), lineWidth: 4).frame(width: 72, height: 72))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("拍摄")
                    .accessibilityIdentifier("camera.shutter")
                }
                .padding(.bottom, 28)
            }
        }
    }
}

/// `-fakeCamera` 自动化测试模拟照片源。
enum FakeCamera {
    static func frame(_ number: Int) -> UIImage {
        UIImage(data: photo(number)) ?? UIImage()
    }

    static func photo(_ number: Int) -> Data {
        let size = CGSize(width: 1600, height: 1200)
        let format = UIGraphicsImageRendererFormat(scale: 1)
        return UIGraphicsImageRenderer(size: size, format: format).jpegData(withCompressionQuality: 0.8) { context in
            UIColor(red: 0.36, green: 0.3, blue: 0.26, alpha: 1).setFill()
            context.fill(CGRect(origin: .zero, size: size))
            UIColor(white: 0.97, alpha: 1).setFill()
            context.fill(CGRect(x: 160, y: 130, width: 1280, height: 940))
            ("Slide \(number)" as NSString).draw(at: CGPoint(x: 240, y: 220),
                                                 withAttributes: [.font: UIFont.systemFont(ofSize: 96, weight: .bold), .foregroundColor: UIColor.black])
            for line in 0..<4 {
                UIColor(white: 0.55, alpha: 1).setFill()
                context.fill(CGRect(x: 240, y: 420 + CGFloat(line) * 130, width: 1120 - CGFloat(line % 2) * 260, height: 34))
            }
        }
    }
}
#endif
