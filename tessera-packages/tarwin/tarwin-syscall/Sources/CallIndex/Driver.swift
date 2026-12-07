import Foundation

@main enum Driver {
  static let package = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
  static let packages = package.deletingLastPathComponent().deletingLastPathComponent()

  static func calls() throws -> [NumberedCall] {
    let doc = try String(
      contentsOf: packages.appendingPathComponent("tessera/roadmap/16-libtessera.md"),
      encoding: .utf8)
    let ext = try String(
      contentsOf: package.appendingPathComponent("extensions.txt"), encoding: .utf8)
    let entries = ext.split(whereSeparator: \.isNewline).filter { !$0.hasPrefix("#") }.map(
      String.init)
    return try Catalogue.number(Catalogue.publicNames(in: doc), extensions: entries)
  }

  static func source() throws -> String {
    try Catalogue.render(calls())
  }

  static func inventorySource() throws -> String {
    try Catalogue.renderInventory(calls())
  }

  static func main() throws {
    let args = Array(CommandLine.arguments.dropFirst())
    guard args.isEmpty || args == ["--check"] else {
      throw IndexError("usage: call-index [--check]")
    }
    // Parse the train inputs once for both artifacts. The public constants
    // and kernel inventory are one generated family; reading the catalogue
    // twice could split them if a train edit landed between the reads.
    let numbered = try calls()
    let source = Catalogue.render(numbered)
    for output in [
      package.appendingPathComponent("Sources/TarwinSyscall/CallNumbers.swift"),
      packages.appendingPathComponent("libtessera/app/Backend/Tarwin/CallNumbers.swift"),
    ] {
      if args.isEmpty {
        try source.write(to: output, atomically: true, encoding: .utf8)
      } else if try String(contentsOf: output, encoding: .utf8) != source {
        throw IndexError("Stale call numbers: \(output.path)")
      }
    }
    let inventory = Catalogue.renderInventory(numbered)
    let inventoryOutput = package.appendingPathComponent("Sources/TarwinSyscall/CallInventory.swift")
    if args.isEmpty {
      try inventory.write(to: inventoryOutput, atomically: true, encoding: .utf8)
    } else if try String(contentsOf: inventoryOutput, encoding: .utf8) != inventory {
      throw IndexError("Stale call inventory: \(inventoryOutput.path)")
    }
  }
}
