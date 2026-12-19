// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// What the host calls itself and what the person at this computer accepts before it takes remote work.
public enum AdastrionHostInfo {
    /// Stored by Core as the device's version (64 characters at most).
    public static let version = "0.5.3 Swift host"

    /// Shown with the signed-in account before "yes": if someone else started the sign-in, the answer is no.
    public static let disclosure = [
        "Chats, tool output, diffs and any file content you or your apps open travel through your Adastrion server and are stored with your chats.",
        "Your repositories are not uploaded.",
        "With memory on, recalled memories and instructions are written into this computer's session files.",
        "Remote work runs with the full permissions of your account on this computer: whoever can use the Adastrion account can read, change and run anything you can.",
        "If you did not start this sign-in, or the account is not yours, do not accept.",
    ]

    public static let appControlConsent = "App control lets your Adastrion apps (web, Android, iPhone, Mac) start Pi in this folder, run its commands and read its files."
    public static let atlasConsent = "Atlas delegation lets Atlas start and continue work in this folder without asking you first. It needs App control."
}
