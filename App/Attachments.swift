// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI
import PhotosUI
import ImageIO
import UniformTypeIdentifiers
import AdastrionClient
#if os(iOS)
import AVFoundation
#endif

private enum Importer {
    static func jpeg(_ data: Data) throws -> DraftFile {
        let options: [CFString:Any] = [kCGImageSourceCreateThumbnailFromImageAlways:true,
            kCGImageSourceCreateThumbnailWithTransform:true, kCGImageSourceThumbnailMaxPixelSize:2048]
        guard let source = CGImageSourceCreateWithData(data as CFData,nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source,0,options as CFDictionary) else {
            throw CoreError("Could not read the selected photo.")
        }
        let bytes = NSMutableData()
        guard let target = CGImageDestinationCreateWithData(bytes, UTType.jpeg.identifier as CFString, 1, nil) else {
            throw CoreError("Could not prepare this photo.")
        }
        // Render pixels into a fresh image. Do not copy GPS or other capture metadata.
        CGImageDestinationAddImage(target,image,[kCGImageDestinationLossyCompressionQuality:0.84] as CFDictionary)
        guard CGImageDestinationFinalize(target) else { throw CoreError("Could not encode the photo.") }
        return DraftFile(name:"Photo.jpg", data:bytes as Data, image:true)
    }

    static func document(_ url: URL, textOnly: Bool) throws -> DraftFile {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        let properties = try url.resourceValues(forKeys:[.fileSizeKey,.isRegularFileKey,.contentTypeKey])
        guard properties.isRegularFile == true, let size = properties.fileSize, size <= 20 * 1024 * 1024 else {
            throw CoreError("Choose a file up to 20 MB.")
        }
        let bytes = try Data(contentsOf:url)
        if properties.contentType?.conforms(to:.image) == true { return try jpeg(bytes) }
        if textOnly && (bytes.count > 200 * 1024 || bytes.contains(0) || String(data:bytes,encoding:.utf8) == nil) {
            throw CoreError("Chat accepts photos and text files up to 200 KB. Use an Agent chat for other documents.")
        }
        return DraftFile(name:url.lastPathComponent, data:bytes, image:false)
    }
}

struct AttachmentButton: View {
    let workspace: Workspace
    let chat: Record
    @State private var photo: PhotosPickerItem?
    @State private var showPhotos = false
    @State private var showFiles = false
    @State private var showCamera = false
    @State private var preparing = false
    var body: some View {
        Menu {
            #if os(iOS)
            Button("Take photo",systemImage:"camera") {
                guard UIImagePickerController.isSourceTypeAvailable(.camera) else {
                    workspace.error = "A camera is unavailable on this device."
                    return
                }
                Task {
                    if await AVCaptureDevice.requestAccess(for:.video) { showCamera = true }
                    else { workspace.error = "Allow camera access in Settings or choose a saved photo." }
                }
            }
            #endif
            Button("Photos",systemImage:"photo.on.rectangle") { showPhotos = true }
            if !chat.isCode {
                Button("Files",systemImage:"doc") { showFiles = true }
            }
        } label: {
            Image(systemName:preparing ? "hourglass" : "plus.circle").font(.title2).frame(width:38,height:44)
        }
        .accessibilityLabel("Add attachment")
        .disabled(preparing)
        .photosPicker(isPresented:$showPhotos,selection:$photo,matching:.images)
        .onChange(of:photo) { _,item in
            guard let item else { return }
            photo = nil
            prepare {
                guard let data = try await item.loadTransferable(type:Data.self) else { throw CoreError("Could not load the photo.") }
                return try await Task.detached { try Importer.jpeg(data) }.value
            }
        }
        .fileImporter(isPresented:$showFiles,allowedContentTypes:[.data]) { result in
            let textOnly = chat.text("mode") != "agent"
            prepare {
                let url = try result.get()
                return try await Task.detached { try Importer.document(url,textOnly:textOnly) }.value
            }
        }
        #if os(iOS)
        .fullScreenCover(isPresented:$showCamera) {
            Camera { image in
                showCamera = false
                guard let image else { return }
                prepare {
                    guard let bytes = image.jpegData(compressionQuality:0.95) else { throw CoreError("Could not process the photo.") }
                    return try await Task.detached { try Importer.jpeg(bytes) }.value
                }
            }.ignoresSafeArea()
        }
        #endif
    }

    private func prepare(_ read: @escaping () async throws -> DraftFile) {
        let original = chat
        preparing = true
        Task {
            defer { preparing = false }
            do {
                let file = try await read()
                guard workspace.chats.contains(where:{ $0.id == original.id }) else { return }
                let files = workspace.drafts[original.id]?.files ?? []
                if file.image {
                    guard files.filter(\.image).count < 8,
                          files.filter(\.image).reduce(file.data.count, { $0 + $1.data.count }) <= 22 * 1024 * 1024
                    else { throw CoreError("Send fewer photos at once.") }
                } else if files.filter({ !$0.image }).count >= 10 { throw CoreError("Send up to ten documents at once.") }
                workspace.edit(original) { $0.files.append(file) }
            } catch { workspace.report(error) }
        }
    }
}

struct ImagePreview: View {
    let data: Data
    var body: some View {
        #if os(iOS)
        if let source = UIImage(data:data) { Image(uiImage:source).resizable().scaledToFit() }
        #else
        if let source = NSImage(data:data) { Image(nsImage:source).resizable().scaledToFit() }
        #endif
    }
}

#if os(iOS)
private struct Camera: UIViewControllerRepresentable {
    let completion: (UIImage?) -> Void
    func makeCoordinator() -> Coordinator { Coordinator(completion) }
    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = .camera
        picker.mediaTypes = [UTType.image.identifier]
        picker.delegate = context.coordinator
        return picker
    }
    func updateUIViewController(_ controller: UIImagePickerController, context: Context) {}
    final class Coordinator: NSObject, UINavigationControllerDelegate, UIImagePickerControllerDelegate {
        let finish: (UIImage?) -> Void
        init(_ finish: @escaping (UIImage?) -> Void) { self.finish = finish }
        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) { finish(nil) }
        func imagePickerController(_ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey:Any]) {
            finish(info[.originalImage] as? UIImage)
        }
    }
}
#endif
