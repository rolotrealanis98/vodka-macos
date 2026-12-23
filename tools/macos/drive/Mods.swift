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

private struct SaveCopy: Decodable, Identifiable {
    let id, name, title: String
    let modified: TimeInterval
    var folder: URL { profile.appendingPathComponent("free-roam/\(id)") }
}

private final class ModSelection: ObservableObject {
    @Published var mode = "Story"
    @Published var plugins = false
    @Published var copies = [SaveCopy]()
    @Published var working = false
    @Published var items = [ModFile]()
    @Published var message = ""
}

struct ModsView: View {
    @ObservedObject var session: Session
    @StateObject private var selection = ModSelection()
    private var multiplayer: Bool { selection.mode == "SixM" }
    private var roaming: Bool { session.tab == "ModsRoam" || selection.mode == "Free Roam" }
    private var saves: Bool { roaming && !selection.plugins }
    private let muted = Color(rgb:0xbfb9ce)
    private var library: ModLibrary {
        if roaming { return ModLibrary(folder:profile.appendingPathComponent("free-roam/mods"),multiplayer:false) }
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
        if saves { loadCopies(); return }
        do { selection.items = try library.entries(); selection.message = "" }
        catch { selection.items = []; selection.message = error.localizedDescription }
    }
    private func loadCopies(_ arguments:[String]? = nil) {
        guard !selection.working else { return }
        selection.working = true
        selection.message = ""
        Task { @MainActor in
            defer { selection.working = false }
            do {
                if let arguments { _ = try await saveCommand(arguments) }
                let data = try await saveCommand(["copies"])
                selection.copies = try JSONDecoder().decode([SaveCopy].self,from:data)
            } catch { selection.message = error.localizedDescription }
        }
    }
    private func newCopy(from source:URL? = nil) {
        let alert = NSAlert()
        alert.messageText = source == nil ? "Copy Story progress" : "Copy saved progress"
        alert.informativeText = "Give this Free Roam copy a name. Its autosaves stay separate from Story."
        let field = NSTextField(frame:NSRect(x:0,y:0,width:270,height:25))
        field.placeholderString = "Copy name"
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        alert.addButton(withTitle:"Create copy")
        alert.addButton(withTitle:"Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        loadCopies(["copy",field.stringValue] + (source.map { [$0.path] } ?? []))
    }
    private func importCopy() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.message = "Choose a SARC save slot or the folder containing your slots."
        panel.prompt = "Choose save"
        if panel.runModal() == .OK, let url = panel.url { newCopy(from:url) }
    }
    private func play(_ copy:SaveCopy) {
        let alert = NSAlert()
        alert.messageText = "Play “\(copy.name)”?"
        let warning = session.readiness.flatMap { $0.warning ? "\($0.headline)\n\n" : nil } ?? ""
        alert.informativeText = warning + "Autosaves go to this copy. The main Play button always opens Story."
        alert.addButton(withTitle:"Play Free Roam")
        alert.addButton(withTitle:"Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        session.managingMods = false
        session.run("--play",copy:copy.id)
    }
    private var copies: [SaveCopy] {
        session.preview ? [SaveCopy(id:"preview",name:"Weekend drive",title:"(Autosave) Down to Earth",modified:1798035270)] : selection.copies
    }
    private var saveList: some View {
        VStack(alignment:.leading,spacing:14) {
            Text("Each copy has its own autosaves. The main Play button opens Story.").foregroundStyle(muted).fixedSize(horizontal:false,vertical:true)
            HStack {
                Button("Import save…",systemImage:"arrow.down.circle",action:importCopy)
                Spacer()
                Button("Free Roam mods") { selection.plugins = true; refresh() }
            }
            if selection.working {
                ProgressView().frame(maxWidth:.infinity,maxHeight:.infinity)
            } else if copies.isEmpty {
                Text("Copy Story or import a saved chapter to start.").foregroundStyle(muted).frame(maxWidth:.infinity,maxHeight:.infinity)
            } else {
                ScrollView {
                    ForEach(copies) { copy in
                        Divider()
                        HStack {
                            VStack(alignment:.leading,spacing:4) {
                                Text(copy.name).font(.headline).lineLimit(1).help(copy.name)
                                if copy.modified > 0 {
                                    Text(copy.title).lineLimit(1).foregroundStyle(muted)
                                    Text(Date(timeIntervalSince1970:copy.modified).formatted(date:.abbreviated,time:.shortened)).font(.caption).foregroundStyle(muted)
                                }
                            }
                            Spacer()
                            Button("Play") { play(copy) }.disabled(copy.modified == 0)
                            Menu {
                                Button("Duplicate…") { newCopy(from:copy.folder.appendingPathComponent("data/7952987A/saves/0009000000000001/00000000-0000-0000-0000-00007952987a")) }.disabled(copy.modified == 0)
                                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([copy.folder]) }
                                Button("Move to Trash",role:.destructive) {
                                    change { try files.trashItem(at:copy.folder,resultingItemURL:nil) }
                                }
                            } label: { Image(systemName:"ellipsis.circle").font(.title3) }
                                .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
                                .accessibilityLabel("Actions for \(copy.name)")
                        }.padding(.vertical,8)
                    }
                }
            }
            Text(selection.message.isEmpty ? "To roam with everything unlocked, import a completed save." : selection.message)
                .font(.callout).foregroundStyle(selection.message.isEmpty ? muted : coral).fixedSize(horizontal:false,vertical:true)
        }
    }
    private func change(_ action:() throws -> Void) {
        do {
            guard !session.busy, try !gameRunning(), !files.fileExists(atPath:lock.path) else {
                throw ModIssue("Close the game before editing mods.")
            }
            do {
                try files.createDirectory(at:lock,withIntermediateDirectories:false)
                defer { try? files.removeItem(at:lock) }
                if !saves { _ = try library.entries() }
                try action()
            }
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
                if roaming && !saves {
                    Button("Back to saves") { selection.plugins = false; refresh() }
                } else if !saves {
                Button("Open folder") {
                    do {
                        try files.createDirectory(at:library.folder,withIntermediateDirectories:true)
                        if !NSWorkspace.shared.open(library.folder) { throw ModIssue("Couldn’t open the folder.") }
                    } catch { selection.message = error.localizedDescription }
                }
                }
            }
            HStack {
                Text("Mods").font(.system(size:23,weight:.bold,design:.rounded))
                Spacer()
                Button(saves ? "Copy Story…" : "Install…",systemImage:"plus") {
                    if saves { newCopy() } else { choose() }
                }.controlSize(.large)
                    .buttonStyle(.borderedProminent).tint(Color(rgb:0xab4162))
            }
            Picker("Mod library",selection:$selection.mode) {
                ForEach(["Story","Free Roam","SixM"],id:\.self) { Text($0) }
            }.pickerStyle(.segmented).labelsHidden().controlSize(.large)
            if saves {
                saveList
            } else {
            if roaming {
                Text("These mods run only in Free Roam, alongside enabled Story mods.").foregroundStyle(muted)
            } else if multiplayer {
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
            }
        }.frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.topLeading)
            .disabled(selection.working)
            .onAppear { if session.tab == "ModsRoam" { selection.mode = "Free Roam" }; refresh() }
            .onChange(of:selection.mode) { selection.plugins = false; refresh() }
            .onReceive(NotificationCenter.default.publisher(for:NSApplication.didBecomeActiveNotification)) { _ in
                if !saves { refresh() }
            }
    }
}
