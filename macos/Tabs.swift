import SwiftUI

extension View {
    func box(_ c:Palette) -> some View {
        padding(12).frame(maxWidth:.infinity,alignment:.leading)
            .background(.primary.opacity(c.dark ? 0.045 : 0.035),in:RoundedRectangle(cornerRadius:15))
            .overlay(RoundedRectangle(cornerRadius:15).strokeBorder(c.hairline,lineWidth:0.7))
    }
}
struct Sections:View {
    @ObservedObject var m:Model
    let c:Palette
    var body:some View {
        HStack(spacing:3) {
            ForEach(Page.allCases,id:\.self) { page in
                let selected = m.page == page
                Button {
                    m.page = page
                    m.resetPanel()
                } label:{
                    HStack(spacing:4) {
                        Image(systemName:page.icon)
                        Text(page.rawValue)
                    }.font(.system(size:11.5,weight:.semibold)).lineLimit(1).minimumScaleFactor(0.8)
                        .foregroundStyle(selected ? c.blue : c.soft)
                        .frame(maxWidth:.infinity).frame(height:29)
                        .background(selected ? c.blue.opacity(0.16) : .clear,in:RoundedRectangle(cornerRadius:9))
                        .contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
            }
        }.padding(3).background(.primary.opacity(0.045),in:RoundedRectangle(cornerRadius:11))
    }
}
struct QualityView:View {
    @ObservedObject var m:Model
    let c:Palette
    let row:Reading
    @State private var details = false
    var body:some View {
        let score = m.options.profile.score(row)
        let color = score >= 75 ? c.mint : score >= 50 ? c.warning : Color.red
        VStack(alignment:.leading,spacing:8) {
            Button { details.toggle() } label:{
                HStack(spacing:10) {
                    ZStack {
                        Circle().stroke(color.opacity(0.18),lineWidth:3)
                        Circle().trim(from:0,to:Double(score)/100).stroke(color,style:StrokeStyle(lineWidth:3,lineCap:.round)).rotationEffect(.degrees(-90))
                        Text(String(score)).font(.system(size:13,weight:.bold,design:.rounded))
                    }.frame(width:36,height:36).foregroundStyle(color)
                    VStack(alignment:.leading,spacing:2) {
                        Text(Profile.title(score)+" соединение").font(.system(size:12,weight:.semibold))
                        Text(m.options.profile.rawValue+" · "+row.mode.rawValue).font(.caption).foregroundStyle(c.soft)
                    }
                    Spacer(minLength:3)
                    if let base = m.baseline(row),let home = base.down,let now = row.down {
                        VStack(alignment:.trailing,spacing:2) {
                            Text("\(Int((100*now/home).rounded()))% от скорости без VPN").font(.system(size:12,weight:.semibold)).foregroundStyle(c.blue)
                            Text(row.networkKey == nil ? "Сеть не сверена" : "Без VPN · "+number(home)+" МБ/с").font(.caption).foregroundStyle(c.soft)
                        }
                    } else if row.client == "Без VPN" && row.down != nil {
                        Text("Без VPN").foregroundStyle(c.mint).font(.callout)
                    }
                    Image(systemName:details ? "chevron.up" : "chevron.down").foregroundStyle(c.soft).font(.caption)
                }.lineLimit(1).minimumScaleFactor(0.8).padding(.horizontal,4).contentShape(Rectangle())
            }.buttonStyle(.plain)
            if details {
                Text("Оценка из 100 по доступным показателям. Ориентиры для высшего балла — загрузка от 12 МБ/с, отдача от 3 МБ/с, отклик до 50 мс и джиттер до 5 мс. Учитывается и разброс скорости. Профиль меняется в истории.")
                if row.client != "Без VPN" && row.down != nil {
                    if let base = m.baseline(row) {
                        Text("Без VPN · "+number(base.down)+" МБ/с · "+base.date.formatted(.dateTime.day().month().hour().minute()))
                    } else { Text("Для сравнения нужен замер без VPN в том же режиме и сети в пределах суток.") }
                }
            }
        }.font(.callout).foregroundStyle(details ? c.soft : Color.primary)
    }
}
struct Ranking:View {
    @ObservedObject var m:Model
    let c:Palette
    @State private var kind:Mode = .full
    var body:some View {
        let rows = m.ranking(kind)
        VStack(alignment:.leading,spacing:10) {
            HStack {
                Label("Рейтинг VPN",systemImage:"trophy.fill").foregroundStyle(c.warning).font(.headline)
                Spacer()
                Picker("Режим рейтинга",selection:$kind) {
                    ForEach(Mode.allCases,id:\.self) { Text($0.rawValue) }
                }.labelsHidden().fixedSize().controlSize(.small)
            }
            Picker("Профиль",selection:$m.options.profile) {
                ForEach(Profile.allCases,id:\.self) { Text($0.rawValue) }
            }.labelsHidden().pickerStyle(.segmented)
            if rows.isEmpty { Text("В этом режиме пока нет подтверждённых замеров VPN за сутки.").font(.callout).foregroundStyle(c.soft) }
            ForEach(Array(rows.enumerated()),id:\.element.id) { i,r in
                HStack(spacing:7) {
                    Text(String(i+1)).foregroundStyle(i == 0 ? c.warning : c.soft).frame(width:14)
                    Brand(name:r.client).badge(23)
                    VStack(alignment:.leading,spacing:1) {
                        Text(r.client+" · "+(r.label.isEmpty ? place(r.country) : r.label)).fontWeight(.semibold)
                        Text(r.date.formatted(.dateTime.hour().minute())+" · "+String(Int(r.ping.rounded()))+" мс · джиттер "+String(Int(r.jitter.rounded()))+" мс").foregroundStyle(c.soft).font(.caption)
                    }
                    Spacer(minLength:1)
                    if let d = r.down { Text(number(d)+" МБ/с").fontWeight(.medium) }
                    Text("\(m.options.profile.score(r))").fontWeight(.bold).foregroundStyle(c.mint)
                        .frame(width:32,height:23).background(c.mint.opacity(0.12),in:Capsule())
                }.lineLimit(1).minimumScaleFactor(0.78).font(.system(size:12)).monospacedDigit()
            }
            if !rows.isEmpty {
                Text("Последний подтверждённый замер каждой локации за сутки. "+(kind == .latency ? "Учтены только отклик и джиттер." : m.options.profile == .downloads ? "Сортировка по скорости загрузки." : "Сортировка по оценке из 100.")).foregroundStyle(c.soft).font(.caption)
            }
        }.box(c).onAppear { kind = m.history.first(where: { $0.client != "Без VPN" && $0.eligible })?.mode ?? m.mode }
    }
}
struct MonitorPage:View {
    @ObservedObject var m:Model
    let c:Palette
    @State private var input = ""
    @State private var note = ""
    var next:String {
        if !m.options.periodic { return "Расписание выключено" }
        if !m.reachable { return "Пауза · нет подключения" }
        if m.paused { return "Пауза · лимитная сеть" }
        if m.remaining < m.options.periodicMode.plan.traffic { return "Бюджет исчерпан до завтра" }
        if m.activeTrigger == .scheduled && m.busy { return m.stage+"…" }
        if let next = m.nextCheck { return "Следующая проверка в "+next.formatted(.dateTime.hour().minute())+(m.saving ? " · батарея" : "") }
        return "Раз в \(m.options.interval) мин"
    }
    var schedule:some View {
        VStack(alignment:.leading,spacing:8) {
            HStack {
                Label("Скорость VPN",systemImage:"timer").font(.headline)
                Spacer()
                Toggle("По расписанию",isOn:$m.options.periodic).controlSize(.small).toggleStyle(.switch)
            }
            HStack {
                Text(next).foregroundStyle(c.blue)
                Spacer()
                Button { m.page = .settings } label:{ Text("Настроить") }.buttonStyle(.link)
            }.font(.callout)
            if m.options.periodic {
                ProgressView(value:min(1,Double(m.allowance.today())/Double(m.options.cap))).tint(c.blue)
                Text("Бюджет на сегодня · осталось \(m.remaining) из \(m.options.cap) МБ").font(.caption).foregroundStyle(c.soft)
                if !m.scheduleNote.isEmpty && m.remaining >= m.options.periodicMode.plan.traffic { Text(m.scheduleNote).font(.caption).foregroundStyle(c.soft) }
            }
        }.box(c)
    }
    func stat(_ name:String,_ value:String) -> some View {
        VStack(spacing:2) {
            Text(value).font(.system(size:14,weight:.semibold,design:.rounded)).monospacedDigit()
            Text(name).font(.caption).foregroundStyle(c.soft)
        }.frame(maxWidth:.infinity)
    }
    var stability:some View {
        let s = m.stability
        let running = m.diagnostic == .stability
        return VStack(alignment:.leading,spacing:9) {
            HStack {
                Label("Стабильность",systemImage:"waveform.path.ecg").font(.headline)
                Spacer()
                if running, let end = s.end { Text(end,style:.timer).monospacedDigit().fixedSize() }
                else {
                    Picker("Длительность",selection:$m.options.duration) {
                        ForEach([1,5,15],id:\.self) { Text("\($0) мин") }
                    }.labelsHidden().controlSize(.small).fixedSize()
                }
                Button(running ? "Стоп" : "Начать") { if running { m.stopDiagnostic() } else { m.startStability() } }
                    .buttonStyle(.borderedProminent).controlSize(.small).disabled(!running && (m.busy || !m.reachable || m.diagnostic != nil))
            }
            if !s.samples.isEmpty {
                let rate = Int((Double(s.valid.count)/Double(s.samples.count)*100).rounded())
                HStack {
                    Text("Успешные запросы · \(rate)%").foregroundStyle(c.soft)
                    Spacer()
                    if let start = s.start { Text(start,style:.time).foregroundStyle(c.soft) }
                }.font(.caption)
                Sparkline(height:36,samples:s.samples.map { $0 ?? 0 },color:c.mint).animation(.easeInOut(duration:0.28),value:s.samples.count)
                HStack {
                    stat("Мин.",ms(s.valid.min()))
                    stat("Среднее",ms(s.mean))
                    stat("Макс.",ms(s.valid.max()))
                    stat("Сбои","\(s.failures)/\(s.samples.count)")
                    stat("Серии сбоев",String(s.outages))
                }
            }
            Text("HTTPS к Cloudflare каждые 5 секунд. Время в мс, включая подключение.").foregroundStyle(c.soft).font(.caption)
        }.box(c)
    }
    var sites:some View {
        let running = m.diagnostic == .sites
        return VStack(alignment:.leading,spacing:9) {
            HStack {
                Label("Доступность сервисов",systemImage:"globe").font(.headline)
                Spacer()
                if let date = m.checkedAt { Text(date,style:.time).foregroundStyle(c.soft).font(.caption) }
                Button(running ? "Стоп" : "Проверить") { if running { m.stopDiagnostic() } else { m.checkSites() } }
                    .controlSize(.small).buttonStyle(.borderedProminent).disabled(!running && (m.busy || !m.reachable || m.diagnostic != nil))
            }
            LazyVGrid(columns:[GridItem(.flexible()),GridItem(.flexible())],spacing:6) {
                ForEach(m.services) { service in
                    let reply = m.responses[service.host]
                    HStack(spacing:5) {
                        Circle().fill(reply == nil ? c.soft.opacity(0.48) : reply?.success == true ? c.mint : c.warning).frame(width:6,height:6)
                        Text(service.name).fontWeight(.medium)
                        Spacer(minLength:1)
                        Text(reply?.text ?? (running ? "…" : "—")).foregroundStyle(c.soft)
                        if m.options.customHosts.contains(service.host) {
                            Button { m.options.customHosts.removeAll { $0 == service.host } } label:{ Image(systemName:"xmark.circle") }.buttonStyle(.plain).disabled(running)
                        }
                    }.lineLimit(1).minimumScaleFactor(0.8).font(.system(size:11)).padding(8)
                        .background(.primary.opacity(0.045),in:RoundedRectangle(cornerRadius:8)).help(service.host)
                }
            }
            HStack {
                TextField("Свой домен, например example.com",text:$input).onSubmit(add)
                Button("Добавить",action:add).disabled(input.isEmpty)
            }.controlSize(.small).disabled(running)
            if !note.isEmpty { Text(note).foregroundStyle(c.warning).font(.caption) }
            Text("Проверка по кнопке · HTTPS HEAD без входа в аккаунт. Ответ 2xx или 3xx означает, что сайт отвечает.").font(.caption).foregroundStyle(c.soft)
        }.box(c)
    }
    func add() {
        guard let host = Service.domain(input),m.services.count < 16,!m.services.contains(where: { $0.host == host }) else {
            note = "Укажи уникальный домен без пути. Можно добавить до 10 сайтов."
            return
        }
        m.options.customHosts.append(host)
        input = ""; note = ""
    }
    var body:some View {
        VStack(alignment:.leading,spacing:10) {
            schedule
            if m.busy { Button("Идёт замер · открыть") { m.page = .test }.buttonStyle(.link) }
            stability
            sites
        }
    }
}
struct PreferencesPage:View {
    @ObservedObject var m:Model
    let c:Palette
    func section<Content:View>(_ title:String,_ icon:String,@ViewBuilder body:()->Content) -> some View {
        VStack(alignment:.leading,spacing:9) {
            Label(title,systemImage:icon).foregroundStyle(c.blue).font(.headline)
            body()
        }.box(c)
    }
    func modes(_ selection:Binding<Mode>,scheduled:Bool) -> some View {
        Picker("Режим",selection:selection) {
            ForEach(scheduled ? [Mode.quick,.full] : Mode.allCases,id:\.self) { mode in
                Text(mode.rawValue+(mode == .latency ? "" : " · до \(mode.plan.traffic) МБ"))
            }
        }
    }
    var body:some View {
        VStack(alignment:.leading,spacing:10) {
            section("Расписание VPN","calendar.badge.clock") {
                Toggle("Проверять скорость VPN",isOn:$m.options.periodic)
                Group {
                    Picker("Интервал",selection:$m.options.interval) {
                        ForEach([15,30,60,120],id:\.self) { Text("Каждые \($0) мин") }
                    }
                    modes($m.options.periodicMode,scheduled:true)
                    Picker("Бюджет за сутки",selection:$m.options.cap) {
                        ForEach([240,480,960,1920],id:\.self) { Text("\($0) МБ") }
                    }
                }.disabled(!m.options.periodic)
                Text("Каждый запуск резервирует полный объём теста. Лимит действует только для расписания. Служебный трафик учитывается отдельно.").font(.caption).foregroundStyle(c.soft)
            }
            section("Автозамер","arrow.triangle.2.circlepath") {
                Toggle("При смене сети",isOn:$m.auto)
                Group {
                    Toggle("Измерять без VPN",isOn:$m.autoDirect)
                        .help("При отключении VPN запускать замер прямого подключения. Ручной замер доступен всегда.")
                    modes($m.options.changeMode,scheduled:false)
                    Picker("Пауза после смены сети",selection:$m.options.delay) {
                        ForEach([3,5,10],id:\.self) { Text("\($0) с") }
                    }
                    Toggle("Пропускать повтор за 5 минут",isOn:$m.options.skipRecent)
                }.disabled(!m.auto)
                Toggle("Пауза в лимитных сетях для обоих режимов",isOn:$m.options.avoidExpensive)
            }
            section("Приложение","gearshape") {
                Toggle("Запускать при входе в систему",isOn:Binding(get:{m.loginEnabled},set:{ _ in m.toggleLogin() }))
                if !m.loginNote.isEmpty { Button(m.loginNote) { m.loginSettings() }.buttonStyle(.link) }
                Picker("Строка меню",selection:$m.options.tray) {
                    ForEach(TrayStyle.allCases,id:\.self) { Text($0.rawValue) }
                }
                Text("Правый клик запускает тест, ⌥ + клик открывает историю, ⇧ + клик запускает расширенный тест.").foregroundStyle(c.soft).font(.caption)
            }
            section("Обновления","arrow.down.circle") {
                Toggle("Загружать обновления автоматически",isOn:$m.automaticUpdates)
                Text("Проверка при запуске и раз в сутки через GitHub. Установка по кнопке.").font(.caption).foregroundStyle(c.soft)
                HStack {
                    Button("Проверить сейчас") { m.checkUpdate() }
                    if let release = m.pendingRelease {
                        if MeterRelease.publicBuild {
                            Button("Установить") { m.installUpdate() }.disabled(m.busy)
                        }
                        Button("В Finder") { NSWorkspace.shared.activateFileViewerSelecting([release.1]) }
                    }
                }.disabled(m.checkingUpdates)
                if !m.updateMessage.isEmpty { Text(m.updateMessage).font(.caption).foregroundStyle(c.soft) }
            }
            section("Уведомления","bell") {
                Toggle("Результаты автозамеров",isOn:Binding(get:{m.options.notifyResults},set:{m.setNotifications(true,enabled:$0)}))
                Toggle("Обрывы, восстановление и падение скорости",isOn:Binding(get:{m.options.notifyChanges},set:{m.setNotifications(false,enabled:$0)}))
                if !m.notificationNote.isEmpty { Text(m.notificationNote).font(.caption).foregroundStyle(c.warning) }
            }
            section("Ресурсы и диагностика","wrench.and.screwdriver") {
                Toggle("Резервные серверы LibreSpeed",isOn:$m.options.fallback)
                Text("При сбоях Cloudflare · Франкфурт и Амстердам").font(.caption).foregroundStyle(c.soft)
                Toggle("Энергосбережение от аккумулятора",isOn:$m.options.energySaving)
                Text("На батарее интервал расписания удваивается.").font(.caption).foregroundStyle(c.soft)
                TimelineView(.periodic(from:.now,by:5)) { _ in
                    let traffic = TrafficRecorder.shared.today
                    Text("Сегодня   ↓ "+number(Double(traffic.received)/1e6)+"   ↑ "+number(Double(traffic.sent)/1e6)+" МБ").monospacedDigit()
                }
                Text("Данные HTTP без заголовков. Расход оператора может отличаться.").font(.caption).foregroundStyle(c.soft)
                DisclosureGroup("Журнал без IP · \(m.issues.count)") {
                    ForEach(m.issues) { issue in
                        Text(issue.date.formatted(.dateTime.day().month().hour().minute())+" · "+issue.message)
                            .font(.caption).foregroundStyle(c.soft).frame(maxWidth:.infinity,alignment:.leading)
                    }
                    if !m.issues.isEmpty { Button("Очистить журнал") { m.issues = [] }.buttonStyle(.link) }
                }
            }
            section("Сравнение без VPN","house") {
                TextField("Метка сети · автоматически по Wi-Fi",text:$m.options.network)
                Text("Если имя Wi-Fi недоступно, укажи свою метку для новых замеров. Меняй её при переходе в другую сеть.").font(.caption).foregroundStyle(c.soft)
            }
            Text("VPN Meter 2.2.0").font(.caption).foregroundStyle(c.soft).frame(maxWidth:.infinity)
        }.toggleStyle(.switch).controlSize(.small).font(.system(size:12)).tint(c.blue)
    }
}
