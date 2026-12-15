import Foundation
import OmuxSessions

let usage = """
Usage: omuxctl ping | workspaces | terminals | events
       omuxctl claude-teams
       omuxctl open <folder>
       omuxctl select <workspace-id>
       omuxctl split <left|right|up|down> [workspace-id]
       omuxctl screen <terminal-id>
       omuxctl input <terminal-id> <text>
       omuxctl notify <terminal-id> <title>
       omuxctl status <terminal-id> <idle|working|blocked|done|error|clear>
       omuxctl hook-config <codex|claude>
       omuxctl hook-install <codex|claude> <settings.json>
       omuxctl browser list | open <url>
       omuxctl browser <navigate|back|forward|reload> <tab-id> [url]
       omuxctl browser <inspect|click|fill> <tab-id> <selector> [text]
       omuxctl sidebar state | clear-progress | clear-log [--workspace <id>]
       omuxctl sidebar status <key> <text> | clear-status <key> [--workspace <id>]
       omuxctl sidebar progress <0...1> [label] | log <info|progress|success|warning|error> <text> [--workspace <id>]
"""

let browserUsage = """
Usage: omuxctl browser list
       omuxctl browser open <url>
       omuxctl browser navigate <tab-id> <url>
       omuxctl browser <back|forward|reload> <tab-id>
       omuxctl browser <inspect|click> <tab-id> <selector>
       omuxctl browser fill <tab-id> <selector> <text>

Examples:
       omuxctl browser list
       omuxctl browser open https://example.com
"""

let sidebarUsage = """
Usage: omuxctl sidebar <state|clear-progress|clear-log> [--workspace <id>]
       omuxctl sidebar status <key> <text> [--workspace <id>]
       omuxctl sidebar clear-status <key> [--workspace <id>]
       omuxctl sidebar progress <0...1> [label] [--workspace <id>]
       omuxctl sidebar log <info|progress|success|warning|error> <text> [--workspace <id>]

Examples:
       omuxctl sidebar status build "Building"
       omuxctl sidebar progress 0.5 "Running tests"
"""

func parse(_ arguments: [String]) -> LocalCommand? {
    guard let first = arguments.first, let operation = LocalCommand.Operation(rawValue: first) else { return nil }
    switch operation {
    case .workspaces, .terminals, .events, .ping:
        return arguments.count == 1 ? LocalCommand(operation) : nil
    case .open:
        guard arguments.count == 2 else { return nil }
        let path = (arguments[1] as NSString).expandingTildeInPath
        let directory = URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL
        return LocalCommand(.open, value: directory.path)
    case .select, .screen:
        guard arguments.count == 2, let id = UUID(uuidString: arguments[1]) else { return nil }
        return LocalCommand(operation, id: id)
    case .split:
        guard (2...3).contains(arguments.count), ["left", "right", "up", "down"].contains(arguments[1]) else { return nil }
        let id = arguments.count == 3 ? UUID(uuidString: arguments[2]) : nil
        guard arguments.count == 2 || id != nil else { return nil }
        return LocalCommand(.split, value: arguments[1], id: id)
    case .input:
        guard arguments.count == 3, let id = UUID(uuidString: arguments[1]), !arguments[2].isEmpty else { return nil }
        return LocalCommand(.input, id: id, bytes: Data(arguments[2].utf8))
    case .notify, .status:
        guard arguments.count == 3, let id = UUID(uuidString: arguments[1]) else { return nil }
        return LocalCommand(operation, value: arguments[2], id: id)
    case .agentHook: return nil
    case .browser:
        return parseBrowser(Array(arguments.dropFirst())).map { LocalCommand(.browser, browser: $0) }
    case .sidebar:
        return parseSidebar(Array(arguments.dropFirst()))
    }
}

func parseSidebar(_ arguments: [String]) -> LocalCommand? {
    var fields = arguments
    var workspace: UUID?
    if fields.count >= 3, fields[fields.count - 2] == "--workspace" {
        guard let id = UUID(uuidString: fields[fields.count - 1]) else { return nil }
        workspace = id
        fields.removeLast(2)
    }
    guard let value = fields.first, let action = LocalSidebarCommand.Action(rawValue: value) else { return nil }
    let terminal = workspace == nil
        ? ProcessInfo.processInfo.environment["OMUX_TERMINAL_ID"].flatMap(UUID.init(uuidString:)) : nil
    let sidebar: LocalSidebarCommand
    switch action {
    case .state, .clearProgress, .clearLog:
        guard fields.count == 1 else { return nil }
        sidebar = LocalSidebarCommand(action, terminalID: terminal)
    case .status, .log:
        guard fields.count == 3 else { return nil }
        sidebar = LocalSidebarCommand(action, terminalID: terminal, key: fields[1], text: fields[2])
    case .clearStatus:
        guard fields.count == 2 else { return nil }
        sidebar = LocalSidebarCommand(action, terminalID: terminal, key: fields[1])
    case .progress:
        guard (2...3).contains(fields.count), let fraction = Double(fields[1]), (0...1).contains(fraction) else { return nil }
        sidebar = LocalSidebarCommand(action, terminalID: terminal, text: fields.count == 3 ? fields[2] : nil, fraction: fraction)
    }
    return LocalCommand(.sidebar, id: workspace, sidebar: sidebar)
}

func parseBrowser(_ arguments: [String]) -> LocalBrowserCommand? {
    guard let name = arguments.first, let action = LocalBrowserCommand.Action(rawValue: name) else { return nil }
    switch action {
    case .list: return arguments.count == 1 ? LocalBrowserCommand(action) : nil
    case .open: return arguments.count == 2 ? LocalBrowserCommand(action, value: arguments[1]) : nil
    default: break
    }
    guard arguments.count >= 2, let id = UUID(uuidString: arguments[1]) else { return nil }
    switch action {
    case .back, .forward, .reload: return arguments.count == 2 ? LocalBrowserCommand(action, tab: id) : nil
    case .navigate, .inspect, .click:
        return arguments.count == 3 ? LocalBrowserCommand(action, tab: id, value: arguments[2]) : nil
    case .fill:
        return arguments.count == 4 ? LocalBrowserCommand(action, tab: id, value: arguments[2], text: arguments[3]) : nil
    case .list, .open: return nil
    }
}

let arguments = Array(CommandLine.arguments.dropFirst())
switch arguments {
case ["claude-teams"]:
    setenv("CLAUDE_CODE_EXPERIMENTAL_AGENT_TEAMS", "1", 1)
    let argv = [strdup("claude"), strdup("--teammate-mode"), strdup("in-process"), nil]
    execvp("claude", argv)
    perror("Unable to launch Claude Code")
    exit(1)
case ["--help"], ["-h"]:
    print(usage)
    exit(0)
case ["browser", "--help"], ["browser", "-h"]:
    print(browserUsage)
    exit(0)
case ["sidebar", "--help"], ["sidebar", "-h"]:
    print(sidebarUsage)
    exit(0)
default:
    break
}
if arguments.first == "hook", arguments.count == 2, let provider = AgentProvider(rawValue: arguments[1]),
   provider.supportsLifecycleHooks {
    if let key = ProcessInfo.processInfo.environment["OMUX_TERMINAL_ID"], let id = UUID(uuidString: key) {
        do {
            let limit = 256 * 1024
            var body = Data()
            while body.count <= limit,
                  let next = try FileHandle.standardInput.read(upToCount: 8192), !next.isEmpty {
                body.append(next)
            }
            if body.count <= limit, let event = try AgentHookEvent.decode(kindProvider: provider, payload: body) {
                _ = try await LocalControlHost.request(LocalCommand(.agentHook, id: id, agentEvent: event))
            }
        } catch {
            // A lifecycle notification should never hold up the coding tool.
        }
    }
    exit(0)
}
if arguments.first == "hook-config", arguments.count == 2,
   let provider = AgentProvider(rawValue: arguments[1]), provider.supportsLifecycleHooks {
    if let data = try AgentHookSettings.merge(Data("{}".utf8), provider: provider) {
        FileHandle.standardOutput.write(data)
    }
    exit(0)
}
if arguments.first == "hook-install", arguments.count == 3, let provider = AgentProvider(rawValue: arguments[1]) {
    do {
        let path = (arguments[2] as NSString).expandingTildeInPath
        let file = URL(fileURLWithPath: path).standardizedFileURL
        let changed = try AgentHookSettings.install(provider, at: file)
        print(changed ? "Installed Omux hooks in \(file.path)." : "Omux hooks are already present.")
        exit(0)
    } catch {
        FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8))
        exit(1)
    }
}
guard let command = parse(arguments) else {
    FileHandle.standardError.write(Data((usage + "\n").utf8))
    exit(2)
}
do {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    if command.operation == .events {
        for try await event in LocalControlHost.eventStream() {
            FileHandle.standardOutput.write(try encoder.encode(event))
            FileHandle.standardOutput.write(Data([10]))
        }
        exit(0)
    }
    let reply = try await LocalControlHost.request(command)
    if let error = reply.error {
        FileHandle.standardError.write(Data((error + "\n").utf8))
        exit(1)
    }
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
    FileHandle.standardOutput.write(try encoder.encode(reply))
    FileHandle.standardOutput.write(Data([10]))
} catch {
    FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8))
    exit(1)
}
