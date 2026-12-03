import Foundation
import ProbeAnalysis
import TarwinProbe
import Testing

@testable import ProbeFrontend

// The modules in `Fixtures` are what `swiftc` prints for the sources beside
// them, with the arguments `probeCompilerArguments` gives. These tests run
// that compiler when the machine has one with the embedded standard library,
// so the front end is also checked against whatever the installed toolchain
// prints today. Setting TARWIN_PROBE_FIXTURES=write rewrites the fixtures.

private func compiler() -> String? {
  guard let path = ProcessInfo.processInfo.environment["PATH"] else { return nil }
  for folder in path.split(separator: ":") {
    let candidate = "\(folder)/swiftc"
    if FileManager.default.isExecutableFile(atPath: candidate) { return candidate }
  }
  return nil
}

private func packageFolder(filePath: String = #filePath) -> URL {
  URL(fileURLWithPath: filePath).deletingLastPathComponent().deletingLastPathComponent()
    .deletingLastPathComponent()
}

/// The compiler's output for a fixture source, nil when this machine cannot
/// compile probes for the architecture.
private func compile(
  _ source: String, _ architecture: ProbeArchitecture, _ output: ProbeCompilerOutput
) -> [UInt8]? {
  guard let swiftc = compiler() else { return nil }
  let package = packageFolder()
  let fixtures = package.appendingPathComponent("tests/ProbeFrontendTests/Fixtures")
  let destination = FileManager.default.temporaryDirectory
    .appendingPathComponent("tarwin-probe-\(UUID().uuidString)")
  defer { try? FileManager.default.removeItem(at: destination) }
  let process = Process()
  process.executableURL = URL(fileURLWithPath: swiftc)
  process.arguments = probeCompilerArguments(
    architecture: architecture, output: output,
    kit: package.appendingPathComponent("kit/ProbeKit.swift").path,
    source: fixtures.appendingPathComponent(source).path, to: destination.path)
  process.standardOutput = FileHandle.nullDevice
  process.standardError = FileHandle.nullDevice
  guard (try? process.run()) != nil else { return nil }
  process.waitUntilExit()
  guard process.terminationStatus == 0, let data = try? Data(contentsOf: destination)
  else { return nil }
  return Array(data)
}

private let fixtureBuilds: [(String, ProbeArchitecture, String)] = [
  ("counter.swift", .aarch64, "counter.aarch64.ll"), ("counter.swift", .x64, "counter.x64.ll"),
  ("counter.swift", .rv64, "counter.rv64.ll"), ("filter.swift", .aarch64, "filter.aarch64.ll"),
  ("filter.swift", .x64, "filter.x64.ll"), ("unbounded.swift", .aarch64, "unbounded.aarch64.ll"),
  ("rawpointer.swift", .aarch64, "rawpointer.aarch64.ll"),
  ("beyond.swift", .aarch64, "beyond.aarch64.ll"),
  ("recursion.swift", .aarch64, "recursion.aarch64.ll"), ("wild.swift", .aarch64, "wild.aarch64.ll"),
]

private func outcome(_ verification: ProbeVerification) -> String {
  switch verification {
  case .verified: return "verified"
  case .refused(let findings):
    var reasons: [String] = []
    for finding in findings where !reasons.contains("\(finding.refusal)") {
      reasons.append("\(finding.refusal)")
    }
    return "refused \(reasons.sorted())"
  case .rejected(let failure): return "rejected \(failure)"
  case .unreadable(let error): return "unreadable \(error)"
  }
}

@Test func theInstalledCompilersOutputIsJudgedLikeTheFixtures() {
  let write = ProcessInfo.processInfo.environment["TARWIN_PROBE_FIXTURES"] == "write"
  for (source, architecture, name) in fixtureBuilds where write || architecture == .aarch64 {
    guard let live = compile(source, architecture, .module) else { continue }
    if write {
      let file = packageFolder().appendingPathComponent("tests/ProbeFrontendTests/Fixtures")
        .appendingPathComponent(name)
      try? Data(live).write(to: file)
      continue
    }
    let hook: ProbeHook = source == "filter.swift" ? .packet : .tracepoint
    let fresh = verifyProbeModule(live, hook: hook, maps: fixtureMaps, architecture: architecture)
    let kept = verifyProbeModule(
      fixture(name), hook: hook, maps: fixtureMaps, architecture: architecture)
    #expect(outcome(fresh) == outcome(kept), "\(name)")
  }
}

/// Instructions the back end emitted between a symbol's label and the end
/// of its function.
private func instructions(of symbol: String, in assembly: [UInt8]) -> Int? {
  var count: Int?
  for line in String(decoding: assembly, as: UTF8.self).split(separator: "\n") {
    let text = line.drop { $0 == " " || $0 == "\t" }
    if count == nil {
      if text.hasPrefix("\(symbol):") { count = 0 }
      continue
    }
    if text.hasPrefix(".cfi_endproc") || text.hasPrefix(".size") { break }
    if text.isEmpty || text.hasPrefix(".") || text.hasPrefix("//") || text.hasPrefix("#")
      || text.hasSuffix(":")
    {
      continue
    }
    count = (count ?? 0) + 1
  }
  return count
}

/// The verified bound has to cover what the back end really emits. A filter
/// without loops or calls into the module is the sharpest case: every emitted
/// instruction of the entry can run at most once, so the bound must be at
/// least their number on each architecture.
@Test func theBoundCoversTheInstructionsTheBackEndEmits() {
  for architecture in [ProbeArchitecture.aarch64, .x64, .rv64] {
    guard let module = compile("filter.swift", architecture, .module),
      let assembly = compile("filter.swift", architecture, .assembly),
      let emitted = instructions(of: probeEntrySymbol, in: assembly)
    else { continue }
    guard let bound = cost(verifyProbeModule(module, hook: .packet, architecture: architecture))
    else {
      Issue.record("the live filter did not verify for \(architecture)")
      continue
    }
    #expect(emitted > 0)
    #expect(bound >= UInt64(emitted), "\(architecture): \(emitted) emitted, bound \(bound)")
  }
}
