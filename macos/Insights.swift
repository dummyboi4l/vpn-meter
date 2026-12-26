import Foundation
import CoreWLAN
import CryptoKit
import UserNotifications

enum Page:String,CaseIterable {
    case test = "Замер", history = "История", monitor = "Монитор", settings = "Настройки"
    var icon:String {
        switch self {
        case .test: return "speedometer"
        case .history: return "clock.arrow.circlepath"
        case .monitor: return "waveform.path.ecg"
        case .settings: return "gearshape"
        }
    }
}
enum Trigger:String,Codable {
    case manual = "Вручную", scheduled = "По расписанию", change = "Смена сети"
}
enum TrayStyle:String,Codable,CaseIterable {
    case shield = "Только щит", rate = "Загрузка", ping = "Задержка", region = "Страна", score = "Оценка", both = "Страна и задержка"
}
struct Options:Codable,Equatable {
    var periodic = true
    var interval = 60
    var cap = 240
    var periodicMode = Mode.quick
    var changeMode = Mode.full
    var delay = 3
    var skipRecent = false
    var avoidExpensive = true
    var notifyResults = false
    var notifyChanges = false
    var energySaving = true
    var fallback = true
    var tray = TrayStyle.shield
    var duration = 5
    var profile = Profile.balanced
    var network = ""
    var customHosts:[String] = []
}
struct Allowance:Codable {
    var day = Date()
    var used = 0
    func today(_ now:Date = Date()) -> Int {
        Calendar.current.isDate(day,inSameDayAs:now) ? used : 0
    }
    mutating func reserve(_ amount:Int,limit:Int,now:Date = Date()) -> Bool {
        let total = today(now) + amount
        guard total <= limit else { return false }
        day = now
        used = total
        return true
    }
}
enum Profile:String,CaseIterable,Codable {
    case balanced = "Баланс", games = "Игры", downloads = "Загрузка", calls = "Звонки"
    func score(_ r:Reading) -> Int {
        // Perceived quality: diminishing returns past the thresholds. Missing
        // dimensions in quick/latency measurements are excluded from the mean.
        let weights:[Double]
        switch self {
        case .balanced: weights = [35,15,25,15,10]
        case .games: weights = [5,5,48,37,5]
        case .downloads: weights = [90,0,3,2,5]
        case .calls: weights = [10,30,20,25,15]
        }
        let values:[Double?] = [
            r.down.map { $0 / 12 }, r.up.map { $0 / 3 },
            (260-r.ping)/210, (70-r.jitter)/65, r.consistency
        ]
        var earned = 0.0, total = 0.0
        for (v,w) in zip(values,weights) {
            if let v { earned += min(1,max(0,v))*w; total += w }
        }
        return Int((100*earned/max(total,1)).rounded())
    }
    static func title(_ score:Int) -> String {
        switch score {
        case 90...: return "Отличное"
        case 75...: return "Хорошее"
        case 50...: return "Среднее"
        default: return "Слабое"
        }
    }
}
extension Reading {
    var eligible:Bool { complete && unverified != true && client != "Не определён" }
    var key:[String] { [client,country,label] }
    static func consistency(_ samples:[Double]) -> Double? {
        guard samples.count >= 3 else { return nil }
        let rates = samples.dropFirst() // omit the small warm-up block
        let mean = rates.reduce(0,+)/Double(rates.count)
        guard mean > 0 else { return 0 }
        let variance = rates.reduce(0) { $0+($1-mean)*($1-mean) }/Double(rates.count)
        return max(0,1-sqrt(variance)/mean)
    }
    static func networkKey(_ alias:String) -> String? {
        let name = alias.trimmingCharacters(in:.whitespacesAndNewlines)
        let value:String
        if !name.isEmpty { value = "alias:"+name.lowercased() }
        else if let ssid = CWWiFiClient.shared().interface()?.ssid(), !ssid.isEmpty { value = "wifi:"+ssid }
        else { return nil }
        return Data(SHA256.hash(data:Data(value.utf8))).base64EncodedString()
    }
}
extension Model {
    func ranking(_ kind:Mode,now:Date = Date()) -> [Reading] {
        var seen = Set<[String]>()
        let candidates = history.filter {
            $0.mode == kind && $0.eligible && $0.client != "Без VPN" &&
            (0...86400).contains(now.timeIntervalSince($0.date)) && seen.insert($0.key).inserted
        }
        return candidates.sorted {
            if options.profile == .downloads && kind != .latency { return ($0.down ?? 0) > ($1.down ?? 0) }
            let a = options.profile.score($0), b = options.profile.score($1)
            return a == b ? $0.ping < $1.ping : a > b
        }
    }
    func baseline(_ row:Reading) -> Reading? {
        guard row.eligible, row.client != "Без VPN", row.down != nil else { return nil }
        return history.first {
            $0.eligible && $0.client == "Без VPN" && $0.mode == row.mode && ($0.down ?? 0) > 0 &&
            $0.source == row.source && $0.networkKey == row.networkKey && abs($0.date.timeIntervalSince(row.date)) < 86400
        }
    }
    func setNotifications(_ results:Bool,enabled:Bool) {
        Task {
            var allow = enabled
            if enabled {
                allow = (try? await UNUserNotificationCenter.current().requestAuthorization(options:[.alert,.sound])) == true
                notificationNote = allow ? "" : "Разреши уведомления для VPN Meter в настройках macOS."
            }
            if results { options.notifyResults = allow } else { options.notifyChanges = allow }
        }
    }
    func notify(_ title:String,_ body:String) {
        guard watch else { return }
        let note = UNMutableNotificationContent()
        note.title = title
        note.body = body
        let request = UNNotificationRequest(identifier:UUID().uuidString,content:note,trigger:nil)
        UNUserNotificationCenter.current().add(request,withCompletionHandler:nil)
    }
    func report(_ row:Reading) {
        guard row.eligible else { return }
        let last = history.first { $0.eligible && $0.key == row.key && $0.mode == row.mode }
        let speed = row.down.map { "↓ "+number($0)+" МБ/с  ·  " } ?? ""
        let text = speed+"Отклик "+String(Int(row.ping.rounded()))+" мс"
        if options.notifyChanges, let before = last?.down, let now = row.down, now < before*0.6 {
            notify(row.client+" · Скорость снизилась на 40% или больше",text)
        } else if options.notifyResults && row.trigger != .manual {
            notify(row.client+" · "+place(row.country),text)
        }
    }
}

import AppKit
import UniformTypeIdentifiers
enum HistoryCSV {
    static func escaped(_ value:String) -> String {
        var s = value
        if let first = value.trimmingCharacters(in:.whitespacesAndNewlines).first, "=+-@".contains(first) {
            s = "'"+s
        }
        return "\""+s.replacingOccurrences(of:"\"",with:"\"\"")+"\""
    }
    static func encode(_ rows:[Reading]) -> String {
        let header = "Время UTC;Подключение;Страна;Узел;Метка;Режим;Загрузка МБ/с;Отдача МБ/с;Отклик мс;Джиттер мс;Запуск;Сервер теста;Проверен"
        let lines = rows.map { row -> String in
            let fields = [row.date.ISO8601Format(),row.client,row.country,row.node,row.label,row.mode.rawValue,
                          row.down == nil ? "" : number(row.down),row.up == nil ? "" : number(row.up),
                          number(row.ping),number(row.jitter),row.trigger?.rawValue ?? "",row.source ?? "Cloudflare",row.eligible ? "Да" : "Нет"]
            return fields.map(escaped).joined(separator:";")
        }
        return "\u{FEFF}"+([header]+lines).joined(separator:"\r\n")+"\r\n"
    }
}
extension Model {
    func exportHistory() {
        let rows = history
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.commaSeparatedText]
        panel.nameFieldStringValue = "VPN Meter.csv"
        panel.begin { response in
            guard response == .OK,let url = panel.url else { return }
            do { try HistoryCSV.encode(rows).write(to:url,atomically:true,encoding:.utf8)
                self.exportNote = "Сохранено замеров · "+String(rows.count)
            } catch { self.exportNote = "Не удалось сохранить файл CSV" }
        }
    }
}
