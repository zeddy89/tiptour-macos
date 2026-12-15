import Foundation

/// App-owned forwarding socket. Use the user's existing SSH identity and known-hosts policy.
@MainActor
final class OneJevTunnel {
    private var connection: Process?
    private var host = ""
    private var port = 0
    private var ready = false

    nonisolated static func validHost(_ value: String) -> Bool {
        value.range(of: #"^[A-Za-z0-9][A-Za-z0-9._-]{0,252}\z"#, options: .regularExpression) != nil
    }

    func stop() {
        if let connection, connection.isRunning { connection.terminate() }
        connection = nil
        ready = false
    }

    func endpoint(for alias: String) async throws -> URL {
        try Task.checkCancellation()
        guard Self.validHost(alias) else { throw VoiceFailure("Enter the SSH host alias for OneJev.") }
        if alias != host || connection?.isRunning != true {
            stop()
            port = Int.random(in: 49152...65535)
            host = alias
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
            process.arguments = ["-N", "-T", "-o", "BatchMode=yes", "-o", "ConnectTimeout=5",
                "-o", "StrictHostKeyChecking=yes", "-o", "ExitOnForwardFailure=yes",
                "-o", "ServerAliveInterval=15", "-o", "ServerAliveCountMax=2",
                "-o", "ForwardAgent=no", "-o", "ControlMaster=no", "-o", "ControlPath=none",
                "-L", "127.0.0.1:\(port):127.0.0.1:18739", alias]
            process.standardInput = FileHandle.nullDevice
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            try process.run()
            connection = process
        }
        let root = URL(string: "http://127.0.0.1:\(port)")!
        guard let process = connection else { throw VoiceFailure("OneJev tunnel unavailable.") }
        let deadline = ContinuousClock.now.advanced(by: .seconds(7))
        while process.isRunning && connection === process && ContinuousClock.now < deadline {
            try Task.checkCancellation()
            if ready { return root.appendingPathComponent("v1/systemone") }
            var probe = URLRequest(url: root.appendingPathComponent("health"), cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 1)
            probe.httpShouldHandleCookies = false
            if let (data, response) = try? await URLSession.shared.data(for: probe),
               (response as? HTTPURLResponse)?.statusCode == 200,
               let health = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               health["model"] as? String == OneJevDecision.model, health["status"] as? String == "ok",
               process.isRunning, connection === process {
                ready = true
                continue
            }
            try await Task.sleep(for: .milliseconds(75))
        }
        if connection === process { stop() }
        throw VoiceFailure("Cannot connect to OneJev. Check SSH and the service on port 18739.")
    }
}
