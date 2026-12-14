import Foundation
import Testing
@testable import KCodeCore

@Suite("Compiler planning benchmarks")
struct CompilerPlanningBenchmarks {
  @Test func resolveDeclaredPackagesAtScale() throws {
    let root = FileManager.default.temporaryDirectory
      .appending(path: UUID().uuidString, directoryHint: .isDirectory)
    let package = root.appending(path: "KLibrary", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: package, withIntermediateDirectories: true)
    defer {
      do { try FileManager.default.removeItem(at: root) }
      catch { Issue.record("Could not remove package fixture \(error)") }
    }
    try Data().write(to: package.appending(path: "Package.swift"))
    let tree = try #require(KiosTree(at: root))
    let references: [PackageManifest.PackageDependency] = (0..<10_000).map { index in
      let path = index.isMultiple(of: 10) ? package.path : "../support/Library\(index)"
      return .init(fileSystem: [.init(path: path)], sourceControl: nil)
    }
    let manifest = PackageManifest(name: "Client", products: [], targets: [], dependencies: references)
    var selected: [String] = []
    let duration = ContinuousClock().measure {
      selected = tree.localKiosPackageNames(in: manifest, for: root)
    }
    #expect(selected == [package.lastPathComponent])
    print("Selected local frameworks from \(references.count) dependencies in \(duration)")
  }

  @Test(arguments: [1_000, 10_000])
  func transformLargeCompile(sourceCount: Int) {
    let modules = FileManager.default.temporaryDirectory.appending(path: "Modules")
    let sources = (0..<sourceCount).map { "Source\($0).swift" }
    let arguments = ["-module-name", "Client", "-target", "arm64-apple-macosx15.0",
                     "-module-alias", "SwiftUI=KwiftUI", "-I", modules.path] + sources
    var transformed: [String] = []
    let duration = ContinuousClock().measure {
      transformed = SwiftCompilerProxy.transformArguments(
        arguments, targetTriple: nil, moduleDirectories: [modules])
    }
    #expect(transformed.suffix(sources.count).elementsEqual(sources))
    #expect(transformed.contains("SwiftUI=KwiftUI"))
    print("Transformed \(sourceCount) compiler inputs in \(duration)")
  }
}
