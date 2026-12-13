import Darwin
import Foundation
import LauncherCore
import SwiftUI

struct DiscordPresence: Sendable {
    let game: GameDefinition
    let started: Date
    var applicationID: String { Self.applicationID(for: game) }

    static let enabledKey = "discordPresenceEnabled"
    static let downloads = ProjectSupport.repository.appendingPathComponent("releases")

    static func applicationID(for game: GameDefinition) -> String {
        game == .dungeons2 ? "1581674562876342452" : "1581675334951108638"
    }

    static func cover(for game: GameDefinition) -> String {
        game == .dungeons2 ? "discord-dungeons" : "discord-bedrock"
    }

    static func coverURL(for game: GameDefinition) -> String {
        switch game {
        case .dungeons2:
            "https://store-images.s-microsoft.com/image/apps.55764.14305479850136392.1d44bfb9-b43e-4fae-a421-d6f972529d66.0979208f-b84a-4926-8960-0358abea7f3c?w=1024&h=1024&format=jpg"
        case .bedrock:
            "https://store-images.s-microsoft.com/image/apps.42664.13510798885735219.3576178f-5830-46af-9837-7194db7781e8.b3e584ef-cdd4-4e1c-ad75-beebd48b7018?w=1024&h=1024&format=jpg"
        }
    }

    static func button(for game: GameDefinition) -> String {
        game == .dungeons2 ? "Download Dungeons II on Mac" : "Download Bedrock on Mac"
    }

    var activity: [String: Any] {
        [
            "type": 0,
            "details": "on Mac",
            "assets": ["large_image": Self.coverURL(for: game), "large_text": game.name,
                       "small_image": "launcher", "small_text": "Minecraft on Mac"],
            "timestamps": ["start": Int64(started.timeIntervalSince1970)],
            "buttons": [["label": Self.button(for: game), "url": Self.downloads.absoluteString]]
        ]
    }

    func run() async {
        while !Task.isCancelled {
            if let socket = DiscordSocket.connect() {
                await publish(on: socket)
            }
            try? await Task.sleep(for: .seconds(5))
        }
    }

    private func publish(on socket: DiscordSocket) async {
        var published = false
        defer {
            if published { _ = socket.activity(nil) }
        }
        guard socket.send(opcode: 0, object: ["v": 1, "client_id": applicationID]),
              socket.waitForEvent("READY"), !Task.isCancelled,
              let nonce = socket.activity(activity) else { return }
        published = true
        guard socket.waitForActivity(nonce) else { return }
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled else { return }
            guard socket.serviceIncoming() else { return }
        }
    }
}

final class DiscordSocket {
    private static let maxPayload = 64 * 1024
    private let descriptor: Int32

    init(_ descriptor: Int32) { self.descriptor = descriptor }
    deinit { Darwin.close(descriptor) }

    static func connect() -> DiscordSocket? {
        let environment = ProcessInfo.processInfo.environment
        let directories = ["XDG_RUNTIME_DIR", "TMPDIR", "TMP", "TEMP"].compactMap { environment[$0] } + ["/tmp"]
        var visited = Set<String>()
        for directory in directories where directory.hasPrefix("/") && visited.insert(directory).inserted {
            for index in 0..<10 {
                let path = URL(fileURLWithPath: directory, isDirectory: true)
                    .appendingPathComponent("discord-ipc-\(index)").path
                if let socket = open(path) { return socket }
            }
        }
        return nil
    }

    private static func open(_ path: String) -> DiscordSocket? {
        var info = stat()
        guard lstat(path, &info) == 0, info.st_uid == geteuid(),
              info.st_mode & S_IFMT == S_IFSOCK else { return nil }
        var address = sockaddr_un()
        let name = path.utf8CString
        guard MemoryLayout.size(ofValue: address.sun_path) >= name.count else { return nil }
        address.sun_family = sa_family_t(AF_UNIX)
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        withUnsafeMutableBytes(of: &address.sun_path) { destination in
            name.withUnsafeBytes { destination.copyMemory(from: $0) }
        }

        let descriptor = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard descriptor >= 0 else { return nil }
        let socket = DiscordSocket(descriptor)
        var enabled: Int32 = 1
        var timeout = timeval(tv_sec: 1, tv_usec: 0)
        guard fcntl(descriptor, F_SETFD, FD_CLOEXEC) == 0,
              setsockopt(descriptor, SOL_SOCKET, SO_NOSIGPIPE, &enabled, socklen_t(MemoryLayout<Int32>.size)) == 0,
              setsockopt(descriptor, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size)) == 0,
              setsockopt(descriptor, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size)) == 0 else { return nil }
        let connected = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(descriptor, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        return connected == 0 ? socket : nil
    }

    func activity(_ activity: [String: Any]?) -> String? {
        let nonce = UUID().uuidString
        let args: [String: Any] = ["pid": getpid(), "activity": activity.map { $0 as Any } ?? NSNull()]
        return send(opcode: 1, object: ["cmd": "SET_ACTIVITY", "args": args, "nonce": nonce]) ? nonce : nil
    }

    func send(opcode: UInt32, object: [String: Any]) -> Bool {
        guard let bytes = try? JSONSerialization.data(withJSONObject: object) else { return false }
        return send(opcode: opcode, bytes: bytes)
    }

    private func send(opcode: UInt32, bytes: Data) -> Bool {
        guard bytes.count <= Self.maxPayload else { return false }
        var header = [opcode.littleEndian, UInt32(bytes.count).littleEndian]
        let packet = header.withUnsafeMutableBytes { Data($0) } + bytes
        return packet.withUnsafeBytes { buffer in
            guard let start = buffer.baseAddress else { return false }
            var sent = 0
            while sent < buffer.count {
                let count = Darwin.send(descriptor, start.advanced(by: sent), buffer.count - sent, 0)
                guard count > 0 else { return false }
                sent += count
            }
            return true
        }
    }

    func waitForEvent(_ event: String) -> Bool {
        waitForFrame { $0["evt"] as? String == event }
    }

    func waitForActivity(_ nonce: String) -> Bool {
        waitForFrame { $0["nonce"] as? String == nonce && $0["cmd"] as? String == "SET_ACTIVITY" }
    }

    private func waitForFrame(_ matches: ([String: Any]) -> Bool) -> Bool {
        for _ in 0..<6 {
            guard let frame = receive() else { return false }
            if frame.opcode == 3 {
                guard send(opcode: 4, bytes: frame.body) else { return false }
                continue
            }
            guard frame.opcode == 1,
                  let json = (try? JSONSerialization.jsonObject(with: frame.body)) as? [String: Any],
                  json["evt"] as? String != "ERROR" else { return false }
            if matches(json) { return true }
        }
        return false
    }

    func serviceIncoming() -> Bool {
        var event = pollfd(fd: descriptor, events: Int16(POLLIN), revents: 0)
        let ready = Darwin.poll(&event, 1, 0)
        if ready == 0 { return true }
        guard ready > 0, event.revents & Int16(POLLIN) != 0, let frame = receive() else { return false }
        if frame.opcode == 3 { return send(opcode: 4, bytes: frame.body) }
        return frame.opcode == 1 || frame.opcode == 4
    }

    func receive() -> (opcode: UInt32, body: Data)? {
        guard let header = read(8) else { return nil }
        let opcode = header.withUnsafeBytes { UInt32(littleEndian: $0.loadUnaligned(as: UInt32.self)) }
        let length = Int(header.withUnsafeBytes { UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: 4, as: UInt32.self)) })
        guard length <= Self.maxPayload, let body = read(length) else { return nil }
        return (opcode, body)
    }

    private func read(_ length: Int) -> Data? {
        if length == 0 { return Data() }
        var bytes = Data(count: length)
        let complete = bytes.withUnsafeMutableBytes { buffer in
            guard let start = buffer.baseAddress else { return false }
            var offset = 0
            while offset < length {
                let count = Darwin.recv(descriptor, start.advanced(by: offset), length - offset, 0)
                guard count > 0 else { return false }
                offset += count
            }
            return true
        }
        return complete ? bytes : nil
    }
}

struct DiscordPresenceSettings: View {
    @EnvironmentObject private var model: AppModel
    @State private var previewGame: GameDefinition = .dungeons2

    var body: some View {
        GroupBox("Discord Rich Presence") {
            VStack(alignment: .leading, spacing: 12) {
                Toggle("Show what I’m playing on Discord", isOn: $model.discordEnabled)
                if model.discordEnabled {
                    Picker("Preview", selection: $previewGame) {
                        Text("Dungeons II").tag(GameDefinition.dungeons2)
                        Text("Bedrock").tag(GameDefinition.bedrock)
                    }.pickerStyle(.segmented).accessibilityIdentifier("discord.previewGame")
                    preview
                }
            }.padding(8).frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var preview: some View {
        HStack(alignment: .center, spacing: 16) {
            Image(nsImage: LauncherArtwork.image(DiscordPresence.cover(for: previewGame), extension: "jpg"))
                .resizable().scaledToFit().frame(width: 72, height: 72)
                .clipShape(.rect(cornerRadius: 12))
                .overlay(alignment: .bottomTrailing) {
                    Image(nsImage: LauncherArtwork.image("launcher-mac"))
                        .resizable().scaledToFit().frame(width: 25, height: 25)
                        .background(.regularMaterial, in: .circle).offset(x: 4, y: 4)
                }
            VStack(alignment: .leading, spacing: 5) {
                Text("Playing \(previewGame.name)").font(.headline)
                Text("on Mac").font(.callout).foregroundStyle(.secondary)
                Link(DiscordPresence.button(for: previewGame), destination: DiscordPresence.downloads)
                    .font(.caption.weight(.medium))
            }
            Spacer()
        }.padding(12).frame(maxWidth: .infinity, alignment: .leading)
            .background(.quaternary.opacity(0.55), in: .rect(cornerRadius: 12))
    }
}
