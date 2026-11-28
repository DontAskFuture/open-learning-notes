import Darwin
import Foundation

/// Shared test fixture helpers for creating temporary directories and executable mock CLI scripts.
enum MockFixtureHelper {
    /// Creates an isolated temporary directory for a single test run.
    static func makeTempDirectory(prefix: String) throws -> URL {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("oln-llm-tests-\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        return base
    }

    /// Writes an executable script (`chmod 0755`) inside `directory` and returns its file URL.
    static func writeExecutableScript(
        in directory: URL,
        name: String,
        contents: String
    ) throws -> URL {
        let url = directory.appendingPathComponent(name)
        try Data(contents.utf8).write(to: url, options: .atomic)
        guard Darwin.chmod(url.path, 0o755) == 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        return url
    }

    /// Recursively cleans up a temporary test directory, restoring `0755` permissions on any `0555` subdirs first.
    static func cleanupDirectory(_ url: URL) {
        let fm = FileManager.default
        if let enumerator = fm.enumerator(at: url, includingPropertiesForKeys: [.isDirectoryKey]) {
            for case let childURL as URL in enumerator {
                _ = Darwin.chmod(childURL.path, 0o755)
            }
        }
        _ = Darwin.chmod(url.path, 0o755)
        try? fm.removeItem(at: url)
    }

    /// Returns `true` if a PID still exists in the OS process table (`kill(pid, 0) == 0` or `EPERM`).
    static func isPIDAlive(_ pid: pid_t) -> Bool {
        if Darwin.kill(pid, 0) == 0 {
            return true
        }
        return errno != ESRCH
    }
}
