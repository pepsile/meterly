import Foundation
import AppKit
import TokeiUpdateSecurity

final class Updater: NSObject, ObservableObject, URLSessionDownloadDelegate {
    enum State: Equatable {
        case idle, checking, upToDate, available(String, URL, String), downloading(Double), installing, failed(String)
    }

    static let isLocalBuild = Bundle.main.object(forInfoDictionaryKey: "TokeiLocalBuild") as? Bool ?? false
    static let automaticCheckInterval: TimeInterval = 6 * 3600
    @Published private(set) var state: State = .idle

    private var downloadTask: URLSessionDownloadTask?
    private var expectedSHA256: String?
    private var lastCheckUserInitiated = false
    private lazy var session: URLSession = {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForResource = 300
        return URLSession(configuration: config, delegate: self, delegateQueue: .main)
    }()

    static let shared = Updater()

    // Local verification builds may contain unreleased fixes, so only check on request.
    func checkForUpdate(userInitiated: Bool = false) {
        guard userInitiated || !Self.isLocalBuild else { return }
        switch state {
        case .idle, .upToDate, .failed: break
        default: return
        }

        lastCheckUserInitiated = userInitiated
        state = .checking
        var request = URLRequest(url: UpdateSecurity.metadataURL, cachePolicy: .reloadIgnoringLocalCacheData,
                                 timeoutInterval: 10)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        session.dataTask(with: request) { [weak self] data, response, _ in
            DispatchQueue.main.async {
                self?.finishCheck(data: data, response: response)
            }
        }.resume()
    }

    private func finishCheck(data: Data?, response: URLResponse?) {
        guard let http = response as? HTTPURLResponse,
              let url = http.url, UpdateSecurity.isAllowedMetadataURL(url) else {
            state = .failed(L("网络不可用"))
            return
        }
        // GitHub returns 404 for a public repository with no published release.
        if http.statusCode == 404 {
            setTransientState(.upToDate, delay: 3)
            return
        }
        guard (200..<300).contains(http.statusCode), let data else {
            state = .failed(L("网络不可用"))
            return
        }
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let tag = UpdateSecurity.releaseTag(from: json) else {
            state = .failed(L("更新信息不完整"))
            return
        }
        guard UpdateSecurity.isNewerVersion(tag, than: AppVersion.releaseTag) else {
            setTransientState(.upToDate, delay: 3)
            return
        }
        guard let release = UpdateSecurity.validatedRelease(from: json) else {
            state = .failed(L("更新信息不完整"))
            return
        }
        state = .available(release.tag, release.downloadURL, release.sha256)
    }

    #if DEBUG
    func showAvailableUpdateForPreview() {
        let url = URL(string: "https://github.com/pepsile/meterly/releases/download/v1.1.1/Meterly-v1.1.1.dmg")!
        state = .available("v1.1.1", url, "")
    }
    #endif

    private func setTransientState(_ nextState: State, delay: TimeInterval) {
        state = nextState
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self else { return }
            if self.state == nextState { self.state = .idle }
        }
    }

    func performUpdate() {
        guard !Self.isLocalBuild || lastCheckUserInitiated else { return }
        guard case .available(_, let url, let sha256) = state else { return }
        guard UpdateSecurity.isAllowedDownloadSourceURL(url) else {
            state = .failed(L("更新地址不受信任"))
            return
        }
        let appURL = Bundle.main.bundleURL
        guard Bundle.main.bundleIdentifier == "com.tokei.app", appURL.pathExtension == "app",
              FileManager.default.isWritableFile(atPath: appURL.deletingLastPathComponent().path) else {
            state = .failed(L("应用所在位置不可更新"))
            return
        }
        expectedSHA256 = sha256
        state = .downloading(0)
        downloadTask = session.downloadTask(with: url)
        downloadTask?.resume()
    }

    // MARK: - URLSessionDownloadDelegate

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didWriteData bytesWritten: Int64, totalBytesWritten: Int64,
                    totalBytesExpectedToWrite: Int64) {
        guard downloadTask.taskIdentifier == self.downloadTask?.taskIdentifier else { return }
        let progress = totalBytesExpectedToWrite > 0
            ? min(1, Double(totalBytesWritten) / Double(totalBytesExpectedToWrite))
            : 0
        state = .downloading(progress)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didFinishDownloadingTo location: URL) {
        guard downloadTask.taskIdentifier == self.downloadTask?.taskIdentifier else { return }
        guard let response = downloadTask.response as? HTTPURLResponse,
              let finalURL = response.url, UpdateSecurity.isAllowedDownloadResponseURL(finalURL) else {
            failDownload(L("更新地址不受信任"))
            return
        }
        guard response.statusCode == 200 else {
            failDownload(L("网络不可用"))
            return
        }
        guard let expectedSHA256 else {
            failDownload(L("更新包缺少校验信息"))
            return
        }

        let workspace: UpdateWorkspace
        do {
            workspace = try UpdateInstaller.createWorkspace()
        } catch {
            failDownload(L("创建更新目录失败"))
            return
        }
        do {
            try FileManager.default.moveItem(at: location, to: workspace.dmgURL)
        } catch {
            try? FileManager.default.removeItem(at: workspace.rootURL)
            failDownload(L("准备更新文件失败"))
            return
        }
        self.expectedSHA256 = nil
        self.downloadTask = nil
        prepare(workspace: workspace, expectedSHA256: expectedSHA256)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        guard let redirectURL = request.url else {
            completionHandler(nil)
            return
        }
        let isDownload = task.taskIdentifier == downloadTask?.taskIdentifier
        let isAllowed = isDownload
            ? UpdateSecurity.isAllowedDownloadResponseURL(redirectURL)
            : UpdateSecurity.isAllowedMetadataURL(redirectURL)
        if !isAllowed, isDownload {
            failDownload(L("更新地址不受信任"))
        }
        completionHandler(isAllowed ? request : nil)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard task.taskIdentifier == downloadTask?.taskIdentifier else { return }
        if let error {
            failDownload(error.localizedDescription)
        }
    }

    private func failDownload(_ message: String) {
        expectedSHA256 = nil
        downloadTask = nil
        state = .failed(message)
    }

    // MARK: - Install

    private func prepare(workspace: UpdateWorkspace, expectedSHA256: String) {
        state = .installing
        let appURL = Bundle.main.bundleURL
        // Hashing, disk image mounting and signature checks can block the menu bar.
        DispatchQueue.global(qos: .userInitiated).async {
            let failure: String?
            var helperStarted = false
            if (try? UpdateSecurity.sha256(of: workspace.dmgURL)) != expectedSHA256 {
                failure = L("更新包校验失败")
            } else {
                do {
                    try UpdateInstaller.script.write(to: workspace.scriptURL, atomically: true, encoding: .utf8)
                    let prepare = Self.installer("prepare", workspace: workspace, appURL: appURL)
                    try prepare.run()
                    helperStarted = true
                    prepare.waitUntilExit()
                    failure = prepare.terminationStatus == 0 ? nil : L("无法验证更新应用")
                } catch {
                    failure = L("准备安装脚本失败")
                }
            }

            DispatchQueue.main.async { [helperStarted] in
                if let failure {
                    // The helper owns cleanup once it has mounted the image.
                    if !helperStarted {
                        try? FileManager.default.removeItem(at: workspace.rootURL)
                    }
                    self.state = .failed(failure)
                    return
                }
                self.install(workspace: workspace, appURL: appURL)
            }
        }
    }

    private func install(workspace: UpdateWorkspace, appURL: URL) {
        do {
            try Self.installer("install", workspace: workspace, appURL: appURL).run()
        } catch {
            try? FileManager.default.removeItem(at: workspace.rootURL)
            state = .failed(L("启动安装程序失败"))
            return
        }
        NSApp.terminate(nil)
    }

    private static func installer(_ phase: String, workspace: UpdateWorkspace, appURL: URL) -> Process {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/bash")
        process.arguments = [
            workspace.scriptURL.path,
            phase,
            workspace.dmgURL.path,
            workspace.mountURL.path,
            appURL.path,
            workspace.rootURL.path,
            workspace.backupURL(for: appURL).path,
        ]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        return process
    }
}
