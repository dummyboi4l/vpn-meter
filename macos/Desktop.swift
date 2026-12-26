import SwiftUI
import Combine
import ServiceManagement
import WidgetKit
import IOKit.ps

extension Model {
    func readLogin() {
        let status = SMAppService.mainApp.status
        loginEnabled = status == .enabled
        loginPending = status == .requiresApproval
        if loginEnabled { loginNote = "" }
        if loginPending { loginNote = "Разреши VPN Meter в настройках macOS → Объекты входа." }
    }
    func toggleLogin() {
        readLogin()
        if loginPending { loginSettings(); return }
        do {
            if loginEnabled { try SMAppService.mainApp.unregister() }
            else { try SMAppService.mainApp.register() }
            loginNote = ""
        } catch { loginNote = "Автозапуск · "+error.localizedDescription }
        readLogin()
    }
    func loginSettings() { SMAppService.openSystemSettingsLoginItems() }

    func snapshot(ack:UUID?) -> MeterState {
        func map(_ row:Reading) -> MeterState.Row {
            .init(country:row.country,provider:row.client,date:row.date,down:row.down,up:row.up,ping:row.ping,jitter:row.jitter,verified:row.unverified != true && row.complete)
        }
        return MeterState(country:route?.country ?? "",provider:provider,mode:mode.rawValue,stage:stage,
                          error:message,auto:auto,download:result?.down ?? (busy ? download.last : nil),
                          upload:result?.up ?? (busy ? upload.last : nil),
                          downSamples:Array(download.suffix(64)),upSamples:Array(upload.suffix(64)),
                          current:result.map(map),
                          recent:history.prefix(3).map(map),ack:ack)
    }
    func startFromMenuBar() {
        if !busy { run(mode == .latency ? .full : mode) }
    }
    var idleReading:String {
        let flag = route.map { String(place($0.country).prefix(1)) } ?? ""
        let delay = result.map { String(Int($0.ping.rounded()))+" мс" } ?? ""
        switch options.tray {
        case .shield: return ""
        case .rate: return result?.down.map { number($0)+" МБ/с" } ?? ""
        case .ping: return delay
        case .region: return flag
        case .score: return result.flatMap { $0.eligible ? String(options.profile.score($0))+"/100" : nil } ?? ""
        case .both: return [flag,delay].filter { !$0.isEmpty }.joined(separator:" ")
        }
    }
    var menuReading:(text:String,bold:Bool) {
        if busy {
            if stage == "Отдача",let n = upload.last { return ("↑ "+number(n)+" МБ/с",false) }
            if let n = result?.down ?? download.last { return ("↓ "+number(n)+" МБ/с",false) }
            if let n = latencies.last { return ("\(Int(n.rounded())) мс",false) }
            return ("…",false)
        }
        guard let row = result else { return ("",false) }
        if let down = row.down { return (number(down)+" МБ/с",true) }
        if row.mode == .latency { return ("\(Int(row.ping.rounded())) мс",true) }
        return ("—",false)
    }
    func command(_ action:String) {
        switch action {
        case "stop": if busy { stop() }
        case "auto-on": auto = true
        case "auto-off": auto = false
        case "refresh": refresh()
        default:
            guard !busy, let selected = Mode(rawValue:action) else { return }
            run(selected)
        }
    }
}

#if !TESTING
@main
#endif
@MainActor final class Desktop: NSObject, NSApplicationDelegate, NSPopoverDelegate {
    static func main() {
        let application = NSApplication.shared
        let delegate = Desktop(model:Model())
        application.delegate = delegate
        application.setActivationPolicy(.accessory)
        withExtendedLifetime(delegate) { application.run() }
    }
    let model:Model
    init(model:Model) {
        self.model = model
        super.init()
    }
    let popup = NSPopover()
    var item:NSStatusItem!
    var observer:AnyCancellable?
    var source:DispatchSourceFileSystemObject?
    var ack:UUID?
    var lastState:MeterState?
    var lastReload = Date.distantPast
    var showSpeed = false
    var finished:UUID?
    var hide:Task<Void,Never>?
    var showWhenReady = false
    var powerSource:CFRunLoopSource?
    var asleep = false

    func applicationDidFinishLaunching(_ notification:Notification) {
        item = NSStatusBar.system.statusItem(withLength:NSStatusItem.variableLength)
        if let button = item.button {
            button.image = MeterGlyph.tray
            button.imagePosition = .imageLeading
            button.setAccessibilityLabel("VPN Meter")
            button.target = self
            button.action = #selector(click(_:))
            button.sendAction(on:[.leftMouseUp,.rightMouseUp])
        }
        popup.behavior = .transient
        popup.delegate = self
        popup.animates = false
        let controller = NSHostingController(rootView:Panel(m:model))
        controller.sizingOptions = [.preferredContentSize,.intrinsicContentSize]
        popup.contentViewController = controller
        model.readLogin()
        if CommandLine.arguments.contains("--enable-login") && !model.loginEnabled && !model.loginPending {
            model.toggleLogin()
        }
        model.readLogin()
        if !model.auto { model.refresh() }
        NSWorkspace.shared.notificationCenter.addObserver(self,selector:#selector(sleeping),name:NSWorkspace.willSleepNotification,object:nil)
        NSWorkspace.shared.notificationCenter.addObserver(self,selector:#selector(waking),name:NSWorkspace.didWakeNotification,object:nil)
        powerSource = IOPSNotificationCreateRunLoopSource({ _ in
            Task { @MainActor in
                guard let host = NSApp.delegate as? Desktop,!host.asleep else { return }
                let previous = host.model.saving
                host.model.readPower()
                if host.model.saving != previous { host.model.armSchedule() }
            }
        },nil)?.takeRetainedValue()
        if let powerSource { CFRunLoopAddSource(CFRunLoopGetMain(),powerSource,.commonModes) }
        startListener()
        observer = model.objectWillChange.receive(on:DispatchQueue.main)
            .throttle(for:.milliseconds(100),scheduler:DispatchQueue.main,latest:true)
            .sink { [weak self] in self?.render() }
        render()
        processCommands()
        if showWhenReady { showPanel() }
    }
    @objc func sleeping() {
        asleep = true
        model.scheduled?.cancel()
        model.pending?.cancel()
        model.stopDiagnostic()
        model.stop()
    }
    @objc func waking() {
        asleep = false
        let due = model.nextCheck
        model.armSchedule(resuming:due)
        model.scheduleCheck(after:Double(model.options.delay),networkEvent:true)
    }
    func applicationDidBecomeActive(_ notification:Notification) { model.readLogin() }
    func applicationWillTerminate(_ notification:Notification) {
        if let powerSource { CFRunLoopSourceInvalidate(powerSource) }
        source?.cancel()
        model.stopDiagnostic()
        model.stop()
        publish(force:true)
    }
    func application(_ application:NSApplication, open urls:[URL]) {
        if urls.contains(MeterStore.panel) {
            if item == nil { showWhenReady = true } else { showPanel() }
        }
    }
    func showPanel() {
        guard let button = item.button else { return }
        model.readLogin()
        NSApp.activate(ignoringOtherApps:true)
        if !popup.isShown {
            popup.show(relativeTo:button.bounds,of:button,preferredEdge:.minY)
        }
        popup.contentViewController?.view.window?.makeKey()
    }
    @objc func click(_ sender:NSStatusBarButton) {
        let event = NSApp.currentEvent
        if event?.modifierFlags.contains(.option) == true {
            model.page = .history
            showPanel()
        } else if event?.modifierFlags.contains(.shift) == true {
            if !model.busy { model.run(.extended) }
            showSpeed = true
            render()
        } else if event?.type == .rightMouseUp || event?.modifierFlags.contains(.control) == true {
            if popup.isShown { popup.performClose(nil) }
            hide?.cancel()
            showSpeed = true
            finished = nil
            model.startFromMenuBar()
            render()
        } else if popup.isShown { popup.performClose(nil) }
        else { showPanel() }
    }
    func render() {
        updateButton()
        publish()
    }
    func updateButton() {
        guard let button = item.button else { return }
        let (label,bold) = showSpeed ? model.menuReading : (model.idleReading,false)
        if showSpeed {
            if model.busy {
                hide?.cancel()
                finished = nil
            } else if let row = model.result {
                if finished != row.id {
                    finished = row.id
                    hide?.cancel()
                    hide = Task { [weak self] in
                        do { try await Task.sleep(for:.seconds(15)) } catch { return }
                        self?.showSpeed = false
                        self?.updateButton()
                    }
                }
            } else { showSpeed = false }
        }
        let title = NSAttributedString(string:label.isEmpty ? "" : " "+label,attributes:[.font:NSFont.monospacedDigitSystemFont(ofSize:13,weight:bold ? .bold : .regular)])
        if !button.attributedTitle.isEqual(to:title) { button.attributedTitle = title }
        button.toolTip = model.busy ? "VPN Meter · "+model.stage : "VPN Meter · Левый клик открывает панель, правый запускает тест"
    }
    func startListener() {
        guard let dir = MeterStore.directory else { return }
        do { try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true) }
        catch { return }
        let fd = open(dir.path,O_EVTONLY)
        guard fd >= 0 else { return }
        let watcher = DispatchSource.makeFileSystemObjectSource(fileDescriptor:fd,eventMask:[.write,.rename],queue:.main)
        watcher.setEventHandler { [weak self] in self?.processCommands() }
        watcher.setCancelHandler { close(fd) }
        watcher.resume()
        source = watcher
    }
    func processCommands() {
        guard let dir = MeterStore.directory,
              let files = try? FileManager.default.contentsOfDirectory(at:dir,includingPropertiesForKeys:nil) else { return }
        for file in files where file.pathExtension == "json" && UUID(uuidString:file.deletingPathExtension().lastPathComponent) != nil {
            guard let data = try? Data(contentsOf:file), let cmd = try? JSONDecoder().decode(WidgetCommand.self,from:data) else { continue }
            do { try FileManager.default.removeItem(at:file) } catch { continue }
            guard abs(cmd.date.timeIntervalSinceNow) < 10 else { continue }
            ack = cmd.id
            model.command(cmd.action)
            publish(force:true)
        }
    }
    func publish(force:Bool = false) {
        var state = model.snapshot(ack:ack)
        let old = lastState
        if let old {
            state.updated = old.updated
            if !force && old == state { return }
            let phaseChanged = old.stage != state.stage || old.provider != state.provider || old.country != state.country
            if !force && !phaseChanged && model.busy && Date().timeIntervalSince(old.updated) < 3 { return }
            state.updated = Date()
        }
        do { try MeterStore.write(state) } catch { return }
        lastState = state
        if force || !model.busy || old?.stage.isEmpty != false || Date().timeIntervalSince(lastReload) >= 5 {
            lastReload = Date()
            #if !TESTING
            WidgetCenter.shared.reloadTimelines(ofKind:MeterStore.kind)
            #endif
        }
    }
}
