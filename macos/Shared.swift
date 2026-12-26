import Foundation
import AppIntents
import AppKit
import WidgetKit

struct MeterState:Codable,Equatable {
    struct Row:Codable,Equatable {
        var country:String
        var provider:String
        var date:Date
        var down,up:Double?
        var ping,jitter:Double
        var verified:Bool
    }
    var updated = Date()
    var country = ""
    var provider = "VPN Meter"
    var mode = "Полный"
    var stage = ""
    var error = ""
    var auto = false
    var download:Double?
    var upload:Double?
    var downSamples:[Double]?
    var upSamples:[Double]?
    var current:Row?
    var recent:[Row] = []
    var ack:UUID?
    var busy:Bool { !stage.isEmpty && Date().timeIntervalSince(updated) < 100 }
}
struct WidgetCommand:Codable {
    var id = UUID()
    var date = Date()
    let action:String
}

enum MeterStore {
    static let kind = "VPNMeter.Status"
    static let appID = "local.soniq.VPNMeter"
    static let panel = URL(string:"vpnmeter-soniq://panel")!
    static let base:URL? = {
        #if TESTING
        return FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString,isDirectory:true)
        #else
        guard let id = Bundle.main.object(forInfoDictionaryKey:"VPNMeterGroup") as? String,
              id != "local.meter.preview",
              let group = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier:id) else { return nil }
        return group.appendingPathComponent("Status",isDirectory:true)
        #endif
    }()
    static var directory:URL? { base?.appendingPathComponent("Actions",isDirectory:true) }
    static var status:URL? { base?.appendingPathComponent("display.json") }
    static func read() -> MeterState? {
        guard let url = status,let data = try? Data(contentsOf:url) else { return nil }
        return try? JSONDecoder().decode(MeterState.self,from:data)
    }
    static func write(_ state:MeterState) throws {
        guard let url = status else { throw CocoaError(.fileNoSuchFile) }
        try JSONEncoder().encode(state).write(to:url,options:.atomic)
    }
    static func send(_ action:String) async throws {
        guard let directory else { throw CocoaError(.fileNoSuchFile) }
        try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true)
        let command = WidgetCommand(action:action)
        let file = directory.appendingPathComponent(command.id.uuidString+".json")
        try JSONEncoder().encode(command).write(to:file,options:.atomic)
        defer { try? FileManager.default.removeItem(at:file) }
        #if WIDGET
        if NSRunningApplication.runningApplications(withBundleIdentifier:appID).isEmpty {
            let host = Bundle.main.bundleURL.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            let config = NSWorkspace.OpenConfiguration()
            config.activates = false
            _ = try await NSWorkspace.shared.openApplication(at:host,configuration:config)
        }
        #endif
        for _ in 0..<35 {
            try await Task.sleep(for:.milliseconds(100))
            if read()?.ack == command.id { return }
        }
        throw CocoaError(.fileReadUnknown)
    }
}

struct MeterIntent: AppIntent {
    static var title:LocalizedStringResource = "Управление VPN Meter"
    static var isDiscoverable:Bool = false
    @Parameter(title:"Действие") var action:String
    init() {}
    init(_ action:String) { self.action = action }
    func perform() async throws -> some IntentResult {
        try await MeterStore.send(action)
        return .result()
    }
}
