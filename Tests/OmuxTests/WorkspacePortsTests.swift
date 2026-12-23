import Darwin
import Testing
@testable import Omux

@Test func workspaceProcessTraversalVisitsEachPositivePIDOnce() {
    let roots: [pid_t] = [10, 10, 20, 0, -1]
    let children: [pid_t: [pid_t]] = [10: [20, 30], 20: [30], 30: [10]]
    var queried: [pid_t] = []

    let descendants = WorkspacePorts.descendants(of: roots) { pid -> [pid_t] in
        queried.append(pid)
        guard queried.count <= children.count else {
            Issue.record("Process traversal queried more PIDs than the fixture contains.")
            return []
        }
        return children[pid, default: []]
    }

    #expect(descendants == [10, 20, 30])
    #expect(queried.sorted() == [10, 20, 30])
}
