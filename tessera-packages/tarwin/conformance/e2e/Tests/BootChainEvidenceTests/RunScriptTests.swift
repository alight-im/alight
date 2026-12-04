import Foundation
import Testing

/// Behavioral tests of `run.sh` that do not start a machine.
@Suite struct RunScriptTests {
  private let packageRoot = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()
    .deletingLastPathComponent()
    .deletingLastPathComponent()

  private func executable(_ text: String, at url: URL) throws {
    try FileManager.default.createDirectory(
      at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data(text.utf8).write(to: url)
    try FileManager.default.setAttributes(
      [.posixPermissions: 0o755], ofItemAtPath: url.path)
  }

  /// A work directory named in the environment is created before the run's
  /// first capture is written into it. The fake Swift tools stop the run at
  /// that first build, so no firmware, QEMU machine or kernel build is needed.
  @Test func aNamedWorkDirectoryIsCreatedBeforeTheRunWritesIt() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let fakebin = root.appendingPathComponent("bin")
    try executable(
      """
      #!/bin/bash
      if [[ ${1:-} == -print-target-info ]]; then
        printf '%s\n' '{"runtimeResourcePath":"/nonexistent/usr/lib/swift"}'
        exit 0
      fi
      exit 1
      """,
      at: fakebin.appendingPathComponent("swiftc"))
    try executable("#!/bin/bash\nexit 1\n", at: fakebin.appendingPathComponent("swift"))

    let work = root.appendingPathComponent("work")
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
    process.arguments = [
      "bash", packageRoot.appendingPathComponent("run.sh").path,
      "--keep", "--only=staged-kernel", "aarch64",
    ]
    var environment = ProcessInfo.processInfo.environment
    environment["PATH"] = fakebin.path + ":" + (environment["PATH"] ?? "/usr/bin:/bin")
    environment["TARWIN_E2E_LIVE_TREE"] = "1"
    environment["TARWIN_E2E_WORK"] = work.path
    environment["TARWIN_E2E_TOOLS"] = root.appendingPathComponent("tools").path
    process.environment = environment
    process.standardOutput = Pipe()
    process.standardError = Pipe()
    try process.run()
    process.waitUntilExit()

    #expect(process.terminationStatus != 0)
    #expect(FileManager.default.fileExists(atPath: work.appendingPathComponent("host-build.log").path))
  }
}
