import Foundation

struct Service:Identifiable,Equatable {
    let name,host:String
    var id:String { host }
    static let defaults:[Service] = [
        .init(name:"YouTube",host:"www.youtube.com"), .init(name:"ChatGPT",host:"chatgpt.com"),
        .init(name:"Telegram",host:"telegram.org"), .init(name:"Discord",host:"discord.com"),
        .init(name:"Spotify",host:"open.spotify.com"), .init(name:"GitHub",host:"github.com")
    ]
    static func domain(_ input:String) -> String? {
        var value = input.trimmingCharacters(in:.whitespacesAndNewlines).lowercased()
        if value.hasPrefix("https://") { value.removeFirst(8) }
        if value.hasSuffix("/") { value.removeLast() }
        let parts = value.split(separator:".",omittingEmptySubsequences:false)
        guard parts.count >= 2, value.count <= 253, let suffix = parts.last, suffix.count >= 2,
              suffix.allSatisfy({ $0.isLetter }), !["localhost","local","internal"].contains(String(suffix)),
              parts.allSatisfy({ part in
                  (1...63).contains(part.count) && part.first != "-" && part.last != "-" &&
                  part.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
              }) else { return nil }
        return value
    }
}
struct Response:Equatable {
    let code:Int?
    let ms:Double?
    var success:Bool { code.map { (200..<400).contains($0) } ?? false }
    var text:String {
        guard let code else { return "Нет ответа" }
        guard success else { return "HTTP \(code)" }
        return "\(Int((ms ?? 0).rounded())) мс"
    }
}
struct Probe:Sendable {
    func measure(_ service:Service?, protocols:[AnyClass]? = nil) async -> Response {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        config.timeoutIntervalForResource = 4
        if let protocols { config.protocolClasses = protocols }
        let session = URLSession(configuration:config,delegate:TrafficRecorder.shared,delegateQueue:nil)
        defer { session.invalidateAndCancel() }
        let url = service.map { "https://"+$0.host+"/" } ?? "https://speed.cloudflare.com/__down?bytes=1&r="+UUID().uuidString
        guard let endpoint = URL(string:url) else { return Response(code:nil,ms:nil) }
        var request = URLRequest(url:endpoint)
        request.httpMethod = service == nil ? "GET" : "HEAD"
        let start = ProcessInfo.processInfo.systemUptime
        do {
            let (data,reply) = try await session.data(for:request)
            let elapsed = (ProcessInfo.processInfo.systemUptime-start)*1000
            let code = (reply as? HTTPURLResponse)?.statusCode
            if service == nil && (code != 200 || data.count != 1) { return Response(code:nil,ms:nil) }
            return Response(code:code,ms:elapsed)
        } catch { return Response(code:nil,ms:nil) }
    }
}
struct Stability {
    var start:Date?
    var end:Date?
    var samples:[Double?] = []
    var valid:[Double] { samples.compactMap { $0 } }
    var failures:Int { samples.count-valid.count }
    var mean:Double? { valid.isEmpty ? nil : valid.reduce(0,+)/Double(valid.count) }
    var outages:Int {
        var lost = false, count = 0
        for n in samples {
            if n == nil && !lost { count += 1 }
            lost = n == nil
        }
        return count
    }
}
enum Diagnostic { case stability, sites }

extension Model {
    var services:[Service] { Service.defaults + options.customHosts.map { Service(name:$0,host:$0) } }
    var remaining:Int { max(0,options.cap-allowance.today()) }
    func armSchedule(resuming due:Date? = nil) {
        scheduled?.cancel()
        nextCheck = nil
        guard watch, options.periodic else { return }
        readPower()
        let period = max(60,options.interval*60)*(saving ? 2 : 1)
        // One catch-up at most after wake, once network routes have settled.
        let seconds = due.map { min(period,max(40,Int($0.timeIntervalSinceNow))) } ?? period
        nextCheck = Date().addingTimeInterval(Double(seconds))
        scheduled = Task(priority:.utility) { [weak self] in
            do { try await Task.sleep(for:.seconds(seconds),tolerance:.seconds(8)) } catch { return }
            guard let self,!Task.isCancelled else { return }
            self.armSchedule()
            self.scheduledCheck()
        }
    }
    var paused:Bool { !reachable || (options.avoidExpensive && expensive) }
    func scheduledCheck() {
        guard options.periodic,!paused,!busy,!refreshing,diagnostic == nil,!waitingForStability else { return }
        guard remaining >= options.periodicMode.plan.traffic else { scheduleNote = "Бюджет исчерпан до завтра"; return }
        guard history.first.map({ Date().timeIntervalSince($0.date) > 300 }) ?? true else {
            scheduleNote = "Пропуск · недавно был замер"; return
        }
        // Confirm the current exit before reserving traffic or clearing the last result.
        refreshing = true
        generation += 1
        let ticket = generation
        task = Task {
            defer { if generation == ticket { refreshing = false } }
            let start = try? await make().route()
            guard generation == ticket else { return }
            let name = await detect(start)
            guard generation == ticket,options.periodic,!paused,diagnostic == nil else { return }
            let change = start.map { update($0,name) } ?? .same
            if change == .switched && auto { runOnChange(); return }
            guard HistoryFilter.vpn.matches(name) else { scheduleNote = "Ожидаю подключения VPN"; return }
            let kind = options.periodicMode
            guard allowance.reserve(kind.plan.traffic,limit:options.cap) else { return }
            store.set(try? JSONEncoder().encode(allowance),forKey:"allowance")
            scheduleNote = ""
            run(kind,retry:false,trigger:.scheduled,confirmed:(start,name))
        }
    }
    func allowsChangeTest(_ detectedName:String) -> Bool {
        autoDirect || HistoryFilter.vpn.matches(detectedName)
    }
    func runOnChange(retry:Bool = true) {
        guard auto, !paused, allowsChangeTest(detected) else { return }
        if options.skipRecent, let first = history.first(where:{
            $0.client == provider && $0.country == route?.country && $0.eligible && $0.mode == options.changeMode
        }), Date().timeIntervalSince(first.date) < 300 { return }
        run(options.changeMode,retry:retry,trigger:.change)
    }
    func stopDiagnostic(clear:Bool = false) {
        diagnosticTask?.cancel()
        diagnosticTask = nil
        diagnostic = nil
        if clear { stability = Stability(); responses = [:]; checkedAt = nil }
    }
    func checkSites() {
        guard diagnostic == nil,!busy,reachable else { return }
        responses = [:]
        checkedAt = nil
        diagnostic = .sites
        scheduleCheck(after:15)
        let targets = services
        diagnosticTask = Task {
            await withTaskGroup(of:(String,Response).self) { group in
                for service in targets {
                    group.addTask { (service.host,await Probe().measure(service)) }
                }
                for await (key,reply) in group {
                    if Task.isCancelled { return }
                    responses[key] = reply
                }
            }
            if !Task.isCancelled {
                let failed = responses.values.filter { !$0.success }.count
                if failed > 0 { record("Сервисы · неудачных ответов \(failed) из \(targets.count)") }
                checkedAt = Date(); diagnostic = nil
            }
        }
    }
    func startStability() {
        guard diagnostic == nil,!busy,reachable else { return }
        let duration = options.duration*60
        let start = Date()
        stability = Stability(start:start,end:start.addingTimeInterval(Double(duration)))
        diagnostic = .stability
        scheduleCheck(after:15)
        diagnosticTask = Task {
            let clock = ContinuousClock()
            let end = clock.now.advanced(by:.seconds(duration))
            while !Task.isCancelled && clock.now < end {
                let next = min(end,clock.now.advanced(by:.seconds(5)))
                let response = await Probe().measure(nil)
                guard !Task.isCancelled else { return }
                stability.samples.append(response.ms)
                do { try await clock.sleep(until:next) } catch { return }
            }
            if !Task.isCancelled {
                if stability.failures > 0 { record("Стабильность · сбоев \(stability.failures) из \(stability.samples.count)") }
                diagnostic = nil
            }
        }
    }
}
