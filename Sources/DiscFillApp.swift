import AppKit
import SwiftUI

@main
struct DiscFillApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var model = DiscModel()

    var body: some Scene {
        WindowGroup {
            DiscView()
                .environmentObject(model)
                .onAppear { model.refreshDisc() }
        }
        .windowResizability(.contentMinSize)
        .defaultSize(width: 560, height: 600)
        .commands { CommandGroup(replacing: .newItem) {} }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

struct FillFile: Identifiable, Hashable {
    let id: URL
    let url: URL
    let bytes: Int64
    let kind: String
}

struct DiscInfo {
    var hasMedia = false
    var blank = false
    var kind = "none"
    var capacity: Int64 = 0
    var raw = ""
    var pioneer = false
}

@MainActor
final class DiscModel: ObservableObject {
    @Published var files: [FillFile] = []
    @Published var selected = Set<URL>()
    @Published var disc = DiscInfo()
    @Published var status = "Insert a blank disc"
    @Published var busy = false
    @Published var folders: [URL] = DiscModel.defaultFolders()

    var usedBytes: Int64 { files.filter { selected.contains($0.url) }.reduce(0) { $0 + $1.bytes } }
    var remaining: Int64 { max(0, disc.capacity - usedBytes) }
    var overCap: Bool { disc.capacity > 0 && usedBytes > disc.capacity }

    static func defaultFolders() -> [URL] {
        []
    }

    func addFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.prompt = "Add"
        guard panel.runModal() == .OK else { return }
        for url in panel.urls where !folders.contains(url) {
            folders.append(url)
        }
        rescan()
    }

    func rescan() {
        files = Library.scan(folders: folders)
        selected = Set(files.map(\.url))
        trimToCapacity()
        status = files.isEmpty ? "Add a folder of music, videos, or other files" : "\(files.count) files"
    }

    func refreshDisc() {
        disc = DiscProbe.read()
        if !disc.hasMedia {
            status = "Insert a blank CD-R, DVD-R, or BD-R"
        } else if !disc.blank {
            status = "Disc is not blank"
        } else {
            status = "Blank \(disc.kind.uppercased()) · \(byteString(disc.capacity))"
        }
        if files.isEmpty { rescan() }
        else { trimToCapacity() }
    }

    func burn() {
        guard disc.hasMedia, disc.blank else {
            status = "Need a blank disc in the burner"
            return
        }
        let chosen = files.filter { selected.contains($0.url) }
        guard !chosen.isEmpty else {
            status = "Pick files first"
            return
        }
        if overCap {
            status = "Selection is bigger than the disc"
            return
        }
        busy = true
        status = "Building image…"
        let payload = chosen.map(\.url)
        let cap = disc.capacity
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                try Burner.burn(files: payload, capacity: cap) { line in
                    DispatchQueue.main.async { self.status = line }
                }
                DispatchQueue.main.async {
                    self.busy = false
                    self.status = "Burn finished"
                    self.refreshDisc()
                }
            } catch {
                DispatchQueue.main.async {
                    self.busy = false
                    self.status = error.localizedDescription
                }
            }
        }
    }

    private func trimToCapacity() {
        guard disc.capacity > 0 else { return }
        var running: Int64 = 0
        var keep = Set<URL>()
        for file in files.sorted(by: { $0.bytes < $1.bytes }) {
            if running + file.bytes <= disc.capacity {
                keep.insert(file.url)
                running += file.bytes
            }
        }
        if usedBytes > disc.capacity {
            selected = keep
        }
    }
}

enum Library {
    static let audio: Set<String> = ["mp3", "m4a", "aac", "wav", "flac", "wma", "aiff", "aif", "ogg"]
    static let video: Set<String> = ["mp4", "mov", "m4v", "mkv", "avi", "webm", "mpg", "mpeg"]

    static func scan(folders: [URL]) -> [FillFile] {
        var out: [FillFile] = []
        let fm = FileManager.default
        for folder in folders {
            guard let walker = fm.enumerator(at: folder, includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey], options: [.skipsHiddenFiles]) else { continue }
            for case let url as URL in walker {
                guard (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { continue }
                let ext = url.pathExtension.lowercased()
                if ext.isEmpty { continue }
                let kind: String
                if audio.contains(ext) { kind = "Music" }
                else if video.contains(ext) { kind = "Video" }
                else { kind = "File" }
                let bytes = Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
                if bytes <= 0 { continue }
                out.append(FillFile(id: url, url: url, bytes: bytes, kind: kind))
            }
        }
        return out.sorted { $0.url.lastPathComponent.localizedCaseInsensitiveCompare($1.url.lastPathComponent) == .orderedAscending }
    }
}

enum DiscProbe {
    static func read() -> DiscInfo {
        let text = run(["/usr/bin/drutil", "status"])
        var info = DiscInfo(raw: text)
        info.pioneer = text.localizedCaseInsensitiveContains("pioneer") || Burner.opticalDevice() != nil
        let lower = text.lowercased()
        if lower.contains("no media") || lower.contains("tray empty") {
            return info
        }
        info.hasMedia = lower.contains("type:") || lower.contains("blank") || lower.contains("name:")
        info.blank = lower.contains("blank") && !lower.contains("not blank")
        if lower.contains("bd-r") || lower.contains("blu-ray") {
            info.kind = "bd-r"
            info.capacity = 25_025_314_816
        } else if lower.contains("dvd") {
            info.kind = "dvd-r"
            info.capacity = 4_700_000_000
        } else if lower.contains("cd-r") || lower.contains("cd_r") || lower.contains("type: cd") {
            info.kind = "cd-r"
            info.capacity = 700 * 1024 * 1024
        }
        if info.hasMedia && info.capacity == 0 {
            info.kind = "unknown"
            info.capacity = 700 * 1024 * 1024
        }
        return info
    }

    static func run(_ args: [String]) -> String {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: args[0])
        proc.arguments = Array(args.dropFirst())
        let out = Pipe()
        proc.standardOutput = out
        proc.standardError = out
        try? proc.run()
        proc.waitUntilExit()
        let data = out.fileHandleForReading.readDataToEndOfFile()
        return String(data: data, encoding: .utf8) ?? ""
    }
}

enum Burner {
    static let blockedVolumes: Set<String> = ["windows", "website"]

    enum BurnError: LocalizedError {
        case blockedVolume
        case noBurner
        case notBlank
        case tooBig
        case command(String)
        var errorDescription: String? {
            switch self {
            case .blockedVolume: return "Will not write the Windows or Website disks"
            case .noBurner: return "No optical burner found"
            case .notBlank: return "Disc is not blank"
            case .tooBig: return "Files do not fit"
            case .command(let s): return s
            }
        }
    }

    static func opticalDevice() -> String? {
        let text = DiscProbe.run(["/usr/bin/hdiutil", "burn", "-list"])
        let lines = text.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        if let pioneer = lines.first(where: { $0.localizedCaseInsensitiveContains("Pioneer") }) {
            return pioneer
        }
        return lines.first(where: { $0.contains("IOService") || $0.hasPrefix("/") })
    }

    static func burn(files: [URL], capacity: Int64, progress: @escaping (String) -> Void) throws {
        for volume in (try? FileManager.default.contentsOfDirectory(atPath: "/Volumes")) ?? [] {
            if blockedVolumes.contains(volume.lowercased()) {
                throw BurnError.blockedVolume
            }
        }
        let info = DiscProbe.read()
        guard info.blank else { throw BurnError.notBlank }
        var total: Int64 = 0
        for file in files {
            total += Int64((try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        }
        guard total <= capacity else { throw BurnError.tooBig }
        guard let device = opticalDevice() else { throw BurnError.noBurner }

        let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "")
        let stage = FileManager.default.temporaryDirectory.appendingPathComponent("DiscFill-\(stamp)", isDirectory: true)
        try FileManager.default.createDirectory(at: stage, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: stage) }
        for file in files {
            let dest = stage.appendingPathComponent(file.lastPathComponent)
            try FileManager.default.copyItem(at: file, to: unique(dest))
        }
        let iso = FileManager.default.temporaryDirectory.appendingPathComponent("DiscFill-\(stamp).iso")
        defer { try? FileManager.default.removeItem(at: iso) }
        progress("Making disc image…")
        let hybrid = DiscProbe.run([
            "/usr/bin/hdiutil", "makehybrid", "-o", iso.path, "-hfs", "-iso", "-joliet", stage.path
        ])
        guard FileManager.default.fileExists(atPath: iso.path) else {
            throw BurnError.command(hybrid.isEmpty ? "makehybrid failed" : hybrid)
        }
        progress("Burning…")
        var args = ["/usr/bin/hdiutil", "burn", "-speed", "4", "-verifyburn", "-noeject", "-noaddpmap", "-nosynth", "-forceclose", "-underrun"]
        args += ["-device", device, iso.path]
        let burned = DiscProbe.run(args)
        if burned.lowercased().contains("error") || burned.lowercased().contains("failed") {
            throw BurnError.command(burned)
        }
    }

    private static func unique(_ url: URL) -> URL {
        var dest = url
        var n = 2
        while FileManager.default.fileExists(atPath: dest.path) {
            let name = url.deletingPathExtension().lastPathComponent
            let ext = url.pathExtension
            dest = url.deletingLastPathComponent().appendingPathComponent(ext.isEmpty ? "\(name) \(n)" : "\(name) \(n).\(ext)")
            n += 1
        }
        return dest
    }
}

func byteString(_ n: Int64) -> String {
    ByteCountFormatter.string(fromByteCount: n, countStyle: .file)
}

struct DiscView: View {
    @EnvironmentObject private var model: DiscModel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Image(systemName: "opticaldisc")
                    .font(.system(size: 28, weight: .semibold))
                    .foregroundStyle(.purple)
                VStack(alignment: .leading, spacing: 2) {
                    Text("DiscFill")
                        .font(.title2.weight(.semibold))
                    Text("Music, videos, and other files on a data disc")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }
            Text("Data disc only — not a Red Book audio CD. Will not write the Windows or Website disks.")
                .font(.caption)
                .foregroundStyle(.secondary)
            HStack {
                Button("Add folder") { model.addFolder() }
                    .disabled(model.busy)
                Button("Rescan files") { model.rescan() }
                    .disabled(model.busy)
                Button("Read disc") { model.refreshDisc() }
                    .disabled(model.busy)
                Spacer()
                VStack(alignment: .trailing, spacing: 2) {
                    Text(model.disc.hasMedia ? model.disc.kind.uppercased() : "No disc")
                        .font(.caption.weight(.semibold))
                    Text("Left \(byteString(model.remaining))")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(model.overCap ? .red : .secondary)
                }
            }
            List(model.files, selection: $model.selected) { file in
                HStack {
                    Text(file.kind)
                        .font(.caption.weight(.semibold))
                        .frame(width: 52, alignment: .leading)
                        .foregroundStyle(.secondary)
                    Text(file.url.lastPathComponent)
                    Spacer()
                    Text(byteString(file.bytes))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                .tag(file.url)
            }
            HStack {
                Text(model.status)
                    .font(.callout)
                    .lineLimit(2)
                Spacer()
                Button("Burn") { model.burn() }
                    .buttonStyle(.borderedProminent)
                    .tint(.purple)
                    .disabled(model.busy || model.selected.isEmpty || !model.disc.blank || model.overCap)
            }
        }
        .padding(18)
        .frame(minWidth: 560, minHeight: 520)
    }
}
