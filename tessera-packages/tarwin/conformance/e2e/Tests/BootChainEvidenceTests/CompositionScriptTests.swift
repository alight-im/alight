import Foundation
import Testing

/// Behavioral tests of the bootless composition checker that compile nothing.
@Suite struct CompositionScriptTests {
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

  /// The checker composes into the matrix's shared tool directory and passes
  /// every direct-kernel outcome to the evaluator. Fixture tools make the run
  /// finish without a compiler, a kernel composition or QEMU.
  @Test func theCheckerUsesTheSharedToolCacheAndEvaluatesEveryDirectBoot() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let harness = root.appendingPathComponent("harness")
    try FileManager.default.createDirectory(at: harness, withIntermediateDirectories: true)
    for name in ["check-composition-boundaries.sh", "toolchain.sh", "boundaries.tsv"] {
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
      printf '%s %s %s\\n' "$1" "$2" "${4:-base}" >>"$3/compositions"
      echo kernel-unbuildable
      """,
      executable: true, at: harness.appendingPathComponent("compose-kernel.sh"))

    let output = root.appendingPathComponent("output")
    let shared = root.appendingPathComponent("shared-tools")
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
    process.arguments = [
      "bash", harness.appendingPathComponent("check-composition-boundaries.sh").path,
      output.path, "aarch64",
    ]
    var environment = ProcessInfo.processInfo.environment
    environment["PATH"] = fakebin.path + ":" + (environment["PATH"] ?? "/usr/bin:/bin")
    environment["TARWIN_E2E_LIVE_TREE"] = "1"
    environment["TARWIN_E2E_TOOLS"] = shared.path
    environment["TARWIN_SWIFTQ"] = fakebin.appendingPathComponent("swiftq").path
    process.environment = environment
    process.standardOutput = Pipe()
    process.standardError = Pipe()
    try process.run()
    process.waitUntilExit()

    #expect(process.terminationStatus == 0)
    #expect(FileManager.default.fileExists(atPath: shared.appendingPathComponent("kernel").path))
    let compositions = try String(
      contentsOf: shared.appendingPathComponent("compositions"), encoding: .utf8)
    let rows = compositions.split(separator: "\n").map(String.init)
    #expect(rows.count == 7)
    #expect(rows.allSatisfy { $0.contains(shared.appendingPathComponent("kernel").path) })
    let evaluated = try String(contentsOf: root.appendingPathComponent("evaluator-arguments"), encoding: .utf8)
    #expect(evaluated.contains("composition-check"))
    #expect(evaluated.contains("--report\n" + output.appendingPathComponent("composition-validation.tsv").path + "\n"))
    #expect(evaluated.contains("aarch64:staged-kernel:kernel-unbuildable"))
    #expect(evaluated.contains("aarch64:shootdown-probe:kernel-unbuildable"))
    #expect(evaluated.contains("aarch64:lockup-probe:kernel-unbuildable"))
  }
}
