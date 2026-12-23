import AppKit
import Foundation

private struct ProgressInfo: Decodable {
    let id: String
    let modified: TimeInterval
    let count: Int

    var description: String {
        let date = Date(timeIntervalSince1970:modified).formatted(date:.abbreviated,time:.shortened)
        return "\(date) · \(count) \(count == 1 ? "slot" : "slots")"
    }
}

private struct Comparison: Decodable {
    let local, peer: ProgressInfo
}

private func saveCommand(_ arguments: [String]) async throws -> Data {
    try await Task.detached(priority:.userInitiated) {
        let process = Process()
        let pipe = Pipe()
        process.executableURL = URL(fileURLWithPath:"/usr/bin/python3")
        process.arguments = ["-B",root.appendingPathComponent("tools/macos/save_sync.py").path] + arguments
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            let message = String(decoding:data,as:UTF8.self).trimmingCharacters(in:.whitespacesAndNewlines)
            throw NSError(domain:"SaveSync",code:1,userInfo:[NSLocalizedDescriptionKey:message])
        }
        return data
    }.value
}

extension Session {
    var peerName: String { studio ? "MacBook Pro" : "Mac Studio" }

    func importSaves() {
        guard !busy else { return }
        busy = true
        failed = false
        status = "Checking saves on \(peerName)…"
        Task { @MainActor in
            defer { busy = false; status = "" }
            let alert = NSAlert()
            do {
                let data = try await saveCommand(["compare"])
                let info = try JSONDecoder().decode(Comparison.self,from:data)
                guard info.local.id != info.peer.id else {
                    alert.messageText = "Story saves match"
                    alert.informativeText = info.local.description
                    alert.runModal()
                    return
                }
                alert.messageText = "Import story saves from \(peerName)?"
                let warning = info.local.modified > info.peer.modified ? "This Mac has newer progress.\n\n" : ""
                alert.informativeText = warning + "This Mac: \(info.local.description)\n\(peerName): \(info.peer.description)\n\nMatching slots and player progress will be replaced. A backup stays on this Mac. Graphics settings stay local."
                alert.addButton(withTitle:"Cancel")
                alert.addButton(withTitle:"Import saves")
                guard alert.runModal() == .alertSecondButtonReturn else { return }
                status = "Importing saves…"
                _ = try await saveCommand(["import",info.local.id,info.peer.id])
                let done = NSAlert()
                done.messageText = "Saves imported from \(peerName)"
                done.informativeText = "Your previous progress is in Tools → Save backups."
                done.runModal()
            } catch {
                let failure = NSAlert()
                failure.messageText = "Couldn’t import saves"
                failure.informativeText = error.localizedDescription
                failure.runModal()
            }
        }
    }
}
