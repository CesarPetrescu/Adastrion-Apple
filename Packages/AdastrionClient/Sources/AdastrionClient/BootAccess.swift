// SPDX-License-Identifier: GPL-3.0-only
import Foundation

public enum BootAccess {
    public static func approve(_ boot:Record,media:Record,enabled:Bool,password:String,accepted:Bool,replace:Bool) throws -> Change {
        let other = media.text("currentBootId")
        guard enabled, accepted, !password.isEmpty, password.count <= 256, boot.text("state") == "pending",
              UUID(uuidString:boot.id) != nil, UUID(uuidString:media.id) != nil, boot.text("mediaId") == media.id,
              media.text("revokedAt").isEmpty, let revision = boot.number("revision") else {
            throw CoreError("Check this request and the USB password.")
        }
        var body: [String:Any] = ["expectedRevision":revision,"password":password]
        if !other.isEmpty && other != boot.id {
            guard replace, UUID(uuidString:other) != nil else { throw CoreError("Confirm replacement of the earlier boot.") }
            body["replaceBootId"] = other
        }
        return Change("/api/code/live-boot/boots/"+boot.id+"/approve","POST",body)
    }
    public static func revoke(_ item:Record,media:Bool) throws -> Change {
        guard UUID(uuidString:item.id) != nil, let revision = item.number("revision") else { throw CoreError("Refresh boot access.") }
        return Change("/api/code/live-boot/"+(media ? "media/" : "boots/")+item.id+"/revoke","POST",["expectedRevision":revision])
    }
}
