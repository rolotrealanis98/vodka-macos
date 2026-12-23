import SwiftUI
import AppKit

let files = FileManager.default
let home = files.homeDirectoryForCurrentUser
let hub = home.appendingPathComponent("Documents/GitHub/personal/gta-vi-mac")
let checkout = hub.appendingPathComponent("vodka-macos-rolo")
let root = files.fileExists(atPath:checkout.appendingPathComponent("start-macos.sh").path)
    ? checkout : home.appendingPathComponent("Documents/GitHub/personal/vodka-macos-rolo")
let rollback = hub.appendingPathComponent("builds/vodka/750ac18a/vodka.exe")
let profiles = home.appendingPathComponent(".cache/vodka-macos/profiles")
let studio = files.fileExists(atPath:profiles.appendingPathComponent("m5-play/launcher.json").path)
let profile = profiles.appendingPathComponent(studio ? "m5-play" : "crossarch-ultra")
let nativePackage = profile.appendingPathComponent("native-host")
let hasNativePackage = files.fileExists(atPath:nativePackage.path)
let playHome = profile.appendingPathComponent("translator-comparison/.play/" + (hasNativePackage ? "crossarch-native" : "crossarch"))
let wine16 = root.appendingPathComponent("target/macos/wine16/MetalSharp-Wine.app")
let wine17 = root.appendingPathComponent("target/macos/wine17/MetalSharp-Wine.app")
let wine = files.isExecutableFile(atPath:wine16.appendingPathComponent("Contents/MacOS/wine").path) ? wine16 : wine17
let fsr = root.appendingPathComponent("target/macos/fsr4-2f65640")
let logFile = profile.appendingPathComponent("drive-launcher.log")
let lock = profile.appendingPathComponent("launch.lock")
let names = ["Native 1080p", "MetalFX", "MetalFX · 2×", "GPU timing",
             "Soft textures", "Soft textures · 2×", "Line smoothing", "Drive",
             "Jitter · normal", "Jitter · reversed", "Fence probe", "Barrier tuning",
             "Shared HUD", "FSR 4 · 2×", "FSR 4", "Balanced", "Performance", "Performance · 720p",
             "Performance HD", "Performance HD+", "HD+ · 1008p", "HD+ · 1080p", "HD+ Native",
             "Performance Ultra", "MetalFX 4K", "Native 1440p", "1440p · Reflection trial",
             "1440p · Extended distance", "1620p · Series X · 2×"]

// Session preferences follow the player across presets. Keep old saved
// configurations decodable and avoid renaming a profile on a HUD change.
struct PlayOptions: Codable {
    enum HUD: String, Codable, CaseIterable {
        case off = "Off", mini = "Mini", full = "Full", metal = "Metal"
    }
    var fullscreen = false
    var hud = HUD.off
    var logging = false
    var preload = false
    var verified: Bool?
}

struct Configuration: Codable, Equatable {
    var output = "MetalFX"
    var frames = true, soft = true, lines = true, cache = true
    var vsync = false, fence = false, barrier = false, hud = false
    var diagnostics = "Off"
    var textureCacheGB: Int?
    var anisotropy: Int?
    var drawDistance: Int?
    private var fullGrid: Bool?
    var fullReflections: Bool {
        get { fullGrid == true }
        set { fullGrid = newValue ? true : nil }
    }
    private var halfShaders: Bool?, streamBursts: Bool?
    var nativeHalf: Bool {
        get { halfShaders == true }
        set { halfShaders = newValue ? true : nil }
    }
    var streaming: Bool {
        get { streamBursts == true }
        set { streamBursts = newValue ? true : nil }
    }
    // Preserve the soft flag in existing saved profiles.
    private var detailed: Bool?
    enum Detail: String, CaseIterable {
        case soft = "Soft", original = "Original", fine = "Fine"
    }
    var detail: Detail {
        get { soft ? .soft : detailed == true ? .fine : .original }
        set {
            soft = newValue == .soft
            detailed = newValue == .fine ? true : nil
        }
    }
    // Older saved profiles omit this field. Missing means the original 30 FPS.
    private var cap: Int?
    var fps: Int {
        get { cap ?? 30 }
        set { cap = newValue == 30 ? nil : newValue }
    }
    static let balancedOutput = "MetalFX · 960p"
    static let performanceOutput = "960p → 1080p"
    static let fastOutput = "720p → 1080p"
    static let mediumOutput = "900p → 1080p"
    static let fineOutput = "1008p → 1080p"
    static let fullOutput = "MetalFX · 1080p"
    static let ultraHD = "1080p → 4K"
    static let nativeQHD = "Native 1440p"
    static let nativeX = "Native 1620p"
    static let nativeSmooth = "Native 1512p"
    static let nativeXQHD = "Native 1440p · Series X"
    static let outputs = ["Native", nativeQHD, nativeXQHD, nativeSmooth, nativeX, "MetalFX", balancedOutput, "FSR 4", ultraHD, fullOutput, fineOutput, performanceOutput, mediumOutput, fastOutput]
    static let modes = ["Off", "GPU timing", "Normal jitter", "Reversed jitter"]

    init(_ preset: Int = 8) {
        if preset == 29 {
            self = Configuration(28)
            output = Self.nativeX
            frames = true
            return
        }
        if preset == 28 {
            self = Configuration(27)
            drawDistance = 125
            return
        }
        if (25...27).contains(preset) {
            self = Configuration(24)
            output = preset == 25 ? Self.ultraHD : Self.nativeQHD
            fullReflections = preset == 27
            fps = 60
            return
        }
        let number = preset == 16 ? 8 : preset >= 17 ? 7 : preset
        if preset >= 17 {
            output = preset == 18 ? Self.fastOutput : Self.performanceOutput
            cap = 40
        }
        if preset == 16 { output = Self.balancedOutput }
        else if number == 1 { output = "Native" }
        else if [14,15].contains(number) { output = "FSR 4" }
        frames = [3,6,8,11,12,13,14].contains(number)
        soft = number >= 5 && preset != 19
        if preset == 19 { textureCacheGB = 4 }
        if preset >= 20 {
            detail = .fine
            textureCacheGB = 16
            if preset == 21 { output = Self.fineOutput }
            if preset == 22 || preset == 24 { output = Self.fullOutput }
            if preset == 23 {
                output = "Native"
                textureCacheGB = 24
            }
        }
        lines = [7,8,11,12,13,14,15].contains(number)
        fence = number == 11 || preset == 24
        barrier = number == 12
        hud = number == 13
        diagnostics = [4:"GPU timing", 9:"Normal jitter", 10:"Reversed jitter"][number] ?? "Off"
        if preset == 24 {
            textureCacheGB = 24
            anisotropy = 16
            streaming = true
            nativeHalf = true
        }
    }

    var preset: Int? { (1...names.count).first { self == Configuration($0) } }
    var title: String { preset.map { names[$0-1] } ?? "Custom" }
    var seriesX: Bool { [Self.nativeX,Self.nativeSmooth,Self.nativeXQHD].contains(output) }
    var native: Bool { output == "Native" || output == Self.nativeQHD || seriesX }
    var supportsGeneration: Bool { !native || seriesX }
    var outputSize: String {
        if output == Self.nativeSmooth { return "1512p" }
        if output == Self.nativeXQHD { return "1440p" }
        if seriesX { return "1620p" }
        if output == Self.mediumOutput { return "1080p" }
        if output == Self.nativeQHD { return "1440p" }
        if output == Self.ultraHD { return "4k" }
        return native || [Self.performanceOutput, Self.fastOutput, Self.fineOutput, Self.fullOutput].contains(output) ? "1080p" : "1440p"
    }
    var renderMode: String {
        if native { return "native" }
        if output == Self.mediumOutput { return "900p" }
        if output == Self.fineOutput { return "1008p" }
        if output == Self.fastOutput { return "quality" }
        return output == Self.balancedOutput || output == Self.performanceOutput ? "960p" : "1080p"
    }
    var supportsJitter: Bool { renderMode == "1080p" && outputSize == "1440p" }
    func resolution(tall: Bool) -> String {
        if output == Self.nativeSmooth { return "2688 × 1512 native" }
        if output == Self.nativeXQHD { return "2560 × 1440 native" }
        if seriesX { return "2880 × 1620 native" }
        if output == Self.mediumOutput { return tall ? "1440 × 896  →  1920 × 1200" : "1600 × 896  →  1920 × 1080" }
        if output == Self.nativeQHD { return "2560 × 1440 native" }
        if output == Self.ultraHD { return "1920 × 1088  →  3840 × 2160" }
        if tall {
            if native { return "1920 × 1200 native" }
            let input = ["quality":"1152 × 720", "960p":"1536 × 960", "1008p":"1616 × 1008"][renderMode] ?? "1728 × 1088"
            return input + (outputSize == "1080p" ? "  →  1920 × 1200" : "  →  2560 × 1600")
        }
        if native { return "1920 × 1080 native" }
        if output == Self.fullOutput { return "1920 × 1080  →  1920 × 1080" }
        if renderMode == "1008p" { return "1792 × 1008  →  1920 × 1080" }
        let input = renderMode == "quality" ? "1280 × 720" : renderMode == "960p" ? "1712 × 960" : "1920 × 1080"
        return input + (outputSize == "1080p" ? "  →  1920 × 1080" : "  →  2560 × 1440")
    }
    var generated: Bool { supportsGeneration && frames && diagnostics == "Off" }
    func summary(tall: Bool) -> String {
        if seriesX { return "\(outputSize)  ·  Full reflections  ·  \(generated ? "2× frames" : "Real frames")" }
        if output == Self.nativeQHD { return fullReflections ? "1440p  ·  Full reflections  ·  Real frames" : "1440p  ·  Native  ·  Real frames" }
        let mode = !native && outputSize != "1440p" ? "MetalFX" : output
        return "\(displaySize(tall: tall))  ·  \(mode)  ·  \(generated ? "2× frames" : "Real frames")"
    }
    func displaySize(tall: Bool) -> String {
        if seriesX { return outputSize }
        if output == Self.nativeQHD { return "1440p" }
        if output == Self.ultraHD { return "4K" }
        return tall ? (outputSize == "1080p" ? "1200p" : "1600p") : outputSize
    }
    func arguments(_ action: String, options: PlayOptions = PlayOptions()) -> [String] {
        var a = ["--compare-runtime","crossarch","--thread-qos","--no-effects","--wine",wine.path,
                 "--output",outputSize,"--render-mode",renderMode,"--fps",String(fps)]
        if cache { a.append("--pipeline-cache") }
        if let textureCacheGB { a += ["--texture-cache-gb", String(textureCacheGB)] }
        if !generated { a.append("--real-frames") }
        switch detail {
        case .soft: a.append("--soft-textures")
        case .fine: a.append("--fine-textures")
        case .original: break
        }
        if lines { a.append("--line-aa") }
        if vsync { a.append("--vsync") }
        if fence { a.append("--fence-probe") }
        if let anisotropy { a += ["--anisotropy",String(anisotropy)] }
        if let drawDistance { a += ["--draw-distance",String(drawDistance)] }
        if seriesX {
            a += ["--console", "series-x", "--reflection-trial", "--full-reflections"]
        }
        else if output == Self.nativeQHD && fullReflections && options.verified == true {
            a += ["--reflection-trial", "--full-reflections"]
        }
        else if options.verified == true && action == "--play" { a.append("--verified-renderer") }
        else if fullReflections { a.append("--full-reflections") }
        if streaming { a.append("--streaming") }
        if nativeHalf { a.append("--native-half") }
        if barrier { a.append("--barrier-after") }
        if hud && generated { a.append("--compact-hud") }
        if output == "FSR 4" { a += ["--fsr4","full-rg","--fsr4-src",fsr.path] }
        if options.fullscreen { a.append("--fullscreen") }
        a += ["--hud",options.hud.rawValue.lowercased()]
        if ["--play","--check"].contains(action) && !options.logging && diagnostics == "Off" {
            a.append("--no-play-log")
        }
        if ["--play","--check"].contains(action) {
            if diagnostics == "GPU timing" { a.append("--gpu-times") }
            if supportsJitter && diagnostics.hasSuffix("jitter") {
                a += ["--temporal-test", diagnostics == "Normal jitter" ? "normal" : "reverse"]
            }
        }
        return a + (action == "--play" ? [action,options.preload ? "--prewarm" : "--learn-stalls"] : [action])
    }
}

func command(_ args: [String], directory: URL = root) -> Process {
    var args = args
    if hasNativePackage && !args.contains("--verified-renderer") && !args.contains("--reflection-trial")
        && (args.contains("--play") || args.contains("--prepare-only")) {
        args += ["--native-host", "--native-package", nativePackage.path]
    }
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/sandbox-exec")
    p.currentDirectoryURL = directory
    p.arguments = ["-p", #"(version 1)(allow default)(deny network-outbound (remote ip "*:*"))(deny network-inbound (local ip "*:*"))"#,
                   directory.appendingPathComponent("start-macos.sh").path] + args
    p.environment = ["PATH":"/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin",
                     "HOME":home.path,"USER":NSUserName(),"TMPDIR":NSTemporaryDirectory(),
                     "LANG":"en_US.UTF-8","CARGO_NET_OFFLINE":"true","LARP_MACOS_HOME":profile.path]
    return p
}

func gameRunning() throws -> Bool {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep")
    p.arguments = ["-ix","winmac.exe|vodka.exe"]
    p.standardOutput = FileHandle.nullDevice
    try p.run()
    p.waitUntilExit()
    return p.terminationStatus != 1
}

struct DriveReport: Decodable {
    var pressure: String? = nil
    var presented: Double? = nil
    var within30: Double? = nil
    let fps: Double
    let low, cache, available, timely: Double?
    let peak: Double
    let hitches: Int
    let timeline: [Double]
    let shaders: [Int]
    static func latest() -> Self? {
        guard let data = try? Data(contentsOf:profile.appendingPathComponent("last-session.json")) else { return nil }
        return try? JSONDecoder().decode(Self.self,from:data)
    }
}

@MainActor final class Session: ObservableObject {
    @Published var report: DriveReport?
    // Mirror setup.display_output for the Wine monitor below the camera housing.
    var tall: Bool {
        guard options.fullscreen else { return false }
        let screen = CGMainDisplayID()
        let aspect = Double(CGDisplayPixelsWide(screen)) / Double(CGDisplayPixelsHigh(screen))
        return [3024.0/1964, 3456.0/2234, 1.6].contains { abs(aspect - $0) <= 0.002 * $0 }
    }
    @Published var options: PlayOptions {
        didSet { UserDefaults.standard.set(try? JSONEncoder().encode(options), forKey:"playOptions") }
    }
    @Published var config: Configuration {
        didSet { if !preview { UserDefaults.standard.set(try? JSONEncoder().encode(config), forKey: "drive") } }
    }
    @Published var busy = false
    @Published var playStage: String?
    var showLauncher: ((Bool) -> Void)?
    private var tracking: Task<Void,Never>?

    private func trackPlay() {
        playStage = "Checking graphics"
        tracking = Task { @MainActor in
            let marker = lock.appendingPathComponent("stage")
            while !Task.isCancelled {
                try? await Task.sleep(for:.milliseconds(500))
                guard !Task.isCancelled, let value = try? String(contentsOf:marker,encoding:.utf8) else { continue }
                if value == "preload" {
                    if playStage != "Preparing shaders" { playStage = "Preparing shaders" }
                } else if let pid = Int32(value) {
                    if NSWorkspace.shared.frontmostApplication?.processIdentifier == pid {
                        playStage = "In game"
                        showLauncher?(false)
                        return
                    }
                    if playStage != "Starting game" { playStage = "Starting game" }
                }
            }
        }
    }
    @Published var tab = "Graphics"
    @Published var readiness: Readiness?
    @Published var reviewing = false
    func requestPlay(launch: () -> Void) {
        guard !busy, let readiness else { return }
        if readiness.warning && !reviewing {
            reviewing = true
            return
        }
        reviewing = false
        launch()
    }
    @Published var saved: [String:Configuration] = {
        guard let data = UserDefaults.standard.data(forKey:"profiles") else { return [:] }
        return (try? JSONDecoder().decode([String:Configuration].self,from:data)) ?? [:]
    }() {
        didSet { UserDefaults.standard.set(try? JSONEncoder().encode(saved), forKey:"profiles") }
    }
    var choices: [String:Configuration] {
        if !saved.isEmpty { return saved }
        if !studio { return ["Quality": Configuration(23)] }
        var smooth = Configuration(29)
        smooth.output = Configuration.nativeSmooth
        smooth.fps = 30
        return ["Quality": Configuration(29), "Smooth": smooth]
    }
    var currentName: String? { choices.keys.sorted().first { choices[$0] == config } }
    var gameFolder: URL {
        let args = config.arguments("--play", options:options)
        if args.contains("--reflection-trial") {
            return playHome.deletingLastPathComponent().appendingPathComponent(
                config.seriesX ? "crossarch-reflections-series-x" : "crossarch-reflections")
        }
        if args.contains("--verified-renderer") {
            return playHome.deletingLastPathComponent().appendingPathComponent("crossarch")
        }
        return playHome
    }
    @Published var managingMods = false
    @Published var compareLighting = false
    var supportsLightingTrial: Bool {
        config.seriesX && files.fileExists(atPath:hub.appendingPathComponent("builds/vodka/af9f0e27/shader-replace").path)
    }
    func saveProfile() {
        let alert = NSAlert()
        alert.messageText = "Save a custom profile"
        alert.informativeText = config.summary(tall: tall)
        let field = NSTextField(frame:NSRect(x:0,y:0,width:270,height:25))
        field.placeholderString = "Profile name"
        alert.accessoryView = field
        alert.addButton(withTitle:"Save")
        alert.addButton(withTitle:"Cancel")
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let name = field.stringValue.trimmingCharacters(in:.whitespacesAndNewlines)
        guard (1...32).contains(name.count), !names.contains(name), choices[name] == nil else {
            let error = NSAlert()
            error.messageText = "Choose an unused name of 1–32 characters."
            error.runModal()
            return
        }
        saved = choices.merging([name:config]) { _, new in new }
    }
    func removeProfile(_ name:String) {
        let alert = NSAlert()
        alert.messageText = "Remove “\(name)” from your profiles?"
        alert.addButton(withTitle:"Remove")
        alert.addButton(withTitle:"Cancel")
        if alert.runModal() == .alertFirstButtonReturn { saved.removeValue(forKey:name) }
    }
    @Published var status = ""
    @Published var failed = false
    let preview: Bool
    init(preview: Bool = false) {
        self.preview = preview
        report = preview ? DriveReport(fps:38,low:24,cache:82,available:8192,timely:12,peak:13.8,hitches:4,
                                      timeline:[24,28,26,37,25,28,30,27,29,25,26],shaders:[109,109]) : DriveReport.latest()
        if !preview, let data = UserDefaults.standard.data(forKey:"playOptions"),
           let saved = try? JSONDecoder().decode(PlayOptions.self,from:data) {
            options = saved
        } else {
            options = studio ? PlayOptions(hud:.mini,logging:true,preload:true) : PlayOptions()
        }
        if !preview, let data = UserDefaults.standard.data(forKey: "drive"),
           let saved = try? JSONDecoder().decode(Configuration.self, from: data),
           Configuration.outputs.contains(saved.output), Configuration.modes.contains(saved.diagnostics) {
            config = saved
        } else {
            var initial = Configuration(preview || studio ? 24 : 8)
            if studio { initial.fps = 60 }
            config = initial
        }
    }
    func run(_ action: String, meshPrune: Bool = false, copy: String? = nil) {
        guard !busy else { return }
        failed = false
        var acquired = false
        do {
            guard try !gameRunning(), !files.fileExists(atPath: lock.path) else {
                failed = true; status = "Another launch is active. Close the game first."; return
            }
            if config.output == "FSR 4" && !files.fileExists(atPath: fsr.appendingPathComponent("tools/native/build_runtime.py").path) {
                failed = true; status = "FSR 4 source missing. Select MetalFX."; return
            }
            try files.createDirectory(at: lock, withIntermediateDirectories: false)
            acquired = true
            try Data().write(to: logFile, options: .atomic)
            let handle = try FileHandle(forWritingTo: logFile)
            var args = config.arguments(action, options:options)
            if let copy { args += ["--free-roam",copy] }
            let trial = action == "--play" && compareLighting && supportsLightingTrial
            if trial { args.append("--lighting-trial") }
            if meshPrune { args.append("--mesh-prune") }
            let p = command(args)
            let quiet = p.arguments?.contains("--no-play-log") == true
            let canRollBack = !config.seriesX && !hasNativePackage && action == "--play" && options.verified != true && files.fileExists(atPath:rollback.path)
            p.standardOutput = handle
            p.standardError = handle
            p.terminationHandler = { process in
                let success = process.terminationStatus == 0
                try? handle.close()
                try? files.removeItem(at: lock)
                Task { @MainActor in
                    self.tracking?.cancel()
                    self.tracking = nil
                    let hidden = self.playStage == "In game"
                    self.playStage = nil
                    if hidden { self.showLauncher?(true) }
                    if action == "--play" && copy == nil && self.cloudEnabled && self.showLauncher != nil {
                        self.status = "Saving Story to iCloud Drive…"
                        await self.publishStory()
                    }
                    self.busy = false
                    self.failed = !success
                    if !success && canRollBack {
                        self.options.verified = true
                        self.status = "Launch failed. Next Play uses the verified renderer. See Tools to switch back."
                        return
                    }
                    if success && action == "--play" && !quiet { self.report = DriveReport.latest() }
                    self.status = success ? (action == "--play" ? "Session finished" : action == "--probe" ? "Runtime checks passed" : "Shader preparation finished") : (quiet ? "Launch failed. Enable gameplay logs and retry." : "Launch failed. Open the launcher log for details.")
                }
            }
            busy = true
            status = action == "--play" ? (options.preload ? "Preloading or playing" : "Starting or playing") : action == "--probe" ? "Checking runtime…" : "Preparing shaders…"
            try p.run()
            if trial { compareLighting = false }
            if action == "--play" { trackPlay() }
        } catch {
            if acquired { try? files.removeItem(at: lock) }
            busy = false; failed = true; status = error.localizedDescription
        }
    }
}
