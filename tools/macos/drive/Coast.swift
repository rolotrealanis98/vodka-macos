import SwiftUI

extension Color {
    init(rgb: Int) {
        self.init(red: Double(rgb >> 16)/255, green: Double((rgb >> 8) & 255)/255, blue: Double(rgb & 255)/255)
    }
}

let coral = Color(rgb: 0xff937f)
let ink = Color(rgb: 0x161326)

// A print-style coastal skyline, drawn at any backing scale.
struct Coast: View {
    var body: some View {
        Canvas { c, size in
            c.scaleBy(x: size.width / 400, y: size.height / 600)
            let sky = Gradient(colors: [0x33255f,0x984898,0xf96d93,0xffb479,0xff7e80,0x623978,0x17152f].map(Color.init(rgb:)))
            c.fill(Path(CGRect(x:0,y:0,width:400,height:600)), with:.linearGradient(sky,startPoint:.zero,endPoint:CGPoint(x:0,y:560)))
            func rect(_ x: Double,_ y: Double,_ w: Double,_ h: Double,_ color: Color) {
                c.fill(Path(CGRect(x:x,y:y,width:w,height:h)),with:.color(color))
            }
            let sun = Path(ellipseIn:CGRect(x:126,y:155,width:185,height:185))
            c.fill(sun,with:.linearGradient(Gradient(colors:[.white,Color(rgb:0xffdd86),coral]),
                                           startPoint:CGPoint(x:0,y:150),endPoint:CGPoint(x:0,y:334)))
            for i in 0..<11 {
                let t = Double(i)
                rect(95,226+t*10,225,0.6+t*0.4,Color(rgb:0xff8986))
            }
            for i in 0..<48 {
                let x = Double(i*83 % 438)-65, y = Double(i*71 % 195)+84
                rect(x,y,Double(i*63 % 80)+10,CGFloat(i%3)+0.5,.white.opacity(0.13))
            }
            for layer in 0...1 {
                for i in 0..<27 {
                    let x = Double(i*17-9), h = Double((i*41+layer*17)%62 + 12) + (i == 18 ? 51 : 0)
                    let y = 343 - h + Double(layer*25)
                    let tone = Color(rgb:layer == 0 ? 0x9a4574 : 0x492958)
                    rect(x,y,Double(14+i%7),350-y,tone)
                    if i%3 == 0 { rect(x+4,y-6,8,6,tone); rect(x+9,y-17,1,12,tone) }
                    for row in 0..<max(0,Int((340-y)/6)) {
                        for col in 0..<3 where (row*7+col*3+i)%5 < 2 {
                            rect(x+3+Double(col*4),y+4+Double(row*6),2,2,Color(rgb:0xffce95).opacity(0.65))
                        }
                    }
                }
            }
            rect(0,340,400,6,ink)
            for i in 0..<270 {
                let y = Double(i*47%155)
                let x = Double(i*193%431)-30
                rect(x,347+y,Double(i%31)+4,Double(i%3)+0.6,
                     abs(x-204) < 18+y/3 ? Color(rgb:0xffcd8b).opacity(0.66) : ink.opacity(0.28))
            }
            func palm(_ x: CGFloat,_ y: CGFloat,_ scale: CGFloat) {
                var g = c
                g.translateBy(x:x,y:y)
                g.scaleBy(x:scale,y:abs(scale))
                var trunk = Path()
                trunk.move(to:.zero)
                trunk.addQuadCurve(to:CGPoint(x:-105,y:380),control:CGPoint(x:0,y:175))
                trunk.addLine(to:CGPoint(x:-68,y:380))
                trunk.addQuadCurve(to:CGPoint(x:6,y:0),control:CGPoint(x:9,y:190))
                g.fill(trunk,with:.color(ink))
                for i in 0..<10 {
                    var leaf = g
                    if i%2 == 1 { leaf.scaleBy(x:-1,y:1) }
                    leaf.rotate(by:.degrees([-62.0,-50,-29,-24,-5,4,19,25,46,57][i]))
                    let len = CGFloat([78,68,104,109,121,127,102,99,82,73][i])
                    var rib = Path()
                    rib.move(to:.zero)
                    rib.addQuadCurve(to:CGPoint(x:len,y:26),control:CGPoint(x:len*0.55,y:-36))
                    leaf.stroke(rib,with:.color(ink),lineWidth:3)
                    for j in 0..<32 {
                        let t = CGFloat(j)/32, px = t*len, py = -72*t*(1-t)+26*t*t
                        let reach = (1-t)*CGFloat(32+j%11)
                        var blade = Path()
                        blade.move(to:CGPoint(x:px,y:py))
                        blade.addQuadCurve(to:CGPoint(x:px+reach*0.74,y:py+reach),control:CGPoint(x:px+reach*0.6,y:py+3))
                        blade.addLine(to:CGPoint(x:px+5,y:py))
                        leaf.fill(blade,with:.color(ink))
                    }
                }
            }
            palm(360,265,-0.64)
            palm(53,185,1.04)
        }.clipped().accessibilityHidden(true)
    }
}

// Loaded locally, never shipped with the launcher sources.
private let splash = NSImage(contentsOf:home.appendingPathComponent("gta-vi/game/xbs_splash.png"))

struct Poster: View {
    var seriesX = false
    var body: some View {
        if let splash {
            GeometryReader { bounds in
                let h = bounds.size.width * 1.44
                ZStack(alignment:.bottom) {
                    ink
                    Image(nsImage:splash).resizable().scaledToFill()
                        .offset(x:h*0.042)
                        .frame(width:bounds.size.width,height:h).clipped()
                        .mask(LinearGradient(stops:[.init(color:.clear,location:0),
                            .init(color:.black,location:0.09),.init(color:.black,location:0.86),
                            .init(color:.clear,location:1)],startPoint:.top,endPoint:.bottom))
                        .frame(maxHeight:.infinity)
                        .accessibilityLabel("Grand Theft Auto VI")
                    Text(seriesX ? "SERIES X   /   CROSSARCH" : "SERIES S   /   CROSSARCH")
                        .font(.system(size:11,weight:.bold)).italic().tracking(2)
                        .foregroundStyle(coral).padding(.bottom,24)
                }.clipped()
            }
        } else {
            fallback
        }
    }
    private var fallback: some View {
        ZStack {
            Coast()
            LinearGradient(stops:[.init(color:.clear,location:0.58),.init(color:ink,location:0.94)],
                           startPoint:.top,endPoint:.bottom)
            VStack(alignment:.leading,spacing:0) {
                Text("VODKA").font(.system(size:32,weight:.black)).italic().tracking(-1)
                Spacer()
                Text("GRAND THEFT").tracking(-1)
                Text("AUTO VI").tracking(-1)
                Text(seriesX ? "SERIES X   /   CROSSARCH" : "SERIES S   /   CROSSARCH").font(.system(size:11,weight:.bold)).tracking(2)
                    .foregroundStyle(coral).padding(.top,14)
            }.font(.system(size:48,weight:.black).width(.condensed)).italic()
                .frame(maxWidth:.infinity,alignment:.leading).padding(30).padding(.top,18)
        }.foregroundStyle(.white)
    }
}

struct LaunchScreen: View {
    let stage: String
    let summary: String
    var body: some View {
        VStack(spacing:0) {
            if let splash {
                Image(nsImage:splash).resizable().scaledToFit().layoutPriority(1)
                    .accessibilityLabel("Grand Theft Auto VI")
            } else {
                Coast()
            }
            HStack(spacing:16) {
                if stage == "In game" {
                    Image(systemName:"gamecontroller.fill").foregroundStyle(coral)
                } else {
                    ProgressView().controlSize(.regular)
                }
                VStack(alignment:.leading,spacing:5) {
                    Text(stage).font(.title2.bold())
                    Text(summary).foregroundStyle(Color(rgb:0xbfb9ce))
                }
                Spacer()
                Button("Minimize") { NSApp.keyWindow?.miniaturize(nil) }
            }.padding(.horizontal,32).frame(maxHeight:.infinity)
        }.background(ink).foregroundStyle(.white).environment(\.colorScheme,.dark)
    }
}

struct Icon: View {
    var body: some View {
        ZStack {
            if let splash {
                Image(nsImage:splash).resizable().scaledToFill().offset(x:35)
            } else {
                Coast()
                Text("V").font(.system(size:690,weight:.black)).italic().foregroundStyle(.white)
                    .shadow(color:ink,radius:0,x:0,y:20).offset(x:-35)
            }
        }.frame(width:824,height:824).clipShape(RoundedRectangle(cornerRadius:184))
            .frame(width:1024,height:1024)
    }
}
