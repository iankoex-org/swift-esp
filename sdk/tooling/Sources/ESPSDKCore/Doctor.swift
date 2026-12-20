import Foundation

/// Checks that the host is set up for the latest supported Swift + ESP-IDF
/// toolchain and has a matching swift-esp SDK bundle installed.
public enum Doctor {
    public static func run(target: String?) async throws -> Bool {
        let target = target ?? "esp32c6"
        var problems: [String] = []

        func ok(_ message: String) { print("[ok]   \(message)") }
        func fail(_ message: String) {
            print("[FAIL] \(message)")
            problems.append(message)
        }

        // Swift toolchain
        var swiftVersion: String?
        var swiftExecutable: String?
        do {
            let swiftc = try await EnvironmentResolver.swiftc(explicit: nil)
            let bin = EnvironmentResolver.toolchainBin(swiftc: swiftc)
            swiftExecutable = FileOps.join(bin, "swift")
            let version = try await ProcessRunner.run(swiftc, ["-version"])
            swiftVersion = Versions.swiftVersion(from: version.combinedOutput)
            if let v = swiftVersion {
                ok("Swift \(v) at \(swiftc)")
            } else {
                fail("could not determine Swift version from \(swiftc)")
            }
        } catch {
            fail("\(error)")
        }

        // ESP-IDF (EIM)
        var idfVersion: String?
        do {
            let installation = try EIM.resolve()
            idfVersion = await Versions.idfVersion(idfPath: installation.idfPath)
            let name = installation.name.isEmpty ? "<custom>" : installation.name
            if let v = idfVersion {
                ok("ESP-IDF \(v) (\(name)) at \(installation.idfPath)")
            } else {
                fail("could not determine ESP-IDF version at \(installation.idfPath)")
            }
            if installation.status != "finished" {
                fail("EIM installation '\(name)' is \(installation.status), not finished")
            }
        } catch {
            fail("\(error)")
        }

        // Installed Swift SDK bundles
        var installed: [String] = []
        if let swiftExecutable {
            if let list = try? await ProcessRunner.run(swiftExecutable, ["sdk", "list"]) {
                installed = list.stdout.split(whereSeparator: \.isNewline)
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { $0.hasPrefix("swift-") }
            }
        }
        let matching = installed.filter { id in
            guard let swiftVersion else { return id.contains("_\(target)-idf") }
            return id.hasPrefix("swift-\(swiftVersion)_\(target)-idf")
        }
        if let sdk = matching.sorted().last {
            ok("SDK bundle \(sdk) installed")
            checkBundleMetadata(sdk: sdk, swiftVersion: swiftVersion, idfVersion: idfVersion, ok: ok, fail: fail)
        } else {
            let versionLabel = swiftVersion ?? "<swift>"
            fail(
                """
                no installed SDK bundle matching Swift \(versionLabel) and target \(target).
                       Build and install one:
                         sdk/swift-esp bundle --target \(target)
                         swift sdk install sdk/build/swift-\(versionLabel)_\(target)-idf*.tar.gz
                """
            )
        }

        // SourceKit-LSP configs in the current project
        for configPath in [
            FileOps.join(FileOps.currentDirectory(), ".sourcekit-lsp/config.json"),
            FileOps.join(FileOps.currentDirectory(), "main/.sourcekit-lsp/config.json"),
        ] where FileOps.exists(configPath) {
            if let data = try? Data(contentsOf: URL(fileURLWithPath: configPath)),
                let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                let swiftPM = object["swiftPM"] as? [String: Any],
                let sdk = swiftPM["swiftSDK"] as? String
            {
                if installed.contains(sdk) {
                    ok("\(configPath) selects installed SDK \(sdk)")
                } else {
                    fail("\(configPath) selects \(sdk), which is not installed")
                }
            }
        }

        if problems.isEmpty {
            print("doctor: OK")
            return true
        }
        print("doctor: \(problems.count) problem(s)")
        return false
    }

    private static func checkBundleMetadata(
        sdk: String,
        swiftVersion: String?,
        idfVersion: String?,
        ok: (String) -> Void,
        fail: (String) -> Void
    ) {
        let home = FileOps.homeDirectory()
        var roots = [
            FileOps.join(home, "Library/org.swift.swiftpm/swift-sdks/\(sdk).artifactbundle"),
            FileOps.join(home, ".swiftpm/swift-sdks/\(sdk).artifactbundle"),
            FileOps.join(home, ".config/swiftpm/swift-sdks/\(sdk).artifactbundle"),
        ]
        if let xdgConfig = ProcessInfo.processInfo.environment["XDG_CONFIG_HOME"],
            !xdgConfig.isEmpty
        {
            roots.append(
                FileOps.join(xdgConfig, "swiftpm/swift-sdks/\(sdk).artifactbundle")
            )
        }
        guard let root = roots.first(where: FileOps.exists),
            let files = try? FileOps.regularFiles(in: root),
            let metadataPath = files.first(where: { $0.hasSuffix("swift-esp-bundle.json") }),
            let data = try? Data(contentsOf: URL(fileURLWithPath: metadataPath)),
            let metadata = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else {
            return
        }

        if let expected = metadata["swiftVersion"] as? String,
            let actual = swiftVersion, expected != actual
        {
            fail("SDK bundle \(sdk) was built for Swift \(expected), host has \(actual)")
        }
        if let expected = metadata["idfVersion"] as? String,
            let actual = idfVersion, expected != actual
        {
            fail("SDK bundle \(sdk) was built for ESP-IDF \(expected), selected IDF is \(actual)")
        }
    }
}
