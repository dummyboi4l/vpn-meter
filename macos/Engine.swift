import Foundation
import os

struct Exit: Equatable {
    let ip, country, node: String
    let warp: Bool
    enum Change { case same, rotated, switched }

    // A Cloudflare data center is not a VPN location. Compare the detected
    // clients, never a user-entered label. BlancVPN may rotate its egress IP.
    func change(to other:Exit, client:String, nextClient:String) -> Change {
        guard country == other.country, warp == other.warp, client == nextClient else {
            return .switched
        }
        if ip == other.ip { return .same }
        if client == "BlancVPN" && !warp && !["XX","T1"].contains(country) {
            return .rotated
        }
        return .switched
    }
}
enum Mode: String, CaseIterable, Codable {
    case latency = "Задержка", quick = "Быстрый", full = "Полный", extended = "Расширенный"

    struct Plan {
        let probes:Int
        let downSeconds, upSeconds:Double
        let downMB, upMB:Int
        var traffic:Int { downMB + upMB }
    }
    var plan:Plan {
        switch self {
        case .latency: return Plan(probes:5, downSeconds:0, upSeconds:0, downMB:0, upMB:0)
        case .quick: return Plan(probes:5, downSeconds:3, upSeconds:0, downMB:24, upMB:0)
        case .full: return Plan(probes:11, downSeconds:6, upSeconds:4, downMB:64, upMB:16)
        case .extended: return Plan(probes:21, downSeconds:18, upSeconds:12, downMB:192, upMB:48)
        }
    }
}
struct Reading: Identifiable, Codable {
    var id = UUID()
    var date = Date()
    let country, node: String
    var client: String
    let label: String
    let mode: Mode
    let ping, jitter: Double
    let down, up: Double?
    // nil for records saved by older versions.
    var unverified: Bool? = nil
    var ipRotated: Bool? = nil
    var trigger:Trigger? = nil
    var networkKey:String? = nil
    var consistency:Double? = nil
    var source:String? = nil
    var complete:Bool {
        (mode.plan.downMB == 0 || down != nil) && (mode.plan.upMB == 0 || up != nil)
    }
}
enum Failure: Error { case invalid, http(Int), backups }
typealias Sample = @MainActor @Sendable (Double) -> Void
protocol Measuring: Sendable {
    func route() async throws -> Exit
    func latency(_ count:Int, sample:Sample) async throws -> (Double,Double)
    func speed(upload:Bool, limit:Int, seconds:Double, sample:Sample) async throws -> Double
}
// Only the received byte count is needed for a download. Keep the payload
// out of Swift and validate the native counter after the request completes.
private final class ByteCounter:NSObject, URLSessionDataDelegate {
    typealias Completion = AsyncThrowingStream<(Int,URLResponse),Error>
    private let sink:Completion.Continuation
    func urlSession(_ session:URLSession,task:URLSessionTask,didFinishCollecting metrics:URLSessionTaskMetrics) {
        TrafficRecorder.shared.urlSession(session,task:task,didFinishCollecting:metrics)
    }
    func urlSession(_ session:URLSession,task:URLSessionTask,willPerformHTTPRedirection response:HTTPURLResponse,
                    newRequest request:URLRequest,completionHandler:@escaping (URLRequest?)->Void) {
        completionHandler(nil)
    }
    init(_ sink:Completion.Continuation) { self.sink = sink }
    func urlSession(_ session:URLSession, task:URLSessionTask, didCompleteWithError error:Error?) {
        if let error { sink.finish(throwing:error) }
        else if let response = task.response { sink.yield((Int(task.countOfBytesReceived),response)); sink.finish() }
        else { sink.finish(throwing:Failure.invalid) }
    }
}

final class Engine: Measuring {
    let session: URLSession
    let backup = OSAllocatedUnfairLock<Relay?>(initialState:nil)
    let fallback:Bool
    var source:String? { backup.withLock { $0?.label } }
    init(protocols:[AnyClass]? = nil,fallback:Bool = false) {
        self.fallback = fallback
        let c = URLSessionConfiguration.ephemeral
        if let protocols { c.protocolClasses = protocols }
        c.urlCache = nil
        c.timeoutIntervalForRequest = 6
        c.timeoutIntervalForResource = 10
        c.httpShouldSetCookies = false
        session = URLSession(configuration:c)
    }
    deinit { session.invalidateAndCancel() }
    private func request(_ path:String, body: Data? = nil) -> URLRequest {
        let sep = path.contains("?") ? "&" : "?"
        var req = URLRequest(url:URL(string:"https://speed.cloudflare.com/"+path+sep+"r="+UUID().uuidString)!)
        if path == "cdn-cgi/trace" { req.timeoutInterval = 3 }
        req.setValue("identity", forHTTPHeaderField:"Accept-Encoding")
        if let body {
            req.httpMethod = "POST"
            req.httpBody = body
            req.setValue("application/octet-stream", forHTTPHeaderField:"Content-Type")
        }
        return req
    }
    private func validate(_ response:URLResponse) throws {
        guard let http = response as? HTTPURLResponse,
              http.url?.host == "speed.cloudflare.com" else { throw Failure.invalid }
        guard (200...299).contains(http.statusCode) else { throw Failure.http(http.statusCode) }
        guard http.mimeType != "text/html" else { throw Failure.invalid }
    }
    private func fetch(_ path:String, body:Data? = nil) async throws -> Data {
        try Task.checkCancellation()
        let (data,response) = try await session.data(for:request(path,body:body),delegate:TrafficRecorder.shared)
        try validate(response)
        return data
    }
    private func download(_ bytes:Int) async throws {
        try Task.checkCancellation()
        let task = session.dataTask(with:request("__down?bytes=\(bytes)"))
        let (stream,sink) = ByteCounter.Completion.makeStream()
        task.delegate = ByteCounter(sink)
        sink.onTermination = { [weak task] reason in
            if case .cancelled = reason { task?.cancel() }
        }
        task.resume()
        var results = stream.makeAsyncIterator()
        guard let (count,response) = try await results.next() else { throw CancellationError() }
        try Task.checkCancellation()
        try validate(response)
        guard count == bytes else { throw Failure.invalid }
    }
    func route() async throws -> Exit {
        do { return try await trace() }
        catch let e as URLError where [.timedOut,.networkConnectionLost,.cannotConnectToHost].contains(e.code) {
            try await Task.sleep(nanoseconds:300_000_000)
            return try await trace()
        }
    }
    private func trace() async throws -> Exit {
        let s = String(decoding:try await fetch("cdn-cgi/trace"),as:UTF8.self)
        var info = [String:String]()
        for line in s.split(separator:"\n") {
            let a = line.split(separator:"=",maxSplits:1)
            if a.count == 2 { info[String(a[0])] = String(a[1]) }
        }
        guard let ip = info["ip"], let country = info["loc"], let node = info["colo"], !ip.isEmpty, country.count == 2, !node.isEmpty else { throw Failure.invalid }
        return Exit(ip:ip,country:country,node:node,warp:["on","plus"].contains(info["warp"] ?? ""))
    }
    func latency(_ count:Int, sample:Sample) async throws -> (Double,Double) {
        do { return try await primaryLatency(count,sample:sample) }
        catch {
            try Task.checkCancellation()
            guard fallback else { throw error }
            return try await relayLatency(count,sample:sample)
        }
    }
    private func primaryLatency(_ count:Int,sample:Sample) async throws -> (Double,Double) {
        var samples = [Double]()
        var retries = 1
        while samples.count < count {
            let start = ProcessInfo.processInfo.systemUptime
            do {
                guard try await fetch("__down?bytes=1").count == 1 else { throw Failure.invalid }
            } catch let e as URLError where e.code == .networkConnectionLost || e.code == .timedOut {
                if retries == 0 {
                    if samples.count >= 3 { break }
                    throw e
                }
                retries -= 1
                continue
            }
            samples.append((ProcessInfo.processInfo.systemUptime-start)*1000)
            await sample(samples[samples.count - 1])
            if samples.count < count { try await Task.sleep(nanoseconds:70_000_000) }
        }
        let differences = zip(samples,samples.dropFirst()).map { abs($0-$1) }
        return (samples.sorted()[samples.count/2],differences.reduce(0,+)/Double(differences.count))
    }
    func speed(upload:Bool, limit:Int, seconds:Double, sample:Sample) async throws -> Double {
        if backup.withLock({ $0 != nil }) {
            return try await relaySpeed(upload:upload,limit:limit,seconds:seconds,sample:sample)
        }
        var budget = limit
        do { return try await primarySpeed(upload:upload,budget:&budget,seconds:seconds,sample:sample) }
        catch {
            try Task.checkCancellation()
            guard fallback && budget >= (upload ? 256000 : 1048576) else { throw error }
            return try await relaySpeed(upload:upload,limit:budget,seconds:seconds,sample:sample)
        }
    }
    private func primarySpeed(upload:Bool,budget:inout Int,seconds:Double,sample:Sample) async throws -> Double {
        let clock = ProcessInfo.processInfo
        let start = clock.systemUptime
        var total = 0
        var size = upload ? 128000 : 256000
        var ceiling = upload ? 4000000 : 6000000
        var reduced = false
        var measured = 0.0
        var payload = Data()
        repeat {
            let before = clock.systemUptime
            let n = min(size,budget)
            budget -= n
            do {
                if upload {
                    if payload.count < n { payload = Data(repeating:17,count:n) }
                    _ = try await fetch("__up",body:payload.prefix(n))
                } else {
                    try await download(n)
                }
            } catch Failure.http(let code) where (code == 403 || code == 413) && n > 256000 && !reduced {
                // One smaller request only. Do not retry rate limits or count rejected bytes.
                reduced = true
                ceiling = min(1000000, n / 2)
                size = ceiling
                continue
            } catch let e as URLError where [.timedOut,.networkConnectionLost].contains(e.code) {
                try Task.checkCancellation()
                // Do not include an interrupted block or its duration in the estimate.
                if total >= 1000000 { break }
                guard !reduced && budget > 0 else { throw e }
                reduced = true
                ceiling = 128000
                size = ceiling
                continue
            }
            let elapsed = max(0.001,clock.systemUptime-before)
            measured += elapsed
            total += n
            await sample(Double(n)/1_000_000/elapsed)
            size = max(64000,min(ceiling,Int(Double(n)*0.85/elapsed)))
        } while budget > 0 && (total == 0 || clock.systemUptime-start < seconds)
        guard total > 0 else { throw Failure.invalid }
        return Double(total)/1_000_000/max(0.001,measured)
    }
    static func identify(warp:Bool, services:String, processes:String) -> String {
        if warp { return "WARP" }
        for line in services.lowercased().split(separator:"\n") where line.contains("(connected)") {
            if line.contains("blancvpn") { return "BlancVPN" }
            if line.contains("org.amnezia.awg") { return "AmneziaWG" }
            if line.contains("amnezia") { return "Amnezia" }
        }
        let root = "/Applications/AmneziaVPN.app/Contents/MacOS/"
        if processes.split(separator:"\n").contains(where: { line in
            ["tun2socks","amneziawg-go","openvpn"].contains { line == root + $0 }
        }) { return "Amnezia" }
        return "Не определён"
    }
    static func direct(services:String,path:String) -> Bool {
        !services.contains("(Connected)") && path.contains("interface: en")
    }
    static func detect(_ route:Exit?) async -> String {
        await Task.detached {
            func read(_ path:String,_ args:[String]) -> String {
                let p = Process(), pipe = Pipe()
                p.executableURL = URL(fileURLWithPath:path)
                p.arguments = args
                p.standardOutput = pipe
                guard (try? p.run()) != nil else { return "" }
                return String(decoding:pipe.fileHandleForReading.readDataToEndOfFile(),as:UTF8.self)
            }
            if route?.warp == true { return "WARP" }
            let services = read("/usr/sbin/scutil",["--nc","list"])
            let name = identify(warp:route?.warp == true,services:services,processes:"")
            if name != "Не определён" { return name }
            let active = identify(warp:false,services:"",processes:read("/bin/ps",["-axo","comm="]))
            if active != "Не определён" { return active }
            // Local route lookup only. Unknown tunnels must not be marked as direct.
            let path = read("/sbin/route",["-n","get","1.1.1.1"])
            return direct(services:services,path:path) ? "Без VPN" : "Не определён"
        }.value
    }
}
