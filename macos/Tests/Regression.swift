// Offline regression suite. Run with ./test.sh in Source.
import Foundation
import AppKit
import CryptoKit
private actor Fixture: Measuring {
    var sequence: [Exit?]
    let failure: Bool?
    var probeCount = 0
    var limits = [Int]()
    var durations = [Double]()
    func checkExtended() {
        precondition(probeCount == 21)
        precondition(limits == [192_000_000,48_000_000])
        precondition(durations == [18,12])
    }
    init(_ s:[Exit?], failUpload:Bool? = nil) { sequence = s; failure = failUpload }
    func route() async throws -> Exit {
        guard let next = sequence.removeFirst() else { throw URLError(.timedOut) }
        return next
    }
    func latency(_ count:Int,sample:Sample) async throws -> (Double,Double) { probeCount = count; await sample(31); return (31,4) }
    func speed(upload:Bool,limit:Int,seconds:Double,sample:Sample) async throws -> Double {
        limits.append(limit); durations.append(seconds)
        if failure == upload { throw URLError(.timedOut) }
        await sample(upload ? 5 : 12)
        return upload ? 5 : 12
    }
}
private final class SimulatedCloudflare: URLProtocol {
    static var traces = 0
    static var requests = [Int]()
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        let url = request.url!
        var data = Data()
        var code = 200
        if url.path == "/cdn-cgi/trace" {
            Self.traces += 1
            if Self.traces == 1 {
                client?.urlProtocol(self,didFailWithError:URLError(.timedOut))
                return
            }
            data = Data("ip=192.0.2.1\nloc=RU\ncolo=DME\nwarp=off\n".utf8)
        } else if url.path == "/__down" {
            let size = Int(URLComponents(url:url,resolvingAgainstBaseURL:false)!.queryItems!.first!.value!)!
            Self.requests.append(size)
            if size == 313 { data = Data(repeating:0,count:11) }
            else if size == 315 { return }
            else if size > 1000000 { code = 403 }
            else { data = Data(repeating:0,count:size) }
        }
        let http = HTTPURLResponse(url:url,statusCode:code,httpVersion:nil,headerFields:nil)!
        client?.urlProtocol(self,didReceive:http,cacheStoragePolicy:.notAllowed)
        client?.urlProtocol(self,didLoad:data)
        client?.urlProtocolDidFinishLoading(self)
    }
}
@main struct Regression {
    @MainActor static func main() async throws {
        let key = "VPNMeter.Tests."+UUID().uuidString
        let defaults = UserDefaults(suiteName:key)!
        defer { defaults.removePersistentDomain(forName:key) }
        let firstLaunch = Model(watch:false,defaults:defaults)
        precondition(firstLaunch.automaticUpdates)
        firstLaunch.automaticUpdates = false
        precondition(!Model(watch:false,defaults:defaults).automaticUpdates)
        let signer = Curve25519.Signing.PrivateKey()
        let pub = signer.publicKey.rawRepresentation.base64EncodedString()
        let data = Data("abc".utf8)
        let digest = SHA256.hash(data:data).map { String(format:"%02x",$0) }.joined()
        let sig = try signer.signature(for:Data("VPNMeter-v1\nmacos-arm64\n2.3.0\n3\n".appending(digest).utf8)).base64EncodedString()
        let release = MeterRelease(version:"2.3.0",size:"3",sha256:digest,signature:sig)
        let count = try release.validate(key:pub)
        precondition(count == 3 && release.matches(data) && !release.matches(Data("abd".utf8)))
        precondition((try? release.validate()) == nil)
        precondition((try? MeterRelease(version:"2.4.0",size:"3",sha256:digest,signature:sig).validate(key:pub)) == nil)
        print("PASS update preference, signature, tampering and wrong publisher")
        let a = Exit(ip:"192.0.2.1",country:"RU",node:"DME",warp:false)
        let b = Exit(ip:a.ip,country:a.country,node:"LED",warp:false)
        let c = Exit(ip:"192.0.2.2",country:"CH",node:"ZRH",warp:false)
        @MainActor func build(_ samples:[Exit?],fail:Bool? = nil) -> Model {
            defaults.removePersistentDomain(forName:key)
            let meter = Fixture(samples, failUpload:fail)
            return Model(watch:false,defaults:defaults,make:{meter},detect:{_ in "Без VPN"})
        }
        @MainActor func run(_ model:Model,_ kind:Mode = .full) async {
            model.run(kind)
            await model.task?.value
            await model.task?.value
            precondition(!model.busy)
        }
        precondition(Engine.direct(services:"(Disconnected)",path:" interface: en0"))
        precondition(!Engine.direct(services:"(Connected)",path:"interface: en0"))
        precondition(!Engine.direct(services:"",path:"interface: utun3"))
        precondition(Engine.identify(warp:true,services:"(Connected) org.amnezia.awg",processes:"") == "WARP")
        precondition(Engine.identify(warp:false,services:"(Connected) org.amnezia.awg",processes:"") == "AmneziaWG")
        print("PASS direct, tunnel, WARP, AmneziaWG")
        let happApp = "/Applications/Happ.app/Contents/MacOS/Happ"
        let incyApp = "/Applications/INCY.app/Contents/MacOS/incy"
        precondition(Engine.identify(warp:false,services:"(Connected) cc.incy.network",processes:"") == "INCY")
        precondition(Engine.identify(warp:false,services:"(Connected) Happ",processes:"") == "Happ")
        precondition(Engine.identify(warp:false,services:"(Disconnected) Happ",processes:happApp) == "Не определён")
        precondition(Engine.desktopName("happy coincidence") == nil)
        precondition(Engine.desktopTunnel(happApp,path:"interface: utun1") == "Happ")
        precondition(Engine.desktopTunnel(incyApp,path:"interface: en0") == nil)
        precondition(Engine.desktopTunnel(incyApp+"\n"+happApp,path:"interface: utun0") == nil)
        precondition(Engine.proxyPort(" HTTPSEnable : 1\n HTTPSProxy : localhost\n HTTPSPort : 1234") == 1234)
        precondition(Engine.proxyPort(" HTTPSEnable : 0\n HTTPSProxy : localhost\n HTTPSPort : 1234") == nil)
        let tree = "  42   1 "+incyApp+"\n 56 42 /tmp/xray\n 88 1 "+happApp
        precondition(Engine.proxyName("56\n",tree:tree) == "INCY")
        precondition(Engine.proxyName("88\n",tree:tree) == "Happ")
        precondition(Engine.proxyName("88\n56\n",tree:tree) == nil)
        print("PASS Happ and INCY services, tunnel, local proxy owner, idle and ambiguous clients")
        let transport = Engine(protocols:[SimulatedCloudflare.self])
        let trace = try await transport.route()
        precondition(trace == a && SimulatedCloudflare.traces == 2)
        var samples:[Double] = []
        let measured = try await transport.speed(upload:false,limit:9000000,seconds:1) { samples.append($0) }
        precondition(!samples.isEmpty && samples.allSatisfy { $0 > 0 })
        let requests = SimulatedCloudflare.requests
        precondition(measured > 0 && requests.max()! <= 6000000 && requests.reduce(0,+) <= 9000000)
        precondition(requests.last! <= 1000000)
        print("PASS HTTP trace retry, reduced size and download budget")
        do {
            _ = try await transport.speed(upload:false,limit:313,seconds:1) { _ in }
            preconditionFailure("A truncated block was accepted")
        } catch Failure.invalid {}
        let stalled = Task { try await transport.speed(upload:false,limit:315,seconds:1) { _ in } }
        try await Task.sleep(for:.milliseconds(80))
        stalled.cancel()
        do { _ = try await stalled.value; preconditionFailure("Stop did not cancel") }
        catch is CancellationError {}
        catch let error as URLError where error.code == .cancelled {}
        print("PASS byte count validation and cancellation mid-transfer")
        let home = build([a,b])
        await run(home)
        precondition(home.best?.down == 12 && home.best?.up == 5 && home.history.count == 1)
        precondition(home.download == [12] && home.upload == [5] && home.latencies == [31])
        home.filter = .vpn
        precondition(home.best == nil && home.visibleRows.isEmpty)
        home.history[0].client = "WARP"
        precondition(home.best?.client == "WARP" && home.visibleRows.count == 1)
        home.filter = .direct
        precondition(home.best == nil && home.visibleRows.isEmpty)
        home.update(c, "BlancVPN")
        precondition(home.download.isEmpty && home.result == nil)
        print("PASS graph data, filters, cleared on IP change")
        let restored = Model(watch:false,defaults:defaults)
        precondition(restored.history.first?.id == home.history.first?.id)
        print("PASS same IP, different node, history reload")
        for pair:[Exit?] in [[a,nil],[nil,a],[nil,nil]] {
            let m = build(pair)
            await run(m)
            precondition(m.history.count == 1 && m.history[0].unverified == true && m.result?.down == 12 && m.result?.up == 5 && m.best == nil)
        }
        print("PASS entering, leaving and double trace timeout")
        let change = build([a,c])
        await run(change)
        precondition(change.history.isEmpty && change.result == nil)
        let retry = build([a,c,c,c])
        retry.autoDirect = true
        retry.auto = true
        await run(retry)
        precondition(retry.history.count == 1 && retry.history[0].node == "ZRH")
        print("PASS IP change and automatic restart")
        let same = Fixture([b])
        let idle = Model(watch:false,defaults:defaults,make:{same},detect:{_ in preconditionFailure("Unneeded VPN lookup")})
        idle.route = a; idle.auto = true
        idle.refresh(background:true)
        await idle.task?.value
        precondition(idle.route == b && !idle.busy && !idle.refreshing)
        print("PASS unchanged IP skips repeated client detection")
        let auto = build([c,c,c])
        auto.autoDirect = true
        auto.route = a; auto.auto = true; auto.mode = .extended
        auto.refresh(background:true)
        await auto.task?.value
        await auto.task?.value
        precondition(auto.history.first?.mode == .full && auto.result?.up == 5)
        print("PASS automatic full measurement")
        for upload in [true,false] {
            let m = build([a,a],fail:upload)
            await run(m)
            precondition(m.result?.ping == 31 && m.history.count == 1)
            precondition(upload ? m.result?.down == 12 : m.result?.up == 5)
        }
        precondition(Mode.allCases == [.latency,.quick,.full,.extended])
        precondition(Mode.extended.plan.traffic == 240 && Mode.full.plan.traffic == 80)
        let meter = Fixture([a,a])
        let extended = Model(watch:false,defaults:defaults,make:{meter},detect:{_ in "WARP"})
        await run(extended,.extended)
        await meter.checkExtended()
        precondition(extended.result?.complete == true && extended.best?.mode == .extended)
        let saved = Model(watch:false,defaults:defaults)
        precondition(saved.history.first?.mode == .extended)
        let failed = build([a,a],fail:true)
        await run(failed,.extended)
        precondition(failed.best == nil && failed.result?.down == 12 && failed.result?.complete == false)
        print("PASS extended 21 probes, 18 + 12 seconds, 240 MB, history and ranking")
        // Simulate two Swiss exits with independent IPv4 / IPv6 and colo changes.
        let ch2 = Exit(ip:"2001:db8::42",country:"CH",node:"GVA",warp:false)
        let ch3 = Exit(ip:"203.0.113.8",country:"CH",node:"ZRH",warp:false)
        let de = Exit(ip:"192.0.2.3",country:"DE",node:"FRA",warp:false)
        let warp = Exit(ip:c.ip,country:"CH",node:"ZRH",warp:true)
        let blanc = "BlancVPN"
        precondition(c.change(to:ch2,client:blanc,nextClient:blanc) == .rotated)
        precondition(c.change(to:ch3,client:blanc,nextClient:blanc) == .rotated)
        precondition(c.change(to:warp,client:blanc,nextClient:blanc) == .switched)
        precondition(c.change(to:de,client:blanc,nextClient:blanc) == .switched)
        precondition(c.change(to:c,client:blanc,nextClient:"Без VPN") == .switched)
        precondition(c.change(to:ch3,client:"Amnezia",nextClient:"Amnezia") == .switched)
        @MainActor func blancModel(_ seq:[Exit?]) -> Model {
            defaults.removePersistentDomain(forName:key)
            let service = Fixture(seq)
            let model = Model(watch:false,defaults:defaults,make:{service},detect:{_ in "BlancVPN"})
            model.auto = true
            return model
        }
        @MainActor func poll(_ model:Model, background:Bool = true) async {
            model.refresh(background:background)
            await model.task?.value
            await model.task?.value
            precondition(!model.busy && !model.refreshing)
        }
        let homeOff = build([a,a,a])
        homeOff.auto = true
        homeOff.update(c,"BlancVPN")
        precondition(!homeOff.autoDirect)
        await poll(homeOff,background:false)
        precondition(homeOff.detected == "Без VPN" && homeOff.history.isEmpty && homeOff.result == nil)
        await run(homeOff)
        precondition(homeOff.history.count == 1 && homeOff.result?.trigger == .manual)
        let homeOn = build([a,a,a])
        homeOn.auto = true
        homeOn.autoDirect = true
        homeOn.update(c,"WARP")
        await poll(homeOn,background:false)
        precondition(homeOn.history.count == 1 && homeOn.result?.trigger == .change)
        precondition(Model(watch:false,defaults:defaults).autoDirect)
        homeOn.autoDirect = false
        let restarted = Model(watch:false,defaults:defaults)
        precondition(!restarted.autoDirect && restarted.auto)
        print("PASS home switch opt-in, manual home test and stored preferences")
        for client in ["BlancVPN","Amnezia","AmneziaWG","WARP","Happ","INCY"] {
            defaults.removePersistentDomain(forName:key)
            let service = Fixture([c,c,c])
            let switched = Model(watch:false,defaults:defaults,make:{service},detect:{_ in client})
            switched.auto = true
            switched.update(a,"Без VPN")
            await poll(switched,background:false)
            precondition(switched.history.count == 1 && switched.result?.trigger == .change && switched.result?.client == client)
        }
        print("PASS VPN auto-start for BlancVPN, Amnezia, AmneziaWG, Happ, INCY and WARP")
        defaults.removePersistentDomain(forName:key)
        let during = Fixture([c,a])
        let midTest = Model(watch:false,defaults:defaults,make:{during},detect:{ route in route == c ? "BlancVPN" : "Без VPN" })
        midTest.auto = true
        await run(midTest)
        precondition(midTest.history.isEmpty && midTest.detected == "Без VPN" && !midTest.busy)
        let before = Fixture([c,a])
        let race = Model(watch:false,defaults:defaults,make:{before},detect:{ route in route == c ? "Amnezia" : "Без VPN" })
        race.auto = true
        race.update(a,"Без VPN")
        await poll(race,background:false)
        let probes = await before.probeCount
        precondition(probes == 0 && race.detected == "Без VPN" && race.history.isEmpty)
        let atTimer = build([a])
        atTimer.auto = true
        atTimer.update(c,"Amnezia")
        atTimer.scheduledCheck()
        await atTimer.task?.value
        await atTimer.task?.value
        precondition(atTimer.history.isEmpty && atTimer.remaining == 240 && !atTimer.busy)
        print("PASS no home retry on disconnect during test, fresh trace or scheduler")
        let series = (0..<60).map { [ch3,c,ch2][$0 % 3] }
        let rotation = blancModel([c,ch2] + series)
        rotation.update(ch3,blanc)
        rotation.label = "Цюрих"
        await run(rotation,.extended)
        let row = rotation.history.first!
        precondition(row.ipRotated == true && row.client == blanc && row.label == "Цюрих")
        precondition(rotation.best?.id == row.id && rotation.message.isEmpty && rotation.route == ch2)
        for (i,item) in series.enumerated() {
            await poll(rotation,background:i % 2 == 0)
            precondition(rotation.route == item && rotation.result?.id == row.id)
            precondition(rotation.history.count == 1 && rotation.label == "Цюрих")
            precondition(rotation.download == [12] && rotation.upload == [5])
        }
        let original = defaults.data(forKey:"history")
        let reload = Model(watch:false,defaults:defaults)
        precondition(defaults.data(forKey:"history") == original && reload.auto)
        precondition(reload.history.first?.ipRotated == true)
        let stored = String(decoding:defaults.data(forKey:"history")!,as:UTF8.self)
        precondition(!stored.contains(c.ip) && !stored.contains(ch2.ip))
        print("PASS 60 alternating Swiss IPs, one saved and ranked test, graph and label intact")
        let switchCountry = blancModel([de,de,de])
        switchCountry.update(c,blanc)
        switchCountry.label = "Цюрих"
        await poll(switchCountry)
        precondition(switchCountry.history.count == 1 && switchCountry.result?.country == "DE")
        precondition(switchCountry.result?.mode == .full && switchCountry.label.isEmpty)
        let disabled = blancModel([c,ch2])
        disabled.auto = false
        await run(disabled,.quick)
        precondition(disabled.result?.ipRotated == true && disabled.result?.mode == .quick)
        let disconnected = Fixture([c,c])
        var clients = [blanc,"Без VPN"]
        let mix = Model(watch:false,defaults:defaults,make:{disconnected},detect:{_ in clients.removeFirst()})
        mix.auto = false
        mix.client = blanc
        let initialCount = mix.history.count
        await run(mix)
        precondition(mix.history.count == initialCount && mix.result == nil && mix.detected == "Без VPN")
        let realSwitch = blancModel([c,de,de,de])
        await run(realSwitch)
        precondition(realSwitch.history.count == 1 && realSwitch.best?.country == "DE")
        print("PASS country switch, manual rotation, disconnect with same IP, automatic restart")
        let churn = blancModel([c,de,de,c, de,c,ch2,ch3,c, de,de,de])
        await run(churn)
        precondition(churn.history.isEmpty && !churn.message.isEmpty)
        for _ in 0..<5 { await poll(churn) }
        precondition(churn.history.isEmpty && churn.result == nil)
        await poll(churn)
        precondition(churn.history.count == 1 && churn.best?.country == "DE")
        print("PASS repeated network changes stop at one retry and rearm on stability")
        let cancel = build([a,a])
        cancel.run(.full)
        cancel.stop()
        await cancel.task?.value
        precondition(cancel.history.isEmpty && !cancel.busy)
        for mode in Mode.allCases {
            let m = build([a,a])
            await run(m,mode)
            precondition(m.history.first?.mode == mode)
        }
        print("PASS partial transfer, cancellation and manual modes")
        let menu = build([a,a])
        menu.mode = .latency
        menu.startFromMenuBar()
        let firstRun = menu.generation
        menu.startFromMenuBar()
        precondition(menu.mode == .full && menu.generation == firstRun && menu.menuReading.text == "…")
        menu.stage = "Загрузка"; menu.download = [8.41]
        precondition(menu.menuReading == ("↓ 8,41 МБ/с",false))
        menu.stage = "Отдача"; menu.upload = [1.75]
        precondition(menu.menuReading == ("↑ 1,75 МБ/с",false))
        await menu.task?.value
        precondition(menu.history.count == 1 && menu.menuReading == ("12,00 МБ/с",true))
        print("PASS menu bar start, duplicate click, live values and bold final download")
        let widget = build([a,a])
        _ = NSApplication.shared
        let host = Desktop(model:widget)
        host.startListener()
        precondition(host.source != nil)
        defer {
            host.source?.cancel()
            if let folder = MeterStore.base { try? FileManager.default.removeItem(at:folder) }
        }
        _ = try await MeterIntent("auto-on").perform()
        precondition(widget.auto && MeterStore.read()?.auto == true)
        _ = try await MeterIntent("Расширенный").perform()
        await widget.task?.value
        host.publish()
        let state = MeterStore.read()!
        precondition(state.mode == "Расширенный" && state.download == 12 && state.upload == 5)
        precondition(state.recent.count == 1 && state.downSamples == [12] && state.upSamples == [5])
        precondition(!String(decoding:try! JSONEncoder().encode(state),as:UTF8.self).contains(a.ip))
        widget.stage = "Загрузка"
        _ = try await MeterIntent("stop").perform()
        precondition(!widget.busy && MeterStore.read()?.current == nil)
        _ = try await MeterIntent("auto-off").perform()
        precondition(!widget.auto && MeterStore.read()?.auto == false)
        let stale = WidgetCommand(date:Date().addingTimeInterval(-60),action:"auto-on")
        try JSONEncoder().encode(stale).write(to:MeterStore.directory!.appendingPathComponent(stale.id.uuidString+".json"),options:.atomic)
        host.processCommands()
        precondition(!widget.auto)
        print("PASS widget AppIntent, file watcher, response, snapshots, stop, stale actions and IP privacy")
        let scheduledMeter = blancModel([c,ch2])
        scheduledMeter.auto = false
        scheduledMeter.scheduledCheck()
        scheduledMeter.scheduledCheck()
        await scheduledMeter.task?.value
        await scheduledMeter.task?.value
        precondition(scheduledMeter.history.count == 1 && scheduledMeter.result?.mode == .quick)
        precondition(scheduledMeter.result?.trigger == .scheduled && scheduledMeter.remaining == 216)
        scheduledMeter.scheduledCheck()
        precondition(!scheduledMeter.refreshing && scheduledMeter.remaining == 216)
        let savedSchedule = Model(watch:false,defaults:defaults)
        precondition(savedSchedule.remaining == 216)
        var budget = Allowance()
        for _ in 0..<10 { precondition(budget.reserve(24,limit:240)) }
        precondition(!budget.reserve(24,limit:240))
        precondition(budget.reserve(24,limit:240,now:Date().addingTimeInterval(86400)) && budget.used == 24)
        let noVPN = build([a])
        noVPN.scheduledCheck()
        await noVPN.task?.value
        precondition(noVPN.history.isEmpty && noVPN.remaining == 240)
        let skip = build([])
        skip.expensive = true
        skip.scheduledCheck()
        precondition(!skip.refreshing)
        skip.expensive = false
        skip.diagnostic = .stability
        skip.scheduledCheck()
        precondition(!skip.refreshing)
        skip.stopDiagnostic()
        skip.options.periodic = false
        skip.scheduledCheck()
        precondition(!skip.refreshing)
        skip.options.periodic = true
        skip.allowance = Allowance(used:240)
        skip.scheduledCheck()
        precondition(!skip.refreshing)
        skip.battery = true
        precondition(skip.saving)
        skip.options.energySaving = false
        precondition(!skip.saving)
        print("PASS periodic VPN-only, deduplication, expensive paths, energy, budget persistence and daily reset")
        let ranks = build([])
        func sampleRow(_ provider:String,_ mb:Double,_ ping:Double,_ delay:Double = 0) -> Reading {
            Reading(date:Date().addingTimeInterval(-delay),country:"CH",node:"ZRH",client:provider,label:"",mode:.full,ping:ping,jitter:8,down:mb,up:4)
        }
        var invalid = sampleRow("Amnezia",100,10)
        invalid.unverified = true
        let fast = sampleRow("BlancVPN",20,150)
        let lowLatency = sampleRow("WARP",10,50)
        let base = sampleRow("Без VPN",25,30)
        ranks.history = [invalid,fast,lowLatency,sampleRow("BlancVPN",30,50,200),base,sampleRow("AmneziaWG",27,12,90000)]
        ranks.options.profile = .games
        precondition(ranks.ranking(.full).map(\.id) == [lowLatency.id,fast.id])
        ranks.options.profile = .downloads
        precondition(ranks.ranking(.full).first?.id == fast.id && ranks.ranking(.quick).isEmpty)
        precondition(ranks.baseline(fast)?.id == base.id)
        var different = fast
        different.networkKey = "other"
        precondition(ranks.baseline(different) == nil && ranks.baseline(invalid) == nil)
        precondition(Reading.consistency([5,4,4,4]) == 1 && Reading.consistency([5,10,1])! < 0.3)
        precondition(HistoryCSV.escaped("=2+3") == "\"'=2+3\"" && HistoryCSV.escaped("a\"b") == "\"a\"\"b\"")
        precondition(!HistoryCSV.encode([different]).contains("other"))
        print("PASS ranking, latest result per VPN, profile, network baseline, variation, safe CSV")
        let stats = Stability(samples:[30,nil,nil,60,nil,90])
        precondition(stats.mean == 60 && stats.outages == 2 && stats.failures == 3)
        precondition(Service.domain("https://GitHub.com/") == "github.com")
        for bad in ["http://test.org","127.0.0.1","foo.local","foo.org:443","foo.org/a","person@host.com"] {
            precondition(Service.domain(bad) == nil)
        }
        precondition(Response(code:302,ms:10).success && !Response(code:403,ms:10).success)
        let serviceReply = await Probe().measure(Service.defaults[0],protocols:[SimulatedCloudflare.self])
        precondition(serviceReply.success)
        let probe = await Probe().measure(nil,protocols:[SimulatedCloudflare.self])
        precondition(probe.success && probe.ms != nil)
        var traffic = Traffic()
        traffic.add(100,20)
        traffic.add(13,40)
        precondition(traffic.received == 113 && traffic.sent == 60)
        traffic.add(10,30,now:Date().addingTimeInterval(86400))
        precondition(traffic.received == 10 && traffic.sent == 30)
        for i in 0..<40 { ranks.record("HTTP "+String(400+i)) }
        precondition(ranks.issues.count == 30 && ranks.issues.first?.message == "HTTP 439")
        print("PASS stability gaps, domains, HTTPS status codes, traffic counters and log retention")
        let alternate = Engine(protocols:[RelayFixture.self],fallback:true)
        _ = try await alternate.latency(2) { _ in }
        precondition(alternate.source == "LibreSpeed · AMS")
        _ = try await alternate.speed(upload:false,limit:2500000,seconds:1) { _ in }
        _ = try await alternate.speed(upload:true,limit:600000,seconds:1) { _ in }
        precondition(RelayFixture.downloaded == 2*1048576)
        let lateFail = Engine(protocols:[RelayFixture.self],fallback:true)
        RelayFixture.downloaded = 0
        _ = try await lateFail.speed(upload:false,limit:2200000,seconds:1) { _ in }
        precondition(RelayFixture.downloaded == 1048576)
        print("PASS primary outage, two backup hosts, fallback constrained by remaining budget")
    }
}
private final class RelayFixture: URLProtocol {
    static var downloaded = 0
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        let url = request.url!
        var bytes = 0
        if url.host == "speed.cloudflare.com" || (url.host == Relay.frankfurt.rawValue && url.lastPathComponent == "empty.php") {
            client?.urlProtocol(self,didFailWithError:URLError(.cannotConnectToHost))
            return
        }
        if url.lastPathComponent == "garbage.php" {
            bytes = Int(URLComponents(url:url,resolvingAgainstBaseURL:false)!.queryItems!.first!.value!)!*1048576
            Self.downloaded += bytes
        }
        let response = HTTPURLResponse(url:url,statusCode:200,httpVersion:nil,headerFields:nil)!
        client?.urlProtocol(self,didReceive:response,cacheStoragePolicy:.notAllowed)
        client?.urlProtocol(self,didLoad:Data(repeating:0,count:bytes))
        client?.urlProtocolDidFinishLoading(self)
    }
}
