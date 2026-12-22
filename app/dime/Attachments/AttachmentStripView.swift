//
//  AttachmentStripView.swift
//  dime
//
//  Inline multi-image attachment picker and horizontal thumbnail strip for TransactionView.
//

import CoreData
import PhotosUI
import SwiftUI
import UIKit

struct DraftAttachment: Identifiable, Equatable {
    let id: UUID
    var existingObjectID: NSManagedObjectID?
    var cloudFileId: String?
    var sha256: String?
    var localFilename: String?
    var thumbnailFilename: String?
    var originalName: String?
    var mimeType: String
    var byteSize: Int64
    var width: Int32
    var height: Int32
    var uploadState: AttachmentUploadState
    var createdAt: Date

    var signature: String {
        "\(id.uuidString):\(cloudFileId ?? ""):\(sha256 ?? "")"
    }

    init(from attachment: TransactionAttachment) {
        self.id = attachment.resolvedId
        self.existingObjectID = attachment.objectID
        self.cloudFileId = attachment.cloudFileId
        self.sha256 = attachment.sha256
        self.localFilename = attachment.localFilename
        self.thumbnailFilename = attachment.thumbnailFilename
        self.originalName = attachment.originalName
        self.mimeType = attachment.mimeType ?? "image/jpeg"
        self.byteSize = attachment.byteSize
        self.width = attachment.width
        self.height = attachment.height
        self.uploadState = attachment.state
        self.createdAt = attachment.createdAt ?? Date.now
    }

    init(from asset: AttachmentStore.StoredAsset, originalName: String? = nil) {
        self.id = UUID()
        self.existingObjectID = nil
        self.cloudFileId = nil
        self.sha256 = asset.sha256
        self.localFilename = asset.localFilename
        self.thumbnailFilename = asset.thumbnailFilename
        self.originalName = originalName ?? "att_\(asset.sha256.prefix(8)).jpg"
        self.mimeType = asset.mimeType
        self.byteSize = asset.byteSize
        self.width = asset.width
        self.height = asset.height
        self.uploadState = .pendingUpload
        self.createdAt = Date.now
    }
}

/// Optional async cloud hooks supplied by BeeCountSyncCoordinator so Attachment UI remains decoupled.
enum AttachmentCloudHooks {
    static var downloadThumbnail: ((String, String?) async -> String?)?
    static var downloadOriginal: ((String, String?) async -> (filename: String, sha256: String, size: Int64, width: Int32, height: Int32)?)?
}

struct AttachmentPickerButton: View {
    @Binding var attachments: [DraftAttachment]
    var onPickCamera: () -> Void
    var onPickLibrary: () -> Void

    private var remaining: Int {
        max(0, AttachmentStore.maxAttachmentsPerTransaction - attachments.count)
    }

    var body: some View {
        Menu {
            if UIImagePickerController.isSourceTypeAvailable(.camera) {
                Button {
                    onPickCamera()
                } label: {
                    Label(bcString("attachment.takePhoto"), systemImage: "camera")
                }
            }

            Button {
                onPickLibrary()
            } label: {
                Label(bcString("attachment.chooseLibrary"), systemImage: "photo.on.rectangle.angled")
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: attachments.isEmpty ? "photo.badge.plus" : "paperclip")
                    .font(.app(.subheadline, weight: .semibold))
                if !attachments.isEmpty {
                    Text("\(attachments.count)")
                        .font(.app(.caption, weight: .semibold))
                        .monospacedDigit()
                }
            }
            .foregroundColor(attachments.isEmpty ? Color.SubtitleText : Color.PrimaryText)
            .padding(.horizontal, 10)
            .frame(height: 32)
            .background(Color.SecondaryBackground, in: Capsule())
        }
        .disabled(remaining == 0)
        .opacity(remaining == 0 ? 0.5 : 1)
        .accessibilityLabel(Text(bcString("attachment.add")))
    }
}

struct AttachmentStripView: View {
    @Binding var attachments: [DraftAttachment]
    var onTap: (Int) -> Void
    var onAddCamera: () -> Void
    var onAddLibrary: () -> Void

    private var canAddMore: Bool {
        attachments.count < AttachmentStore.maxAttachmentsPerTransaction
    }

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(Array(attachments.enumerated()), id: \.element.id) { index, item in
                    AttachmentThumbnailTile(item: item) {
                        onTap(index)
                    } onRemove: {
                        withAnimation(.easeInOut(duration: 0.2)) {
                            attachments.removeAll { $0.id == item.id }
                        }
                    } onThumbnailDownloaded: { filename in
                        if let i = attachments.firstIndex(where: { $0.id == item.id }) {
                            attachments[i].thumbnailFilename = filename
                        }
                    }
                }

                if canAddMore {
                    Menu {
                        if UIImagePickerController.isSourceTypeAvailable(.camera) {
                            Button {
                                onAddCamera()
                            } label: {
                                Label(bcString("attachment.takePhoto"), systemImage: "camera")
                            }
                        }
                        Button {
                            onAddLibrary()
                        } label: {
                            Label(bcString("attachment.chooseLibrary"), systemImage: "photo.on.rectangle.angled")
                        }
                    } label: {
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(Color.SecondaryBackground)
                            .frame(width: 56, height: 56)
                            .overlay {
                                Image(systemName: "plus")
                                    .font(.system(size: 18, weight: .semibold))
                                    .foregroundColor(Color.SubtitleText)
                            }
                    }
                    .accessibilityLabel(Text(bcString("attachment.add")))
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 4)
        }
    }
}

private struct AttachmentThumbnailTile: View {
    let item: DraftAttachment
    let onTap: () -> Void
    let onRemove: () -> Void
    let onThumbnailDownloaded: (String) -> Void

    @State private var image: UIImage?
    @State private var isLoading = false

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Button(action: onTap) {
                ZStack(alignment: .bottomLeading) {
                    Group {
                        if let image {
                            Image(uiImage: image)
                                .resizable()
                                .scaledToFill()
                        } else if isLoading {
                            ProgressView()
                                .scaleEffect(0.8)
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                                .background(Color.SecondaryBackground)
                        } else {
                            Image(systemName: "photo")
                                .font(.system(size: 18, weight: .medium))
                                .foregroundColor(Color.SubtitleText)
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                                .background(Color.SecondaryBackground)
                        }
                    }
                    .frame(width: 56, height: 56)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .stroke(Color.Outline.opacity(0.6), lineWidth: 1)
                    }

                    statusBadge
                        .padding(3)
                }
            }
            .buttonStyle(.plain)

            Button(action: onRemove) {
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 16))
                    .foregroundStyle(.white, Color.black.opacity(0.65))
            }
            .buttonStyle(.plain)
            .offset(x: 5, y: -5)
            .accessibilityLabel(Text(bcString("attachment.delete")))
        }
        .task(id: "\(item.thumbnailFilename ?? ""):\(item.cloudFileId ?? "")") {
            await loadImage()
        }
    }

    @ViewBuilder
    private var statusBadge: some View {
        switch item.uploadState {
        case .uploading:
            ProgressView()
                .scaleEffect(0.55)
                .frame(width: 16, height: 16)
                .background(Color.black.opacity(0.55), in: Circle())
        case .failed:
            Image(systemName: "exclamationmark.circle.fill")
                .font(.system(size: 12))
                .foregroundStyle(.white, Color.AlertRed)
        case .cloudOnly:
            if image == nil {
                Image(systemName: "icloud.and.arrow.down.fill")
                    .font(.system(size: 10))
                    .foregroundColor(.white)
                    .padding(3)
                    .background(Color.black.opacity(0.55), in: Circle())
            }
        case .pendingUpload:
            EmptyView()
        case .synced:
            EmptyView()
        }
    }

    private func loadImage() async {
        if let local = AttachmentStore.shared.loadThumbnail(filename: item.thumbnailFilename)
            ?? AttachmentStore.shared.loadOriginal(filename: item.localFilename) {
            image = local
            return
        }
        guard let cloudFileId = item.cloudFileId, !cloudFileId.isEmpty,
              let downloader = AttachmentCloudHooks.downloadThumbnail else {
            return
        }
        isLoading = true
        defer { isLoading = false }
        if let savedFilename = await downloader(cloudFileId, item.sha256) {
            image = AttachmentStore.shared.loadThumbnail(filename: savedFilename)
            onThumbnailDownloaded(savedFilename)
        }
    }
}

// MARK: - System Pickers (PHPicker & Camera)

struct AttachmentLibraryPicker: UIViewControllerRepresentable {
    let selectionLimit: Int
    let onPicked: ([UIImage]) -> Void
    @Environment(\.dismiss) private var dismiss

    func makeUIViewController(context: Context) -> PHPickerViewController {
        var config = PHPickerConfiguration(photoLibrary: .shared())
        config.filter = .images
        config.selectionLimit = max(1, selectionLimit)
        config.preferredAssetRepresentationMode = .current
        let picker = PHPickerViewController(configuration: config)
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ uiViewController: PHPickerViewController, context: Context) {}

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    final class Coordinator: NSObject, PHPickerViewControllerDelegate {
        let parent: AttachmentLibraryPicker

        init(parent: AttachmentLibraryPicker) {
            self.parent = parent
        }

        func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
            parent.dismiss()
            guard !results.isEmpty else { return }

            let group = DispatchGroup()
            var loaded = [(Int, UIImage)]()
            let lock = NSLock()

            for (index, result) in results.enumerated() {
                let provider = result.itemProvider
                guard provider.canLoadObject(ofClass: UIImage.self) else { continue }
                group.enter()
                provider.loadObject(ofClass: UIImage.self) { object, _ in
                    if let image = object as? UIImage {
                        lock.lock()
                        loaded.append((index, image))
                        lock.unlock()
                    }
                    group.leave()
                }
            }

            group.notify(queue: .main) {
                let ordered = loaded.sorted { $0.0 < $1.0 }.map(\.1)
                if !ordered.isEmpty {
                    self.parent.onPicked(ordered)
                }
            }
        }
    }
}

struct AttachmentCameraPicker: UIViewControllerRepresentable {
    let onCaptured: (UIImage) -> Void
    @Environment(\.dismiss) private var dismiss

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = .camera
        picker.cameraCaptureMode = .photo
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ uiViewController: UIImagePickerController, context: Context) {}

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        let parent: AttachmentCameraPicker

        init(parent: AttachmentCameraPicker) {
            self.parent = parent
        }

        func imagePickerController(_ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            if let image = info[.originalImage] as? UIImage {
                parent.onCaptured(image)
            }
            parent.dismiss()
        }

        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
            parent.dismiss()
        }
    }
}
