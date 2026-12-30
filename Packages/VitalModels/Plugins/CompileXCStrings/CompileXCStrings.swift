import Foundation
import PackagePlugin

@main
struct CompileXCStrings: BuildToolPlugin {
    func createBuildCommands(context: PluginContext, target: Target) async throws -> [Command] {
        // Xcode's build system natively compiles `.process("Resources/Localizable.xcstrings")`
        // via `xcstringstool compile` + `CopyStringsFile` into `VitalModels_VitalModels.bundle`.
        // Running a second `CompileXCStrings` prebuild command under `xcodebuild` schedules
        // an unordered `CpResource` into the same `.lproj` directories, racing `CopyStringsFile`
        // (`Invalid argument (22)` / `remove failed` warm DerivedData cache poisoning).
        // Swift 6.4+ (`swiftbuild` default backend) also compiles `.xcstrings` natively, so
        // this fallback plugin is only needed for Swift < 6.4 standalone `swift build/test`
        // (e.g. Xcode 26.5 / Swift 6.3 legacy native SwiftPM backend).
        let outputDirectoryURL = context.pluginWorkDirectoryURL
        if outputDirectoryURL.path.contains("/BuildToolPluginIntermediates/")
            || ProcessInfo.processInfo.environment["XCODE_VERSION_ACTUAL"] != nil
        {
            return []
        }

        #if compiler(>=6.4)
        return []
        #else
        guard let target = target as? SourceModuleTarget else { return [] }

        let xcstringsFiles = target.sourceFiles.filter { $0.url.pathExtension == "xcstrings" }
        guard !xcstringsFiles.isEmpty else { return [] }

        return xcstringsFiles.map { file in
            .prebuildCommand(
                displayName: "Compile \(file.url.lastPathComponent)",
                executable: URL(fileURLWithPath: "/usr/bin/xcrun"),
                arguments: [
                    "xcstringstool",
                    "compile",
                    file.url.path,
                    "--output-directory",
                    outputDirectoryURL.path,
                ],
                outputFilesDirectory: outputDirectoryURL
            )
        }
        #endif
    }
}
