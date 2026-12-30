import Foundation
import PackagePlugin

@main
struct TerminalSources: BuildToolPlugin {
    func createBuildCommands(context: PluginContext, target: Target) async throws -> [Command] {
        guard let upstream = context.package.dependencies.first(where: { $0.package.id.lowercased() == "swiftterm" })?.package,
              let source = upstream.targets.first(where: { $0.name == "SwiftTerm" }) as? SourceModuleTarget else {
            Diagnostics.error("SwiftTerm sources unavailable")
            return []
        }
        let files = source.sourceFiles(withSuffix: "swift").map(\.url)
        let origin = upstream.directoryURL
        let generator = origin.appending(path: "Sources/SwiftTermBuildInfoGenerator")
        let inputs = ["BuildInfoGenerator.swift", "TerminfoSource.swift", "XtgettcapTableGenerator.swift"]
            .map { generator.appending(path: $0) } + [origin.appending(path: "swifterm-terminfo")]
        let root = context.package.directoryURL.appending(path: "Plugins/TerminalSources")
        let script = root.appending(path: "prepare.sh")
        let diff = root.appending(path: "motion.patch")
        let out = context.pluginWorkDirectoryURL
        return [.buildCommand(displayName: "Prepare SwiftTerm 1.99.6 for the macOS motion renderer",
            executable: URL(fileURLWithPath: "/bin/bash"),
            arguments: [script.path, out.path, diff.path, origin.path] + files.map(\.path),
            inputFiles: [script, diff] + inputs + files,
            outputFiles: (files.map(\.lastPathComponent) + ["SwiftTermTerminfo.swift", "SwiftTermBuildInfo.swift"])
                .map { out.appending(path: $0) })]
    }
}
