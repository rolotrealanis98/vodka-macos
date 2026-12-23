import SwiftUI
import UniformTypeIdentifiers

struct ModFile: Identifiable {
    let url: URL
    let enabled: Bool
    var id: URL { url }
    var name: String { url.lastPathComponent }
}

struct ModLibrary {
    let folder: URL
    let multiplayer: Bool
    static let sixM = ["sixm.dll","sixm_host.dll"]
    var disabled: URL { folder.appendingPathComponent("Disabled") }

    func entries() throws -> [ModFile] {
        var result = [ModFile]()
        for dir in [folder,disabled] where files.fileExists(atPath:dir.path) {
            guard try dir.resourceValues(forKeys:[.isSymbolicLinkKey]).isSymbolicLink == false else {
                throw CocoaError(.fileReadNoPermission)
            }
            for url in try files.contentsOfDirectory(at:dir,includingPropertiesForKeys:nil) {
                guard ["asi","dll"].contains(url.pathExtension.lowercased()),
                      try url.resourceValues(forKeys:[.isRegularFileKey]).isRegularFile == true else { continue }
                result.append(ModFile(url:url,enabled:dir == folder))
            }
        }
        return result.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    // The native loader only scans the immediate folder. Keep disabled plugins
    // below it, with their original filenames, including companion .asi files.
    func enable(_ item:ModFile, _ enabled:Bool) throws {
        guard enabled != item.enabled else { return }
        if enabled { try validate(item.url) }
        let dir = enabled ? folder : disabled
        try files.createDirectory(at:dir,withIntermediateDirectories:true)
        try files.moveItem(at:item.url,to:dir.appendingPathComponent(item.name))
    }

    func validate(_ url:URL) throws {
        let name = url.lastPathComponent.lowercased()
        if !multiplayer && Self.sixM.contains(name) {
            throw ModIssue("Choose SixM to install multiplayer files separately.")
        }
        guard ["dll","asi"].contains(url.pathExtension.lowercased()),
              try url.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey]).isRegularFile == true,
              try url.resourceValues(forKeys:[.isSymbolicLinkKey]).isSymbolicLink == false else {
            throw ModIssue("Choose a Windows .asi or .dll file.")
        }
        let f = try FileHandle(forReadingFrom:url)
        defer { try? f.close() }
        let dos = try f.read(upToCount:64) ?? Data()
        let invalid = ModIssue("\(url.lastPathComponent) isn’t a 64-bit Windows plugin.")
        guard dos.count == 64, dos.starts(with:[77,90]) else { throw invalid }
        let offset = dos[60...63].reversed().reduce(UInt64(0)) { $0 * 256 + UInt64($1) }
        try f.seek(toOffset:offset)
        let pe = try f.read(upToCount:26) ?? Data()
        guard pe.count == 26, pe.starts(with:[80,69,0,0,0x64,0x86]),
              pe[23] & 0x20 != 0, pe[24] == 11, pe[25] == 2 else { throw invalid }
    }

    func install(_ urls:[URL]) throws {
        var names = Set(try entries().map { $0.name.lowercased() })
        for url in urls {
            try validate(url)
            guard names.insert(url.lastPathComponent.lowercased()).inserted else {
                throw ModIssue("Duplicate: \(url.lastPathComponent). Remove the old copy first.")
            }
        }
        try files.createDirectory(at:disabled,withIntermediateDirectories:true)
        var copied = [URL]()
        do {
            for url in urls {
                let dest = disabled.appendingPathComponent(url.lastPathComponent)
                try files.copyItem(at:url,to:dest)
                copied.append(dest)
                try validate(dest)
            }
        } catch {
            for dest in copied { try? files.removeItem(at:dest) }
            throw error
        }
    }

    static func check() throws {
        let temp = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try files.createDirectory(at:temp,withIntermediateDirectories:false)
        defer { try? files.removeItem(at:temp) }
        let story = ModLibrary(folder:temp.appendingPathComponent("mods"),multiplayer:false)
        let six = ModLibrary(folder:temp.appendingPathComponent("other"),multiplayer:true)
        var data = Data(repeating:0,count:90)
        data[0] = 77; data[1] = 90; data[60] = 64
        data.replaceSubrange(64..<70,with:[80,69,0,0,0x64,0x86])
        data[87] = 32; data[88] = 11; data[89] = 2
        let a = temp.appendingPathComponent("Camera.ASI"), b = temp.appendingPathComponent("sixm.dll")
        try data.write(to:a); try data.write(to:b)
        do { try story.install([a,b]); preconditionFailure() } catch is ModIssue {}
        let empty = try story.entries()
        precondition(empty.isEmpty)
        try six.install([b]); try story.install([a])
        do { try story.install([a]); preconditionFailure() } catch is ModIssue {}
        let imported = try story.entries()
        precondition(imported.count == 1 && !imported[0].enabled)
        try story.enable(imported[0],true)
        let active = try story.entries()
        precondition(active.count == 1 && active[0].enabled)
        try story.enable(active[0],false)
        let restored = try Data(contentsOf:imported[0].url)
        precondition(restored == data && !files.fileExists(atPath:active[0].url.path))
        let invalid = temp.appendingPathComponent("broken.dll")
        try Data().write(to:invalid)
        do { try story.install([invalid]); preconditionFailure() } catch is ModIssue {}
    }
}

private struct ModIssue: LocalizedError {
    let errorDescription: String?
    init(_ message:String) { errorDescription = message }
}

private final class ModSelection: ObservableObject {
    @Published var multiplayer = false
    @Published var items = [ModFile]()
    @Published var message = ""
}

struct ModsView: View {
    @ObservedObject var session: Session
    @StateObject private var selection = ModSelection()
    private var multiplayer: Bool { selection.multiplayer }
    private let muted = Color(rgb:0xbfb9ce)
    private var library: ModLibrary {
        let base = multiplayer
            ? home.appendingPathComponent(".cache/vodka-macos-sixm/translator-comparison/.play/crossarch")
            : session.gameFolder
        return ModLibrary(folder:base.appendingPathComponent("bin/mods"),multiplayer:multiplayer)
    }
    private var rows: [ModFile] {
        guard session.preview, session.tab != "ModsEmpty" else { return selection.items }
        return ["CameraTools.asi","Lighting and weather presets.dll","ViceHook.dll"].enumerated().map {
            ModFile(url:library.folder.appendingPathComponent($0.element),enabled:$0.offset != 1)
        }
    }
    private func refresh() {
        guard !session.preview else { return }
        do { selection.items = try library.entries(); selection.message = "" }
        catch { selection.items = []; selection.message = error.localizedDescription }
    }
    private func change(_ action:() throws -> Void) {
        do {
            guard !session.busy, try !gameRunning(), !files.fileExists(atPath:lock.path) else {
                throw ModIssue("Close the game before editing mods.")
            }
            try files.createDirectory(at:lock,withIntermediateDirectories:false)
            defer { try? files.removeItem(at:lock) }
            _ = try library.entries()
            try action()
            refresh()
        } catch { selection.message = error.localizedDescription }
    }
    private func choose() {
        let picker = NSOpenPanel()
        picker.title = "Install mods"
        picker.allowsMultipleSelection = true
        picker.allowedContentTypes = ["asi","dll"].compactMap { UTType(filenameExtension:$0) }
        picker.prompt = "Install"
        guard picker.runModal() == .OK else { return }
        change { try library.install(picker.urls) }
    }
    var body: some View {
        VStack(alignment:.leading,spacing:16) {
            HStack {
                Button { session.managingMods = false } label: {
                    Label("Tools",systemImage:"chevron.left")
                }.buttonStyle(.plain).foregroundStyle(coral).keyboardShortcut(.cancelAction)
                Spacer()
                Button("Open folder") {
                    do {
                        try files.createDirectory(at:library.folder,withIntermediateDirectories:true)
                        if !NSWorkspace.shared.open(library.folder) { throw ModIssue("Couldn’t open the folder.") }
                    } catch { selection.message = error.localizedDescription }
                }
            }
            HStack {
                Text("Mods").font(.system(size:23,weight:.bold,design:.rounded))
                Spacer()
                Button("Install…",systemImage:"plus",action:choose).controlSize(.large)
                    .buttonStyle(.borderedProminent).tint(Color(rgb:0xab4162))
            }
            Picker("Mod library",selection:$selection.multiplayer) {
                Text("Story").tag(false)
                Text("SixM").tag(true)
            }.pickerStyle(.segmented).labelsHidden().controlSize(.large)
            if multiplayer {
                let missing = ModLibrary.sixM.filter { name in !rows.contains { $0.enabled && $0.name.lowercased() == name } }
                Text(missing.isEmpty ? "Both files enabled. Offline setup only." : "Offline setup · Missing or disabled: \(missing.joined(separator:", "))")
                    .foregroundStyle(muted).fixedSize(horizontal:false,vertical:true)
            } else {
                Text("\(rows.filter(\.enabled).count) enabled · \(session.config.seriesX ? "Series X" : "Series S") · Applies on next launch")
                    .foregroundStyle(muted)
            }
            if rows.isEmpty {
                VStack(spacing:10) {
                    Image(systemName:"puzzlepiece.extension").font(.largeTitle).foregroundStyle(coral)
                    Text("No mods installed").font(.headline)
                    Text("Choose Install to add .asi or .dll files.").foregroundStyle(muted)
                }.frame(maxWidth:.infinity,maxHeight:.infinity)
            } else {
                ScrollView {
                    VStack(spacing:0) {
                        ForEach(rows) { item in
                            Divider()
                            HStack(spacing:10) {
                                Text(item.name).lineLimit(1).truncationMode(.middle).help(item.name)
                                Spacer()
                                Toggle(item.name,isOn:Binding(get:{item.enabled},set:{ value in
                                    change { try library.enable(item,value) }
                                })).labelsHidden().toggleStyle(.switch)
                                Menu {
                                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([item.url]) }
                                    Button("Move to Trash",role:.destructive) {
                                        change { try files.trashItem(at:item.url,resultingItemURL:nil) }
                                    }
                                } label: { Image(systemName:"ellipsis.circle").font(.title3) }
                                    .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
                                    .accessibilityLabel("Actions for \(item.name)")
                            }.padding(.vertical,12)
                        }
                    }
                }
            }
            Text(selection.message.isEmpty ? "New mods start disabled. Enable only plugins you trust. They run as code inside the game." : selection.message)
                .font(.callout).foregroundStyle(selection.message.isEmpty ? muted : coral).fixedSize(horizontal:false,vertical:true)
        }.frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.topLeading)
            .onAppear { refresh() }.onChange(of:multiplayer) { refresh() }
            .onReceive(NotificationCenter.default.publisher(for:NSApplication.didBecomeActiveNotification)) { _ in refresh() }
    }
}
