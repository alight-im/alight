import Foundation
import ProbeBuild
import TarwinProbe
import Testing

private func handoffPackageFolder(filePath: String = #filePath) -> URL {
  URL(fileURLWithPath: filePath).deletingLastPathComponent().deletingLastPathComponent()
    .deletingLastPathComponent()
}

private func handoffExecutableOnPath(_ name: String) -> String? {
  guard let path = ProcessInfo.processInfo.environment["PATH"] else { return nil }
  for folder in path.split(separator: ":") {
    let candidate = "\(folder)/\(name)"
    if FileManager.default.isExecutableFile(atPath: candidate) { return candidate }
  }
  return nil
}

private func shellQuoted(_ value: String) -> String {
  "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
}

private func writeExecutable(_ bytes: String, to url: URL) throws {
  try Data(bytes.utf8).write(to: url)
  try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
}

/// The build operation's evidence chain is a composition property, not only
/// a property of clang: the frontend must run once and the backend must be
/// invoked on exactly the IR byte string that verification accepted. Use
/// executable test doubles at both process boundaries. The Swift double emits
/// the checked-in verified x64 module and counts invocations; the clang double
/// byte-compares its `-c` input with that same module before delegating to the
/// real backend. If the service recompiles source, rewrites the module or
/// supplies another file, either the count or the byte comparison fails even
/// though every individual compiler remains capable.
@Test func buildHandsTheVerifiedModuleExactlyOnceToTheBackend() throws {
  guard let clang = handoffExecutableOnPath("clang") else { return }
  let package = handoffPackageFolder()
  let root = FileManager.default.temporaryDirectory
    .appendingPathComponent("probe-exact-handoff-\(UUID().uuidString)")
  try FileManager.default.createDirectory(
    at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
  defer { try? FileManager.default.removeItem(at: root) }

  let fixture = package.appendingPathComponent(
    "tests/ProbeFrontendTests/Fixtures/filter.x64.ll")
  let original = try String(contentsOf: fixture, encoding: .utf8)
  let module = root.appendingPathComponent("verified-input.ll")
  try Data(original.utf8).write(to: module)

  let swiftCount = root.appendingPathComponent("swift-count")
  let clangCount = root.appendingPathComponent("clang-count")
  let backendInputExact = root.appendingPathComponent("backend-input-exact")
  let fakeSwift = root.appendingPathComponent("swiftc-double")
  let fakeClang = root.appendingPathComponent("clang-double")

  // These are generated executable test doubles in private temporary storage,
  // not repository build scripts. They use only paths discovered in this test
  // process and preserve every production argument when delegating to clang.
  try writeExecutable(
    """
    #!/bin/sh
    output=
    previous=
    for argument in "$@"; do
      if [ "$previous" = "-o" ]; then output=$argument; fi
      previous=$argument
    done
    echo swift >> \(shellQuoted(swiftCount.path))
    cp \(shellQuoted(module.path)) "$output"
    """,
    to: fakeSwift)
  try writeExecutable(
    """
    #!/bin/sh
    module=
    previous=
    for argument in "$@"; do
      if [ "$previous" = "-c" ]; then module=$argument; fi
      previous=$argument
    done
    echo clang >> \(shellQuoted(clangCount.path))
    cmp -s "$module" \(shellQuoted(module.path)) || exit 42
    \(shellQuoted(clang)) "$@"
    status=$?
    if [ "$status" -eq 0 ]; then echo exact >> \(shellQuoted(backendInputExact.path)); fi
    exit "$status"
    """,
    to: fakeClang)

  let result = buildProbe(
    source: package.appendingPathComponent(
      "tests/ProbeFrontendTests/Fixtures/filter.swift").path,
    kit: package.appendingPathComponent("kit/ProbeKit.swift").path,
    architecture: .x64, hook: .packet, maps: [],
    swiftc: fakeSwift.path, backend: fakeClang.path)

  guard case .success(let built) = result else {
    Issue.record("the exact handoff doubles did not produce a linked probe: \(result)")
    return
  }
  #expect(!built.text.isEmpty)
  let swiftInvocations = try String(contentsOf: swiftCount, encoding: .utf8)
    .split(separator: "\n").count
  let clangInvocations = try String(contentsOf: clangCount, encoding: .utf8)
    .split(separator: "\n").count
  #expect(swiftInvocations == 1)
  #expect(clangInvocations == 1)
  #expect(FileManager.default.fileExists(atPath: backendInputExact.path))
}
