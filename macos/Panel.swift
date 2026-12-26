import SwiftUI

// A single, fixed-size template image for both appearances of the macOS menu bar.
struct MeterGlyph: Shape {
    func path(in rect:CGRect) -> Path {
        var p = Path()
        p.move(to: .init(x:9,y:0.3))
        p.addCurve(to:.init(x:16.6,y:2.9),control1:.init(x:10,y:0.3),control2:.init(x:14.9,y:1.7))
        p.addQuadCurve(to:.init(x:17,y:4),control:.init(x:17,y:3.2))
        p.addCurve(to:.init(x:9,y:17.7),control1:.init(x:17,y:11),control2:.init(x:15.8,y:14.9))
        p.addCurve(to:.init(x:1,y:4),control1:.init(x:2.2,y:14.9),control2:.init(x:1,y:11))
        p.addQuadCurve(to:.init(x:1.4,y:2.9),control:.init(x:1,y:3.2))
        p.addCurve(to:.init(x:9,y:0.3),control1:.init(x:3.1,y:1.7),control2:.init(x:8,y:0.3))
        p.closeSubpath()
        for i in 0..<3 {
            let h = CGFloat(4 + 2*i)
            p.addRoundedRect(in:.init(x:4.5+3.5*CGFloat(i),y:12-h,width:2,height:h),cornerSize:.init(width:1,height:1))
        }
        return p.applying(CGAffineTransform(translationX:rect.minX,y:rect.minY).scaledBy(x:rect.width/18,y:rect.height/18))
    }
    static let tray:NSImage = {
        let im = NSImage(size:NSSize(width:18,height:18),flipped:true) { frame in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
            ctx.addPath(MeterGlyph().path(in:frame).cgPath)
            ctx.setFillColor(NSColor.black.cgColor)
            ctx.fillPath(using:.evenOdd)
            return true
        }
        im.isTemplate = true
        im.accessibilityDescription = "VPN Meter"
        return im
    }()
}

struct Palette {
    let dark:Bool
    init(_ scheme:ColorScheme) { dark = scheme == .dark }
    var mint:Color { dark ? Color(red:0.35,green:0.90,blue:0.76) : Color(red:0.00,green:0.44,blue:0.34) }
    var blue:Color { dark ? Color(red:0.48,green:0.72,blue:1) : Color(red:0.11,green:0.36,blue:0.79) }
    var warning:Color { dark ? Color(red:1,green:0.76,blue:0.33) : Color(red:0.62,green:0.35,blue:0.01) }
    var soft:Color { dark ? Color(white:0.73) : Color(white:0.36) }
    var hairline:Color { .primary.opacity(dark ? 0.11 : 0.10) }
    var hero:LinearGradient {
        let a = dark ? Color(red:0.096,green:0.156,blue:0.166) : Color(red:0.936,green:0.989,blue:0.974)
        let b = dark ? Color(red:0.11,green:0.135,blue:0.196) : Color(red:0.932,green:0.961,blue:1)
        return LinearGradient(colors:[a,b],startPoint:.leading,endPoint:.trailing)
    }
    var accent:LinearGradient {
        LinearGradient(colors:[Color(red:0.11,green:0.42,blue:0.93),Color(red:0.29,green:0.32,blue:0.88)],startPoint:.topLeading,endPoint:.bottomTrailing)
    }
}

private struct Metric:View {
    @Environment(\.accessibilityReduceMotion) var reduceMotion
    let title:String, icon:String, text:String, unit:String
    let color:Color
    let samples:[Double]
    let help:String
    var body:some View {
        VStack(alignment:.leading,spacing:3) {
            HStack(spacing:5) {
                Image(systemName:icon).font(.system(size:13,weight:.semibold))
                Text(title).font(.system(size:12,weight:.semibold))
            }.foregroundStyle(color)
            HStack(alignment:.firstTextBaseline,spacing:6) {
                // A stable width keeps the unit out of the outgoing digit's animation.
                // The invisible sample tracks the font metrics without measuring live text.
                Text(verbatim:unit == "МБ/с" ? "88,88" : "888")
                    .hidden()
                    .overlay(alignment:.trailing) {
                        Text(verbatim:text)
                            .lineLimit(1).minimumScaleFactor(0.52)
                            .contentTransition(.numericText())
                            .animation(reduceMotion ? nil : .easeOut(duration:0.22),value:text)
                    }
                    .font(.system(size:34,weight:.semibold,design:.rounded)).monospacedDigit()
                    .clipped()
                Text(unit).font(.system(size:12,weight:.medium)).foregroundStyle(.secondary).fixedSize()
            }.frame(height:40).lineLimit(1)
            Sparkline(samples:samples,color:color).animation(reduceMotion ? nil : .easeInOut(duration:0.25),value:samples)
        }
        .frame(maxWidth:.infinity,alignment:.leading)
        .help(help)
        .accessibilityElement(children:.combine)
    }
}

func ms(_ n:Double?) -> String {
    n.map { String(Int($0.rounded())) } ?? "—"
}

private struct ResultCard:View {
    @ObservedObject var m:Model
    let c:Palette
    var displayMode:Mode { m.busy ? m.mode : (m.result?.mode ?? m.mode) }
    var times:[Double] { m.latencies }
    var variation:[Double] { zip(times,times.dropFirst()).map { abs($1-$0) } }
    var ping:Double? { m.result?.ping ?? (m.busy ? times.last : nil) }
    var jitter:Double? { m.result?.jitter ?? (m.busy ? variation.last : nil) }
    var latency:some View {
        Metric(title:"Задержка",icon:"timer",text:ms(ping),unit:"мс",color:c.blue,samples:times,help:"Время ответа Cloudflare по HTTPS. Итог — медиана запросов.")
    }
    func delay(_ title:String,_ icon:String,_ n:Double?) -> some View {
        HStack(spacing:5) {
            Image(systemName:icon).foregroundStyle(c.soft).font(.system(size:12))
            Text(title).foregroundStyle(c.soft)
            Spacer(minLength:2)
            Text(ms(n)+" мс").fontWeight(.semibold).monospacedDigit()
        }.font(.system(size:12)).lineLimit(1).minimumScaleFactor(0.8)
    }
    var body:some View {
        VStack(spacing:10) {
            HStack(spacing:29) {
                if displayMode == .latency {
                    latency
                    Metric(title:"Джиттер",icon:"waveform.path",text:ms(jitter),unit:"мс",color:c.mint,samples:variation,help:"Разница между соседними значениями задержки. Итог — средняя разница.")
                } else {
                    Metric(title:"Загрузка",icon:"arrow.down.circle.fill",text:number(m.result?.down ?? (m.busy ? m.download.last : nil)),unit:"МБ/с",color:c.mint,samples:m.download,help:"Скорость загрузки по блокам. Итог — средняя за замер.")
                    if displayMode == .quick { latency }
                    else {
                        Metric(title:"Отдача",icon:"arrow.up.circle.fill",text:number(m.result?.up ?? (m.busy ? m.upload.last : nil)),unit:"МБ/с",color:c.blue,samples:m.upload,help:"Скорость отдачи по блокам. Итог — средняя за замер.")
                    }
                }
            }.overlay { Rectangle().fill(c.hairline).frame(width:1,height:79) }
            if displayMode != .latency {
                Rectangle().fill(c.hairline).frame(height:1)
                HStack(spacing:29) {
                    if displayMode == .quick {
                        Text("Быстрый замер").font(.callout).foregroundStyle(c.soft).frame(maxWidth:.infinity,alignment:.leading)
                    } else {
                        delay("Задержка","timer",ping).help("Медианное время ответа Cloudflare по HTTPS")
                    }
                    delay("Джиттер","waveform.path",jitter).help("Средняя разница между соседними замерами задержки")
                }.overlay { Rectangle().fill(c.hairline).frame(width:1,height:13) }
            }
        }
        .padding(.horizontal,15).padding(.vertical,13)
        .background(Brand(name:m.provider).gradient.opacity(c.dark ? 0.07 : 0.045),in:RoundedRectangle(cornerRadius:17))
        .background(c.hero,in:RoundedRectangle(cornerRadius:17))
        .overlay(RoundedRectangle(cornerRadius:17).strokeBorder(Brand(name:m.provider).gradient.opacity(0.45),lineWidth:1))
    }
}

private struct HistoryRow:View {
    let row:Reading
    let c:Palette
    var brand:Brand { Brand(name:row.client) }
    var details:String {
        var parts = [row.mode.rawValue,row.trigger?.rawValue ?? "",row.source ?? "Cloudflare"]
        if row.ipRotated == true { parts.append("Выходной IP изменился в пределах одной страны") }
        if row.unverified == true { parts.append("IP не подтверждён") }
        if !row.complete { parts.append("Неполный замер") }
        parts += [row.client, row.label, row.date.formatted(), "Правый клик для смены подписи"]
        return parts.filter { !$0.isEmpty }.joined(separator:" · ")
    }
    var time:String {
        if Calendar.current.isDateInToday(row.date) { return row.date.formatted(.dateTime.hour().minute()) }
        return row.date.formatted(.dateTime.day().month(.twoDigits).hour().minute())
    }
    func rate(_ x:Double?,_ icon:String,_ color:Color) -> some View {
        HStack(spacing:3) {
            Image(systemName:icon).font(.system(size:11,weight:.bold)).foregroundStyle(color)
            Text(number(x)).font(.system(size:13,weight:.semibold,design:.rounded))
        }.frame(width:55,alignment:.trailing).lineLimit(1).minimumScaleFactor(0.75)
    }
    var body:some View {
        HStack(spacing:9) {
            brand.badge(29)
            VStack(alignment:.leading,spacing:3) {
                HStack(spacing:4) {
                    if row.unverified == true || !row.complete { Image(systemName:"exclamationmark.triangle.fill").font(.caption).foregroundStyle(c.warning) }
                    if row.ipRotated == true {
                        Image(systemName:"arrow.triangle.2.circlepath")
                            .font(.caption).foregroundStyle(c.soft)
                            .accessibilityLabel("Смена IP в той же стране")
                            .help("BlancVPN сменил выходной IP в той же стране")
                    }
                    if row.trigger == .scheduled { Image(systemName:"clock").font(.caption).foregroundStyle(c.blue).help("По расписанию") }
                    if row.mode == .extended { Image(systemName:"stopwatch").font(.caption).foregroundStyle(c.blue).help("Расширенный замер") }
                    Text(place(row.country)+(row.label.isEmpty ? "" : " · "+row.label)).font(.system(size:13,weight:.semibold))
                }
                Text(row.client+" · "+row.node+" · "+time).font(.system(size:11)).foregroundStyle(c.soft)
            }.lineLimit(1).minimumScaleFactor(0.86)
            Spacer(minLength:0)
            VStack(alignment:.trailing,spacing:3) {
                if row.down != nil || row.up != nil {
                    HStack(alignment:.firstTextBaseline,spacing:5) {
                        rate(row.down,"arrow.down",c.mint)
                        rate(row.up,"arrow.up",c.blue)
                        Text("МБ/с").font(.system(size:11,weight:.medium)).foregroundStyle(c.soft)
                    }
                }
                Text(ms(row.ping)+" мс  ·  джиттер "+ms(row.jitter)+" мс").font(.system(size:11)).foregroundStyle(c.soft)
            }.monospacedDigit().fixedSize()
        }
        .padding(.horizontal,11).frame(height:54)
        .background(brand.gradient.opacity(c.dark ? 0.055 : 0.05),in:RoundedRectangle(cornerRadius:13))
        .overlay(RoundedRectangle(cornerRadius:13).strokeBorder(brand.gradient.opacity(c.dark ? 0.70 : 0.75),lineWidth:1))
        .contentShape(Rectangle())
        .accessibilityElement(children:.combine)
        .help(details)
    }
}

private struct TactileButton:ButtonStyle {
    func makeBody(configuration:Configuration) -> some View {
        configuration.label.opacity(configuration.isPressed ? 0.68 : 1)
            .scaleEffect(configuration.isPressed ? 0.985 : 1)
            .animation(.easeOut(duration:0.12),value:configuration.isPressed)
    }
}
private struct History:View {
    @ObservedObject var m:Model
    let c:Palette
    var header:some View {
        HStack(spacing:9) {
            Text("Все замеры").font(.system(size:15,weight:.semibold))
            if !m.history.isEmpty {
                Text(String(m.visibleRows.count)).font(.system(size:11,weight:.medium)).foregroundStyle(c.soft)
                    .padding(.horizontal,6).padding(.vertical,2).background(.primary.opacity(0.07),in:Capsule())
            }
            Spacer()
            if !m.history.isEmpty && !m.clear {
                Button { m.exportHistory() } label: { Image(systemName:"square.and.arrow.up").foregroundStyle(c.blue) }.help("Сохранить всю историю в CSV")
            }
            if m.clear {
                Button("Удалить все замеры") {
                    m.history = []; m.result = nil; m.message = ""
                    m.clear = false; m.filter = .all
                }.foregroundStyle(.red).disabled(m.busy)
                Button("Отмена") { m.clear = false }
            } else if !m.history.isEmpty {
                Menu {
                    Picker("Фильтр",selection:$m.filter) {
                        ForEach(HistoryFilter.allCases,id:\.self) { f in Text(f.rawValue).tag(f) }
                    }.pickerStyle(.inline).labelsHidden()
                } label: {
                    HStack(spacing:5) {
                        Image(systemName:"line.3.horizontal.decrease")
                        Text(m.filter.rawValue)
                        Image(systemName:"chevron.down").font(.system(size:9,weight:.semibold))
                    }.font(.callout.weight(.medium)).foregroundStyle(m.filter == .all ? c.soft : c.blue)
                }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .help("Фильтр истории и лучшего результата")
                Button { m.clear = true } label: { Image(systemName:"trash").frame(width:22,height:24).foregroundStyle(c.soft) }
                    .disabled(m.busy).help("Очистить всю историю").accessibilityLabel("Очистить историю")
            }
        }.buttonStyle(.plain).frame(height:24)
    }
    @ViewBuilder var best:some View {
        if let b = m.best {
            HStack(spacing:6) {
                Image(systemName:"trophy.fill").foregroundStyle(c.warning)
                Text("За 30 мин · "+m.mode.rawValue.lowercased()).foregroundStyle(c.soft)
                Text(b.client+" · "+(b.label.isEmpty ? place(b.country) : b.label)).lineLimit(1)
                Spacer(minLength:0)
                Text(m.mode == .latency ? ms(b.ping)+" мс" : number(b.down)+" МБ/с").monospacedDigit().fixedSize()
            }.font(.system(size:12,weight:.medium))
            .help(m.mode == .latency ? "Минимальная задержка за 30 минут" : "Лучшая загрузка за 30 минут в выбранном режиме")
        }
    }
    var body:some View {
        VStack(alignment:.leading,spacing:8) {
            header
            if m.visibleRows.isEmpty {
                HStack {
                    if m.history.isEmpty {
                        Label("Результаты появятся после первого замера",systemImage:"clock")
                    } else {
                        Text("Для этого фильтра нет замеров")
                        Spacer()
                        Button("Показать все") { m.filter = .all }.buttonStyle(.link)
                    }
                }.foregroundStyle(c.soft).font(.callout).frame(height:38)
            } else {
                best
                LazyVStack(spacing:7) {
                        ForEach(m.visibleRows) { row in
                            HistoryRow(row:row,c:c).contextMenu {
                                Text("Указать подключение")
                                ForEach(providers,id:\.self) { item in
                                    Button(item) {
                                        if let index = m.history.firstIndex(where: { $0.id == row.id }) {
                                            m.history[index].client = item
                                        }
                                    }
                                }
                            }
                        }
                    }.padding(.trailing,2)

                .id(m.filter)
            }
        }
    }
}

struct Panel:View {
    @ObservedObject var m:Model
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var c:Palette { Palette(scheme) }
    private var header:some View {
        HStack(spacing:7) {
            Text("VPN Meter").font(.system(size:16,weight:.bold,design:.rounded))
            Spacer()
            if let r = m.result, !m.busy {
                Text(r.mode.rawValue+" · "+r.date.formatted(.dateTime.hour().minute())).font(.system(size:11,weight:.medium)).foregroundStyle(c.soft)
                    .help("Последний замер для текущего подключения")
            }
            Menu {
                Button { m.refresh() } label: { Label("Обновить данные сети",systemImage:"arrow.clockwise") }.disabled(m.busy || m.refreshing)
                Button { m.page = .test; m.edit.toggle() } label: { Label("Подключение и сервер",systemImage:"slider.horizontal.3") }.disabled(m.busy)
                Divider()
                #if !TESTING
                Button { m.toggleLogin() } label: {
                    Label("Запускать при входе в систему",systemImage:m.loginEnabled ? "checkmark" : "power")
                }
                if m.loginPending {
                    Button("Разрешить в настройках macOS…") { m.loginSettings() }
                }
                Divider()
                #endif
                Button { NSApplication.shared.terminate(nil) } label: { Label("Завершить VPN Meter",systemImage:"power") }
            } label: {
                Image(systemName:"ellipsis").font(.system(size:14,weight:.semibold)).frame(width:28,height:24)
                    .background(.primary.opacity(0.07),in:Capsule())
            }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .help("Обновить сеть, настроить подключение или выйти").accessibilityLabel("Меню VPN Meter")
        }
    }
    private var connection:some View {
        VStack(spacing:9) {
            HStack(spacing:11) {
                Button { m.edit.toggle() } label: {
                    HStack(spacing:10) {
                        Brand(name:m.provider).badge(34)
                        VStack(alignment:.leading,spacing:3) {
                            HStack(spacing:6) {
                                Text(m.provider).font(.system(size:14,weight:.semibold))
                                Image(systemName:m.edit ? "chevron.up" : "chevron.down").font(.system(size:10,weight:.bold)).foregroundStyle(c.soft)
                            }
                            Text(m.route.map { place($0.country)+" · "+$0.node+(m.label.isEmpty ? "" : " · "+m.label) } ?? (m.refreshing ? "Определяю сеть…" : "IP недоступен"))
                                .font(.callout).foregroundStyle(c.soft).lineLimit(1)
                        }
                    }.contentShape(Rectangle())
                }.disabled(m.busy).help("Выбрать VPN и подписать сервер")
                Spacer(minLength:1)
                if m.route != nil {
                    Button { m.showIP.toggle() } label: {
                        Label(m.showIP ? "Скрыть IP" : "Показать IP",systemImage:m.showIP ? "eye.slash" : "eye")
                            .font(.callout.weight(.medium)).foregroundStyle(c.blue)
                            .padding(.horizontal,10).frame(height:26).background(c.blue.opacity(0.1),in:Capsule())
                    }.fixedSize()
                }
                Button { m.refresh() } label: {
                    if m.refreshing { ProgressView().controlSize(.small).frame(width:24,height:26) }
                    else { Image(systemName:"arrow.clockwise").foregroundStyle(c.soft).frame(width:24,height:26) }
                }.disabled(m.busy || m.refreshing).help("Обновить IP и подключение").accessibilityLabel("Обновить подключение")
            }.buttonStyle(.plain)
            if m.showIP,let r = m.route {
                Text(r.ip).font(.system(.callout,design:.monospaced)).textSelection(.enabled).lineLimit(1).minimumScaleFactor(0.72)
            }
            if m.edit {
                HStack {
                    Picker("Подключение",selection:$m.client) {
                        Text("Авто · "+m.detected).tag("Авто")
                        ForEach(providers,id:\.self) { Text($0) }
                    }.labelsHidden().frame(width:165)
                    TextField("Название сервера",text:$m.label).onSubmit { m.edit = false }
                    Button("Готово") { m.edit = false }.buttonStyle(.link)
                }.disabled(m.busy)
            }
        }
    }
    private var modeSelector:some View {
        Menu {
            ForEach(Mode.allCases,id:\.self) { k in
                Button { m.mode = k } label: {
                    let cost = k == .latency ? " · только отклик" : " · до \(k.plan.traffic) МБ"
                    Label(k.rawValue+cost,systemImage:m.mode == k ? "checkmark" : k == .quick ? "bolt" : k == .latency ? "timer" : k == .extended ? "stopwatch" : "arrow.up.arrow.down")
                }
            }
        } label: {
            Label(m.mode.rawValue,systemImage:"chevron.down")
        }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        .font(.system(size:13,weight:.semibold)).environment(\.colorScheme,.dark)
        .frame(width:m.mode == .extended ? 145 : 110,height:42).contentShape(Rectangle())
        .accessibilityLabel("Режим теста, "+m.mode.rawValue).help(m.mode == .extended ? "21 проверка задержки, 18 с загрузки и 12 с отдачи. До 240 МБ." : "Выбрать режим измерения")
    }
    private var action:some View {
        HStack(spacing:0) {
            if m.busy {
                HStack(spacing:12) {
                    Text(m.stage).fixedSize()
                    ProgressView(value:m.progress).progressViewStyle(.linear).tint(.white).animation(.easeInOut,value:m.progress)
                    Button { m.stop() } label: {
                        Label("Стоп",systemImage:"stop.fill").font(.callout.bold()).padding(.horizontal,12).frame(height:27)
                            .background(.white.opacity(0.17),in:Capsule())
                    }
                }.padding(.horizontal,14)
            } else {
                Button { m.run(m.mode) } label: {
                    HStack(spacing:8) {
                        Image(systemName:"play.fill").font(.system(size:12))
                        Text(m.mode == .latency ? "Измерить задержку" : "Измерить скорость")
                    }.frame(maxWidth:.infinity).frame(height:42).contentShape(Rectangle())
                }
                Rectangle().fill(.white.opacity(0.32)).frame(width:1,height:22)
                modeSelector
            }
        }
        .buttonStyle(TactileButton()).font(.system(size:14,weight:.semibold)).foregroundStyle(.white)
        .frame(height:42).background(c.accent,in:RoundedRectangle(cornerRadius:13))
        .overlay(RoundedRectangle(cornerRadius:13).strokeBorder(.white.opacity(0.14),lineWidth:0.7).allowsHitTesting(false))
    }
    private var mainPage:some View {
        VStack(alignment:.leading,spacing:11) {
            connection.padding(.vertical,1)
            ResultCard(m:m,c:c)
            if let row = m.result,!m.busy,row.eligible {
                QualityView(m:m,c:c,row:row)
            }
            action
            if m.mode == .extended && !m.busy {
                Label("Загрузка 18 с · отдача 12 с · до 240 МБ",systemImage:"stopwatch").font(.callout).foregroundStyle(c.soft)
            }
            if !m.message.isEmpty {
                Label(m.message,systemImage:"exclamationmark.triangle").foregroundStyle(c.warning).font(.callout).fixedSize(horizontal:false,vertical:true)
            }
            if let source = m.result?.source {
                Label("Резерв · "+source,systemImage:"arrow.triangle.branch").foregroundStyle(c.blue).font(.caption)
            }
            HStack {
                Text(m.auto && !m.autoDirect ? "При смене VPN" : "При смене сети").font(.system(size:12,weight:.medium))
                Spacer()
                let kind = m.options.changeMode
                Text(kind.rawValue+(kind == .latency ? "" : " · до \(kind.plan.traffic) МБ")).font(.caption).foregroundStyle(c.soft)
                Toggle("Автозамер",isOn:$m.auto).labelsHidden().toggleStyle(.switch).controlSize(.small).tint(.blue)
            }.help(m.autoDirect ? "Смена IP в той же стране BlancVPN не запускает тест." : "Автозамер только при подключении или смене VPN. Измерения без VPN можно включить в настройках.")
            Divider()
            HStack {
                Text("Последние замеры").font(.headline)
                Spacer()
                Button("История  ›") { m.page = .history }.buttonStyle(.link)
            }
            if m.history.isEmpty {
                Text("Здесь появятся результаты первых замеров").font(.callout).foregroundStyle(c.soft)
            }
            VStack(spacing:7) {
                ForEach(m.history.prefix(3)) { row in HistoryRow(row:row,c:c) }
            }
        }
    }
    var body:some View {
        VStack(alignment:.leading,spacing:10) {
            header
            Sections(m:m,c:c)
            ScrollViewReader { reader in
            ScrollView {
                Group {
                    switch m.page {
                    case .test: mainPage
                    case .history:
                        VStack(alignment:.leading,spacing:12) {
                            Ranking(m:m,c:c)
                            History(m:m,c:c)
                            if !m.exportNote.isEmpty { Text(m.exportNote).font(.caption).foregroundStyle(c.soft) }
                        }
                    case .monitor: MonitorPage(m:m,c:c)
                    case .settings: PreferencesPage(m:m,c:c)
                    }
                }.frame(maxWidth:.infinity,alignment:.topLeading).padding(.horizontal,1).padding(.bottom,3)
                .id(m.page).transition(.opacity.combined(with:.offset(y:4)))
            }.scrollIndicators(.automatic)
            .onChange(of:m.page) { _,current in reader.scrollTo(current,anchor:.top) }
            }
            .animation(reduceMotion ? nil : .easeInOut(duration:0.20),value:m.page)
        }
        .padding(16).frame(width:434,height:min(696,(NSScreen.main?.visibleFrame.height ?? 760)-34))
        .background((c.dark ? Color(red:0.066,green:0.072,blue:0.092) : Color(red:0.99,green:0.992,blue:1)).opacity(0.96))
        .onAppear { m.panelOpened() }.onDisappear { m.resetPanel() }
    }
}
