import SwiftUI
import IOKit

// Sample counters rather than running top or asking for administrator access.
// A GPU client can disappear independently of its process. Compare like IDs
// only, and never interpret an unavailable counter as zero load.
struct MacSample: Sendable {
    struct ProcessUse: Sendable {
        let name: String
        let start, ticks, bytes: UInt64
        let system: Bool
        var estimatedCPU: Double? = nil
    }
    struct Client: Sendable {
        let pid: Int32
        let nanos: UInt64
    }
    var time = ProcessInfo.processInfo.systemUptime
    var pressure: Int32 = 0
    var gpu: Int?
    var clients: [UInt64:Client] = [:]
    var processes: [Int32:ProcessUse] = [:]

    static func collect() -> Self {
        var sample = Self()
        var size = MemoryLayout<Int32>.size
        sysctlbyname("kern.memorystatus_vm_pressure_level", &sample.pressure, &size, nil, 0)
        sample.readGPU()
        let capacity = max(512,Int(proc_listallpids(nil,0)) + 256)
        var ids = [Int32](repeating:0,count:capacity)
        let count = ids.withUnsafeMutableBytes { proc_listallpids($0.baseAddress,Int32($0.count)) }
        for pid in ids.prefix(max(0,Int(count))) where pid > 1 && pid != getpid() {
            var info = proc_bsdinfo()
            let length = Int32(MemoryLayout.size(ofValue:info))
            guard proc_pidinfo(pid,PROC_PIDTBSDINFO,0,&info,length) == length else { continue }
            var usage = rusage_info_v0()
            let result = withUnsafeMutablePointer(to:&usage) {
                $0.withMemoryRebound(to:rusage_info_t?.self, capacity:1) {
                    proc_pid_rusage(pid,RUSAGE_INFO_V0,$0)
                }
            }
            guard result == 0 else { continue }
            let name = withUnsafeBytes(of:info.pbi_name) { String(decoding:$0.prefix { $0 != 0 }, as:UTF8.self) }
            let short = withUnsafeBytes(of:info.pbi_comm) { String(decoding:$0.prefix { $0 != 0 }, as:UTF8.self) }
            let label = name.isEmpty ? short : name
            sample.processes[pid] = ProcessUse(name:label.isEmpty ? "PID \(pid)" : label,
                start:usage.ri_proc_start_abstime, ticks:usage.ri_user_time + usage.ri_system_time,
                bytes:usage.ri_phys_footprint, system:info.pbi_uid != getuid() ||
                    ["WindowServer","loginwindow","Finder","Dock","SystemUIServer","kernel_task"].contains(label))
        }
        sample.includeRestrictedProcesses()
        return sample
    }

    // Other users' daemons often deny proc_pid_rusage. ps exposes their
    // resident memory and decayed CPU usage, without arguments or elevation.
    private mutating func includeRestrictedProcesses() {
        let ps = Process(), pipe = Pipe()
        ps.executableURL = URL(fileURLWithPath:"/bin/ps")
        ps.arguments = ["-Aco","pid=,uid=,rss=,pcpu=,comm="]
        ps.environment = ["LC_ALL":"C"]
        ps.standardOutput = pipe
        guard (try? ps.run()) != nil else { return }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        ps.waitUntilExit()
        guard ps.terminationStatus == 0 else { return }
        for line in String(decoding:data,as:UTF8.self).split(separator:"\n") {
            let fields = line.split(maxSplits:4,whereSeparator:\.isWhitespace)
            guard fields.count == 5, let pid = Int32(fields[0]), pid > 1, pid != getpid(),
                  pid != ps.processIdentifier, processes[pid] == nil,
                  let kb = UInt64(fields[2]), let cpu = Double(fields[3]), cpu.isFinite else { continue }
            processes[pid] = ProcessUse(name:String(fields[4]).trimmingCharacters(in:.whitespaces),
                start:0,ticks:0,bytes:kb * 1024,system:true,estimatedCPU:cpu)
        }
    }

    private mutating func readGPU() {
        func property(_ id:io_object_t,_ key:String) -> AnyObject? {
            IORegistryEntryCreateCFProperty(id,key as CFString,kCFAllocatorDefault,0)?.takeRetainedValue()
        }
        let device = IOServiceGetMatchingService(kIOMainPortDefault,IOServiceMatching("AGXAccelerator"))
        guard device != 0 else { return }
        defer { IOObjectRelease(device) }
        if let stats = property(device,"PerformanceStatistics") as? [String:Any],
           let percent = stats["Device Utilization %"] as? Int, (0...100).contains(percent) {
            gpu = percent
        }
        var iterator: io_iterator_t = 0
        guard IORegistryEntryGetChildIterator(device,kIOServicePlane,&iterator) == KERN_SUCCESS else { return }
        defer { IOObjectRelease(iterator) }
        while true {
            let child = IOIteratorNext(iterator)
            guard child != 0 else { break }
            defer { IOObjectRelease(child) }
            var id: UInt64 = 0
            guard let usage = property(child,"AppUsage") as? [[String:Any]],
                  let creator = property(child,"IOUserClientCreator") as? String,
                  creator.hasPrefix("pid "), let pid = Int32(creator.dropFirst(4).prefix(while:\.isNumber)),
                  IORegistryEntryGetRegistryEntryID(child,&id) == KERN_SUCCESS else { continue }
            let times = usage.compactMap { ($0["accumulatedGPUTime"] as? NSNumber)?.uint64Value }
            if !times.isEmpty { clients[id] = Client(pid:pid,nanos:times.reduce(0,+)) }
        }
    }
}

struct Readiness {
    struct Row: Identifiable {
        var id: String { "\(system):\(name)" }
        let name: String
        let system: Bool
        var count = 0
        var ram = 0.0
        var cpu = 0.0
        var gpu: Double?
        var score: Double { max((gpu ?? 0)/10, ram/4, cpu/90) }
        var title: String { count > 1 ? "\(name) ×\(count)" : name }
    }
    let rows: [Row]
    let gpu: Int?
    let pressure: Int32
    let busyGPU: Bool
    var warning: Bool { pressure >= 2 || busyGPU || (rows.first?.score ?? 0) >= 1 }
    var pressureText: String {
        switch pressure {
        case 1: return "Normal"
        case 2: return "High"
        case 4: return "Critical"
        default: return "Unknown"
        }
    }
    var headline: String {
        if rows.isEmpty { return "Process data unavailable" }
        if pressure >= 2 { return "High memory pressure" }
        if busyGPU { return "GPU busy" }
        if let row = rows.first, row.score >= 1 { return "\(row.title) is busy" }
        return gpu == nil || pressure == 0 ? "Partial system check" : "Ready to play"
    }
    var advice: String {
        if rows.isEmpty { return "Use Activity Monitor to check background tasks before playing." }
        if let task = rows.first(where:{ !$0.system && $0.score >= 1 }) {
            let name = String(task.title.prefix(32))
            return "Pause or quit \(name) if unused. Leave locked services running."
        }
        if warning {
            return "Wait for background work to settle or close unused apps. Leave locked services running."
        }
        return "Live usage before launch. Sampling stops when you play."
    }

    static func compare(_ old:MacSample, _ new:MacSample) -> Self {
        let seconds = max(0.001,new.time - old.time)
        var scale = mach_timebase_info_data_t()
        mach_timebase_info(&scale)
        let factor = Double(scale.numer)/Double(scale.denom)/1e9/seconds * 100
        var gpuTime = [Int32:Double]()
        for (id,client) in new.clients {
            guard let last = old.clients[id], last.pid == client.pid, client.nanos >= last.nanos else { continue }
            gpuTime[client.pid,default:0] += Double(client.nanos - last.nanos)/1e9/seconds * 100
        }
        var groups = [String:Row]()
        for (pid,p) in new.processes {
            guard let last = old.processes[pid], last.start == p.start, last.name == p.name,
                  p.ticks >= last.ticks else { continue }
            let key = "\(p.system):\(p.name)"
            var row = groups[key] ?? Row(name:p.name,system:p.system)
            row.count += 1
            row.ram += Double(p.bytes)/1e9
            row.cpu += p.estimatedCPU ?? Double(p.ticks - last.ticks)*factor
            if let value = gpuTime[pid] { row.gpu = (row.gpu ?? 0) + value }
            groups[key] = row
        }
        let rows = groups.values.sorted { $0.score == $1.score ? $0.id < $1.id : $0.score > $1.score }
        return Self(rows:rows,gpu:new.gpu,pressure:new.pressure,
                    busyGPU:(new.gpu ?? 0) >= 30 && (old.gpu ?? 0) >= 30)
    }
}

struct ReadinessView: View {
    let report: Readiness
    let muted: Color
    var body: some View {
        VStack(alignment:.leading,spacing:9) {
            HStack {
                Text("GPU \(report.gpu.map { "\($0)%" } ?? "unavailable")").bold()
                Spacer()
                Text("Memory pressure: \(report.pressureText)").bold()
            }
            Text(report.advice)
                .foregroundStyle(muted).fixedSize(horizontal:false,vertical:true)
            HStack {
                Text("Process")
                Spacer()
                Text("GPU time").frame(width:65,alignment:.trailing)
                    .help("GPU time over this interval. Concurrent work can overlap.")
                Text("RAM").frame(width:70,alignment:.trailing)
                    .help("Memory footprint, or resident memory for restricted processes.")
                Text("CPU").frame(width:55,alignment:.trailing)
            }.font(.caption).foregroundStyle(muted)
            ScrollView {
                LazyVStack(spacing:9) {
                    ForEach(report.rows.prefix(30)) { row in
                        HStack {
                            Text(row.title).lineLimit(1).truncationMode(.middle).help(row.title)
                            if row.system {
                                Image(systemName:"lock.fill").font(.caption).foregroundStyle(muted)
                                    .accessibilityLabel("System service").help("Leave this service running")
                            }
                            Spacer(minLength:0)
                            Text(row.gpu.map { String(format:"%.1f%%",$0) } ?? "—")
                                .frame(width:65,alignment:.trailing).foregroundStyle((row.gpu ?? 0) >= 10 ? coral : .white)
                            Text(String(format:"%.1f GB",row.ram)).frame(width:70,alignment:.trailing)
                                .foregroundStyle(row.ram >= 4 ? coral : .white)
                            Text(String(format:"%.0f%%",row.cpu)).frame(width:55,alignment:.trailing)
                                .foregroundStyle(row.cpu >= 90 ? coral : .white)
                        }
                    }
                }.monospacedDigit().padding(.trailing,2)
            }
            HStack {
                Text("100% CPU = 1 core · — unavailable").font(.caption).foregroundStyle(muted)
                Spacer()
                Button("Activity Monitor") {
                    if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier:"com.apple.ActivityMonitor") {
                        NSWorkspace.shared.open(url)
                    }
                }.buttonStyle(.plain).foregroundStyle(coral)
            }
        }
    }
}
