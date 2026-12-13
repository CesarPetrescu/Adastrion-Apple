// SPDX-License-Identifier: GPL-3.0-only
import Foundation

extension Origin {
    public func resetToken(from text: String) throws -> String {
        let input = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let link = URLComponents(string: input), link.scheme?.lowercased() == "https",
              link.user == nil, link.password == nil, link.query == nil,
              link.host?.lowercased() == url.host?.lowercased(), (link.port ?? 443) == (url.port ?? 443),
              link.path == "/reset-password", let token = link.fragment, !token.isEmpty, token.count <= 128,
              token.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "-_".contains($0)) })
        else { throw CoreError("Paste the complete reset link from this server.") }
        return token
    }
}
