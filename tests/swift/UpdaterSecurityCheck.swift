import Foundation

private struct CheckError: Error {
    let message: String
}

@main
struct UpdaterSecurityCheck {
    private static let appID = "com.meterly.update-test"
    private static let assetName = "Meterly-v1.1.1.dmg"
    private static let downloadURL = "https://github.com/pepsile/meterly/releases/download/v1.1.1/\(assetName)"

    static func main() throws {
        try checkReleaseMetadata()

        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("meterly-updater-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }

        let file = root.appendingPathComponent("test.dmg")
        try Data("abc".utf8).write(to: file)
        try expect(
            try UpdateSecurity.sha256(of: file) == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad",
            "File hashing should match SHA-256"
        )
        try checkInstaller(in: root)
        print("Updater security checks passed")
    }

    private static func checkReleaseMetadata() throws {
        let digest = String(repeating: "AB", count: 32)
        func asset(url: String = downloadURL, digest: Any = "sha256:" + String(repeating: "AB", count: 32)) -> [String: Any] {
            ["name": assetName, "browser_download_url": url, "digest": digest]
        }

        let json: [String: Any] = ["tag_name": "v1.1.1", "assets": [["name": "source.zip"], asset()]]
        let release = UpdateSecurity.validatedRelease(from: json)
        try expect(release?.tag == "v1.1.1" && release?.downloadURL.absoluteString == downloadURL &&
                   release?.sha256 == digest.lowercased(), "Accept the release's named DMG and SHA-256 digest")
        for invalid in [asset(digest: NSNull()), asset(digest: digest), asset(digest: "sha256:xyz"),
                        asset(url: downloadURL.replacingOccurrences(of: "https:", with: "http:")),
                        asset(url: downloadURL.replacingOccurrences(of: "pepsile/meterly", with: "other/repo")),
                        asset(url: downloadURL + "?untrusted=1")] {
            try expect(UpdateSecurity.validatedRelease(from: ["tag_name": "v1.1.1", "assets": [invalid]]) == nil,
                       "Reject malformed assets and downloads outside the release URL")
        }
        try expect(UpdateSecurity.validatedRelease(from: [
            "tag_name": "v1.1.1", "download_url": downloadURL, "sha256": digest,
        ]) == nil, "Reject metadata without GitHub assets")
        for valid in [UpdateSecurity.metadataURL.absoluteString,
                      "https://github.com/pepsile/meterly/releases/download/v1.1.2/latest.json",
                      "https://release-assets.githubusercontent.com/github-production-release-asset/1?sig=x"] {
            try expect(UpdateSecurity.isAllowedMetadataURL(URL(string: valid)!), "Accept latest.json and its redirects")
        }
        for invalid in ["https://api.github.com/repos/pepsile/meterly/releases/latest",
                        "https://github.com/pepsile/meterly/releases/latest",
                        "https://github.com/other/repo/releases/latest/download/latest.json",
                        "https://github.com/pepsile/meterly/releases/download/latest/latest.json",
                        "https://github.com/pepsile/meterly/releases/download/v1.1.2/other.json",
                        "https://github.com/pepsile/meterly/releases/latest/download/latest.json?other=1",
                        "http://github.com/pepsile/meterly/releases/latest/download/latest.json"] {
            try expect(!UpdateSecurity.isAllowedMetadataURL(URL(string: invalid)!), "Reject other metadata URLs")
        }
        try expect(UpdateSecurity.isAllowedDownloadResponseURL(
            URL(string: "https://release-assets.githubusercontent.com/github-production-release-asset/example?token=x")!
        ), "Accept GitHub's observed CDN")
        for invalid in ["https://release-assets.githubusercontent.com.example.com/file.dmg",
                        "https://evil@release-assets.githubusercontent.com/file.dmg",
                        "https://release-assets.githubusercontent.com:444/file.dmg",
                        "http://release-assets.githubusercontent.com/file.dmg"] {
            try expect(!UpdateSecurity.isAllowedDownloadResponseURL(URL(string: invalid)!), "Reject unsafe redirects")
        }
        try expect(UpdateSecurity.isNewerVersion("v1.10.0", than: "v1.9.99"), "Compare version components numerically")
        try expect(!UpdateSecurity.isNewerVersion("v1.1.0", than: "v1.1.0"), "Equal versions are not upgrades")
        try expect(!UpdateSecurity.isNewerVersion("v1.0.56", than: "v1.1.0"), "Reject downgrades")
        try expect(UpdateSecurity.releaseTag(from: ["tag_name": "v1.1.1-beta"]) == nil, "Reject non-release versions")
    }

    private static func checkInstaller(in root: URL) throws {
        let fm = FileManager.default
        let installed = root.appendingPathComponent("Installed Test App.app")
        let source = root.appendingPathComponent("image")
        let candidate = source.appendingPathComponent("Meterly.app")
        try fm.createDirectory(at: installed, withIntermediateDirectories: false)
        let marker = installed.appendingPathComponent("old")
        try Data().write(to: marker)
        try createApp(at: candidate, in: root)

        let keychain = root.appendingPathComponent("test.keychain-db").path
        let password = UUID().uuidString
        let commonName = "Meterly Updater Test"
        let key = root.appendingPathComponent("test.key").path
        let cert = root.appendingPathComponent("test.pem").path
        let p12 = root.appendingPathComponent("test.p12").path
        let config = root.appendingPathComponent("openssl.cnf")
        try """
            [req]
            distinguished_name = subject
            prompt = no
            x509_extensions = signing
            [subject]
            CN = \(commonName)
            [signing]
            basicConstraints = critical,CA:FALSE
            keyUsage = critical,digitalSignature
            extendedKeyUsage = codeSigning
            """.write(to: config, atomically: true, encoding: .utf8)
        try requireSuccess("/usr/bin/openssl",
                           ["req", "-new", "-x509", "-newkey", "rsa:2048", "-nodes", "-days", "1",
                            "-config", config.path, "-keyout", key, "-out", cert])
        try requireSuccess("/usr/bin/openssl", [
            "pkcs12", "-export", "-in", cert, "-inkey", key, "-out", p12, "-passout", "pass:\(password)",
        ])
        try requireSuccess("/usr/bin/security", ["create-keychain", "-p", password, keychain])
        defer { _ = try? run("/usr/bin/security", ["delete-keychain", keychain]) }
        // GitHub's macOS runners ignore `codesign --keychain` unless that keychain is also in the
        // user search list, so add it for the test and put the original list back afterwards.
        let searchList = try run("/usr/bin/security", ["list-keychains", "-d", "user"]).output
            .split(separator: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "\"")) }
            .filter { !$0.isEmpty }
        try requireSuccess("/usr/bin/security", ["list-keychains", "-d", "user", "-s", keychain] + searchList)
        defer { _ = try? run("/usr/bin/security", ["list-keychains", "-d", "user", "-s"] + searchList) }
        try requireSuccess("/usr/bin/security", ["unlock-keychain", "-p", password, keychain])
        try requireSuccess("/usr/bin/security", [
            "import", p12, "-P", password, "-k", keychain, "-T", "/usr/bin/codesign",
        ])
        try requireSuccess("/usr/bin/security", [
            "set-key-partition-list", "-S", "apple-tool:,apple:", "-s", "-k", password, keychain,
        ])
        let fingerprint = try run("/usr/bin/openssl", ["x509", "-in", cert, "-noout", "-fingerprint", "-sha1"])
            .output.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: "=").last!
            .replacingOccurrences(of: ":", with: "").lowercased()
        let requirement = #"identifier "\#(appID)" and certificate leaf = H"\#(fingerprint)""#
        let fixtureScript = UpdateInstaller.makeScript(requirement: requirement)

        let productionRequirement = #"identifier "com.tokei.app" and certificate leaf = H"179db3fe8b760ece94a5ebb3d559c2e26c66b022""#
        try expect(UpdateInstaller.signingRequirement == productionRequirement, "Production pin must match Meterly Release")
        try expect(UpdateInstaller.script.contains("-R '=\(productionRequirement)'"),
                   "The production script must enforce the pin with codesign")

        func exercise(_ script: String, succeeds: Bool) throws -> UpdateWorkspace {
            let workspace = try UpdateInstaller.createWorkspace(in: root)
            let permissions = try fm.attributesOfItem(atPath: workspace.rootURL.path)[.posixPermissions] as? Int
            try expect(permissions == 0o700, "Use a private update workspace")
            try script.write(to: workspace.scriptURL, atomically: true, encoding: .utf8)
            try requireSuccess("/usr/bin/hdiutil", [
                "create", "-volname", "MeterlyUpdaterTest", "-srcfolder", source.path,
                "-format", "UDZO", workspace.dmgURL.path,
            ])
            // The final tamper check runs after launch. macOS protects that bundle
            // against new marker files, so verify identity and contents in place.
            let identity = try fm.attributesOfItem(atPath: installed.path)[.systemFileNumber] as? NSNumber
            let sentinel = fm.fileExists(atPath: marker.path)
                ? marker : installed.appendingPathComponent("Contents/Resources/signature.txt")
            let before = try Data(contentsOf: sentinel)
            let result = try installer("prepare", workspace: workspace, installed: installed)
            try expect((result.status == 0) == succeeds, "Unexpected verification result: \(result.output)")
            let after = try fm.attributesOfItem(atPath: installed.path)[.systemFileNumber] as? NSNumber
            try expect(identity != nil && identity == after, "Preparation must keep the old app in place")
            try expect(try Data(contentsOf: sentinel) == before, "Preparation must preserve installed contents")
            try expect(fm.fileExists(atPath: workspace.rootURL.path) == succeeds, "Clean up failed preparations")
            return workspace
        }

        try requireSuccess("/usr/bin/codesign", ["--force", "--sign", "-", candidate.path])
        _ = try exercise(fixtureScript, succeeds: false)

        try requireSuccess("/usr/bin/codesign", [
            "--force", "--timestamp=none", "--sign", commonName, "--keychain", keychain, candidate.path,
        ])
        let otherLeaf = String(repeating: "0", count: 40)
        _ = try exercise(UpdateInstaller.makeScript(
            requirement: #"identifier "\#(appID)" and certificate leaf = H"\#(otherLeaf)""#
        ), succeeds: false)
        let workspace = try exercise(fixtureScript, succeeds: true)
        let installation = try installer("install", workspace: workspace, installed: installed)
        try expect(installation.status == 0, "Installer should replace and launch the test app: \(installation.output)")
        try expect(!fm.fileExists(atPath: marker.path), "Install the verified app")
        try expect(!fm.fileExists(atPath: workspace.backupURL(for: installed).path), "Remove the backup after success")

        let resource = candidate.appendingPathComponent("Contents/Resources/signature.txt")
        try Data("changed after signing".utf8).write(to: resource)
        try requireSuccess("/usr/bin/codesign", ["--display", candidate.path])
        _ = try exercise(fixtureScript, succeeds: false)
    }

    private static func installer(_ phase: String, workspace: UpdateWorkspace, installed: URL) throws
        -> (status: Int32, output: String) {
        try run("/bin/bash", [
            workspace.scriptURL.path, phase, workspace.dmgURL.path, workspace.mountURL.path,
            installed.path, workspace.rootURL.path, workspace.backupURL(for: installed).path,
        ])
    }

    private static func createApp(at app: URL, in root: URL) throws {
        let macOS = app.appendingPathComponent("Contents/MacOS")
        let resources = app.appendingPathComponent("Contents/Resources")
        try FileManager.default.createDirectory(at: macOS, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: resources, withIntermediateDirectories: true)
        try Data("original resource".utf8).write(to: resources.appendingPathComponent("signature.txt"))
        let code = root.appendingPathComponent("main.c")
        try "int main(void) { return 0; }".write(to: code, atomically: true, encoding: .utf8)
        try requireSuccess("/usr/bin/xcrun", ["clang", code.path, "-o", macOS.appendingPathComponent("Tokei").path])
        let plist: [String: Any] = [
            "CFBundleName": "Meterly Updater Test",
            "CFBundleIdentifier": appID,
            "CFBundleExecutable": "Tokei",
            "CFBundlePackageType": "APPL",
            "LSUIElement": true,
        ]
        try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
            .write(to: app.appendingPathComponent("Contents/Info.plist"))
    }

    private static func requireSuccess(_ executable: String, _ arguments: [String]) throws {
        let result = try run(executable, arguments)
        try expect(result.status == 0, "\(executable) failed: \(result.output)")
    }

    private static func run(_ executable: String, _ arguments: [String]) throws
        -> (status: Int32, output: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, String(decoding: data, as: UTF8.self))
    }

    private static func expect(_ assertion: @autoclosure () throws -> Bool, _ message: String) throws {
        guard try assertion() else {
            fputs("\(message)\n", stderr)
            throw CheckError(message: message)
        }
    }
}
