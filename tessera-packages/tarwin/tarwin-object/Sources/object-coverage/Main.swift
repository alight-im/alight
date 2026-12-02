import Foundation
import TarwinObjectCoverage

struct ObjectCoverageError: Error, CustomStringConvertible {
  let description: String
  init(_ description: String) { self.description = description }
}

private func safeID(_ value: String) -> Bool {
  !value.isEmpty && value.utf8.count <= 128 && value != "." && value != ".."
    && value.utf8.allSatisfy {
      (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0)
        || [45, 46, 95].contains($0)
    }
}

@main enum ObjectCoverageMain {
  static func main() throws {
    var collection = UUID().uuidString
    var arch = "x64"
    var build = "host"
    var output: String? = nil
    var args = Array(CommandLine.arguments.dropFirst())
    while !args.isEmpty {
      let arg = args.removeFirst()
      func value() throws -> String {
        guard !args.isEmpty else { throw ObjectCoverageError("missing value for \(arg)") }
        return args.removeFirst()
      }
      switch arg {
      case "--collection": collection = try value()
      case "--arch": arch = try value()
      case "--build": build = try value()
      case "--output": output = try value()
      default:
        throw ObjectCoverageError(
          "usage: object-coverage [--collection UUID] [--arch aarch64|x64|rv64] [--build ID] [--output PATH]")
      }
    }
    guard ["aarch64", "x64", "rv64"].contains(arch), safeID(build),
      UUID(uuidString: collection)?.uuidString == collection
    else { throw ObjectCoverageError("invalid collection, architecture or build identifier") }

    let report = ObjectCoverageReport()
    let text = report.render(collection: collection, arch: arch, build: build)
    if let output {
      try text.write(toFile: output, atomically: true, encoding: .utf8)
    } else {
      // A failing probe still has to leave its exact wrong rows in the capture.
      // print may remain buffered when the process exits nonzero; write the
      // prefix synchronously before reporting failure through the exit code.
      FileHandle.standardOutput.write(Data(text.utf8))
    }
    if !report.healthy {
      exit(1)
    }
  }
}
