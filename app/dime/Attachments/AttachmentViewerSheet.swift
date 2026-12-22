//
//  AttachmentViewerSheet.swift
//  dime
//
//  Full-screen swipeable image viewer with pinch-to-zoom, on-demand cloud download,
//  share, save to Photos, and delete.
//

import SwiftUI
import UIKit

struct AttachmentViewerSheet: View {
    @Binding var attachments: [DraftAttachment]
    @State var currentIndex: Int
    var onDelete: ((UUID) -> Void)?
    @Environment(\.dismiss) private var dismiss

    @State private var loadedImages: [UUID: UIImage] = [:]
    @State private var loadingIds: Set<UUID> = []
    @State private var failedIds: Set<UUID> = []
    @State private var shareImage: UIImage?
    @State private var showShareSheet = false
    @State private var savedBanner = false

    private var activeItem: DraftAttachment? {
        guard currentIndex >= 0, currentIndex < attachments.count else { return nil }
        return attachments[currentIndex]
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            if attachments.isEmpty {
                Color.clear.onAppear { dismiss() }
            } else {
                TabView(selection: $currentIndex) {
                    ForEach(Array(attachments.enumerated()), id: \.element.id) { index, item in
                        ZoomableAttachmentPage(
                            image: loadedImages[item.id],
                            isLoading: loadingIds.contains(item.id),
                            isFailed: failedIds.contains(item.id),
                            onRetry: {
                                Task { await loadOriginal(for: item) }
                            }
                        )
                        .tag(index)
                        .task(id: item.id) {
                            await loadOriginal(for: item)
                        }
                    }
                }
                .tabViewStyle(.page(indexDisplayMode: attachments.count > 1 ? .always : .never))
            }

            VStack {
                HStack(spacing: 12) {
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundColor(.white)
                            .frame(width: 38, height: 38)
                            .background(Color.white.opacity(0.18), in: Circle())
                    }
                    .accessibilityLabel(Text(bcString("attachment.close")))

                    Spacer()

                    if attachments.count > 1 {
                        Text("\(min(currentIndex + 1, attachments.count)) / \(attachments.count)")
                            .font(.app(.subheadline, weight: .semibold))
                            .foregroundColor(.white)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(Color.white.opacity(0.18), in: Capsule())
                    }

                    Spacer()

                    Menu {
                        if let item = activeItem, let img = loadedImages[item.id] {
                            Button {
                                shareImage = img
                                showShareSheet = true
                            } label: {
                                Label(bcString("attachment.share"), systemImage: "square.and.arrow.up")
                            }

                            Button {
                                UIImageWriteToSavedPhotosAlbum(img, nil, nil, nil)
                                withAnimation { savedBanner = true }
                                DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) {
                                    withAnimation { savedBanner = false }
                                }
                            } label: {
                                Label(bcString("attachment.saveToPhotos"), systemImage: "square.and.arrow.down")
                            }
                        }

                        if let item = activeItem {
                            Button(role: .destructive) {
                                let removeId = item.id
                                onDelete?(removeId)
                                withAnimation {
                                    attachments.removeAll { $0.id == removeId }
                                    loadedImages.removeValue(forKey: removeId)
                                    if currentIndex >= attachments.count {
                                        currentIndex = max(0, attachments.count - 1)
                                    }
                                    if attachments.isEmpty {
                                        dismiss()
                                    }
                                }
                            } label: {
                                Label(bcString("attachment.delete"), systemImage: "trash")
                            }
                        }
                    } label: {
                        Image(systemName: "ellipsis")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundColor(.white)
                            .frame(width: 38, height: 38)
                            .background(Color.white.opacity(0.18), in: Circle())
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 12)

                if savedBanner {
                    Text(bcString("attachment.saved"))
                        .font(.app(.subheadline, weight: .semibold))
                        .foregroundColor(.white)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(Color.IncomeGreen.opacity(0.9), in: Capsule())
                        .transition(.opacity.combined(with: .move(edge: .top)))
                        .padding(.top, 8)
                }

                Spacer()
            }
        }
        .sheet(isPresented: $showShareSheet) {
            if let shareImage {
                ActivityShareSheet(items: [shareImage])
            }
        }
    }

    private func loadOriginal(for item: DraftAttachment) async {
        if loadedImages[item.id] != nil { return }
        if let local = AttachmentStore.shared.loadOriginal(filename: item.localFilename) {
            loadedImages[item.id] = local
            return
        }
        if let thumb = AttachmentStore.shared.loadThumbnail(filename: item.thumbnailFilename) {
            loadedImages[item.id] = thumb
        }

        guard let cloudFileId = item.cloudFileId, !cloudFileId.isEmpty,
              let downloader = AttachmentCloudHooks.downloadOriginal else {
            return
        }

        loadingIds.insert(item.id)
        failedIds.remove(item.id)
        defer { loadingIds.remove(item.id) }

        if let downloaded = await downloader(cloudFileId, item.sha256) {
            if let full = AttachmentStore.shared.loadOriginal(filename: downloaded.filename) {
                loadedImages[item.id] = full
                if let idx = attachments.firstIndex(where: { $0.id == item.id }) {
                    attachments[idx].localFilename = downloaded.filename
                    attachments[idx].sha256 = downloaded.sha256
                    attachments[idx].byteSize = downloaded.size
                    attachments[idx].width = downloaded.width
                    attachments[idx].height = downloaded.height
                    if attachments[idx].uploadState == .cloudOnly {
                        attachments[idx].uploadState = .synced
                    }
                }
            }
        } else if loadedImages[item.id] == nil {
            failedIds.insert(item.id)
        }
    }
}

private struct ZoomableAttachmentPage: View {
    let image: UIImage?
    let isLoading: Bool
    let isFailed: Bool
    let onRetry: () -> Void

    @State private var scale: CGFloat = 1
    @State private var lastScale: CGFloat = 1

    var body: some View {
        ZStack {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    .scaleEffect(scale)
                    .gesture(
                        MagnificationGesture()
                            .onChanged { value in
                                scale = max(1, min(4, lastScale * value))
                            }
                            .onEnded { _ in
                                lastScale = scale
                                if scale < 1.05 {
                                    withAnimation(.spring(response: 0.25, dampingFraction: 0.8)) {
                                        scale = 1
                                        lastScale = 1
                                    }
                                }
                            }
                    )
                    .onTapGesture(count: 2) {
                        withAnimation(.spring(response: 0.25, dampingFraction: 0.8)) {
                            if scale > 1.1 {
                                scale = 1
                                lastScale = 1
                            } else {
                                scale = 2.5
                                lastScale = 2.5
                            }
                        }
                    }
            }

            if isLoading {
                VStack(spacing: 10) {
                    ProgressView()
                        .tint(.white)
                    Text(bcString("attachment.downloading"))
                        .font(.app(.footnote, weight: .medium))
                        .foregroundColor(.white.opacity(0.85))
                }
                .padding(16)
                .background(Color.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            } else if isFailed {
                VStack(spacing: 10) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 28))
                        .foregroundColor(.yellow)
                    Text(bcString("attachment.downloadFailed"))
                        .font(.app(.body, weight: .medium))
                        .foregroundColor(.white)
                    Button("Retry", action: onRetry)
                        .font(.app(.subheadline, weight: .semibold))
                        .foregroundColor(.black)
                        .padding(.horizontal, 18)
                        .padding(.vertical, 8)
                        .background(Color.white, in: Capsule())
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct ActivityShareSheet: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}
