import SwiftUI

// Samples are successful blocks in order of completion. Each series has its own zero baseline.
struct Sparkline: View, Animatable {
    var animatableData:Double
    init(height:CGFloat = 30,samples:[Double],color:Color) {
        self.height = height
        self.samples = samples
        self.color = color
        self.animatableData = Double(max(0,samples.count-1))
    }
    var height:CGFloat = 30
    let samples:[Double]
    let color:Color
    var body: some View {
        Canvas { context,size in
            let floor = size.height - 2
            let width = size.width - 7
            guard let maxValue = samples.max(), maxValue > 0 else {
                var line = Path()
                line.move(to:CGPoint(x:2,y:floor/2))
                line.addLine(to:CGPoint(x:width+3,y:floor/2))
                context.stroke(line,with:.color(color.opacity(0.30)),style:StrokeStyle(lineWidth:1,dash:[3,4]))
                return
            }
            let step = width/max(1,animatableData)
            let points = samples.enumerated().map { i, n in
                let x = min(Double(i),max(0,animatableData))
                let fraction = min(1,max(0,x-Double(i)+1))
                let previous = samples[max(0,i-1)]
                let value = previous+(n-previous)*fraction
                return CGPoint(x:3+x*step, y:floor-4-(floor-9)*value/maxValue)
            }
            guard let first = points.first,let last = points.last else { return }
            var line = Path()
            line.move(to:first)
            for (a,b) in zip(points,points.dropFirst()) {
                line.addCurve(to:b,control1:CGPoint(x:a.x+step*0.42,y:a.y),control2:CGPoint(x:b.x-step*0.42,y:b.y))
            }
            var fill = line
            fill.addLine(to:.init(x:last.x,y:floor))
            fill.addLine(to:.init(x:first.x,y:floor))
            fill.closeSubpath()
            let fade = Gradient(colors:[color.opacity(0.29),color.opacity(0)])
            context.fill(fill,with:.linearGradient(fade,startPoint:.zero,endPoint:.init(x:0,y:floor)))
            context.stroke(line,with:.color(color),style:StrokeStyle(lineWidth:1.6,lineCap:.round,lineJoin:.round))
            context.fill(Path(ellipseIn:CGRect(x:last.x-3,y:last.y-3,width:6,height:6)),with:.color(color))
        }
        .frame(height:height).accessibilityHidden(true)
    }
}

