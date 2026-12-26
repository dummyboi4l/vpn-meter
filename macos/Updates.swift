import Foundation
import CryptoKit
import AppKit

enum ReleaseError: Error { case invalid, unavailable, manual }

struct MeterRelease: Decodable {
    let version, size, sha256, signature: String
    static let key = "NMEvz16ww8lXr0Lu0gXma8L4CvkZdZ36o/QJtUD18nQ="
    static let root = "https://github.com/dummyboi4l/vpn-meter/releases"
    static var installed: String {
        Bundle.main.object(forInfoDictionaryKey:"CFBundleShortVersionString") as? String ?? "2.2.0"
    }
    func validate(key: String = Self.key) throws -> Int {
        let message = ["VPNMeter-v1","macos-arm64",version,size,sha256].joined(separator:"\n")
        guard version.range(of:#"^[0-9]{1,8}\.[0-9]{1,8}\.[0-9]{1,8}$"#, options:.regularExpression) != nil,
              let count = Int(size), (1...128*1024*1024).contains(count),
              let bytes = Data(base64Encoded:key), let sig = Data(base64Encoded:signature),
              try Curve25519.Signing.PublicKey(rawRepresentation:bytes).isValidSignature(sig,for:Data(message.utf8))
        else { throw ReleaseError.invalid }
        return count
    }
    func matches(_ data: Data) -> Bool {
        String(data.count) == size && SHA256.hash(data:data).map { String(format:"%02x",$0) }.joined() == sha256
    }
    static func check() async throws -> (MeterRelease, URL)? {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForResource = 120
        config.httpShouldSetCookies = false
        let session = URLSession(configuration:config)
        defer { session.invalidateAndCancel() }
        func fetch(_ path: String, limit: Int) async throws -> Data {
            guard let url = URL(string:root+path) else { throw ReleaseError.invalid }
            let (file,response) = try await session.download(from:url)
            defer { try? FileManager.default.removeItem(at:file) }
            guard (response as? HTTPURLResponse)?.statusCode == 200, response.url?.scheme == "https" else { throw ReleaseError.unavailable }
            guard let length = try file.resourceValues(forKeys:[.fileSizeKey]).fileSize, length <= limit else { throw ReleaseError.invalid }
            return try Data(contentsOf:file,options:.mappedIfSafe)
        }
        let manifest = try await fetch("/latest/download/updates.json",limit:16384)
        guard let item = try JSONDecoder().decode([String:MeterRelease].self,from:manifest)["macos-arm64"] else { throw ReleaseError.invalid }
        let length = try item.validate()
        guard item.version.compare(installed,options:.numeric) == .orderedDescending else { return nil }
        let fm = FileManager.default
        let folder = try fm.url(for:.applicationSupportDirectory,in:.userDomainMask,appropriateFor:nil,create:true)
            .appendingPathComponent("VPN Meter/Updates",isDirectory:true)
        try fm.createDirectory(at:folder,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
        let zip = folder.appendingPathComponent("VPN Meter \(item.version).zip")
        if let existing = try? Data(contentsOf:zip,options:.mappedIfSafe), item.matches(existing) { return (item,zip) }
        let data = try await fetch("/download/v\(item.version)/VPN-Meter-macOS-arm64.zip",limit:length)
        guard item.matches(data) else { throw ReleaseError.invalid }
        try Task.checkCancellation()
        try data.write(to:zip,options:.atomic)
        return (item,zip)
    }
    // Install only the public distribution. A personal widget build needs the same signing identity.
    static var publicBuild: Bool {
        (Bundle.main.object(forInfoDictionaryKey:"VPNMeterGroup") as? String) == "local.meter.preview"
    }
    func install(_ archive: URL) async throws {
        let fm = FileManager.default, app = Bundle.main.bundleURL
        guard Self.publicBuild, fm.isWritableFile(atPath:app.deletingLastPathComponent().path),
              !app.path.contains("/AppTranslocation/") else { throw ReleaseError.manual }
        let dir = try fm.url(for:.itemReplacementDirectory,in:.userDomainMask,appropriateFor:app,create:true)
        defer { try? fm.removeItem(at:dir) }
        let copy = dir.appendingPathComponent("archive.zip")
        try fm.copyItem(at:archive,to:copy)
        _ = try validate()
        guard matches(try Data(contentsOf:copy,options:.mappedIfSafe)) else { throw ReleaseError.invalid }
        func run(_ path:String,_ args:[String]) throws {
            let p = Process()
            p.executableURL = URL(fileURLWithPath:path)
            p.arguments = args
            try p.run()
            p.waitUntilExit()
            if p.terminationStatus != 0 { throw ReleaseError.invalid }
        }
        try run("/usr/bin/ditto",["-x","-k",copy.path,dir.path])
        let bundle = dir.appendingPathComponent("VPN Meter.app")
        guard let replacement = Bundle(url:bundle), replacement.bundleIdentifier == Bundle.main.bundleIdentifier,
              replacement.object(forInfoDictionaryKey:"CFBundleShortVersionString") as? String == version else { throw ReleaseError.invalid }
        try run("/usr/bin/codesign",["--verify","--deep","--strict",bundle.path])
        _ = try fm.replaceItemAt(app,withItemAt:bundle,options:.usingNewMetadataOnly)
        try? fm.removeItem(at:archive)
    }
}

extension Model {
    func scheduleUpdate() {
        updateTimer?.cancel()
        guard watch, automaticUpdates else { return }
        updateTimer = Task { [weak self] in
            try? await Task.sleep(for:.seconds(8))
            while !Task.isCancelled, self != nil {
                if self?.busy == false && self?.expensive == false && self?.reachable == true {
                    self?.checkUpdate()
                    try? await Task.sleep(for:.seconds(86400))
                } else {
                    try? await Task.sleep(for:.seconds(300))
                }
            }
        }
    }
    func checkUpdate() {
        guard !checkingUpdates else { return }
        checkingUpdates = true
        updateMessage = "Проверяю обновления…"
        Task {
            defer { checkingUpdates = false }
            do {
                pendingRelease = try await MeterRelease.check()
                if let release = pendingRelease {
                    updateMessage = "Версия \(release.0.version) загружена. Подпись проверена."
                    if !MeterRelease.publicBuild { updateMessage += " Для сохранения виджета нужна локальная сборка с той же подписью." }
                } else { updateMessage = "Установлена последняя версия" }
            } catch ReleaseError.invalid {
                updateMessage = "Не удалось подтвердить подлинность обновления."
            } catch {
                updateMessage = "Не удалось проверить обновления. Повторите позже."
            }
        }
    }
    func installUpdate() {
        guard let release = pendingRelease, !checkingUpdates, !busy else { return }
        checkingUpdates = true
        Task {
            defer { checkingUpdates = false }
            do {
                try await release.0.install(release.1)
                pendingRelease = nil
                updateMessage = "Обновление установлено. Перезапустите VPN Meter."
            } catch {
                updateMessage = "Автоустановка недоступна. Архив можно открыть в Finder."
            }
        }
    }
}
