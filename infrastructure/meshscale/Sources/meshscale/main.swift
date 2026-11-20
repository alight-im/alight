import Foundation
import MeshScaleCLI

let code = try await MeshScaleCommand.run(
  arguments: Array(CommandLine.arguments.dropFirst()))
exit(code)
