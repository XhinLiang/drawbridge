import Foundation
import DrawbridgeCore
import CPFShim

/// Drives `pfctl` to load/clear the Drawbridge anchor, populate the blocked
/// table, and kill in-flight states. Also opens the `/dev/pf` fd the proxies
/// use for original-destination recovery.
final class PFController {
    let anchorName: String
    let tableName: String

    init(anchorName: String, tableName: String) {
        self.anchorName = anchorName
        self.tableName = tableName
    }

    func openPF() -> Int32 { pf_open() }

    /// Load (or clear) the anchor ruleset for the current state.
    func apply(_ input: PFRenderInput) {
        let rules = PFRuleRenderer.renderAnchor(input)
        // Empty ruleset clears the anchor (on-intranet → no interception).
        run("/sbin/pfctl", ["-a", anchorName, "-f", "-"], stdin: rules)
    }

    /// Replace the blocked table contents (the accumulated /24, /64 prefixes).
    func setTable(_ cidrs: [CIDR]) {
        let args = ["-a", anchorName, "-t", tableName, "-T", "replace"] + cidrs.map { $0.description }
        run("/sbin/pfctl", args)
    }

    /// Drop existing pf states to the given prefixes (kill in-flight connections).
    func killStates(to cidrs: [CIDR]) {
        for c in cidrs {
            let host = c.description.components(separatedBy: "/").first ?? c.description
            run("/sbin/pfctl", ["-k", host])
        }
    }

    /// Remove the anchor ruleset entirely (used on shutdown / reconcile).
    func flush() {
        run("/sbin/pfctl", ["-a", anchorName, "-F", "all"])
    }

    @discardableResult
    private func run(_ path: String, _ args: [String], stdin: String? = nil) -> Int32 {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        if let stdin {
            let pipe = Pipe()
            p.standardInput = pipe
            do { try p.run() } catch { return -1 }
            pipe.fileHandleForWriting.write(Data(stdin.utf8))
            pipe.fileHandleForWriting.closeFile()
        } else {
            do { try p.run() } catch { return -1 }
        }
        p.waitUntilExit()
        return p.terminationStatus
    }
}
