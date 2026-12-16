import SwiftUI
import UIKit
import PhotosUI
import Photos
import UniformTypeIdentifiers

/// PHPicker is available since iOS14. Keep provider bytes rather than decoding
/// and recompressing image data, preserving HEIC/GIF/alpha and video files.
struct MinisPhotoItem: Identifiable, Equatable, @unchecked Sendable {
    let id = UUID()
    let provider: NSItemProvider
    let itemIdentifier: String?
    var supportedContentTypes: [UTType] { provider.registeredTypeIdentifiers.compactMap { UTType($0) } }
    static func == (lhs: Self, rhs: Self) -> Bool { lhs.id == rhs.id }
    func loadData() async throws -> Data {
        let identifier = provider.registeredTypeIdentifiers.first { UTType($0)?.conforms(to: .image) == true } ?? UTType.data.identifier
        return try await withCheckedThrowingContinuation { continuation in
            provider.loadDataRepresentation(forTypeIdentifier: identifier) { data, error in
                if let data { continuation.resume(returning: data) }
                else { continuation.resume(throwing: error ?? CocoaError(.fileReadUnknown)) }
            }
        }
    }
    func loadVideoURL() async throws -> URL {
        let identifier = provider.registeredTypeIdentifiers.first { UTType($0)?.conforms(to: .movie) == true } ?? UTType.movie.identifier
        return try await withCheckedThrowingContinuation { continuation in
            provider.loadFileRepresentation(forTypeIdentifier: identifier) { url, error in
                guard let url else { continuation.resume(throwing: error ?? CocoaError(.fileReadUnknown)); return }
                do {
                    let copy = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + "_" + url.lastPathComponent)
                    try FileManager.default.copyItem(at: url, to: copy)
                    continuation.resume(returning: copy)
                } catch { continuation.resume(throwing: error) }
            }
        }
    }
}

struct MinisPhotoPickerFilter {
    let native: PHPickerFilter
    static let images = Self(native: .images)
    static let videos = Self(native: .videos)
    static func any(of filters: [Self]) -> Self { Self(native: .any(of: filters.map(\.native))) }
}

private struct MinisPhotoPickerSheet: UIViewControllerRepresentable {
    let limit: Int
    let filter: MinisPhotoPickerFilter
    let complete: ([MinisPhotoItem]) -> Void
    func makeCoordinator() -> Coordinator { Coordinator(complete: complete) }
    func makeUIViewController(context: Context) -> PHPickerViewController {
        var config = PHPickerConfiguration(photoLibrary: .shared())
        config.filter = filter.native
        config.selectionLimit = limit
        config.preferredAssetRepresentationMode = .current
        config.selection = .ordered
        let picker = PHPickerViewController(configuration: config)
        picker.delegate = context.coordinator
        return picker
    }
    func updateUIViewController(_ controller: PHPickerViewController, context: Context) { context.coordinator.complete = complete }
    final class Coordinator: NSObject, PHPickerViewControllerDelegate {
        var complete: ([MinisPhotoItem]) -> Void
        init(complete: @escaping ([MinisPhotoItem]) -> Void) { self.complete = complete }
        func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
            complete(results.map { MinisPhotoItem(provider: $0.itemProvider, itemIdentifier: $0.assetIdentifier) })
        }
    }
}

extension View {
    func minisPhotosPicker(isPresented: Binding<Bool>, selection: Binding<[MinisPhotoItem]>, maxSelectionCount: Int = 1,
                           matching: MinisPhotoPickerFilter, photoLibrary: PHPhotoLibrary = .shared()) -> some View {
        sheet(isPresented: isPresented) {
            MinisPhotoPickerSheet(limit: maxSelectionCount, filter: matching) { items in
                isPresented.wrappedValue = false
                if !items.isEmpty { selection.wrappedValue = items }
            }
        }
    }
    func minisPhotosPicker(isPresented: Binding<Bool>, selection: Binding<MinisPhotoItem?>,
                           matching: MinisPhotoPickerFilter, photoLibrary: PHPhotoLibrary = .shared()) -> some View {
        sheet(isPresented: isPresented) {
            MinisPhotoPickerSheet(limit: 1, filter: matching) { items in
                isPresented.wrappedValue = false
                if let item = items.first { selection.wrappedValue = item }
            }
        }
    }
}

struct MinisPhotosPicker: View {
    let title: String
    @Binding var selection: MinisPhotoItem?
    let matching: MinisPhotoPickerFilter
    @State private var showing = false
    init(_ title: String, selection: Binding<MinisPhotoItem?>, matching: MinisPhotoPickerFilter) {
        self.title = title; _selection = selection; self.matching = matching
    }
    var body: some View {
        Button(title) { showing = true }
            .minisPhotosPicker(isPresented: $showing, selection: $selection, matching: matching)
    }
}
