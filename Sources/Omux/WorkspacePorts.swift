import Darwin
import Foundation

enum WorkspacePorts {
    @concurrent
    static func listening(roots: [pid_t]) async -> [UInt16] {
        guard !roots.isEmpty, !Task.isCancelled else { return [] }
        let processes = descendants(of: roots)
        let scan = Process()
        let pipe = Pipe()
        scan.executableURL = URL(fileURLWithPath: "/usr/sbin/lsof")
        scan.arguments = ["-nP", "-a", "-p", processes.map(String.init).joined(separator: ","),
                          "-iTCP", "-sTCP:LISTEN", "-Fn"]
        scan.standardInput = FileHandle.nullDevice
        scan.standardError = FileHandle.nullDevice
        scan.standardOutput = pipe
        do {
            try scan.run()
            let handle = pipe.fileHandleForReading
            var data = Data()
            while data.count < 64 * 1024,
                  let part = try handle.read(upToCount: 8 * 1024), !part.isEmpty {
                data.append(part)
            }
            try handle.close()
            scan.waitUntilExit()
            return parse(String(decoding: data, as: UTF8.self))
        } catch {
            if scan.isRunning { scan.terminate() }
            return []
        }
    }

    @concurrent
    static func previewListener(port: UInt16) async -> String? {
        let scan = Process()
        let pipe = Pipe()
        scan.executableURL = URL(fileURLWithPath: "/usr/sbin/lsof")
        scan.arguments = ["-nP", "-a", "-iTCP:\(port)", "-sTCP:LISTEN", "-Fpfnt"]
        scan.standardInput = FileHandle.nullDevice
        scan.standardError = FileHandle.nullDevice
        scan.standardOutput = pipe
        do {
            try scan.run()
            let fields = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
                .split(whereSeparator: \.isNewline)
            scan.waitUntilExit()
            let endpoints = fields.filter { $0.first == "n" }
            let addresses = ["n[::1]:\(port)", "n[::]:\(port)", "n127.0.0.1:\(port)", "n*:\(port)", "n0.0.0.0:\(port)"]
            guard scan.terminationStatus == 0, endpoints.count == 1,
                  let endpoint = endpoints.first, addresses.contains(String(endpoint)),
                  fields.filter({ $0.first == "p" }).count == 1,
                  fields.filter({ $0.first == "f" }).count == 1 else { return nil }
            guard let rawPID = fields.first(where: { $0.first == "p" }),
                  let rawFD = fields.first(where: { $0.first == "f" }),
                  let pid = pid_t(rawPID.dropFirst()), let descriptor = Int32(rawFD.dropFirst()) else { return nil }
            var socket = socket_fdinfo()
            let size = Int32(MemoryLayout<socket_fdinfo>.size)
            guard proc_pidfdinfo(pid, descriptor, PROC_PIDFDSOCKETINFO, &socket, size) == size,
                  socket.psi.soi_so != 0, socket.psi.soi_pcb != 0 else { return nil }
            let family = fields.contains("tIPv6") ? "v6" : "v4"
            return "\(family):\(pid):\(descriptor):\(socket.psi.soi_so):\(socket.psi.soi_pcb)"
        } catch {
            return nil
        }
    }

    nonisolated static func parse(_ fields: String) -> [UInt16] {
        let ports = fields.split(whereSeparator: \.isNewline).compactMap { field -> UInt16? in
            guard field.hasPrefix("n"), let separator = field.lastIndex(of: ":") else { return nil }
            let host = field[field.index(after: field.startIndex)..<separator]
            guard ["*", "0.0.0.0", "127.0.0.1", "[::1]", "[::]"].contains(host) else { return nil }
            guard let port = UInt16(field[field.index(after: separator)...]), port > 0 else { return nil }
            return port
        }
        return Set(ports).sorted()
    }

    private nonisolated static func descendants(of roots: [pid_t]) -> [pid_t] {
        var children = [pid_t](repeating: 0, count: 256)
        return descendants(of: roots) { pid in
            let count = children.withUnsafeMutableBytes {
                proc_listchildpids(pid, $0.baseAddress, Int32($0.count))
            }
            return children.prefix(max(0, Int(count)))
        }
    }

    nonisolated static func descendants<Children: Sequence>(
        of roots: [pid_t], childrenOf: (pid_t) -> Children
    ) -> [pid_t] where Children.Element == pid_t {
        var pending = roots
        var visited: Set<pid_t> = []
        while let pid = pending.popLast(), visited.count < 512 {
            guard pid > 0, visited.insert(pid).inserted else { continue }
            pending.append(contentsOf: childrenOf(pid))
        }
        return visited.sorted()
    }
}
