import Foundation
import Testing
@testable import KCodeCore

@Suite("Compat shims and result bundles")
struct CompatShimTests {
  @Test func xcrunParsesModes() throws {
    var parsed = try XcrunCompat.parse(["--find", "swiftc"])
    #expect(parsed.mode == .find && parsed.tool == "swiftc")

    parsed = try XcrunCompat.parse(["-n", "--toolchain", "pinned", "clang", "-v"])
    #expect(parsed.dryRun)
    #expect(parsed.toolchain == "pinned")
    #expect(parsed.tool == "clang")
    #expect(parsed.toolArguments == ["-v"])

    parsed = try XcrunCompat.parse(["--sdk", "kios", "swift", "--version"])
    #expect(parsed.sdk == "kios")
    #expect(parsed.tool == "swift")
    #expect(parsed.toolArguments == ["--version"])
  }

  @Test func skipTestingAndResultBundleParse() throws {
    let request = try XcodebuildRequest(arguments: [
      "test", "-scheme", "App",
      "-only-testing:AppTests/FooTests",
      "-skip-testing:AppTests/FlakyTests",
      "-resultBundlePath", "/tmp/results",
      "-enableCodeCoverage",
    ])
    #expect(request.testSkip == "AppTests/FlakyTests")
    #expect(request.resultBundle?.path == "/tmp/results")
    #expect(request.coverage)

    let build = request.buildRequest(defaultPackage: URL(fileURLWithPath: "/tmp/pkg"))
    #expect(build.codeCoverage)
    #expect(build.resultBundle?.path == "/tmp/results")
  }

  @Test func resultBundleWritesItsContents() throws {
    let url = FileManager.default.temporaryDirectory
      .appending(path: "result-\(UUID().uuidString).xcresult", directoryHint: .isDirectory)
    var request = BuildRequest(package: URL(fileURLWithPath: "/tmp/pkg"))
    request.product = "App"
    try ResultBundle.write(at: url, for: request, filter: "Foo", scheme: "App")

    for file in ["Info.plist", "test-results.json"] {
      #expect(FileManager.default.fileExists(atPath: url.appending(path: file).path))
    }
    let results = try JSONSerialization.jsonObject(
      with: Data(contentsOf: url.appending(path: "test-results.json"))) as? [String: Any]
    #expect(results?["outcome"] as? String == "succeeded")
    #expect(results?["filter"] as? String == "Foo")
  }

  @Test func kiosTreeLocatesByAncestor() throws {
    let root = FileManager.default.temporaryDirectory
      .appending(path: "kios-tree-\(UUID().uuidString)", directoryHint: .isDirectory)
    let kpackage = root.appending(path: "kios/KUIKit", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: kpackage, withIntermediateDirectories: true)
    FileManager.default.createFile(
      atPath: kpackage.appending(path: "Package.swift").path, contents: Data("// test\n".utf8))
    let nested = root.appending(path: "apps/myapp", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)

    let tree = try #require(KiosTree.locate(from: nested))
    #expect(tree.url.path == root.appending(path: "kios").path)
    #expect(tree.packages.map(\.lastPathComponent) == ["KUIKit"])
    // A directory whose ancestors hold no kios/ finds nothing.
    let bare = FileManager.default.temporaryDirectory
      .appending(path: "kios-none-\(UUID().uuidString)/deep", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: bare, withIntermediateDirectories: true)
    #expect(KiosTree.locate(from: bare) == nil)
  }
}
