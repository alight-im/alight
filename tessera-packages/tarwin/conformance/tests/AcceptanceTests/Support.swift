import Foundation
import Testing

import ProcessControl

func acceptanceTool(_ name: String) throws -> String {
  try #require(
    executableInSearchPath(name, path: ProcessInfo.processInfo.environment["PATH"] ?? ""))
}
