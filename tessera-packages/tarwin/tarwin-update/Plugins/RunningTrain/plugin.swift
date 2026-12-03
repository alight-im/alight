// Tarwin §33.1 and §33.4: every build of `TarwinUpdate` states the train it
// is and the trains whose boot information blocks that train's kernel
// accepts. `runningTrainWindow` is generated here from `TARWIN-CHANGES.md`,
// the record beside the kernel packages, and regenerated whenever that file
// changes (UP-039).

import Foundation
import PackagePlugin

@main
struct RunningTrain: BuildToolPlugin {
  func createBuildCommands(context: PluginContext, target: Target) throws -> [Command] {
    let log = context.package.directoryURL.deletingLastPathComponent()
      .appending(path: "TARWIN-CHANGES.md")
    let output = context.pluginWorkDirectoryURL.appending(path: "RunningTrainWindow.swift")
    return [
      .buildCommand(
        displayName: "State the train and its window",
        executable: try context.tool(named: "tarwin-train-window").url,
        arguments: [log.path, output.path],
        inputFiles: [log], outputFiles: [output])
    ]
  }
}
