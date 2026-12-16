// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI
import UIKit
import PhotosUI
import Photos
import ImageIO
import CoreImage.CIFilterBuiltins
import ApelinProtocol

@MainActor struct DevelopmentDistributionRepositoryCardView: View {
    let repository: DistributionRepository
    @State private var title = ""
    @State private var icon: Data?
    @State private var photo: MinisPhotoItem?
    @State private var status: String?
    private var key: String { "development.repositoryCard." + repository.fullName }
    private var link: URL? {
        var value = URLComponents()
        value.scheme = "irisin"; value.host = "repository"; value.path = "/add"
        value.queryItems = [URLQueryItem(name: "url", value: repository.sourceURL)]
        return value.url
    }
    private var qr: UIImage? {
        guard let link else { return nil }
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(link.absoluteString.utf8); filter.correctionLevel = "M"
        guard let output = filter.outputImage, let image = CIContext().createCGImage(output, from: output.extent) else { return nil }
        return UIImage(cgImage: image)
    }
    private var card: some View {
        VStack(spacing: 18) {
            if let icon, let image = UIImage(data: icon) { Image(uiImage: image).resizable().scaledToFill().frame(width: 72, height: 72).clipShape(RoundedRectangle(cornerRadius: 16)) }
            else { Image(systemName: "shippingbox.fill").font(.system(size: 56)).foregroundColor(.blue) }
            Text(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? repository.fullName.split(separator: "/").last.map(String.init) ?? repository.fullName : title).font(.title.bold())
            if let qr { Image(uiImage: qr).interpolation(.none).resizable().scaledToFit().frame(width: 210, height: 210).padding(16).background(Color.white) }
            Text(repository.sourceURL).font(.callout).multilineTextAlignment(.center).foregroundColor(.black)
            Text(repository.fullName).font(.caption).foregroundColor(.gray)
        }.padding(28).frame(width: 340).background(Color.white).foregroundColor(.black)
    }
    var body: some View {
        ScrollView {
            VStack(spacing: 18) {
                card.clipShape(RoundedRectangle(cornerRadius: 22)).shadow(radius: 2)
                TextField("卡片标题（空为仓库名）", text: $title).textFieldStyle(.roundedBorder).padding(.horizontal)
                    .onChange(of: title) { _ in saveStyle() }
                MinisPhotosPicker("选择图标…", selection: $photo, matching: .images)
                if icon != nil { Button("移除图标", role: .destructive) { icon = nil; saveStyle() } }
                Button("保存卡片到照片") { saveImage() }
                Button("在 Irisin 打开此软件源") {
                    guard let link else { return }
                    UIApplication.shared.open(link) { opened in if !opened { status = "无法打开 Irisin；请先安装或更新。" } }
                }
                if let status { Text(status).font(.caption).foregroundColor(.secondary).padding() }
            }.padding(.vertical)
        }
        .navigationTitle("软件源卡片")
        .onAppear { title = UserDefaults.standard.string(forKey: key + ".title") ?? ""; icon = UserDefaults.standard.data(forKey: key + ".icon") }
        .onChange(of: photo) { item in
            Task {
                guard let item, let data = try? await item.loadData(), data.count <= 32 * 1024 * 1024,
                      let source = CGImageSourceCreateWithData(data as CFData, nil),
                      let thumb = CGImageSourceCreateThumbnailAtIndex(source, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true,
                        kCGImageSourceThumbnailMaxPixelSize: 256, kCGImageSourceCreateThumbnailWithTransform: true] as CFDictionary) else {
                    status = "图标无法读取或文件过大。"; return
                }
                icon = UIImage(cgImage: thumb).pngData(); saveStyle()
            }
        }
    }
    private func saveStyle() {
        UserDefaults.standard.set(title, forKey: key + ".title")
        UserDefaults.standard.set(icon, forKey: key + ".icon")
    }
    @MainActor private func saveImage() {
        let image: UIImage?
        if #available(iOS 16.0, *) {
            let renderer = ImageRenderer(content: card)
            renderer.scale = 3
            image = renderer.uiImage
        } else {
            // Fixed-width card; keep the same contents and 3x image on iOS 15.
            let host = UIHostingController(rootView: card)
            host.view.bounds = CGRect(x: 0, y: 0, width: 340, height: 1)
            let size = host.view.systemLayoutSizeFitting(
                CGSize(width: 340, height: UIView.layoutFittingCompressedSize.height),
                withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel)
            host.view.bounds = CGRect(origin: .zero, size: size)
            host.view.backgroundColor = .white
            host.view.setNeedsLayout()
            host.view.layoutIfNeeded()
            let format = UIGraphicsImageRendererFormat()
            format.scale = 3
            format.opaque = true
            image = UIGraphicsImageRenderer(size: size, format: format).image { context in
                host.view.layer.render(in: context.cgContext)
            }
        }
        guard let image, let data = image.pngData() else { status = "无法生成卡片。"; return }
        PHPhotoLibrary.requestAuthorization(for: .addOnly) { authorization in
            guard authorization == .authorized || authorization == .limited else {
                DispatchQueue.main.async { status = "请在系统设置允许 Minis 添加照片。" }; return
            }
            PHPhotoLibrary.shared().performChanges({
                PHAssetCreationRequest.forAsset().addResource(with: .photo, data: data, options: nil)
            }) { saved, _ in DispatchQueue.main.async { status = saved ? "卡片已保存。" : "照片未保存。" } }
        }
    }
}
