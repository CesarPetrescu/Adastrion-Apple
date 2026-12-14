// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI
import PhotosUI
import ImageIO
import UniformTypeIdentifiers
import AdastrionClient

/// Your photo: chosen with the system photo picker, sent as one JPEG (the server crops it square), or removed.
struct ProfilePhotoSection: View {
    let workspace: Workspace
    let activity: Activity
    @State private var pick: PhotosPickerItem?
    @State private var photo: CGImage?
    @State private var removing = false
    private var hasPhoto: Bool { !workspace.account.text("avatarVersion").isEmpty }

    var body: some View {
        Section("Photo") {
            HStack(spacing: 16) {
                Group {
                    if let photo { Image(decorative: photo, scale: 1).resizable().scaledToFill() }
                    else { Image(systemName: "person.crop.circle.fill").resizable().foregroundStyle(.secondary) }
                }
                .frame(width: 64, height: 64)
                .clipShape(Circle())
                VStack(alignment: .leading, spacing: 8) {
                    PhotosPicker(hasPhoto ? "Change photo" : "Choose photo", selection: $pick, matching: .images)
                        .buttonStyle(.borderless)
                        .accessibilityIdentifier("profile-photo-choose")
                    if hasPhoto {
                        Button("Remove photo", role: .destructive) { removing = true }
                            .buttonStyle(.borderless)
                            .accessibilityIdentifier("profile-photo-remove")
                    }
                }
            }
        }
        .task(id: workspace.account.text("avatarVersion")) { await load() }
        .onChange(of: pick) { _, item in if let item { save { try await Self.jpeg(item) } } }
        .confirmationDialog("Remove your photo?", isPresented: $removing, titleVisibility: .visible) {
            Button("Remove", role: .destructive) { save { nil } }
        }
    }

    private func load() async {
        guard hasPhoto, let data = try? await workspace.api.profilePhoto(of: workspace.account.id),
              let source = CGImageSourceCreateWithData(data as CFData, nil) else { photo = nil; return }
        photo = CGImageSourceCreateImageAtIndex(source, 0, nil)
    }

    private func save(_ jpeg: @escaping () async throws -> Data?) {
        Task {
            await activity.run(hasPhoto && pick == nil ? "Photo removed" : "Photo saved") {
                let user = try await workspace.api.setProfilePhoto(try await jpeg())
                guard user.id == workspace.account.id else { throw CoreError("Account update could not be verified.") }
                workspace.account = user
            }
            pick = nil
        }
    }

    /// The picked photo upright, at most 1024 pixels on its long side, as JPEG.
    /// ponytail: a transparent PNG's clear parts turn dark; draw it on white first if that ever matters.
    private static func jpeg(_ item: PhotosPickerItem) async throws -> Data {
        guard let data = try await item.loadTransferable(type: Data.self),
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: 1024] as CFDictionary) else {
            throw CoreError("This photo can't be read. Choose another one.")
        }
        let out = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(out, UTType.jpeg.identifier as CFString, 1, nil) else { throw CoreError("This photo can't be prepared.") }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.9] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw CoreError("This photo can't be prepared.") }
        return out as Data
    }
}
