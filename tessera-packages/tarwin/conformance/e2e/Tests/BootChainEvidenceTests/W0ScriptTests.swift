import Foundation
import Testing

/// Behavioral tests of the bootless signed-W0 checker that compile nothing.
@Suite struct W0ScriptTests {
  private let packageRoot = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()
    .deletingLastPathComponent()
    .deletingLastPathComponent()

  private func write(_ text: String, executable: Bool = false, at url: URL) throws {
    try FileManager.default.createDirectory(
      at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data(text.utf8).write(to: url)
    if executable {
      try FileManager.default.setAttributes(
        [.posixPermissions: 0o755], ofItemAtPath: url.path)
    }
  }

  private func fixture() throws -> (root: URL, harness: URL, output: URL, shared: URL) {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let harness = root.appendingPathComponent("harness")
    try FileManager.default.createDirectory(at: harness, withIntermediateDirectories: true)
    for name in ["check-w0-boundaries.sh", "toolchain.sh", "boundaries.tsv"] {
      try FileManager.default.copyItem(
        at: packageRoot.appendingPathComponent(name), to: harness.appendingPathComponent(name))
    }
    // toolchain.sh sources the compile-queue helper beside the harness's
    // parent; the fixture's queue executes the job directly because the
    // harness swift products are shell scripts, not compile jobs.
    try FileManager.default.copyItem(
      at: packageRoot.deletingLastPathComponent().appendingPathComponent("swiftq.sh"),
      to: root.appendingPathComponent("swiftq.sh"))
    let fakebin = root.appendingPathComponent("fakebin")
    let products = root.appendingPathComponent("products")
    try write(
      """
      #!/bin/bash
      shift
      exec "$@"
      """,
      executable: true, at: fakebin.appendingPathComponent("swiftq"))
    try write(
      """
      #!/bin/bash
      if [[ ${1:-} == -print-target-info ]]; then
        printf '%s\\n' '{"runtimeResourcePath":"/nonexistent/usr/lib/swift"}'
        exit 0
      fi
      exit 1
      """,
      executable: true, at: fakebin.appendingPathComponent("swiftc"))
    try write(
      """
      #!/bin/bash
      for argument in "$@"; do
        if [[ $argument == --show-bin-path ]]; then
          printf '%s\\n' '\(products.path)'
          exit 0
        fi
      done
      exit 0
      """,
      executable: true, at: fakebin.appendingPathComponent("swift"))
    try write(
      """
      #!/bin/bash
      printf '%s\\n' "$@" >"\(root.path)/evaluator-arguments"
      """,
      executable: true, at: products.appendingPathComponent("tarwin-boot-e2e"))
    try write(
      """
      #!/bin/bash
      printf '%s %s\\n' "$1" "$3" >>"$3/assemblies"
      exit 1
      """,
      executable: true, at: harness.appendingPathComponent("assemble-boot-set.sh"))
    return (root, harness, root.appendingPathComponent("output"), root.appendingPathComponent("shared-tools"))
  }

  private func run(
    _ harness: URL, output: URL, shared: URL, fakebin: URL, openssl: String
  ) throws -> (status: Int32, error: String) {
    try write(openssl, executable: true, at: fakebin.appendingPathComponent("openssl"))
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
    process.arguments = [
      "bash", harness.appendingPathComponent("check-w0-boundaries.sh").path, output.path,
    ]
    var environment = ProcessInfo.processInfo.environment
    environment["PATH"] = fakebin.path + ":" + (environment["PATH"] ?? "/usr/bin:/bin")
    environment["TARWIN_E2E_LIVE_TREE"] = "1"
    environment["TARWIN_E2E_TOOLS"] = shared.path
    environment["TARWIN_SWIFTQ"] = fakebin.appendingPathComponent("swiftq").path
    process.environment = environment
    process.standardOutput = Pipe()
    let error = Pipe()
    process.standardError = error
    try process.run()
    process.waitUntilExit()
    return (
      process.terminationStatus,
      String(decoding: error.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    )
  }

  @Test func theCheckerUsesSharedToolsAndEvaluatesEverySignedW0Boot() throws {
    let (root, harness, output, shared) = try fixture()
    defer { try? FileManager.default.removeItem(at: root) }
    let fakebin = root.appendingPathComponent("fakebin")
    let openssl = """
      #!/bin/bash
      while (($#)); do
        [[ $1 == -out ]] && { shift; printf key >"$1"; }
        shift
      done
      """
    let result = try run(harness, output: output, shared: shared, fakebin: fakebin, openssl: openssl)
    #expect(result.status == 0)
    let assemblies = try String(contentsOf: shared.appendingPathComponent("assemblies"), encoding: .utf8)
    let rows = assemblies.split(separator: "\n").map(String.init)
    #expect(rows.count == 3)
    #expect(rows.allSatisfy { $0.contains(shared.path) })
    let evaluated = try String(contentsOf: root.appendingPathComponent("evaluator-arguments"), encoding: .utf8)
    #expect(evaluated.contains("w0-check"))
    #expect(evaluated.contains("--report\n" + output.appendingPathComponent("w0-validation.tsv").path + "\n"))
    #expect(evaluated.contains("aarch64:signed-w0:unbuildable"))
    #expect(evaluated.contains("x64:signed-w0:unbuildable"))
    #expect(evaluated.contains("rv64:signed-w0:unbuildable"))
  }

  @Test func aHostWithoutMLDSAProducesNoArtifactVerdict() throws {
    let (root, harness, output, shared) = try fixture()
    defer { try? FileManager.default.removeItem(at: root) }
    let result = try run(
      harness, output: output, shared: shared, fakebin: root.appendingPathComponent("fakebin"),
      openssl: "#!/bin/bash\nexit 1\n")
    #expect(result.status == 2)
    #expect(result.error.contains("ML-DSA-65"))
    #expect(!FileManager.default.fileExists(atPath: shared.appendingPathComponent("assemblies").path))
  }
}
