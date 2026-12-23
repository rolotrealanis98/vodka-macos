import AppKit
import Foundation

private struct ProgressInfo: Decodable {
    let id: String
    let title: String?
    let modified: TimeInterval
    let count: Int

    var description: String {
        let date = Date(timeIntervalSince1970:modified).formatted(date:.abbreviated,time:.shortened)
        let mission = title.flatMap { $0.isEmpty ? nil : "\($0)\n" } ?? ""
        return "\(mission)\(date) · \(count) \(count == 1 ? "slot" : "slots")"
    }
}

private struct Comparison: Decodable {
    let local, peer: ProgressInfo
}

private struct CloudComparison: Decodable {
    let local: ProgressInfo
    let peer: ProgressInfo?
    let file: String?
    let independent, seen: Bool?
}

func saveCommand(_ arguments: [String]) async throws -> Data {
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
    var cloudEnabled: Bool { files.fileExists(atPath:profile.appendingPathComponent("icloud-receipt.json").path) }

    func publishStory() async {
        do { _ = try await saveCommand(["cloud-publish"]) }
        catch {
            let alert = NSAlert()
            alert.messageText = "Couldn’t save to iCloud Drive"
            alert.informativeText = "\(error.localizedDescription)\n\nYour local saves are still here. Retry in Tools → iCloud saves."
            alert.runModal()
        }
    }

    func checkCloud(play:Bool) {
        guard !busy else { return }
        if play && !cloudEnabled { run("--play"); return }
        busy = true
        failed = false
        status = "Checking iCloud Drive…"
        Task { @MainActor in
            var proceed = false
            defer {
                busy = false
                status = ""
                if proceed { run("--play") }
            }
            let alert = NSAlert()
            do {
                if !cloudEnabled {
                    alert.messageText = "Sync Story with iCloud Drive?"
                    alert.informativeText = "Save a copy after playing and ask before importing from \(peerName). Free Roam stays local."
                    alert.addButton(withTitle:"Enable sync")
                    alert.addButton(withTitle:"Cancel")
                    guard alert.runModal() == .alertFirstButtonReturn else { return }
                }
                // Retry any unsent local progress, including after a launcher crash.
                _ = try await saveCommand(["cloud-publish"])
                let data = try await saveCommand(["cloud-check"])
                let info = try JSONDecoder().decode(CloudComparison.self,from:data)
                guard let peer = info.peer, let file = info.file, peer.id != info.local.id,
                      !(play && info.seen == true) else {
                    if play { proceed = true; return }
                    let done = NSAlert()
                    done.messageText = info.peer == nil ? "Waiting for \(peerName)" : "Story saves match"
                    done.informativeText = "This Mac: \(info.local.description)\n\nStory snapshots are in iCloud Drive → GTA VI → Story."
                    done.runModal()
                    return
                }
                let review = NSAlert()
                review.messageText = "Use Story progress from \(peerName)?"
                let warning = info.local.modified > peer.modified ? "This Mac has newer progress.\n\n" :
                    info.independent == true ? "The two Macs may have progressed separately.\n\n" : ""
                review.informativeText = warning + "This Mac: \(info.local.description)\n\n\(peerName): \(peer.description)\n\nImport replaces matching slots and player progress. A backup stays on this Mac."
                review.addButton(withTitle:play ? "Play local" : "Keep local")
                review.addButton(withTitle:play ? "Import and play" : "Import saves")
                if play { review.addButton(withTitle:"Cancel") }
                switch review.runModal() {
                case .alertFirstButtonReturn:
                    _ = try await saveCommand(["cloud-keep",info.local.id,file])
                    proceed = play
                case .alertSecondButtonReturn:
                    _ = try await saveCommand(["cloud-import",info.local.id,file])
                    proceed = play
                    if !play {
                        let done = NSAlert()
                        done.messageText = "Story saves imported"
                        done.informativeText = "Your previous progress is in Tools → Save backups."
                        done.runModal()
                    }
                default: break
                }
            } catch {
                let failure = NSAlert()
                failure.messageText = "Couldn’t sync Story saves"
                failure.informativeText = error.localizedDescription
                if play {
                    failure.addButton(withTitle:"Cancel")
                    failure.addButton(withTitle:"Play local")
                }
                proceed = failure.runModal() == .alertSecondButtonReturn && play
            }
        }
    }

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
