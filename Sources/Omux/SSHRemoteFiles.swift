import Darwin
import Foundation

nonisolated struct SSHRemoteItem: Sendable, Identifiable {
    let path: String
    let name: String
    let isDirectory: Bool
    var id: String { path }
}

nonisolated struct SSHRemoteDirectory: Sendable {
    let path: String
    let items: [SSHRemoteItem]
    let truncated: Bool
}

nonisolated enum SSHRemoteFiles {
    static let textLimit = 2_000_000

    @concurrent
    static func list(_ path: String, on endpoint: SSHWorkspaceEndpoint) async throws -> SSHRemoteDirectory {
        try withChannel(endpoint) { try $0.list(path) }
    }

    @concurrent
    static func read(_ path: String, on endpoint: SSHWorkspaceEndpoint) async throws -> String {
        let bytes = try withChannel(endpoint) { try $0.read(path) }
        return try decodeText(bytes)
    }

    static func decodeText(_ bytes: Data) throws -> String {
        guard !bytes.contains(0), let text = String(data: bytes, encoding: .utf8) else {
            throw SSHWorkspaceError.unsupportedFile
        }
        return text
    }

    @concurrent
    static func save(_ text: String, replacing original: String, at path: String,
                     on endpoint: SSHWorkspaceEndpoint) async throws {
        let updated = Data(text.utf8)
        guard updated.count <= textLimit, !updated.contains(0) else { throw SSHWorkspaceError.unsupportedFile }
        try withChannel(endpoint) { channel in
            try channel.replace(path, original: Data(original.utf8), updated: updated)
        }
    }

    @concurrent
    static func changeForward(_ forwarding: SSHPortForward, cancel: Bool, on endpoint: SSHWorkspaceEndpoint) async throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
        process.arguments = try endpoint.forwardArguments(forwarding, cancel: cancel)
        let diagnostics = Pipe()
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = diagnostics
        try process.run()
        let timeout = terminateAfterDeadline(process)
        defer { timeout.cancel() }
        let message = try diagnostics.fileHandleForReading.readToEnd() ?? Data()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw SSHWorkspaceError.forwardFailed(String(decoding: message.prefix(2048), as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines))
        }
    }

    private static func withChannel<T>(_ endpoint: SSHWorkspaceEndpoint, _ body: (SFTPChannel) throws -> T) throws -> T {
        let process = Process()
        let send = Pipe()
        let receive = Pipe()
        _ = fcntl(send.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
        process.arguments = try endpoint.subsystemArguments()
        process.standardInput = send
        process.standardOutput = receive
        process.standardError = FileHandle.nullDevice
        try process.run()
        let timeout = terminateAfterDeadline(process)
        defer {
            timeout.cancel()
            try? send.fileHandleForWriting.close()
            if process.isRunning { process.terminate() }
            try? receive.fileHandleForReading.close()
            process.waitUntilExit()
        }
        let channel = try SFTPChannel(input: receive.fileHandleForReading, output: send.fileHandleForWriting)
        return try body(channel)
    }

    private static func terminateAfterDeadline(_ process: Process) -> DispatchWorkItem {
        let timeout = DispatchWorkItem {
            if process.isRunning { process.terminate() }
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + .seconds(20), execute: timeout)
        return timeout
    }
}

private nonisolated final class SFTPChannel {
    private let input: FileHandle
    private let output: FileHandle
    private var id: UInt32 = 0
    private var atomicRename = false
    private static let chunk = 32_768

    private enum Kind: UInt8 {
        case initialize = 1, version = 2, open = 3, close = 4, read = 5, write = 6, lstat = 7
        case setstat = 9, opendir = 11, readdir = 12, remove = 13, realpath = 16
        case status = 101, handle = 102, data = 103, name = 104, attrs = 105, extended = 200
    }

    private struct Attributes {
        var size: UInt64?
        var owner: UInt32?
        var group: UInt32?
        var mode: UInt32?

        var directory: Bool { (mode ?? 0) & 0o170000 == 0o040000 }
        var regular: Bool { (mode ?? 0) & 0o170000 == 0o100000 }
    }

    init(input: FileHandle, output: FileHandle) throws {
        self.input = input
        self.output = output
        var initialization = Message()
        initialization.add(UInt32(3))
        try send(.initialize, initialization)
        var response = try receive()
        guard try response.byte() == Kind.version.rawValue, try response.u32() == 3 else {
            throw SSHWorkspaceError.protocolError
        }
        while response.remaining > 0 {
            let name = try response.string()
            let value = try response.string()
            if name == "posix-rename@openssh.com", value == "1" { atomicRename = true }
        }
    }

    func list(_ path: String) throws -> SSHRemoteDirectory {
        var canonical = try request(.realpath, pathMessage(path), expects: .name)
        guard try canonical.u32() == 1 else { throw SSHWorkspaceError.protocolError }
        let folder = try canonical.string()
        guard folder.hasPrefix("/") else { throw SSHWorkspaceError.protocolError }
        var opened = try request(.opendir, pathMessage(folder), expects: .handle)
        let handle = try opened.blob()
        defer { try? close(handle) }
        var items: [SSHRemoteItem] = []
        var seen: Set<String> = []
        let limit = 2_000
        while seen.count < limit {
            var reply: Message
            do { reply = try request(.readdir, handleMessage(handle), expects: .name) }
            catch SSHWorkspaceError.status(1) { break }
            let count = try reply.u32()
            guard count > 0, count <= 4096 else { throw SSHWorkspaceError.protocolError }
            for _ in 0..<count {
                let filenameData = try reply.blob()
                _ = try reply.blob()
                let info = try attributes(&reply)
                guard let name = String(data: filenameData, encoding: .utf8), name != ".", name != "..",
                      !name.isEmpty, !name.contains("/"), !name.contains("\0"), seen.insert(name).inserted else { continue }
                if info.directory || info.regular {
                    let itemPath = (folder == "/" ? "/" : folder + "/") + name
                    items.append(SSHRemoteItem(path: itemPath, name: name, isDirectory: info.directory))
                }
                if seen.count >= limit { break }
            }
        }
        return SSHRemoteDirectory(path: folder, items: items.sorted {
            if $0.isDirectory != $1.isDirectory { return $0.isDirectory }
            return $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }, truncated: seen.count >= limit)
    }

    func read(_ path: String) throws -> Data {
        let info = try stat(path)
        return try read(path, info: info)
    }

    private func read(_ path: String, info: Attributes) throws -> Data {
        let limit = SSHRemoteFiles.textLimit
        guard info.regular, (info.size ?? 0) <= UInt64(limit) else { throw SSHWorkspaceError.unsupportedFile }
        let handle = try open(path, flags: 1)
        defer { try? close(handle) }
        var bytes = Data()
        while bytes.count <= limit {
            var message = handleMessage(handle)
            message.add(UInt64(bytes.count))
            message.add(UInt32(min(Self.chunk, limit + 1 - bytes.count)))
            var reply: Message
            do { reply = try request(.read, message, expects: .data) }
            catch SSHWorkspaceError.status(1) { return bytes }
            let chunk = try reply.blob()
            guard !chunk.isEmpty, chunk.count <= min(Self.chunk, limit + 1 - bytes.count) else {
                throw SSHWorkspaceError.protocolError
            }
            bytes.append(chunk)
        }
        throw SSHWorkspaceError.tooLarge
    }

    func replace(_ path: String, original: Data, updated: Data) throws {
        guard atomicRename else { throw SSHWorkspaceError.unsupportedAtomicSave }
        let info = try stat(path)
        guard try read(path, info: info) == original else { throw SSHWorkspaceError.changedOnDisk }
        let folder = String(path.prefix(through: path.lastIndex(of: "/") ?? path.startIndex))
        let temporary = folder + ".omux-save-" + UUID().uuidString
        let handle = try open(temporary, flags: 0x2 | 0x8 | 0x20, mode: 0o600)
        var opened = true
        var saved = false
        defer {
            if opened { try? close(handle) }
            if !saved { _ = try? request(.remove, pathMessage(temporary), expects: .status) }
        }
        var position = 0
        while position < updated.count {
            let end = min(updated.count, position + Self.chunk)
            var message = handleMessage(handle)
            message.add(UInt64(position))
            message.add(Data(updated[position..<end]))
            _ = try request(.write, message, expects: .status)
            position = end
        }
        try close(handle)
        opened = false

        let replacement = try stat(temporary)
        var metadata = pathMessage(temporary)
        let differentOwner = info.owner != replacement.owner || info.group != replacement.group
        if differentOwner, let owner = info.owner, let group = info.group {
            metadata.add(UInt32(2 | 4))
            metadata.add(owner)
            metadata.add(group)
        } else {
            metadata.add(UInt32(4))
        }
        metadata.add((info.mode ?? 0o600) & 0o777)
        _ = try request(.setstat, metadata, expects: .status)
        guard try read(path) == original else { throw SSHWorkspaceError.changedOnDisk }
        var rename = Message()
        rename.add("posix-rename@openssh.com")
        rename.add(temporary)
        rename.add(path)
        _ = try request(.extended, rename, expects: .status)
        saved = true
    }

    private func open(_ path: String, flags: UInt32, mode: UInt32? = nil) throws -> Data {
        var requestBody = pathMessage(path)
        requestBody.add(flags)
        if let mode {
            requestBody.add(UInt32(4))
            requestBody.add(mode)
        } else { requestBody.add(UInt32(0)) }
        var response = try request(.open, requestBody, expects: .handle)
        return try response.blob()
    }

    private func close(_ handle: Data) throws {
        _ = try request(.close, handleMessage(handle), expects: .status)
    }

    private func stat(_ path: String) throws -> Attributes {
        var response = try request(.lstat, pathMessage(path), expects: .attrs)
        return try attributes(&response)
    }

    private func attributes(_ response: inout Message) throws -> Attributes {
        let flags = try response.u32()
        guard flags & ~UInt32(0x8000000f) == 0 else { throw SSHWorkspaceError.protocolError }
        var info = Attributes()
        if flags & 1 != 0 { info.size = try response.u64() }
        if flags & 2 != 0 { info.owner = try response.u32(); info.group = try response.u32() }
        if flags & 4 != 0 { info.mode = try response.u32() }
        if flags & 8 != 0 { _ = try response.u64() }
        if flags & 0x80000000 != 0 {
            let count = try response.u32()
            guard count < 1024 else { throw SSHWorkspaceError.protocolError }
            for _ in 0..<count { _ = try response.blob(); _ = try response.blob() }
        }
        return info
    }

    private func pathMessage(_ path: String) -> Message {
        var message = Message()
        message.add(path)
        return message
    }

    private func handleMessage(_ handle: Data) -> Message {
        var message = Message()
        message.add(handle)
        return message
    }

    private func request(_ kind: Kind, _ body: Message, expects expected: Kind) throws -> Message {
        if Task.isCancelled { throw CancellationError() }
        id &+= 1
        var message = Message()
        message.add(id)
        message.data.append(body.data)
        try send(kind, message)
        var response = try receive()
        let type = try response.byte()
        guard try response.u32() == id else { throw SSHWorkspaceError.protocolError }
        if type == Kind.status.rawValue {
            let code = try response.u32()
            if code == 0, expected == .status { return response }
            throw SSHWorkspaceError.status(code)
        }
        guard type == expected.rawValue else { throw SSHWorkspaceError.protocolError }
        return response
    }

    private func send(_ kind: Kind, _ message: Message) throws {
        var frame = Message()
        frame.add(UInt32(message.data.count + 1))
        frame.data.append(kind.rawValue)
        frame.data.append(message.data)
        do { try output.write(contentsOf: frame.data) }
        catch { throw SSHWorkspaceError.disconnected }
    }

    private func receive() throws -> Message {
        var length = Message(data: try readExactly(4))
        let size = try length.u32()
        guard (1...1_048_576).contains(size) else { throw SSHWorkspaceError.protocolError }
        return Message(data: try readExactly(Int(size)))
    }

    private func readExactly(_ count: Int) throws -> Data {
        var data = Data()
        while data.count < count {
            guard let part = try input.read(upToCount: count - data.count), !part.isEmpty else {
                throw SSHWorkspaceError.disconnected
            }
            data.append(part)
        }
        return data
    }

    private struct Message {
        var data = Data()
        private var index = 0
        var remaining: Int { data.count - index }

        init(data: Data = Data()) { self.data = data }

        mutating func add(_ value: UInt32) { writeNumber(value) }
        mutating func add(_ value: UInt64) { writeNumber(value) }
        mutating func add(_ value: String) { add(Data(value.utf8)) }
        mutating func add(_ value: Data) {
            add(UInt32(value.count))
            data.append(value)
        }
        private mutating func writeNumber<T: FixedWidthInteger>(_ value: T) {
            withUnsafeBytes(of: value.bigEndian) { data.append(contentsOf: $0) }
        }
        mutating func byte() throws -> UInt8 { try number() }
        mutating func u32() throws -> UInt32 { try number() }
        mutating func u64() throws -> UInt64 { try number() }
        private mutating func number<T: FixedWidthInteger>() throws -> T {
            let length = MemoryLayout<T>.size
            guard remaining >= length else { throw SSHWorkspaceError.protocolError }
            let result = data[index..<(index + length)].reduce(T.zero) { ($0 << 8) | T($1) }
            index += length
            return result
        }
        mutating func blob() throws -> Data {
            let length = Int(try u32())
            guard length <= remaining else { throw SSHWorkspaceError.protocolError }
            defer { index += length }
            return Data(data[index..<(index + length)])
        }
        mutating func string() throws -> String {
            guard let value = String(data: try blob(), encoding: .utf8) else { throw SSHWorkspaceError.protocolError }
            return value
        }
    }
}
