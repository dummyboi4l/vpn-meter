import SwiftUI
import WidgetKit

struct StatusEntry: TimelineEntry {
    var date = Date()
    var state:MeterState
}

struct StatusProvider: TimelineProvider {
    func placeholder(in context:Context) -> StatusEntry { StatusEntry(state:Self.preview) }
    static var preview:MeterState {
        let row = MeterState.Row(country:"CH",provider:"BlancVPN",date:Date(),down:11.57,up:1.5,ping:93,jitter:20,verified:true)
        return MeterState(country:row.country,provider:row.provider,auto:true,download:row.down,upload:row.up,downSamples:[1.9,4.6,7.3,6.9,11.9,13,12.4,13.1,10.7,14.2,13.1,14.6],upSamples:[0.4,1.5,1.4,1.7,1.9,1.6,1.5,1.6],current:row,recent:[row])
    }
    func getSnapshot(in context:Context,completion:@escaping (StatusEntry)->Void) {
        completion(StatusEntry(state:context.isPreview ? Self.preview : (MeterStore.read() ?? MeterState())))
    }
    func getTimeline(in context:Context,completion:@escaping (Timeline<StatusEntry>)->Void) {
        var state = MeterStore.read() ?? MeterState()
        if !state.stage.isEmpty && !state.busy {
            state.stage = ""; state.error = "Обнови данные сети"
            state.current = nil; state.download = nil; state.upload = nil
            state.downSamples = nil; state.upSamples = nil
        }
        let next = Date().addingTimeInterval(state.busy ? 10 : 1800)
        completion(Timeline(entries:[StatusEntry(state:state)],policy:.after(next)))
    }
}

struct MeterView:View {
    let s:MeterState
    @Environment(\.widgetFamily) var family
    let mint = Color(red:0.40,green:0.94,blue:0.78)
    let blue = Color(red:0.54,green:0.77,blue:1)
    func fmt(_ n:Double?) -> String { n.map { String(format:"%.2f",$0).replacingOccurrences(of:".",with:",") } ?? "—" }
    func country(_ iso:String) -> String {
        if iso.isEmpty { return "" }
        let flag = iso.unicodeScalars.compactMap { UnicodeScalar($0.value+127397).map(String.init) }.joined()
        return flag+" "+(Locale(identifier:"ru_RU").localizedString(forRegionCode:iso) ?? iso)
    }
    func metric(_ value:Double?,_ icon:String,_ color:Color) -> some View {
        HStack(alignment:.firstTextBaseline,spacing:4) {
            Image(systemName:icon).font(.system(size:13,weight:.bold)).foregroundStyle(color)
            Text(fmt(value)).font(.system(size:24,weight:.semibold,design:.rounded)).monospacedDigit()
            Text("МБ/с").font(.system(size:10)).foregroundStyle(.white.opacity(0.8))
        }.frame(maxWidth:.infinity,alignment:.leading).minimumScaleFactor(0.65)
    }
    func control(_ action:String,_ label:String,icon:String) -> some View {
        Button(intent:MeterIntent(action)) {
            HStack(spacing:4) {
                Image(systemName:icon)
                Text(label)
            }.frame(maxWidth:.infinity).frame(height:27).background(.white.opacity(0.12),in:RoundedRectangle(cornerRadius:9))
        }.buttonStyle(.plain).font(.system(size:11,weight:.semibold))
    }
    var body:some View {
        VStack(alignment:.leading,spacing:6) {
            HStack(spacing:5) {
                Link(destination:MeterStore.panel) {
                    HStack(spacing:5) {
                        Image(systemName:"chart.bar.fill").foregroundStyle(mint)
                        Text(s.provider).fontWeight(.bold)
                        Text(country(s.country)).foregroundStyle(.white.opacity(0.78))
                    }
                }
                Spacer(minLength:1)
                if s.busy { Text(s.stage).foregroundStyle(mint) }
                else if let row = s.current { Text(row.date,style:.time).foregroundStyle(.white.opacity(0.73)) }
            }.font(.system(size:12)).minimumScaleFactor(0.7)
            HStack(spacing:8) {
                metric(s.download,"arrow.down",mint)
                metric(s.upload,"arrow.up",blue)
            }
            if !(s.downSamples ?? []).isEmpty || !(s.upSamples ?? []).isEmpty {
                HStack(spacing:8) {
                    Sparkline(height:22,samples:s.downSamples ?? [],color:mint)
                    Sparkline(height:22,samples:s.upSamples ?? [],color:blue)
                }
            }
            HStack(spacing:5) {
                if !s.error.isEmpty { Text(s.error).foregroundStyle(.orange) }
                else if let row = s.current {
                    Text("Задержка \(Int(row.ping.rounded())) мс  ·  Джиттер \(Int(row.jitter.rounded())) мс")
                } else { Text(s.busy ? "Идёт тест…" : "Запусти замер скорости") }
            }.font(.system(size:11)).foregroundStyle(.white.opacity(0.8)).minimumScaleFactor(0.8)
            Spacer(minLength:0)
            HStack(spacing:7) {
                Button(intent:MeterIntent(s.busy ? "stop" : "Полный")) {
                    Label(s.busy ? "Стоп" : "Измерить",systemImage:s.busy ? "stop.fill" : "play.fill")
                        .font(.system(size:12,weight:.bold)).frame(maxWidth:.infinity).frame(height:30)
                        .background(Color(red:0.16,green:0.38,blue:0.92),in:RoundedRectangle(cornerRadius:10))
                }.buttonStyle(.plain).accessibilityLabel(s.busy ? "Остановить замер" : "Измерить скорость, полный тест до 80 МБ")
                Link(destination:MeterStore.panel) {
                    Label("Панель",systemImage:"arrow.up.right").font(.system(size:12,weight:.medium))
                        .padding(.horizontal,12).frame(height:30).background(.white.opacity(0.12),in:RoundedRectangle(cornerRadius:10))
                }
            }
            if family == .systemLarge {
                HStack(spacing:5) {
                    control("Задержка","Отклик",icon:"timer")
                    control("Быстрый","Быстрый",icon:"bolt")
                    control("Расширенный","Расширенный",icon:"stopwatch")
                }.disabled(s.busy)
                HStack {
                    Text("Автозамер").fontWeight(.medium)
                    Spacer()
                    Button(intent:MeterIntent(s.auto ? "auto-off" : "auto-on")) {
                        Text(s.auto ? "Включён" : "Выключен").fontWeight(.bold).foregroundStyle(s.auto ? mint : .white)
                    }.buttonStyle(.plain)
                }.font(.system(size:12)).padding(.vertical,3)
                Divider().overlay(.white.opacity(0.18))
                Text("Последние замеры").font(.system(size:12,weight:.semibold))
                ForEach(Array(s.recent.prefix(3).enumerated()),id:\.offset) { _,row in
                    HStack(spacing:5) {
                        Text((row.verified ? "" : "⚠︎ ")+row.provider+" · "+country(row.country)).minimumScaleFactor(0.72)
                        Spacer(minLength:2)
                        if row.down == nil && row.up == nil {
                            Text("\(Int(row.ping.rounded())) мс").monospacedDigit()
                        } else {
                            Text("↓ "+fmt(row.down)+"  ↑ "+fmt(row.up)).monospacedDigit()
                        }
                        Text(row.date,style:.time).foregroundStyle(.white.opacity(0.65))
                    }.font(.system(size:11))
                }
                Spacer(minLength:0)
            }
        }.lineLimit(1).foregroundStyle(.white).padding(14)
        .containerBackground(for:.widget) {
            LinearGradient(colors:[Color(red:0.07,green:0.18,blue:0.20),Color(red:0.10,green:0.13,blue:0.23)],startPoint:.topLeading,endPoint:.bottomTrailing)
        }.widgetURL(MeterStore.panel)
    }
}

@main struct MeterWidget:Widget {
    var body:some WidgetConfiguration {
        StaticConfiguration(kind:MeterStore.kind,provider:StatusProvider()) { entry in
            MeterView(s:entry.state)
        }
        .configurationDisplayName("VPN Meter")
        .description("Замерь скорость, проверь задержку и сравни последние подключения.")
        .contentMarginsDisabled()
        .supportedFamilies([.systemMedium,.systemLarge])
    }
}
