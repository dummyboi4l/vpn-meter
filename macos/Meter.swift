import SwiftUI
import Network

func number(_ n:Double?) -> String {
    guard let n else { return "—" }
    return String(format:n < 0.01 ? "%.3f" : "%.2f", n).replacingOccurrences(of:".",with:",")
}
func place(_ s:String) -> String {
    guard !s.isEmpty else { return "Сеть" }
    let flag = s.unicodeScalars.compactMap { UnicodeScalar($0.value+127397).map(String.init) }.joined()
    return flag+" "+(Locale(identifier:"ru_RU").localizedString(forRegionCode:s) ?? s)
}
enum HistoryFilter: String, CaseIterable {
    case all = "Все сети", vpn = "Только VPN", direct = "Без VPN"
    func matches(_ client: String) -> Bool {
        switch self {
        case .all: return true
        case .vpn: return ["BlancVPN","Amnezia","AmneziaWG","WARP","Happ","INCY"].contains(client)
        case .direct: return client == "Без VPN"
        }
    }
}

@MainActor final class Model: ObservableObject {
    @Published var page = Page.test
    @Published var options = Options() {
        didSet {
            store.set(try? JSONEncoder().encode(options),forKey:"options21")
            if options.periodic != oldValue.periodic || options.interval != oldValue.interval || options.energySaving != oldValue.energySaving {
                scheduleNote = ""
                armSchedule()
                if !options.periodic && busy && activeTrigger == .scheduled { stop() }
            }
            if options.notifyChanges != oldValue.notifyChanges { scheduleCheck(after:0) }
            if options.cap != oldValue.cap || options.periodicMode != oldValue.periodicMode { scheduleNote = "" }
        }
    }
    @Published var battery = false
    @Published var issues:[Issue] = [] {
        didSet { store.set(try? JSONEncoder().encode(issues),forKey:"issues21") }
    }
    @Published var exportNote = ""
    @Published var notificationNote = ""
    @Published var allowance = Allowance()
    @Published var nextCheck:Date?
    @Published var scheduleNote = ""
    @Published var expensive = false
    @Published var reachable = true
    @Published var stability = Stability()
    @Published var diagnostic:Diagnostic?
    @Published var responses:[String:Response] = [:]
    @Published var checkedAt:Date?
    var scheduled:Task<Void,Never>?
    var diagnosticTask:Task<Void,Never>?
    var activeTrigger = Trigger.manual
    @Published var loginEnabled = false
    @Published var loginPending = false
    @Published var loginNote = ""
    @Published var route: Exit?
    @Published var clear = false; @Published var showIP = false
    @Published var detected = "Не определён"
    @Published var client = "Авто"
    @Published var label = ""
    @Published var edit = false
    @Published var mode = Mode.full
    @Published var progress:Double = 0
    @Published var refreshing = false
    let make: () -> any Measuring
    let detect: (Exit?) async -> String
    @Published var automaticUpdates = true {
        didSet { store.set(automaticUpdates,forKey:"automaticUpdates"); scheduleUpdate() }
    }
    @Published var checkingUpdates = false
    @Published var updateMessage = ""
    @Published var pendingRelease: (MeterRelease, URL)?
    var updateTimer:Task<Void,Never>?
    let watch:Bool
    let store:UserDefaults
    @Published var result: Reading? {
        didSet {
            if result == nil { resetSamples() }
        }
    }
    @Published var download:[Double] = []
    @Published var upload:[Double] = []
    @Published var latencies:[Double] = []
    @Published var filter = HistoryFilter.all
    func resetSamples() {
        download.removeAll(); upload.removeAll(); latencies.removeAll()
    }
    var visibleRows:[Reading] {
        filter == .all ? history : history.filter { filter.matches($0.client) }
    }
    func resetPanel() {
        showIP = false; edit = false; clear = false
    }
    @Published var message = ""
    @Published var stage = ""
    @Published var history:[Reading] = [] {
        didSet { store.set(try? JSONEncoder().encode(history),forKey:"history") }
    }
    // Independent preference so existing 2.1 Options decode without migration.
    @Published var autoDirect = false {
        didSet {
            store.set(autoDirect,forKey:"autoDirect")
            if !autoDirect && busy && activeTrigger == .change && detected == "Без VPN" { stop() }
        }
    }
    @Published var auto = false {
        didSet {
            store.set(auto,forKey:"auto")
            if !auto { waitingForStability = false }
            if !auto && busy && activeTrigger == .change { stop() }
            if watch && auto != oldValue {
                scheduleCheck(after:0)
            }
        }
    }
    var task: Task<Void,Never>?
    var pending: Task<Void,Never>?
    var waitingForStability = false
    private var lastActivity = Date.distantPast
    var generation = 0
    let monitor = NWPathMonitor()
    var busy:Bool { !stage.isEmpty }
    var best: Reading? {
        visibleRows.lazy.filter { $0.unverified != true && $0.date.timeIntervalSinceNow > -1800 && $0.mode == self.mode && $0.complete }
            .max { ($0.down ?? -$0.ping) < ($1.down ?? -$1.ping) }
    }
    var provider:String { client == "Авто" ? detected : client }
    init(watch:Bool = true, defaults:UserDefaults = .standard,
         make:(() -> any Measuring)? = nil,
         detect:@escaping (Exit?) async -> String = Engine.detect) {
        self.watch = watch
        self.make = make ?? {
            let enabled = (try? JSONDecoder().decode(Options.self,from:defaults.data(forKey:"options21") ?? Data()))?.fallback ?? true
            return Engine(fallback:enabled)
        }
        self.detect = detect
        store = defaults
        _automaticUpdates = Published(initialValue:defaults.object(forKey:"automaticUpdates") as? Bool ?? true)
        // Restore without firing didSet and overwriting the persisted history.
        let saved = (try? JSONDecoder().decode([Reading].self,from:defaults.data(forKey:"history") ?? Data())) ?? []
        _history = Published(initialValue:saved)
        _auto = Published(initialValue:defaults.bool(forKey:"auto"))
        _autoDirect = Published(initialValue:defaults.bool(forKey:"autoDirect"))
        if let data = defaults.data(forKey:"options21"),let saved = try? JSONDecoder().decode(Options.self,from:data) {
            _options = Published(initialValue:saved)
        }
        if let data = defaults.data(forKey:"allowance"),let saved = try? JSONDecoder().decode(Allowance.self,from:data) {
            _allowance = Published(initialValue:saved)
        }
        if let data = defaults.data(forKey:"issues21"),let saved = try? JSONDecoder().decode([Issue].self,from:data) {
            _issues = Published(initialValue:saved)
        }
        guard watch else { return }
        armSchedule()
        scheduleUpdate()
        monitor.pathUpdateHandler = { [weak self] path in
            let connected = path.status == .satisfied
            Task { @MainActor in
                guard let self else { return }
                if self.reachable != connected && self.options.notifyChanges {
                    self.notify("VPN Meter",connected ? "Связь восстановлена" : "Нет подключения к сети")
                }
                self.reachable = connected
                self.expensive = path.isExpensive || path.isConstrained
                if self.paused && self.busy && self.activeTrigger != .manual { self.stop() }
                self.lastActivity = Date()
                self.scheduleCheck(after:self.route == nil ? 0 : Double(self.options.delay), networkEvent:true)
            }
        }
        monitor.start(queue:DispatchQueue(label:"path",qos:.utility))
    }
    deinit {
        updateTimer?.cancel()
        monitor.cancel()
        scheduled?.cancel()
        diagnosticTask?.cancel()
        pending?.cancel()
    }
    // A single cancellable fallback for IP changes without an NWPath notification.
    // Keep the old polling cadence while switching servers, back off when idle.
    func scheduleCheck(after seconds:Double, networkEvent:Bool = false) {
        pending?.cancel()
        pending = nil
        guard watch, (auto || options.notifyChanges || diagnostic != nil || networkEvent), reachable else { return }
        pending = Task(priority:.utility) { [weak self] in
            do { try await Task.sleep(for:.seconds(seconds),tolerance:.milliseconds(250)) }
            catch { return }
            guard let self, !Task.isCancelled, self.reachable else { return }
            self.refresh(background:!networkEvent)
            self.scheduleCheck(after:self.saving ? 90 : (Date().timeIntervalSince(self.lastActivity) < 90 ? 15 : 60))
        }
    }
    func panelOpened() {
        guard watch else { return }
        lastActivity = Date()
        refresh()
        scheduleCheck(after:15)
    }
    @discardableResult
    func update(_ r:Exit, _ name:String) -> Exit.Change {
        let change = route?.change(to:r,client:detected,nextClient:name) ?? .same
        if change == .switched {
            lastActivity = Date()
            stopDiagnostic(clear:true)
            scheduleNote = ""
            if options.notifyChanges && name == "Без VPN" && HistoryFilter.vpn.matches(detected) {
                notify("VPN отключён","Сейчас используется прямое подключение")
            }
            result = nil; label = ""; client = "Авто"; showIP = false; message = ""
        }
        if route != r { route = r }
        if detected != name { detected = name }
        return change
    }
    func refresh(background:Bool = false) {
        guard !busy, !refreshing else { return }
        generation += 1
        let ticket = generation
        refreshing = true
        task = Task {
            defer { if ticket == generation { refreshing = false } }
            let r = try? await make().route()
            guard ticket == generation else { return }
            // Path changes and panel opens always refresh the client. Skip redundant polling.
            if background, !waitingForStability, let previous = route {
                guard let r else { return }
                if previous.ip == r.ip && previous.country == r.country && previous.warp == r.warp {
                    if previous != r { route = r }
                    return
                }
            }
            let name = await detect(r)
            guard ticket == generation else { return }
            if let r {
                let change = update(r,name)
                guard auto else { return }
                if waitingForStability {
                    // A stable observation only rearms the next genuine switch.
                    // It must not trigger a third test for the previous switch.
                    if change != .switched { waitingForStability = false }
                } else if change == .switched {
                    runOnChange()
                }
            } else if route == nil { detected = name }
        }
    }
    func stop() {
        generation += 1
        task?.cancel()
        refreshing = false
        if busy { result = nil }
        stage = ""
        progress = 0
    }
    func reason(_ error:Error) -> String {
        switch error {
        case Failure.http(let code): return "Cloudflare · HTTP \(code)"
        case Failure.backups: return "нет ответа от основного и резервных серверов"
        case Failure.invalid: return "неполный или неверный ответ Cloudflare"
        case URLError.timedOut: return "истекло время ожидания"
        default: return "ошибка сети"
        }
    }
    func run(_ kind:Mode, retry:Bool = true,trigger:Trigger = .manual,confirmed:(Exit?,String)? = nil) {
        stop()
        stopDiagnostic()
        activeTrigger = trigger
        clear = false; edit = false
        waitingForStability = false
        let ticket = generation
        lastActivity = Date()
        let previousMode = mode
        mode = kind
        let plan = kind.plan
        stage = "Подключение"
        progress = 0.05
        result = nil; message = ""
        task = Task {
            defer {
                if ticket == generation {
                    stage = ""; progress = 0
                    if trigger == .scheduled { mode = previousMode }
                }
            }
            do {
                let engine = make()
                let start:Exit?
                let name:String
                if let confirmed { (start,name) = confirmed }
                else {
                    start = try? await engine.route()
                    try Task.checkCancellation()
                    name = await detect(start)
                }
                try Task.checkCancellation()
                if let start { update(start,name) } else { detected = name }
                // VPN may have disconnected between the network event and this fresh trace.
                if trigger == .change && !allowsChangeTest(name) { return }
                let network = watch ? await Task.detached { [alias = options.network] in Reading.networkKey(alias) }.value : nil
                try Task.checkCancellation()
                stage = "Задержка"
                progress = 0.16
                var benchmark = (engine as? Engine)?.source
                let (ping,jitter) = try await engine.latency(plan.probes) { [weak self] point in
                    guard let self, self.generation == ticket else { return }
                    if let source = (engine as? Engine)?.source,source != benchmark {
                        benchmark = source
                        self.latencies.removeAll()
                    }
                    self.latencies.append(point)
                    let span = kind == .latency ? 0.76 : 0.13
                    self.progress = 0.16 + span * Double(self.latencies.count) / Double(plan.probes)
                }
                try Task.checkCancellation()
                var down, up:Double?
                var notes = [String]()
                @MainActor func reading(_ r:Exit?, pending:Bool) -> Reading {
                    Reading(country:r?.country ?? "",node:r?.node ?? "—",client:provider,
                            label:label.trimmingCharacters(in:.whitespacesAndNewlines),
                            mode:kind,
                            ping:ping,jitter:jitter,down:down,up:up,unverified:pending,
                            trigger:trigger,networkKey:network,consistency:Reading.consistency(download),source:(engine as? Engine)?.source)
                }
                result = reading(start,pending:true)
                if plan.downMB > 0 {
                    stage = "Загрузка"; progress = 0.30
                    let began = ProcessInfo.processInfo.systemUptime
                    do {
                        down = try await engine.speed(upload:false,limit:plan.downMB * 1_000_000,seconds:plan.downSeconds) { [weak self] point in
                            guard let self, self.generation == ticket else { return }
                            if let source = (engine as? Engine)?.source,source != benchmark {
                                benchmark = source
                                self.download.removeAll()
                            }
                            self.download.append(point)
                            let elapsed = ProcessInfo.processInfo.systemUptime - began
                            let span = plan.upMB > 0 ? 0.38 : 0.63
                            self.progress = 0.30 + span * min(1,elapsed/plan.downSeconds)
                        }
                    } catch { notes.append("Загрузка · "+reason(error)) }
                    try Task.checkCancellation()
                    result = reading(start,pending:true)
                }
                if plan.upMB > 0 {
                    stage = "Отдача"; progress = 0.68
                    let began = ProcessInfo.processInfo.systemUptime
                    do {
                        up = try await engine.speed(upload:true,limit:plan.upMB * 1_000_000,seconds:plan.upSeconds) { [weak self] point in
                            guard let self, self.generation == ticket else { return }
                            if let source = (engine as? Engine)?.source,source != benchmark {
                                benchmark = source
                                self.upload.removeAll()
                            }
                            self.upload.append(point)
                            let elapsed = ProcessInfo.processInfo.systemUptime - began
                            self.progress = 0.68 + 0.25 * min(1,elapsed/plan.upSeconds)
                        }
                    } catch { notes.append("Отдача · "+reason(error)) }
                    try Task.checkCancellation()
                    result = reading(start,pending:true)
                }
                stage = "Проверка IP"; progress = 0.94
                let end = try? await make().route()
                try Task.checkCancellation()
                let current = await detect(end)
                try Task.checkCancellation()
                let change = start.flatMap { first in
                    end.map { first.change(to:$0,client:name,nextClient:current) }
                }
                let clientSwitched = name != current && name != "Не определён" && current != "Не определён"
                if change == .switched || (change == nil && clientSwitched) {
                    result = nil
                    if let end { update(end,current) }
                    if auto && !allowsChangeTest(current) {
                        waitingForStability = false
                        if end == nil { detected = current; route = nil; client = "Авто"; label = ""; showIP = false }
                        return
                    }
                    if auto && retry && !paused {
                        stage = "Смена сети"
                        try await Task.sleep(nanoseconds:2_500_000_000)
                        if auto && !paused { runOnChange(retry:false); return }
                    }
                    waitingForStability = auto && !retry && trigger != .scheduled
                    message = waitingForStability
                        ? "Сеть менялась дважды. Автоповтор остановлен."
                        : "Подключение изменилось во время теста. Повтори замер."
                    return
                }
                let pending = change == nil
                if pending { notes.append("IP не подтверждён. Замер вне рейтинга.") }
                var row = reading(start ?? end,pending:pending)
                if change == .rotated { row.ipRotated = true }
                if let end { update(end,current) }
                result = row
                message = notes.joined(separator:"  ")
                report(row)
                if let source = row.source { record("Резервный замер · "+source) }
                record(message)
                history = [row] + history.prefix(99)
            } catch {
                guard ticket == generation else { return }
                message = stage+" · "+reason(error)
                record(message)
                result = nil
            }
        }
    }
}
let providers = ["Amnezia","BlancVPN","WARP","AmneziaWG","Happ","INCY","Без VPN","Другой"]
struct Brand {
    let name:String
    var colors:[Color] {
        switch name {
        case "BlancVPN": return [0x62D6FF,0x3283FF,0x455DEB].map(rgb)
        case "Amnezia","AmneziaWG": return [0x74CDBF,0x91BAE2,0x8A72C3,0xF7BD85,0xFA8D24].map(rgb)
        case "Happ": return [0xBD9CFF,0x835FFF].map(rgb)
        case "INCY": return [0x62E7FF,0x347DED,0x715EFF].map(rgb)
        case "WARP": return [0xFFBC52,0xF6821F,0xEF5183].map(rgb)
        case "Без VPN": return [0x41D8BC,0x339AB9].map(rgb)
        default: return [.secondary.opacity(0.42),.secondary.opacity(0.18)]
        }
    }
    func rgb(_ n:Int) -> Color {
        Color(red:Double(n>>16)/255,green:Double(n>>8 & 255)/255,blue:Double(n & 255)/255)
    }
    var gradient:LinearGradient { LinearGradient(colors:colors,startPoint:.topLeading,endPoint:.bottomTrailing) }
    static let icons:[String:NSImage] = ["Blanc","Amnezia","WARP"].reduce(into:[:]) { result,key in
        if let url = Bundle.main.url(forResource:key,withExtension:"png") { result[key] = NSImage(contentsOf:url) }
    }
    @ViewBuilder func badge(_ size:CGFloat = 30) -> some View {
        Group {
            if ["Amnezia","AmneziaWG","BlancVPN","WARP"].contains(name),
               let icon = Self.icons[name == "BlancVPN" ? "Blanc" : name == "WARP" ? "WARP" : "Amnezia"] {
                Image(nsImage:icon).resizable()
            } else if name == "Happ" || name == "INCY" {
                gradient.overlay(Text(name == "Happ" ? "H" : "I").font(.system(size:size*0.58,weight:.bold,design:.rounded)).foregroundStyle(.white))
            } else {
                gradient.overlay(Image(systemName:name == "Без VPN" ? "house.fill" : "network").foregroundStyle(.white).font(.system(size:15,weight:.medium)))
            }
        }.frame(width:size,height:size).clipShape(RoundedRectangle(cornerRadius:size*0.26))
    }
}
