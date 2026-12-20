import Foundation

public enum HeaderCheck {
    public static func run(sdkID: String?, repoPath: String?) async throws {
        let environment = EnvironmentResolver.environment()
        let repo = ((repoPath ?? FileOps.currentDirectory()) as NSString).expandingTildeInPath

        guard FileOps.exists(FileOps.join(repo, "Package.swift")) else {
            throw ToolError("error: no Package.swift at \(repo)")
        }

        let executable: String
        if let swift = ExecutableLookup.path(named: "swift") {
            executable = swift
        } else {
            executable = "/usr/bin/env"
        }
        let sdk: String
        if let explicit = sdkID ?? environment["SWIFT_ESP_SDK_ID"], !explicit.isEmpty {
            sdk = explicit
        } else {
            sdk = try await installedSDKID(
                swiftExecutable: executable,
                target: environment["IDF_TARGET"] ?? "esp32c6"
            )
        }

        let temporary = FileOps.join(
            NSTemporaryDirectory(),
            "swift-esp-headers-\(UUID().uuidString)"
        )
        defer { try? FileManager.default.removeItem(atPath: temporary) }

        let probeDirectory = FileOps.join(temporary, "Sources/Probe")
        try FileOps.ensureDirectory(probeDirectory)
        try FileOps.write(Templates.probePackage(repoPath: repo), to: FileOps.join(temporary, "Package.swift"))
        try FileOps.write(Templates.probeSource, to: FileOps.join(probeDirectory, "Probe.swift"))

        print("building header probe with SDK '\(sdk)'...")

        var arguments = [
            "build",
            "--package-path", temporary,
            "--configuration", "release",
            "--swift-sdk", sdk,
            "--build-system", "native",
        ]
        if executable.hasSuffix("/env") {
            arguments.insert("swift", at: 0)
        }

        // Resolve the real compiler: on swiftly installs `swiftc` on PATH is a
        // proxy, and pinning SWIFTPM_CUSTOM_BIN_DIR to the proxy breaks it.
        var swiftcPath = ExecutableLookup.path(named: "swiftc")
        if let swiftly = ExecutableLookup.path(named: "swiftly"),
            let resolved = try? await ProcessRunner.run(swiftly, ["run", "which", "swiftc"]),
            resolved.succeeded
        {
            let candidate = resolved.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
            if !candidate.isEmpty { swiftcPath = candidate }
        }

        var toolchainEnvironment: [String: String] = [:]
        if let swiftcPath {
            toolchainEnvironment["SWIFTPM_CUSTOM_BIN_DIR"] =
                (swiftcPath as NSString).deletingLastPathComponent
        }

        let result = try await ProcessRunner.run(
            executable,
            arguments,
            environment: toolchainEnvironment
        )

        if !result.stdout.isEmpty { print(result.stdout, terminator: "") }
        if !result.stderr.isEmpty {
            FileHandle.standardError.write(Data(result.stderr.utf8))
        }
        guard result.succeeded else {
            throw ToolError("header probe failed with status \(result.status)")
        }
        print("header probe: OK")
    }

    /// Finds the installed Swift SDK bundle for the current toolchain/target.
    static func installedSDKID(swiftExecutable: String, target: String) async throws -> String {
        let args =
            swiftExecutable.hasSuffix("/env")
            ? ["swift", "sdk", "list"]
            : ["sdk", "list"]
        let list = try await ProcessRunner.run(swiftExecutable, args)
        let ids = list.stdout.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { $0.hasPrefix("swift-") && $0.contains("_\(target)-idf") }
            .sorted()
        guard let id = ids.last else {
            throw ToolError(
                """
                error: no installed swift-esp SDK bundle for target '\(target)'.
                       Install one with: swift sdk install sdk/build/swift-*_\(target)-idf*.tar.gz
                """
            )
        }
        return id
    }
}
