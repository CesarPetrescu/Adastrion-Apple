// SPDX-License-Identifier: GPL-3.0-only
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// The signed-in person's photo. The server crops it to a 512-pixel square JPEG; the app sends one JPEG of at most 5 MiB.
public enum ProfilePhoto {
    public static let maxBytes = 5 * 1024 * 1024

    /// One `file` part, as the server takes a photo.
    static func form(_ jpeg: Data, boundary: String) throws -> Data {
        guard jpeg.starts(with: [0xFF, 0xD8, 0xFF]) else { throw CoreError("Choose a photo.") }
        guard jpeg.count <= maxBytes else { throw CoreError("Choose a photo smaller than 5 MB.") }
        var data = Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"profile.jpg\"\r\nContent-Type: image/jpeg\r\n\r\n".utf8)
        data.append(jpeg)
        data.append(Data("\r\n--\(boundary)--\r\n".utf8))
        return data
    }
}

public extension CoreAPI {
    /// Sets the photo (a JPEG) or removes it (nil). Answers the account as it is now.
    func setProfilePhoto(_ jpeg: Data?) async throws -> Record {
        var req = try request("/api/auth/me/avatar")
        if let jpeg {
            let boundary = UUID().uuidString
            req.httpMethod = "POST"
            req.httpBody = try ProfilePhoto.form(jpeg, boundary: boundary)
            req.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        } else {
            req.httpMethod = "DELETE"
        }
        return try Record(data: try await perform(req).0).object("user")
    }

    /// A person's photo, as the server keeps it.
    func profilePhoto(of user: String) async throws -> Data {
        guard UUID(uuidString: user) != nil else { throw CoreError("Invalid account.") }
        return try await perform(request("/api/users/\(user)/avatar")).0
    }
}
