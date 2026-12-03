// Tarwin §29.2: every build of `TarwinUpdate` states the digest of the
// system-call table the same build compiles. `runningSystemCallTable` is
// generated here from `tarwin-syscall`'s `CallNumbers.swift`, the package
// beside this one, and regenerated whenever that file changes (UP-037).

import Foundation
import PackagePlugin

@main
struct CallTableDigest: BuildToolPlugin {
  func createBuildCommands(context: PluginContext, target: Target) throws -> [Command] {
    let table = context.package.directoryURL.deletingLastPathComponent()
      .appending(path: "tarwin-syscall/Sources/TarwinSyscall/CallNumbers.swift")
    let output = context.pluginWorkDirectoryURL.appending(path: "RunningCallTable.swift")
    return [
      .buildCommand(
        displayName: "Digest the system-call table",
        executable: try context.tool(named: "tarwin-call-table-digest").url,
        arguments: [table.path, output.path],
        inputFiles: [table], outputFiles: [output])
    ]
  }
}
