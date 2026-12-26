import Foundation
import IOKit.ps
import os

struct Traffic:Codable {
    var date = Date()
    var received:Int64 = 0
    var sent:Int64 = 0
    mutating func add(_ down:Int64,_ up:Int64,now:Date = Date()) {
        if !Calendar.current.isDate(date,inSameDayAs:now) { self = Traffic(date:now) }
        received += max(0,down)
        sent += max(0,up)
    }
}
final class TrafficRecorder:NSObject,URLSessionTaskDelegate,Sendable {
    static let shared = TrafficRecorder()
    private let amounts = OSAllocatedUnfairLock(initialState:(try? JSONDecoder().decode(Traffic.self,from:UserDefaults.standard.data(forKey:"transfer21") ?? Data())) ?? Traffic())
    var today:Traffic {
        amounts.withLock { Calendar.current.isDateInToday($0.date) ? $0 : Traffic() }
    }
    func urlSession(_ session:URLSession,task:URLSessionTask,didFinishCollecting metrics:URLSessionTaskMetrics) {
        let down = metrics.transactionMetrics.reduce(Int64(0)) { $0 + max(0,$1.countOfResponseBodyBytesReceived) }
        let up = metrics.transactionMetrics.reduce(Int64(0)) { $0 + max(0,$1.countOfRequestBodyBytesSent) }
        amounts.withLock {
            $0.add(max(down,task.countOfBytesReceived),max(up,task.countOfBytesSent))
            #if !TESTING
            UserDefaults.standard.set(try? JSONEncoder().encode($0),forKey:"transfer21")
            #endif
        }
    }
    func urlSession(_ session:URLSession,task:URLSessionTask,willPerformHTTPRedirection response:HTTPURLResponse,
                    newRequest request:URLRequest,completionHandler:@escaping (URLRequest?)->Void) {
        completionHandler(nil)
    }
}
struct Issue:Codable,Identifiable {
    var id = UUID()
    var date = Date()
    var message:String
}
extension Model {
    var saving:Bool { options.energySaving && battery }
    func readPower() {
        guard watch,let snapshot = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let current = IOPSGetProvidingPowerSourceType(snapshot)?.takeUnretainedValue() else { return }
        let value = (current as String) == "Battery Power"
        if value != battery { battery = value }
    }
    func record(_ text:String) {
        guard !text.isEmpty else { return }
        // Only fixed internal descriptions and HTTP status codes, no URLs, IPs or user labels.
        issues = [Issue(message:text)]+issues.prefix(29)
    }
}
enum Relay:String,CaseIterable {
    case frankfurt = "fra.speedtest.clouvider.net"
    case amsterdam = "ams.speedtest.clouvider.net"
    var label:String { self == .frankfurt ? "LibreSpeed · FRA" : "LibreSpeed · AMS" }
}
extension Engine {
    func relayRequest(_ relay:Relay,chunks:Int? = nil,upload:Data? = nil) async throws -> Int {
        let path = chunks.map { "garbage.php?ckSize=\($0)&" } ?? "empty.php?"
        let url = URL(string:"https://"+relay.rawValue+"/backend/"+path+"r="+UUID().uuidString)!
        var req = URLRequest(url:url,timeoutInterval:5)
        req.setValue("identity",forHTTPHeaderField:"Accept-Encoding")
        if let upload {
            req.httpMethod = "POST"
            req.httpBody = upload
            req.setValue("application/octet-stream",forHTTPHeaderField:"Content-Type")
        }
        let (data,resp) = try await session.data(for:req,delegate:TrafficRecorder.shared)
        guard let http = resp as? HTTPURLResponse,http.url?.host == relay.rawValue,
              (200..<300).contains(http.statusCode), data.count == (chunks ?? 0)*1048576 else { throw Failure.invalid }
        return data.count
    }
    func relayLatency(_ count:Int, sample:Sample) async throws -> (Double,Double) {
        for relay in Relay.allCases {
            var points:[Double] = []
            do {
                for _ in 0..<count {
                    try Task.checkCancellation()
                    let start = ProcessInfo.processInfo.systemUptime
                    _ = try await relayRequest(relay)
                    points.append(1000*(ProcessInfo.processInfo.systemUptime-start))
                    if points.count < count { try await Task.sleep(for:.milliseconds(70)) }
                }
                backup.withLock { $0 = relay }
                for point in points { await sample(point) }
                let diff = zip(points,points.dropFirst()).map { abs($0-$1) }
                return (points.sorted()[points.count/2],diff.reduce(0,+)/Double(max(1,diff.count)))
            } catch { try Task.checkCancellation() }
        }
        throw Failure.backups
    }
    func relaySpeed(upload:Bool,limit:Int,seconds:Double,sample:Sample) async throws -> Double {
        let first = backup.withLock { $0 } ?? Relay.frankfurt
        var remaining = limit
        let block = upload ? 256000 : 1048576
        for relay in [first]+Relay.allCases.filter({ $0 != first }) {
            var total = 0, duration = 0.0, blocks = 1
            while remaining >= block && duration < seconds {
                try Task.checkCancellation()
                let count = min(blocks,remaining/block)
                let size = count*block
                remaining -= size
                let payload = upload ? Data(repeating:17,count:size) : nil
                let start = ProcessInfo.processInfo.systemUptime
                do { _ = try await relayRequest(relay,chunks:upload ? nil : count,upload:payload) }
                catch { try Task.checkCancellation(); break }
                let elapsed = max(0.001,ProcessInfo.processInfo.systemUptime-start)
                backup.withLock { $0 = relay }
                total += size
                duration += elapsed
                await sample(Double(size)/elapsed/1_000_000)
                blocks = max(1,min(upload ? 8 : 4,Int(Double(count)*0.8/elapsed)))
            }
            if total > 0 { return Double(total)/duration/1_000_000 }
        }
        throw Failure.backups
    }
}
