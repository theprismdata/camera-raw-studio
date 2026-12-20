import Foundation

/// Anthropic의 공식 명령줄 도구 `ant`로 Claude Console 계정에 로그인합니다.
/// claude.ai(Pro, Max) 로그인은 외부 앱에 허용되지 않아 쓰지 않습니다.
enum ClaudeSignIn {
    static let installCommand = "brew install anthropics/tap/ant"

    /// 터미널이나 Claude Code의 로그인과 섞이지 않도록 이 앱만의 폴더를 씁니다.
    private static let configFolder = URL.applicationSupportDirectory
        .appending(path: Bundle.main.bundleIdentifier ?? "CameraImageWorker").appending(path: "Claude")

    static var isSignedIn: Bool {
        FileManager.default.fileExists(atPath: configFolder.appending(path: "credentials/default.json").path)
    }

    static func signIn() async throws {
        try FileManager.default.createDirectory(
            at: configFolder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]
        )
        let result = try await run(["auth", "login"])
        guard result.status == 0, isSignedIn else {
            throw AISignInError.failed(String(result.error.suffix(300)))
        }
    }

    /// 만료가 가까우면 `ant`가 알아서 갱신합니다.
    static func accessToken() async throws -> String {
        let result = try await run(["auth", "print-credentials", "--access-token"])
        guard result.status == 0, !result.output.isEmpty else { throw AISignInError.expired }
        return result.output
    }

    /// 요금이 청구되는 조직과 로그인한 계정
    static func accountName() async -> String? {
        guard let output = try? await run(["auth", "status"]).output else { return nil }
        return accountName(inStatus: output)
    }

    static func accountName(inStatus text: String) -> String? {
        guard let match = text.firstMatch(of: /Logged in to (.+) as (\S+)/) else { return nil }
        return "\(match.1) (\(match.2))"
    }

    static func signOut() async throws {
        let result = try await run(["auth", "logout"])
        guard result.status == 0, !isSignedIn else { throw AISignInError.failed(String(result.error.suffix(300))) }
    }

    /// 앱을 실행한 환경의 API 키나 다른 프로필이 끼어들지 않게 합니다.
    static func environment(from base: [String: String]) -> [String: String] {
        var environment = base.filter { !$0.key.hasPrefix("ANTHROPIC_") }
        environment["ANTHROPIC_CONFIG_DIR"] = configFolder.path
        return environment
    }

    // MARK: - Process

    private struct Output: Sendable {
        let status: Int32
        let output: String
        let error: String
    }

    private static func run(_ arguments: [String]) async throws -> Output {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        for folder in ["/opt/homebrew/bin", "/usr/local/bin", "\(home)/go/bin", "\(home)/.local/bin"] {
            let tool = URL(filePath: "\(folder)/ant")
            guard FileManager.default.isExecutableFile(atPath: tool.path) else { continue }
            // 이름이 같은 Apache Ant를 거릅니다.
            guard try await launch(tool, ["--version"]).output.hasPrefix("ant version") else { continue }
            return try await launch(tool, arguments)
        }
        throw AISignInError.toolMissing
    }

    private final class ProcessBox: @unchecked Sendable {
        let process = Process()
    }

    private static func launch(_ tool: URL, _ arguments: [String]) async throws -> Output {
        let box = ProcessBox()
        let output = Pipe(), error = Pipe()
        box.process.executableURL = tool
        box.process.arguments = arguments
        box.process.environment = environment(from: ProcessInfo.processInfo.environment)
        box.process.standardInput = FileHandle.nullDevice
        box.process.standardOutput = output
        box.process.standardError = error
        try Task.checkCancellation()
        let status = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Int32, any Error>) in
                box.process.terminationHandler = { continuation.resume(returning: $0.terminationStatus) }
                do { try box.process.run() } catch {
                    box.process.terminationHandler = nil
                    continuation.resume(throwing: error)
                }
            }
        } onCancel: {
            if box.process.isRunning { box.process.terminate() }
        }
        try Task.checkCancellation()
        func text(_ pipe: Pipe) -> String {
            String(decoding: (try? pipe.fileHandleForReading.readToEnd()) ?? Data(), as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return Output(status: status, output: text(output), error: text(error))
    }
}
