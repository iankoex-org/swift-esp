import Foundation

/// Copies the ESP-IDF + SwiftPM project template into a new directory.
public enum InitProject {
    public static func run(directory: String, force: Bool) throws {
        guard let root = Versions.repositoryRoot() else {
            throw ToolError(
                "error: cannot locate the swift-esp repository (sdk/VERSION not found); run init from a checkout"
            )
        }
        let template = FileOps.join(root, "templates/espidf-project")
        guard FileOps.isDirectory(template) else {
            throw ToolError("error: project template not found at \(template)")
        }

        let destination = FileOps.absolute((directory as NSString).expandingTildeInPath)
        if FileOps.exists(destination) {
            let entries = try FileOps.contents(of: destination)
            if !entries.isEmpty && !force {
                throw ToolError(
                    "error: \(destination) is not empty (pass --force to overwrite template files)"
                )
            }
        }

        try FileOps.ensureDirectory(destination)
        try FileOps.copyContents(of: template, to: destination)
        print("created swift-esp project in \(destination)")
        print("next: cd \(destination) && eim shell v6.1.1 && idf.py set-target esp32c6 && idf.py build")
    }
}
