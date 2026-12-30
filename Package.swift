// swift-tools-version: 6.2
import PackageDescription
import Foundation

// With standalone Command Line Tools, SwiftBuild can find Testing.framework
// but omit its macros on incremental builds. Limit the extra search path to tests.
private let testSettings: [SwiftSetting] = {
    let path = "/Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/testing"
    guard FileManager.default.fileExists(atPath: path + "/libTestingMacros.dylib"),
          CommandLine.arguments[0].contains("/CommandLineTools/") ||
            ProcessInfo.processInfo.environment["SDKROOT"]?.contains("/CommandLineTools/") == true
    else { return [] }
    return [.unsafeFlags(["-plugin-path", path])]
}()

let package = Package(
    name: "NekyiaTerminalLab",
    platforms: [.macOS(.v26)],
    products: [
        .executable(name: "NekyiaTerminalLab", targets: ["TerminalLab"]),
        .executable(name: "NekyiaDesktop", targets: ["Desktop"])
    ],
    dependencies: [
        .package(url: "https://github.com/migueldeicaza/SwiftTerm.git", exact: "1.99.6")
    ],
    targets: [
        .plugin(name: "TerminalSources", capability: .buildTool()),
        .plugin(name: "HarnessCatalog", capability: .buildTool()),
        .target(name: "LabTerm", swiftSettings: [.swiftLanguageMode(.v6)], plugins: ["TerminalSources"]),
        .target(name: "WorkspaceKit"),
        .systemLibrary(name: "SystemArchive"),
        .executableTarget(name: "Desktop", dependencies: ["LabTerm", "WorkspaceKit", "SystemArchive"], plugins: ["HarnessCatalog"]),
        .executableTarget(name: "TerminalLab", dependencies: ["LabTerm", "WorkspaceKit"]),
        .testTarget(name: "LabTests", dependencies: ["TerminalLab", "LabTerm", "WorkspaceKit"], swiftSettings: testSettings),
        .testTarget(name: "DesktopTests", dependencies: ["Desktop", "WorkspaceKit"], swiftSettings: testSettings)
    ],
    swiftLanguageModes: [.v5]
)
