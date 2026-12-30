import Foundation
import PackagePlugin

// Embed the same data as the Rust helper. No bundle lookup or child process at runtime.
@main
struct HarnessCatalog: BuildToolPlugin {
    func createBuildCommands(context: PluginContext, target: Target) async throws -> [Command] {
        let input = context.package.directoryURL.appending(path: "engine/harnesses.json")
        let output = context.pluginWorkDirectoryURL.appending(path: "HarnessCatalog.swift")
        return [.buildCommand(displayName: "Embed NEKYIA harness capabilities",
            executable: URL(fileURLWithPath: "/bin/sh"),
            arguments: ["-ec", ##"""
                { echo 'let harnessCatalogJSON = #"""'
                  cat "$1"
                  echo '"""#'
                } > "$2"
                """##, "embed", input.path, output.path],
            inputFiles: [input], outputFiles: [output])]
    }
}
