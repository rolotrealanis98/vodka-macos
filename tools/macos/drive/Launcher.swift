import SwiftUI
import AppKit
import Charts

struct Launcher: View {
    static let tabs = ["Graphics","Session","Metal","Tuning","Stats","Tools"]
    @ObservedObject var session: Session
    var previewCheck: Readiness? = nil
    private var check: Readiness? { previewCheck ?? session.readiness }
    private var showCheck: Bool { (session.reviewing || previewCheck != nil) && check != nil && !session.busy }
    private var config: Configuration { session.config }
    let muted = Color(rgb:0xbfb9ce)

    var body: some View {
        if let stage = session.playStage {
            LaunchScreen(stage:stage,summary:config.summary(tall:session.tall))
        } else {
            settings
        }
    }

    private var settings: some View {
        HStack(spacing:0) {
            Poster(seriesX:config.seriesX).frame(width:362)
            if session.managingMods {
                ModsView(session:session).padding(30).padding(.top,12)
            } else {
            VStack(alignment:.leading,spacing:18) {
                HStack {
                    Text("GTA VI Launcher").font(.system(size:23,weight:.bold,design:.rounded))
                    Spacer()
                    Menu {
                        Button("Save profile as…",systemImage:"bookmark") { session.saveProfile() }
                        if !session.saved.isEmpty {
                            Menu("Remove profile") {
                                ForEach(session.saved.keys.sorted(),id:\.self) { name in
                                    Button(name) { session.removeProfile(name) }
                                }
                            }
                        }
                    } label: {
                        Image(systemName:"ellipsis.circle").font(.title2).foregroundStyle(muted)
                            .frame(width:28,height:28)
                    }.menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
                        .accessibilityLabel("Profile actions").help("Profile actions").disabled(session.busy)
                }
                Menu {
                    ForEach(session.choices.keys.sorted(),id:\.self) { name in
                        if let choice = session.choices[name] {
                            Button { session.config = choice } label: {
                                if choice == config { Label(name,systemImage:"checkmark") }
                                else { Text(name) }
                                Text(choice.summary(tall:session.tall))
                            }
                        }
                    }
                } label: {
                    HStack(spacing:14) {
                        Image(systemName:"steeringwheel").font(.system(size:25)).foregroundStyle(coral)
                        VStack(alignment:.leading,spacing:3) {
                            Text(session.currentName ?? config.title).font(.headline).lineLimit(1)
                            Text(config.summary(tall:session.tall)).foregroundStyle(muted).lineLimit(1)
                        }
                        Spacer()
                        Image(systemName:"chevron.up.chevron.down")
                    }.padding(15).background(Color.white.opacity(0.07),in:RoundedRectangle(cornerRadius:12))
                }.menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).disabled(session.busy)
                if showCheck {
                    HStack {
                        Text("Before you play").font(.headline)
                        Spacer()
                        Button("Back to settings") { session.reviewing = false }
                            .buttonStyle(.plain).foregroundStyle(coral).keyboardShortcut(.cancelAction)
                    }.frame(height:28)
                } else {
                    Picker("Settings",selection:$session.tab) {
                        ForEach(Self.tabs,id:\.self) { Text($0) }
                    }.labelsHidden().pickerStyle(.segmented).controlSize(.large).tint(Color(rgb:0xab4162))
                }
                Group {
                    if showCheck, let check {
                        ReadinessView(report:check,muted:muted)
                    } else {
                    switch session.tab {
                    case "Graphics": graphics
                    case "Session": playOptions
                    case "Metal": metal
                    case "Tuning": tuning
                    case "Stats": stats
                    default: tools
                    }
                    }
                }.frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.topLeading)
                if session.failed {
                    Button { NSWorkspace.shared.open(files.fileExists(atPath:logFile.path) ? logFile : profile) } label: {
                        Label(session.status,systemImage:"exclamationmark.triangle").lineLimit(2)
                    }.buttonStyle(.plain).foregroundStyle(coral)
                } else if showCheck {
                    Label("Offline   ·   Hardware RT   ·   \(config.fps) FPS cap",systemImage:"network.slash")
                        .foregroundStyle(muted)
                } else if !session.busy, let check {
                    Button { session.reviewing = true } label: {
                        HStack {
                            Label(check.headline,systemImage:check.warning ? "exclamationmark.triangle" : "gauge.with.dots.needle.50percent")
                                .lineLimit(1).foregroundStyle(check.warning ? coral : muted)
                            Spacer()
                            Text("Review usage ›").foregroundStyle(coral)
                        }.contentShape(Rectangle())
                    }.buttonStyle(.plain)
                } else if !session.busy && !session.preview {
                    Label("Checking GPU, memory and CPU…",systemImage:"gauge.with.dots.needle.50percent")
                        .foregroundStyle(muted)
                } else {
                    Label(session.status.isEmpty ? "Offline   ·   Hardware RT   ·   \(config.fps) FPS cap" : session.status,
                          systemImage:session.status.isEmpty ? "network.slash" : "info.circle")
                        .foregroundStyle(muted)
                }
                Button {
                    session.requestPlay { session.checkCloud(play:true) }
                } label: {
                    HStack {
                        if session.busy { ProgressView().controlSize(.small) }
                        else { Image(systemName:"play.fill") }
                        Text(session.busy ? "Session active" : check?.warning == true
                             ? (showCheck ? "Play anyway" : "Review before playing")
                             : session.compareLighting && session.supportsLightingTrial ? "Play with lighting test"
                             : session.options.preload ? "Preload & Play" : "Play")
                    }.font(.system(size:19,weight:.bold)).foregroundStyle(ink)
                        .frame(maxWidth:.infinity,minHeight:55)
                        .background(LinearGradient(colors:[Color(rgb:0xffbd85),coral,Color(rgb:0xff82a4)],
                                                   startPoint:.leading,endPoint:.trailing),in:RoundedRectangle(cornerRadius:12))
                }.buttonStyle(.plain).keyboardShortcut(.defaultAction).disabled(session.busy || (check == nil && !session.preview))
            }.padding(30).padding(.top,12)
            }
        }.background(Color(rgb:0x191726)).foregroundStyle(.white).tint(coral)
            .environment(\.colorScheme,.dark)
            .task(id:session.busy) {
                guard !session.preview else { return }
                session.readiness = nil
                guard !session.busy else { return }
                var last = await Task.detached(priority:.utility) { MacSample.collect() }.value
                while !Task.isCancelled {
                    do { try await Task.sleep(for:.seconds(session.readiness == nil ? 1 : 3)) } catch { return }
                    let next = await Task.detached(priority:.utility) { MacSample.collect() }.value
                    guard !Task.isCancelled else { return }
                    session.readiness = Readiness.compare(last,next)
                    last = next
                }
            }
    }

    var graphics: some View {
        VStack(alignment:.leading,spacing:12) {
            HStack { Text("Resolution & scaling"); Spacer(); Picker("Resolution & scaling",selection:$session.config.output) {
                ForEach(Configuration.outputs,id:\.self) { output in
                    Text(session.tall ? output.replacingOccurrences(of:"→ 1080p",with:"→ 1200p") : output).tag(output)
                }
            }.labelsHidden().pickerStyle(.menu) }
            Text(config.resolution(tall:session.tall))
                .font(.callout.monospacedDigit()).foregroundStyle(muted)
            Divider()
            HStack {
                Text("Real FPS cap")
                Spacer()
                Picker("Real FPS cap",selection:$session.config.fps) {
                    ForEach([30,40,60],id:\.self) { Text(String($0)).tag($0) }
                }.labelsHidden().pickerStyle(.segmented).fixedSize().tint(Color(rgb:0xab4162))
            }
            setting("MetalFX frame generation · 2×",Binding(get:{ config.generated },set:{session.config.frames = $0}))
                .disabled(!config.supportsGeneration || config.diagnostics != "Off")
            HStack {
                Text("Texture detail")
                Spacer()
                Picker("Texture detail",selection:$session.config.detail) {
                    ForEach(Configuration.Detail.allCases,id:\.self) { Text($0.rawValue).tag($0) }
                }.labelsHidden().pickerStyle(.segmented).fixedSize().tint(Color(rgb:0xab4162))
            }.help("Fine favors sharper distant textures. Choose Original or Soft if details shimmer in motion.")
            HStack {
                Text("Draw distance")
                Spacer()
                Picker("Draw distance",selection:$session.config.drawDistance) {
                    Text("Game default").tag(nil as Int?)
                    ForEach([50,60,70,80,90,100,125,150],id:\.self) { Text("\($0)%").tag(Optional($0)) }
                }.labelsHidden().pickerStyle(.menu)
            }.help("Controls how far objects and grass keep their detail. Game default uses your F10 setting.")
            setting("Directional line smoothing",$session.config.lines)
            setting("Vertical sync",$session.config.vsync)
        }.toggleStyle(.switch).disabled(session.busy)
            .onChange(of:config.output) {
                if !config.supportsGeneration { session.config.frames = false }
                if config.seriesX { session.config.fullReflections = true }
                if !config.supportsJitter && config.diagnostics.hasSuffix("jitter") {
                    session.config.diagnostics = "Off"
                }
            }
    }

    var playOptions: some View {
        VStack(alignment:.leading,spacing:12) {
            HStack {
                Text("Applies to all profiles").foregroundStyle(muted)
                Spacer()
                Button("Clean play") {
                    session.options = PlayOptions(fullscreen:true, preload:true)
                    session.config.diagnostics = "Off"
                    session.config.cache = true
                }.buttonStyle(.plain).foregroundStyle(coral)
                    .help("Fullscreen, HUD and diagnostics off, gameplay logs off, caching and full preload on")
            }
            setting("Fullscreen",$session.options.fullscreen)
                .help("Hide the menu bar and Dock on a single display. With multiple displays, use a borderless window.")
            HStack {
                Text("Performance HUD")
                Spacer()
                Picker("Performance HUD",selection:$session.options.hud) {
                    ForEach(PlayOptions.HUD.allCases,id:\.self) { Text($0.rawValue).tag($0) }
                }.labelsHidden().pickerStyle(.menu)
            }
            setting("Gameplay logs",Binding(get:{session.options.logging || config.diagnostics != "Off"},
                                           set:{session.options.logging = $0}))
                .disabled(config.diagnostics != "Off")
            Text(config.diagnostics == "Off" ? "F9 cycles the in-game HUD. Metal uses Apple’s overlay." : "Diagnostics require logs. Turn them off in Tuning.")
                .font(.callout).foregroundStyle(muted)
            Divider()
            setting("Preload before play",$session.options.preload)
            Text(session.options.preload
                 ? "Prepares shaders and loads known pipelines before every drive. Startup can take several minutes."
                 : "Faster startup. Loads likely pipelines first, using local driving history.")
                .font(.callout).foregroundStyle(muted).fixedSize(horizontal:false,vertical:true)
        }.toggleStyle(.switch).disabled(session.busy)
    }

    var metal: some View {
        VStack(alignment:.leading,spacing:12) {
            HStack {
                Text("Anisotropic filtering")
                Spacer()
                Picker("Anisotropic filtering",selection:$session.config.anisotropy) {
                    Text("Game default").tag(nil as Int?)
                    ForEach([2,4,8,16],id:\.self) { Text("\($0)×").tag(Optional($0)) }
                }.labelsHidden().pickerStyle(.menu)
            }
            Text("Keeps roads and angled surfaces clearer at a distance.")
                .font(.callout).foregroundStyle(muted).fixedSize(horizontal:false,vertical:true)
            Divider()
            setting(config.output == Configuration.nativeQHD && session.options.verified == true
                    ? "Full reflections · x64 trial" : "Full-detail reflections",$session.config.fullReflections)
                .disabled(config.seriesX || (session.options.verified == true && config.output != Configuration.nativeQHD))
                .help("Trace water and glass at full resolution without raising global illumination. May lower FPS.")
            setting("Fast GPU waits",$session.config.fence)
            setting("Parallel texture streaming",$session.config.streaming)
            setting("Native FP16 shaders",$session.config.nativeHalf)
            Text("Experimental. Changing FP16 rebuilds shaders. Turn it off if lighting or reflections look wrong.")
                .font(.callout).foregroundStyle(muted).fixedSize(horizontal:false,vertical:true)
        }.toggleStyle(.switch).disabled(session.busy)
    }

    var tuning: some View {
        VStack(alignment:.leading,spacing:12) {
            setting("Persistent pipeline cache",$session.config.cache)
            HStack {
                Text("Texture cache")
                Spacer()
                Picker("Texture cache",selection:$session.config.textureCacheGB) {
                    Text("Auto").tag(nil as Int?)
                    ForEach([2,4,8,12,16,24,32],id:\.self) { Text("\($0) GB").tag(Optional($0)) }
                }.labelsHidden().pickerStyle(.menu)
            }.help("Maximum memory for reusing textures after they leave view. The game can release them under memory pressure.")
            setting("Narrow destination barriers",$session.config.barrier)
            setting("Reuse HUD across frames",Binding(get:{config.generated && config.hud},set:{session.config.hud = $0})).disabled(!config.generated)
            if session.supportsLightingTrial {
                setting("Test lighting on next play",$session.compareLighting)
                    .help("Compare corrected material highlights and local shadows for one session. Keeps the current resolution and frame generation.")
            }
            Divider()
            HStack { Text("Diagnostics"); Spacer(); Picker("Diagnostics",selection:$session.config.diagnostics) {
                ForEach(Configuration.modes,id:\.self) { mode in
                    Text(mode).disabled(!config.supportsJitter && mode.hasSuffix("jitter"))
                }
            }.labelsHidden() }
            Text("Diagnostics use real frames only. Test one change at a time for a fair comparison.")
                .font(.callout).foregroundStyle(muted).fixedSize(horizontal:false,vertical:true)
        }.toggleStyle(.switch).disabled(session.busy)
    }

    func setting(_ label:String,_ value:Binding<Bool>) -> some View {
        HStack {
            Text(label)
            Spacer()
            Toggle(label,isOn:value).labelsHidden().accessibilityLabel(label)
        }
    }

    @ViewBuilder var stats: some View {
        if let r = session.report, !r.timeline.isEmpty {
            VStack(alignment:.leading,spacing:9) {
                HStack {
                    Text(r.presented == nil ? "Last logged play" : "Busy scenes").font(.headline)
                    Spacer()
                    if let presented = r.presented {
                        Text(String(format:"%.1f real · %.1f presented FPS",r.fps,presented)).bold()
                    } else {
                        Text(String(format:"%.1f real FPS",r.fps)).bold()
                    }
                }
                Chart {
                    ForEach(r.timeline.indices,id:\.self) { i in
                        LineMark(x:.value("Sample",i),y:.value("Frame time (ms)",r.timeline[i])).foregroundStyle(coral)
                    }
                    RuleMark(y:.value("30 FPS",1000.0/30)).lineStyle(StrokeStyle(dash:[4,4])).foregroundStyle(muted)
                }.chartXAxis(.hidden).frame(height:67)
                Text("Real frame time · peak sample per group · target 33.3 ms").font(.caption).foregroundStyle(muted)
                if let low = r.low, let timely = r.within30 {
                    Text(String(format:"1%% low %.1f FPS   ·   %.1f%% within 33.3 ms",low,timely))
                }
                Text("\(r.hitches) hitches over 100 ms").help("Busy scenes use intervals with at least 3,000 draws per frame.")
                if let cache = r.cache {
                    Text(String(format:"Texture reuse %.1f%%   ·   %.2f GiB peak",cache,r.peak))
                }
                if let available = r.available {
                    Text(String(format:"Minimum free %.1f GiB",available/1024) + (r.pressure.map { "   ·   Peak pressure: \($0)" } ?? ""))
                }
                Text("Shaders loaded per layout: " + (r.shaders.isEmpty ? "Unknown" : r.shaders.map(String.init).joined(separator:" / ")))
            }.monospacedDigit()
        } else {
            Text("Enable Gameplay logs in Session, then finish a drive to see frame times, texture reuse and memory here.").foregroundStyle(muted)
        }
    }

    var tools: some View {
        VStack(alignment:.leading,spacing:11) {
            HStack {
                Button("iCloud saves…",systemImage:"icloud") { session.checkCloud(play:false) }
                    .help("Compare Story snapshots and choose before importing.")
                Button("Import from \(session.peerName)…") { session.importSaves() }
                    .help("Transfer Story saves directly between Macs.")
            }.controlSize(.large).disabled(session.busy)
            link("Save backups","clock.arrow.circlepath",profile.appendingPathComponent("save-backups"))
            link("Saved games","folder",profile.appendingPathComponent("data"))
            Button { session.managingMods = true } label: {
                HStack { Label("Manage mods",systemImage:"puzzlepiece.extension"); Spacer(); Image(systemName:"chevron.right") }
                    .contentShape(Rectangle())
            }.buttonStyle(.plain).foregroundStyle(coral).disabled(session.busy)
            Divider()
            HStack {
                Button("Test runtime") { session.run("--probe") }
                Button("Prepare shaders") { session.run("--prepare-only") }
            }.controlSize(.large).disabled(session.busy)
            if files.fileExists(atPath:rollback.path) {
                setting("Use verified renderer for Play",Binding(get:{session.options.verified == true},
                    set:{session.options.verified = $0})).toggleStyle(.switch).disabled(session.busy || config.seriesX)
                    .help("Use the verified translation-only renderer on the next launch. Full-detail reflections require the new build.")
            }
            link("Session logs","chart.xyaxis.line",session.gameFolder)
            link("Launcher log","doc.text",logFile)
        }
    }

    func link(_ title:String,_ symbol:String,_ url:URL) -> some View {
        Button {
            if !NSWorkspace.shared.open(url) {
                session.failed = true; session.status = "Could not open \(title.lowercased())."
            }
        } label: {
            HStack { Label(title,systemImage:symbol); Spacer(); Image(systemName:"arrow.up.right") }
                .contentShape(Rectangle())
        }.buttonStyle(.plain).disabled(!files.fileExists(atPath:url.path))
    }
}

@main @MainActor
final class DriveApp: NSObject, NSApplicationDelegate, NSWindowDelegate {
    let session = Session()
    var window: NSWindow!

    static func installMenus(_ app:NSApplication) {
        let bar = NSMenu()
        func menu(_ title:String) -> NSMenu {
            let submenu = NSMenu(title:title)
            bar.addItem(withTitle:title,action:nil,keyEquivalent:"").submenu = submenu
            return submenu
        }
        let name = "GTA VI Launcher"
        let application = menu(name)
        application.addItem(withTitle:"About \(name)",action:#selector(NSApplication.orderFrontStandardAboutPanel(_:)),keyEquivalent:"")
        application.addItem(.separator())
        let services = NSMenu(title:"Services")
        application.addItem(withTitle:"Services",action:nil,keyEquivalent:"").submenu = services
        app.servicesMenu = services
        application.addItem(.separator())
        application.addItem(withTitle:"Hide \(name)",action:#selector(NSApplication.hide(_:)),keyEquivalent:"h")
        application.addItem(withTitle:"Hide Others",action:#selector(NSApplication.hideOtherApplications(_:)),keyEquivalent:"h").keyEquivalentModifierMask = [.option,.command]
        application.addItem(withTitle:"Show All",action:#selector(NSApplication.unhideAllApplications(_:)),keyEquivalent:"")
        application.addItem(.separator())
        application.addItem(withTitle:"Quit \(name)",action:#selector(NSApplication.terminate(_:)),keyEquivalent:"q")
        menu("File").addItem(withTitle:"Close Window",action:#selector(NSWindow.performClose(_:)),keyEquivalent:"w")
        let edit = menu("Edit")
        edit.addItem(withTitle:"Undo",action:Selector(("undo:")),keyEquivalent:"z")
        edit.addItem(withTitle:"Redo",action:Selector(("redo:")),keyEquivalent:"z").keyEquivalentModifierMask = [.shift,.command]
        edit.addItem(.separator())
        edit.addItem(withTitle:"Cut",action:#selector(NSText.cut(_:)),keyEquivalent:"x")
        edit.addItem(withTitle:"Copy",action:#selector(NSText.copy(_:)),keyEquivalent:"c")
        edit.addItem(withTitle:"Paste",action:#selector(NSText.paste(_:)),keyEquivalent:"v")
        edit.addItem(withTitle:"Select All",action:#selector(NSText.selectAll(_:)),keyEquivalent:"a")
        let windows = menu("Window")
        windows.addItem(withTitle:"Minimize",action:#selector(NSWindow.performMiniaturize(_:)),keyEquivalent:"m")
        windows.addItem(withTitle:"Bring All to Front",action:#selector(NSApplication.arrangeInFront(_:)),keyEquivalent:"")
        app.windowsMenu = windows
        app.mainMenu = bar
    }

    static func render<V: View>(_ view:V, to path:String) throws {
        let renderer = ImageRenderer(content:view)
        guard let image = renderer.cgImage,
              let data = NSBitmapImageRep(cgImage:image).representation(using:.png,properties:[:])
        else { throw CocoaError(.fileWriteUnknown) }
        try data.write(to:URL(fileURLWithPath:path))
    }

    static func main() throws {
        let app = NSApplication.shared
        let args = CommandLine.arguments
        if args.dropFirst().first?.hasPrefix("--") == true { app.setActivationPolicy(.accessory) }
        if args.last == "--check-menu" {
            installMenus(app)
            let items = app.mainMenu!.items.flatMap { $0.submenu?.items ?? [] }
            for (key,action) in [("q",#selector(NSApplication.terminate(_:))),("h",#selector(NSApplication.hide(_:))),
                                 ("w",#selector(NSWindow.performClose(_:))),("m",#selector(NSWindow.performMiniaturize(_:))),
                                 ("v",#selector(NSText.paste(_:)))] {
                precondition(items.contains { $0.keyEquivalent == key && $0.keyEquivalentModifierMask == .command && $0.action == action })
            }
            precondition(Bundle.main.object(forInfoDictionaryKey:"LSUIElement") as? Bool != true)
            precondition(app.target(forAction:#selector(NSApplication.terminate(_:))) as? NSApplication === app)
            return
        }
        if args.last == "--check-mods" {
            try ModLibrary.check()
            return
        }
        if args.last == "--check-load" {
            let session = Session(preview:true)
            var launches = 0
            func play() { session.requestPlay { launches += 1 } }
            play()
            precondition(launches == 0)
            var a = MacSample(time:1,pressure:1,gpu:0)
            a.processes[10] = .init(name:"Renderer",start:1,ticks:0,bytes:500_000_000,system:false)
            a.clients[9] = .init(pid:10,nanos:100)
            var b = a
            b.time = 2
            b.clients[9] = .init(pid:10,nanos:500_000_100)
            session.readiness = Readiness.compare(a,b)
            play()
            precondition(session.reviewing && launches == 0)
            session.reviewing = false
            play()
            precondition(session.reviewing && launches == 0)
            play()
            precondition(!session.reviewing && launches == 1)
            b.clients[9] = .init(pid:10,nanos:0)
            session.readiness = Readiness.compare(a,b)
            play()
            precondition(launches == 2 && session.readiness?.rows.first?.gpu == nil)
            b.pressure = 2
            precondition(Readiness.compare(a,b).warning)
            b.pressure = 1
            b.processes[10] = .init(name:"Renderer",start:1,ticks:0,bytes:6_000_000_000,system:false)
            precondition(Readiness.compare(a,b).warning)
            let old = MacSample.collect()
            Thread.sleep(forTimeInterval:1)
            let check = Readiness.compare(old,MacSample.collect())
            print(check.headline,check.pressureText,check.gpu as Any,check.rows.count,"groups")
            for row in check.rows.prefix(8) { print(row.title,row.cpu,row.gpu as Any,row.ram) }
            guard !check.rows.isEmpty else { exit(1) }
            return
        }
        if args.count == 3 && args[1] == "--icon" {
            try render(Icon(),to:args[2]); return
        }
        if args.count == 3 && args[1] == "--preview" {
            let model = Session(preview:true)
            for tab in Launcher.tabs + ["Usage","UsageNarrow","Graphics4K","Graphics4KNarrow","GraphicsQHD","GraphicsGrid","GraphicsDistance","GraphicsDistanceNarrow","GraphicsX","GraphicsXNarrow","Mods","ModsNarrow","ModsEmpty","ModsRoam","Preload","Playing"] {
                model.managingMods = tab.hasPrefix("Mods")
                if tab == "Preload" { model.playStage = "Preparing shaders" }
                if tab == "Playing" { model.playStage = "In game" }
                model.tab = tab.hasPrefix("Graphics") ? "Graphics" : tab
                if tab.hasPrefix("Graphics4K") { model.config = Configuration(25) }
                if tab == "GraphicsQHD" { model.config = Configuration(26) }
                if tab == "GraphicsGrid" { model.config = Configuration(27) }
                if tab.hasPrefix("GraphicsDistance") { model.config = Configuration(28) }
                if tab.hasPrefix("GraphicsX") { model.config = Configuration(29) }
                let width:CGFloat = ["Graphics","Graphics4K","GraphicsDistance","GraphicsX","Usage","Preload","Mods"].contains(tab) ? 830 : 800
                let height:CGFloat = width == 830 ? 620 : 600
                let sample = Readiness(rows:[
                    .init(name:"Blender",system:false,count:1,ram:8.2,cpu:148,gpu:57),
                    .init(name:"fseventsd",system:true,count:1,ram:14.5,cpu:101),
                    .init(name:"Google Chrome Helper (Renderer)",system:false,count:9,ram:5.3,cpu:34,gpu:4),
                    .init(name:"WindowServer",system:true,count:1,ram:1.4,cpu:24,gpu:8),
                    .init(name:"agy",system:false,count:18,ram:2.9,cpu:1)
                ],gpu:68,pressure:2,busyGPU:true)
                let view = NSHostingView(rootView:Launcher(session:model,previewCheck:tab.hasPrefix("Usage") ? sample : nil).frame(width:width,height:height))
                view.appearance = NSAppearance(named:.darkAqua)
                view.frame = NSRect(x:0,y:0,width:width,height:height)
                view.layoutSubtreeIfNeeded()
                let rep = view.bitmapImageRepForCachingDisplay(in:view.bounds)!
                view.cacheDisplay(in:view.bounds,to:rep)
                try rep.representation(using:.png,properties:[:])!.write(to:URL(fileURLWithPath:args[2]+tab+".png"))
            }
            return
        }
        if args.last == "--verify" || args.last == "--verify-options" {
            let optionsOnly = args.last == "--verify-options"
            let hd = Configuration(19)
            var baseline = Configuration(17)
            baseline.soft = false
            let legacy = try JSONDecoder().decode(Configuration.self,from:JSONEncoder().encode(baseline))
            precondition(legacy.textureCacheGB == nil && !legacy.arguments("--play").contains("--texture-cache-gb"))
            baseline.textureCacheGB = 4
            precondition(hd == baseline && hd.arguments("--play").joined(separator:" ").contains("--texture-cache-gb 4"))
            let savedHD = try JSONDecoder().decode(Configuration.self,from:JSONEncoder().encode(hd))
            precondition(savedHD == hd)
            var plus = Configuration(20)
            let plusArgs = plus.arguments("--play")
            for (preset, mode) in [(21,"1008p"), (22,"1080p")] {
                var expected = plusArgs
                expected[expected.firstIndex(of:"--render-mode")! + 1] = mode
                precondition(Configuration(preset).arguments("--play") == expected)
            }
            precondition(plusArgs.contains("--fine-textures") && !plusArgs.contains("--soft-textures"))
            precondition(plusArgs.contains("--real-frames") && plus.textureCacheGB == 16)
            let savedPlus = try JSONDecoder().decode(Configuration.self,from:JSONEncoder().encode(plus))
            precondition(savedPlus == plus)
            plus.detail = .original
            plus.textureCacheGB = 4
            precondition(plus == hd)
            var trial = Configuration(17)
            precondition(trial.fps == 40 && !trial.generated && trial.renderMode == "960p")
            trial.fps = 60
            precondition(trial.arguments("--play").contains("60"))
            let restored = try JSONDecoder().decode(Configuration.self,from:JSONEncoder().encode(trial))
            precondition(restored == trial)
            let full = PlayOptions(fullscreen:true,hud:.metal,preload:true)
            var native = Configuration(23)
            var reference = Configuration(22)
            reference.textureCacheGB = 24
            var ultra = Configuration(24)
            var uhd = ultra
            uhd.fps = 60
            uhd.output = Configuration.ultraHD
            precondition(uhd == Configuration(25) && uhd.outputSize == "4k" && uhd.renderMode == "1080p")
            let restoredUltra = try JSONDecoder().decode(Configuration.self,from:JSONEncoder().encode(ultra))
            precondition(restoredUltra == ultra)
            for action in ["--play","--prepare-only"] {
                let flags = ultra.arguments(action,options:full)
                precondition(!flags.contains("--parallel-render") && flags.contains("--pipeline-cache"))
                precondition(["--anisotropy","16","--streaming","--native-half","--fence-probe","--real-frames"].allSatisfy(flags.contains))
            }
            var measured = ultra
            precondition(!ultra.arguments("--play").contains("--full-reflections"))
            measured.fullReflections = true
            let restoredGrid = try JSONDecoder().decode(Configuration.self,from:JSONEncoder().encode(measured))
            precondition(restoredGrid.arguments("--play").contains("--full-reflections"))
            measured.fullReflections = false
            precondition(measured == ultra)
            measured.diagnostics = "GPU timing"
            measured.streaming = false
            measured.fence = false
            let measuredArgs = measured.arguments("--play")
            precondition(measuredArgs.contains("--gpu-times") && !measuredArgs.contains("--parallel-render"))
            precondition(!measuredArgs.contains("--streaming") && !measuredArgs.contains("--fence-probe"))
            precondition(!reference.arguments("--play").contains("--parallel-render"))
            ultra.nativeHalf = false
            ultra.streaming = false
            ultra.anisotropy = nil
            ultra.fence = false
            precondition(ultra == reference)
            var nativeArgs = reference.arguments("--play",options:full)
            nativeArgs[nativeArgs.firstIndex(of:"--render-mode")! + 1] = "native"
            precondition(native.arguments("--play",options:full) == nativeArgs)
            precondition(nativeArgs.contains("--line-aa") && native.resolution(tall:true) == "1920 × 1200 native")
            native.diagnostics = "GPU timing"
            precondition(native.arguments("--play",options:full).contains("--gpu-times"))
            let play = Configuration(16).arguments("--play",options:full)
            var rollbackOptions = full
            rollbackOptions.verified = true
            let qhd = Configuration(26).arguments("--play",options:rollbackOptions)
            precondition(qhd.contains("--verified-renderer") && qhd.contains("--real-frames"))
            precondition(qhd.joined(separator:" ").contains("--output 1440p --render-mode native --fps 60"))
            let grid = Configuration(27).arguments("--play",options:rollbackOptions)
            precondition(grid.contains("--reflection-trial") && grid.contains("--full-reflections") && !grid.contains("--verified-renderer"))
            var distance = Configuration(28)
            let midpoint = Configuration(29)
            let x = midpoint.arguments("--play", options:rollbackOptions)
            precondition(midpoint.generated && x.contains("series-x") && x.contains("1620p") && x.contains("native"))
            precondition(x.contains("--full-reflections") && !x.contains("--real-frames") && !x.contains("--verified-renderer"))
            precondition(distance.arguments("--play",options:rollbackOptions).joined(separator:" ").contains("--draw-distance 125"))
            distance.drawDistance = nil
            precondition(distance.arguments("--play",options:rollbackOptions) == grid)
            ultra.fullReflections = true
            let fallback = ultra.arguments("--play", options:rollbackOptions)
            precondition(fallback.contains("--verified-renderer") && !fallback.contains("--full-reflections"))
            precondition(play.contains("--prewarm") && !play.contains("--learn-stalls"))
            precondition(play.contains("--no-play-log") && play.contains("--fullscreen") && play.contains("metal"))
            precondition(!Configuration(4).arguments("--play",options:full).contains("--no-play-log"))
            precondition(!Configuration(8).arguments("--prepare-only",options:full).contains("--prewarm"))
            var expected = Configuration(8).arguments("--play")
            expected[expected.firstIndex(of:"--render-mode")! + 1] = "960p"
            precondition(Configuration(16).arguments("--play") == expected)
            for n in 1...names.count {
                let config = Configuration(n)
                precondition(config.preset == n)
                let args = config.arguments("--play")
                precondition(args.suffix(2) == ["--play","--learn-stalls"])
                // Check this checkout's grammar even on a bench with a different installed runtime.
                let source = URL(fileURLWithPath:#filePath).deletingLastPathComponent()
                    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
                let p = command(config.arguments("--check",options:n == 16 || n >= 19 ? full : PlayOptions())
                                + (optionsOnly ? ["--validate-options"] : []), directory:optionsOnly ? source : root)
                try p.run(); p.waitUntilExit()
                guard p.terminationStatus == 0 else { throw CocoaError(.executableLoad) }
            }
            return
        }
        if args.count == 2 && ["--verify-runtime", "--play-saved", "--play-saved-mesh"].contains(args[1]) {
            let play = args[1] != "--verify-runtime"
            let model = Session(preview: !play)
            model.run(play ? "--play" : "--probe", meshPrune: args[1] == "--play-saved-mesh")
            while model.busy { RunLoop.main.run(until:Date().addingTimeInterval(0.1)) }
            print(model.status)
            if model.failed { exit(1) }
            return
        }
        let delegate = DriveApp()
        app.setActivationPolicy(.regular)
        installMenus(app)
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        window = NSWindow(contentRect:NSRect(x:0,y:0,width:830,height:620),
                          styleMask:[.titled,.closable,.miniaturizable,.fullSizeContentView],backing:.buffered,defer:false)
        window.title = "GTA VI Launcher"
        session.showLauncher = { [weak self] show in
            guard let window = self?.window, !window.isMiniaturized else { return }
            if show { window.orderFront(nil) } else { window.orderOut(nil) }
        }
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.appearance = NSAppearance(named:.darkAqua)
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.isMovableByWindowBackground = true
        window.contentView = NSHostingView(rootView:Launcher(session:session).frame(width:830,height:620).ignoresSafeArea())
        window.center()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }
    func windowShouldClose(_ sender:NSWindow) -> Bool { !session.busy }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender:NSApplication) -> Bool { !session.busy }
    func applicationShouldHandleReopen(_ sender:NSApplication,hasVisibleWindows flag:Bool) -> Bool {
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.makeKeyAndOrderFront(nil); return true
    }
    func applicationShouldTerminate(_ sender:NSApplication) -> NSApplication.TerminateReply {
        if session.busy { window.makeKeyAndOrderFront(nil); return .terminateCancel }
        return .terminateNow
    }
}
