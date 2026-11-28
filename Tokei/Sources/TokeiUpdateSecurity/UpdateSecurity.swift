import CryptoKit
import Foundation

public struct UpdateRelease: Equatable, Sendable {
    public let tag: String
    public let downloadURL: URL
    public let sha256: String

    public init(tag: String, downloadURL: URL, sha256: String) {
        self.tag = tag
        self.downloadURL = downloadURL
        self.sha256 = sha256
    }
}

public struct UpdateWorkspace: Equatable, Sendable {
    public let identifier: String
    public let rootURL: URL
    public let dmgURL: URL
    public let mountURL: URL
    public let scriptURL: URL

    public func backupURL(for appURL: URL) -> URL {
        appURL.deletingLastPathComponent().appendingPathComponent(
            "\(appURL.lastPathComponent).tokei-backup-\(identifier)"
        )
    }
}

public enum UpdateInstaller {
    public static func createWorkspace(
        in baseDirectory: URL = FileManager.default.temporaryDirectory,
        fileManager: FileManager = .default
    ) throws -> UpdateWorkspace {
        let identifier = UUID().uuidString.lowercased()
        let rootURL = baseDirectory.appendingPathComponent(
            "tokei-update-\(identifier)", isDirectory: true
        )
        try fileManager.createDirectory(
            at: rootURL,
            withIntermediateDirectories: false,
            attributes: [.posixPermissions: 0o700]
        )
        return UpdateWorkspace(
            identifier: identifier,
            rootURL: rootURL,
            dmgURL: rootURL.appendingPathComponent("Meterly.dmg"),
            mountURL: rootURL.appendingPathComponent("mount", isDirectory: true),
            scriptURL: rootURL.appendingPathComponent("install.sh")
        )
    }

    // Keep the pin independent of the running app, which may have an ad-hoc signature.
    static let signingRequirement = #"identifier "com.tokei.app" and certificate leaf = H"179db3fe8b760ece94a5ebb3d559c2e26c66b022""#
    public static let script = makeScript(requirement: signingRequirement)

    static func makeScript(requirement: String) -> String {
        """
        #!/bin/bash
        set -u

        if [ "$#" -ne 6 ]; then
            exit 2
        fi

        PHASE="$1"
        DMG_PATH="$2"
        MOUNT_DIR="$3"
        APP_PATH="$4"
        WORK_DIR="$5"
        BACKUP_PATH="$6"
        STAGED_APP="$WORK_DIR/Meterly.app"
        MOUNTED=0
        OLD_MOVED=0

        detach() {
            [ "$MOUNTED" -eq 1 ] || return 0
            /usr/bin/hdiutil detach "$MOUNT_DIR" -quiet ||
                /usr/bin/hdiutil detach "$MOUNT_DIR" -quiet -force || return 1
            MOUNTED=0
        }

        cleanup() {
            # Never remove a workspace while the volume is still mounted inside it.
            detach && /bin/rm -rf "$WORK_DIR"
        }

        validate_app() {
            local candidate="$1"
            local plist="$candidate/Contents/Info.plist"
            local executable

            [ -f "$plist" ] || return 1
            executable=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleExecutable' "$plist" 2>/dev/null) || return 1
            [ "$executable" = "Tokei" ] || return 1
            [ -x "$candidate/Contents/MacOS/$executable" ] || return 1
            /usr/bin/codesign --verify --deep --strict -R '=\(requirement)' "$candidate"
        }

        fail() {
            if [ "$OLD_MOVED" -eq 1 ]; then
                /bin/rm -rf "$APP_PATH"
                # Leave the backup in place if the original cannot be moved back.
                /bin/mv "$BACKUP_PATH" "$APP_PATH" || exit 1
            fi
            cleanup
            if [ "$PHASE" = install ]; then
                /usr/bin/open -n "$APP_PATH" >/dev/null 2>&1 || true
            fi
            exit 1
        }

        trap fail HUP INT TERM

        case "$PHASE" in
            prepare)
                # Keep the old app open until disk image and signer validation succeed.
                /bin/mkdir -p "$MOUNT_DIR" || fail
                /usr/bin/hdiutil attach "$DMG_PATH" -nobrowse -quiet -readonly -mountpoint "$MOUNT_DIR" || fail
                MOUNTED=1
                validate_app "$MOUNT_DIR/Meterly.app" || fail
                /bin/cp -R "$MOUNT_DIR/Meterly.app" "$STAGED_APP" || fail
                /usr/bin/xattr -cr "$STAGED_APP" >/dev/null 2>&1 || true
                detach || fail
                ;;
            install)
                /bin/sleep 1
                validate_app "$STAGED_APP" || fail
                [ -d "$APP_PATH" ] && [ ! -e "$BACKUP_PATH" ] || fail
                /bin/mv "$APP_PATH" "$BACKUP_PATH" || fail
                OLD_MOVED=1
                /bin/cp -R "$STAGED_APP" "$APP_PATH" || fail
                validate_app "$APP_PATH" || fail
                /usr/bin/open -n "$APP_PATH" >/dev/null 2>&1 || fail
                OLD_MOVED=0
                /bin/rm -rf "$BACKUP_PATH"
                cleanup
                ;;
            *) exit 2 ;;
        esac
        """
    }
}

public enum UpdateSecurity {
    /// A release asset rather than api.github.com: anonymous API calls are capped at 60 an hour
    /// per IP, and shared proxy exits used up that allowance before Meterly could check.
    /// The file mirrors the API's release JSON, so `validatedRelease` reads both.
    public static let metadataURL = URL(string: "https://github.com/pepsile/meterly/releases/latest/download/latest.json")!
    private static let downloadSourceHosts: Set<String> = ["github.com"]
    private static let downloadRedirectHosts: Set<String> = [
        "release-assets.githubusercontent.com",
    ]

    public static func releaseTag(from json: [String: Any]) -> String? {
        guard let tag = json["tag_name"] as? String,
              tag.hasPrefix("v"), versionParts(tag) != nil else { return nil }
        return tag
    }

    public static func isNewerVersion(_ remote: String, than local: String) -> Bool {
        guard let remoteParts = versionParts(remote),
              let localParts = versionParts(local) else { return false }
        return localParts.lexicographicallyPrecedes(remoteParts)
    }

    public static func validatedRelease(from json: [String: Any]) -> UpdateRelease? {
        guard let tag = releaseTag(from: json),
              let assets = json["assets"] as? [[String: Any]] else { return nil }
        let name = "Meterly-\(tag).dmg"
        guard let asset = assets.first(where: { $0["name"] as? String == name }),
              let rawURL = asset["browser_download_url"] as? String,
              let url = URL(string: rawURL),
              isAllowedDownloadSourceURL(url),
              url.path == "/pepsile/meterly/releases/download/\(tag)/\(name)",
              let digest = normalizedSHA256(asset["digest"] as? String) else { return nil }
        return UpdateRelease(tag: tag, downloadURL: url, sha256: digest)
    }

    public static func isAllowedMetadataURL(_ url: URL) -> Bool {
        // GitHub redirects /latest/download/ to the tagged asset, then to its signed CDN URL.
        if isAllowedHTTPSURL(url, hosts: downloadRedirectHosts) { return true }
        guard isAllowedHTTPSURL(url, hosts: downloadSourceHosts), url.query == nil else { return false }
        if url.path == metadataURL.path { return true }
        let parts = url.path.split(separator: "/", omittingEmptySubsequences: false)
        return parts.count == 7 && parts[0].isEmpty
            && parts[1...4].elementsEqual(["pepsile", "meterly", "releases", "download"])
            && versionParts(String(parts[5])) != nil && parts[6] == "latest.json"
    }

    public static func isAllowedDownloadSourceURL(_ url: URL) -> Bool {
        isAllowedHTTPSURL(url, hosts: downloadSourceHosts)
            && url.path.hasPrefix("/pepsile/meterly/releases/download/")
            && url.query == nil
    }

    public static func isAllowedDownloadResponseURL(_ url: URL) -> Bool {
        isAllowedDownloadSourceURL(url) || isAllowedHTTPSURL(url, hosts: downloadRedirectHosts)
    }

    private static func normalizedSHA256(_ raw: String?) -> String? {
        guard let raw, raw.hasPrefix("sha256:") else { return nil }
        let digest = raw.dropFirst("sha256:".count).lowercased()
        guard digest.utf8.count == 64,
              digest.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) })
        else { return nil }
        return digest
    }

    public static func sha256(of fileURL: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: fileURL)
        defer { try? handle.close() }

        var hasher = SHA256()
        while true {
            let data = try handle.read(upToCount: 1024 * 1024) ?? Data()
            if data.isEmpty { break }
            hasher.update(data: data)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private static func versionParts(_ tag: String) -> [Int]? {
        let version = tag.hasPrefix("v") ? tag.dropFirst() : tag[...]
        let components = version.split(separator: ".", omittingEmptySubsequences: false)
        guard components.count == 3,
              components.allSatisfy({ !$0.isEmpty && $0.utf8.allSatisfy { (48...57).contains($0) } })
        else { return nil }
        let numbers = components.compactMap { Int($0) }
        return numbers.count == 3 ? numbers : nil
    }

    private static func isAllowedHTTPSURL(_ url: URL, hosts: Set<String>) -> Bool {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              components.scheme?.lowercased() == "https",
              let host = components.host?.lowercased(),
              hosts.contains(host),
              components.user == nil,
              components.password == nil,
              components.fragment == nil,
              components.port == nil || components.port == 443 else {
            return false
        }
        return true
    }
}
