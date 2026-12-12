import Foundation
import Testing

@testable import Acceptance
@testable import HostSuites

private func tarwinRoot() -> URL {
  URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()  // HostSuitesTests
    .deletingLastPathComponent()  // tests
    .deletingLastPathComponent()  // conformance
    .deletingLastPathComponent()  // tarwin
}

private func hostedKernelPopulationKeys(_ script: String) -> [String]? {
  guard let open = script.range(of: "hosted_kernel_cases='") else { return nil }
  let rest = script[open.upperBound...]
  guard let close = rest.firstIndex(of: "'") else { return nil }
  return rest[..<close].split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
}

private func hostWiringProjection(_ id: String, root: URL) -> [String] {
  guard let entry = hostSuiteEntry(id: id) else { return [id, "missing"] }
  let kind: String
  switch entry.execution {
  case .swiftTest: kind = "swift-test"
  case .script: kind = "script"
  }
  let package = root.appendingPathComponent(entry.packagePath).standardizedFileURL
  let artifact: String
  switch entry.execution {
  case .swiftTest:
    artifact = package.appendingPathComponent("Package.swift").path
  case .script(let path):
    artifact = root.appendingPathComponent(path).path
  }
  let missing = kind == "script" ? "missing-script" : "missing-package"
  return [
    id, kind, entry.suite, entry.packagePath, entry.filter,
    entry.relatedCases.joined(separator: ","), entry.additionalSuites.joined(separator: ","),
    entry.requirements.map(\.rawValue).joined(separator: ","),
    hostExactCaseFileExists(atPath: artifact) ? "present" : missing,
  ]
}

@Test func registryNamesAreUniqueAndUseKnownSuites() {
  let ids = hostSuiteEntries.map(\.id)
  #expect(Set(ids).count == ids.count)
  #expect(hostSuiteDuplicateEntryIDs(hostSuiteEntries).isEmpty)
  let executions = hostSuiteEntries.map { entry in
    switch entry.execution {
    case .swiftTest(let packagePath, let filter): return "swift-test:\(packagePath):\(filter)"
    case .script(let path): return "script:\(path)"
    }
  }
  #expect(Set(executions).count == executions.count)
  #expect(Set(hostSuiteNames).count == hostSuiteNames.count)
  for entry in hostSuiteEntries {
    #expect(hostSuiteNames.contains(entry.suite))
    for suite in entry.additionalSuites { #expect(hostSuiteNames.contains(suite)) }
    #expect(!entry.packagePath.isEmpty)
    #expect(!entry.filter.isEmpty)
    if entry.suite == "harness" {
      // Harness self-validation is not evidence for any acceptance case;
      // inventing traceability here would misrepresent what passed.
      #expect(entry.relatedCases.isEmpty, Comment(rawValue: entry.id))
    } else {
      #expect(!entry.relatedCases.isEmpty, Comment(rawValue: entry.id))
    }
    #expect(Set(entry.relatedCases).count == entry.relatedCases.count)
  }
  for suite in hostSuiteNames {
    #expect(!hostSuiteEntries(suite: suite).isEmpty)
  }
}

@Test func registryTracesOnlyToCataloguedAcceptanceCases() {
  var catalog = Set(cases())
  for arch in ["aarch64", "x64", "rv64"] {
    catalog.formUnion(platformCases(arch, backend: nil))
  }
  catalog.formUnion(nativeStorageCases(nil))
  catalog.formUnion(["hv.nested", "hv.reject-nested", "hv.confidential-attestation", "hv.reject-confidential"])
  for entry in hostSuiteEntries {
    for key in entry.relatedCases {
      #expect(catalog.contains(key), Comment(rawValue: "\(entry.id): \(key)"))
    }
  }
}

@Test func registryPackageAndTargetWiringExists() throws {
  let root = tarwinRoot()
  for entry in hostSuiteEntries {
    switch entry.execution {
    case .swiftTest(let packagePath, let filter):
      let package = root.appendingPathComponent(packagePath)
      let manifest = package.appendingPathComponent("Package.swift")
      #expect(hostExactCaseFileExists(atPath: manifest.path), Comment(rawValue: entry.id))
      let text = try String(contentsOf: manifest, encoding: .utf8)
      let pattern = "\\.testTarget\\s*\\(\\s*name:\\s*\"" + NSRegularExpression.escapedPattern(for: filter) + "\""
      let expression = try NSRegularExpression(pattern: pattern)
      let range = NSRange(text.startIndex..<text.endIndex, in: text)
      #expect(
        expression.firstMatch(in: text, range: range) != nil,
        Comment(rawValue: "\(entry.id): \(filter)"))
    case .script(let path):
      let script = root.appendingPathComponent(path)
      #expect(hostExactCaseFileExists(atPath: script.path), Comment(rawValue: entry.id))
      let text = try String(contentsOf: script, encoding: .utf8)
      if path.hasPrefix("conformance/") {
        // The harness's own scripts are POSIX shell or, where the artifact
        // matrix needs arrays, bash. The runner invokes every script through
        // nice; compile work inside them is submitted to the machine-wide queue.
        #expect(
          text.hasPrefix("#!/bin/sh\n") || text.hasPrefix("#!/bin/bash\n"),
          Comment(rawValue: entry.id))
      } else {
        // A package's probe names its shell; the runner lowers its priority.
        #expect(text.hasPrefix("#!"), Comment(rawValue: entry.id))
      }
    }
  }
}

@Test func qemuIntegrationScriptsAreRegisteredAsScriptsNotSwiftFilters() throws {
  let scripts = hostSuiteEntries.filter {
    if case .script(let path) = $0.execution { return path.hasPrefix("conformance/") }
    return false
  }
  #expect(Set(scripts.map(\.id)) == [
    "platform.embedded-compile", "platform.entry-assembly", "integration.qemu-stage-two", "integration.qemu-storage",
    "integration.qemu-metal-guest", "integration.qemu-limits-guest", "integration.qemu-power-guest",
    "integration.qemu-objects-ipc-guest", "integration.qemu-scheduling-guest",
    "integration.qemu-preemption-guest",
    "integration.qemu-allocator-guest", "integration.qemu-memory-guest",
    "integration.qemu-gpu-guest",
    "integration.qemu-probes-guest", "integration.qemu-loader-guest",
    "integration.qemu-security-guest", "integration.qemu-trace-guest",
    "integration.qemu-devices-guest", "integration.qemu-device-restart-guest",
    "integration.qemu-device-hotplug-guest", "integration.qemu-storage-suite-guest",
    "integration.qemu-dump-guest", "integration.qemu-stop-guest",
    "integration.qemu-boot-guest", "integration.qemu-syscalls-guest",
    "integration.qemu-network-guest", "integration.metal-hosted",
    "integration.hosted-io-preflight", "integration.hosted-kernel-conformance",
    "integration.hosted-kernel-extended-conformance",
    "platform.composition-boundaries", "boot.w0-boundaries",
    "boot.section6-chain", "boot.section6-scenarios", "boot.section6-probes",
    "harness.compile-queue",
  ])
  #expect(scripts.contains { $0.id == "platform.embedded-compile" && $0.suite == "platform" && $0.requirements.isEmpty })
  #expect(scripts.contains { $0.id == "platform.entry-assembly" && $0.suite == "platform" && $0.requirements.isEmpty })
  // Guest-boot integration scripts require QEMU; the compile gates and the
  // hosted Metal check run on the host itself instead.
  for entry in scripts where entry.id.hasPrefix("integration.qemu") {
    #expect(entry.requirements.contains(.qemu), Comment(rawValue: entry.id))
  }
  for entry in scripts {
    #expect(entry.filter.hasSuffix(".sh"), Comment(rawValue: entry.id))
    #expect(entry.packagePath.hasPrefix("conformance"), Comment(rawValue: entry.id))
  }
  #expect(scripts.contains { $0.suite == "hypervisor" })
  #expect(scripts.contains { $0.suite == "storage" })
  #expect(scripts.contains { $0.suite == "gpu" && $0.requirements.contains(.metal) })
  let hostedIO = try #require(scripts.first { $0.id == "integration.hosted-io-preflight" })
  #expect(hostedIO.requirements == [.apple])
  #expect(!hostedIO.requirements.contains(.qemu))
}

@Test func hostedKernelConformancePublishesFreshMachineEvidence() throws {
  let entry = try #require(hostSuiteEntry(id: "integration.hosted-kernel-conformance"))
  guard case .script(let path) = entry.execution else {
    Issue.record("hosted kernel conformance is not registered as a script")
    return
  }
  #expect(path == "conformance/check-hosted-kernel-conformance.sh")
  #expect(entry.suite == "system-calls")
  #expect(entry.requirements == [.apple])
  #expect(entry.takesWorkDirectory)
  let captures = [
    "objects.handle-lifetime", "objects.types-rights-signals",
    "ipc.ring", "ipc.channel", "ipc.port", "ipc.call", "ipc.cancel", "ipc.peer-death",
    "hosted.syscall.dispatch-origin-arguments", "hosted.syscall.user-copy-fault-isolation",
    "sched.precedence-starvation", "sched.fairness", "sched.inheritance-donation",
    "sched.work-interval", "sched.heterogeneous-placement", "sched.kernel-floating-point",
    "sched.lazy-extended-vector", "sched.preemption-critical-section", "sched.deadline-admission-budget",
    "time.clock-page", "time.timer-deadlines",
    "memory.cow", "memory.file", "memory.compression-swap", "memory.purge-jetsam",
    "memory.large-pages", "memory.tags", "memory.sva",
    "allocator.type-isolation", "allocator.zero-tag-quarantine", "allocator.failure",
    "loader.relocations", "loader.image-integrity", "loader.page-integrity",
    "loader.expiry-revocation", "loader.train-target", "loader.trust-state",
    "security.control-flow", "security.shadow-stack", "security.return-control-flow",
    "security.indirect-control-flow", "security.code-pointer-integrity", "security.speculation-cpu-model",
    "security.capability-only", "security.measured-firmware", "security.cpu-admission",
    "security.user-memory", "security.gated-writer", "security.key-isolation",
    "security.attestation-challenge",
    "boot.ab-fallback", "boot.rollback", "boot.recovery", "boot.soft-reboot", "boot.live-update",
    "limits.cpus",
  ]
  #expect(entry.workEvidenceFiles.count == captures.count + 1)
  #expect(entry.workEvidenceFiles.contains("evidence/hosted-conformance.tsv"))
  for key in captures {
    #expect(entry.workEvidenceFiles.contains("evidence/\(key).log"), Comment(rawValue: key))
  }
  // The supplemental hosted syscall keys are intentionally not acceptance
  // traceability. The index must still trace the catalogued behavior the
  // gate exercises.
  for key in captures where !key.hasPrefix("hosted.") {
    #expect(entry.relatedCases.contains(key), Comment(rawValue: key))
  }
  for suite in ["objects-ipc", "scheduling", "memory", "allocator", "loader-signing", "security", "boot-update", "limits"] {
    #expect(entry.additionalSuites.contains(suite), Comment(rawValue: suite))
  }

  let script = try String(
    contentsOf: tarwinRoot().appendingPathComponent(path), encoding: .utf8)
  let common = try String(
    contentsOf: tarwinRoot().appendingPathComponent("conformance/hosted-kernel-conformance-common.sh"),
    encoding: .utf8)
  for key in captures {
    #expect(script.contains(key), Comment(rawValue: key))
  }
  let population = try #require(hostedKernelPopulationKeys(script))
  #expect(population == captures)
  #expect(script.contains("hosted-kernel-conformance-common.sh"))
  #expect(common.contains("--output \"$evidence\""))
  #expect(common.contains("tarwin-hosted-conformance"))
  #expect(common.contains("tarwin-hosted-case"))
}

@Test func hostedKernelExtendedConformancePublishesFreshMachineEvidence() throws {
  let entry = try #require(hostSuiteEntry(id: "integration.hosted-kernel-extended-conformance"))
  guard case .script(let path) = entry.execution else {
    Issue.record("extended hosted kernel conformance is not registered as a script")
    return
  }
  #expect(path == "conformance/check-hosted-kernel-extended-conformance.sh")
  #expect(entry.suite == "system-calls")
  #expect(entry.requirements == [.apple])
  #expect(entry.takesWorkDirectory)
  let captures = [
    "power.10000-cycles", "power.connected-standby", "power.wake", "power.thermal",
    "device.dma-isolation", "device.interrupts", "device.restart-under-load", "device.hotplug-removal",
    "probes.verifier-positive", "probes.verifier-negative", "probes.hooks",
    "limits.physical-memory", "limits.numa-nodes", "limits.processes", "limits.threads-default", "limits.threads-policy",
    "limits.handles-default", "limits.handles-policy", "limits.channel-bytes", "limits.channel-handles",
    "limits.queue-default", "limits.queue-option", "limits.port-packets",
    "limits.ring-range-and-power-of-two", "limits.mappings", "limits.memory-object-bytes",
    "limits.timers", "limits.virtual-machines", "limits.vcpus", "limits.probe-instructions",
    "limits.probe-map-entries",
    "trace.log-filter-ring", "trace.per-cpu-events", "trace.user-ring", "trace.monotonic",
    "trace.counters-ownership", "trace.counter-callchains", "trace.panic-warm-reset",
  ]
  #expect(entry.workEvidenceFiles.count == captures.count + 1)
  #expect(entry.workEvidenceFiles.contains("evidence/hosted-conformance.tsv"))
  for key in captures {
    #expect(entry.workEvidenceFiles.contains("evidence/\(key).log"), Comment(rawValue: key))
    #expect(entry.relatedCases.contains(key), Comment(rawValue: key))
  }
  for suite in ["devices", "power", "probes", "limits"] {
    #expect(entry.additionalSuites.contains(suite), Comment(rawValue: suite))
  }
  let core = try #require(hostSuiteEntry(id: "integration.hosted-kernel-conformance"))
  #expect(Set(entry.relatedCases).isDisjoint(with: Set(core.relatedCases)))

  let script = try String(
    contentsOf: tarwinRoot().appendingPathComponent(path), encoding: .utf8)
  let common = try String(
    contentsOf: tarwinRoot().appendingPathComponent("conformance/hosted-kernel-conformance-common.sh"),
    encoding: .utf8)
  for key in captures {
    #expect(script.contains(key), Comment(rawValue: key))
  }
  let population = try #require(hostedKernelPopulationKeys(script))
  #expect(population == captures)
  #expect(script.contains("hosted-kernel-conformance-common.sh"))
  #expect(common.contains("--output \"$evidence\""))
  #expect(common.contains("tarwin-hosted-conformance"))
  #expect(common.contains("tarwin-hosted-case"))
}

// Every conformance-owned check script is a runner entry. The scripts are
// integration evidence for whole suites; a newly added check that is merely
// documented would otherwise never run in `--all`.
@Test func registryCoversEveryConformanceCheckScript() throws {
  let conformance = tarwinRoot().appendingPathComponent("conformance")
  guard
    let enumerator = FileManager.default.enumerator(
      at: conformance, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
  else {
    Issue.record("cannot enumerate conformance scripts")
    return
  }
  var present: Set<String> = []
  for case let script as URL in enumerator where script.lastPathComponent.hasPrefix("check-")
    && script.pathExtension == "sh"
  {
    present.insert(script.lastPathComponent)
  }
  let wired = Set(
    hostSuiteEntries.compactMap { entry -> String? in
      guard case .script(let path) = entry.execution, path.hasPrefix("conformance/")
      else { return nil }
      return URL(fileURLWithPath: path).lastPathComponent
    })
  #expect(!present.isEmpty)
  #expect(present.isSubset(of: wired), Comment(rawValue: present.subtracting(wired).sorted().joined(separator: ",")))
}

// Package probe scripts are evidence only when the registry can select them.
// `StageTwoHarness/run.sh` is the one deliberate exception: its first argument
// is an architecture/profile selector for the wrapper probes, not a work
// directory, so registering it directly would run the harness incorrectly.
// Classifying that helper here keeps every future probe script wired by default.
@Test func registryCoversEveryPackageProbeRunScriptOrClassifiesItAsHarness() throws {
  let root = tarwinRoot()
  let wired = Set(
    hostSuiteEntries.compactMap { entry -> String? in
      guard case .script(let path) = entry.execution else { return nil }
      return path.lowercased()
    })
  let harnessOnly: Set<String> = ["tarwin-hv/tests/stagetwoharness/run.sh"]
  guard
    let enumerator = FileManager.default.enumerator(
      at: root, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
  else {
    Issue.record("cannot enumerate tarwin probe scripts")
    return
  }
  var missing: [String] = []
  for case let script as URL in enumerator where script.lastPathComponent == "run.sh" {
    let relative = script.path.replacingOccurrences(of: root.path + "/", with: "")
    let components = relative.split(separator: "/")
    guard components.dropLast().contains(where: { $0.lowercased() == "tests" }) else { continue }
    let key = relative.lowercased()
    if !wired.contains(key) && !harnessOnly.contains(key) { missing.append(relative) }
  }
  #expect(missing.isEmpty, Comment(rawValue: missing.sorted().joined(separator: ",")))
}

// Every malformed-input fuzz target is conformance evidence only when the
// registry can select it: the runner executes SwiftPM test targets, so a
// target added to the fuzz package without a registry entry would build and
// even pass in a filtered run yet never execute in `--all`. The wiring is
// exact in both directions — each test target directory of the package names
// exactly one entry filter and each fuzz-package entry names a target that
// exists — so a renamed, dropped or merely documented target is corrupt
// wiring rather than silent loss.
@Test func registryCoversExactlyTheFuzzPackageTestTargets() throws {
  let fuzzTests = tarwinRoot().appendingPathComponent("conformance/fuzz/tests")
  guard
    let contents = try? FileManager.default.contentsOfDirectory(
      at: fuzzTests, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])
  else {
    Issue.record("cannot enumerate fuzz test targets")
    return
  }
  var present: Set<String> = []
  for directory in contents {
    let values = try? directory.resourceValues(forKeys: [.isDirectoryKey])
    guard values?.isDirectory == true else { continue }
    present.insert(directory.lastPathComponent)
  }
  let wired = Set(
    hostSuiteEntries.compactMap { entry -> String? in
      guard case .swiftTest(let packagePath, let filter) = entry.execution,
        packagePath == "conformance/fuzz"
      else { return nil }
      return filter
    })
  #expect(!present.isEmpty)
  #expect(!wired.isEmpty)
  #expect(
    present == wired,
    Comment(rawValue:
      "unwired: \(present.subtracting(wired).sorted().joined(separator: ","));"
        + " foreign: \(wired.subtracting(present).sorted().joined(separator: ","))"))
}

// Host-capability requirements are part of every script's contract: without
// them a missing debugger or timeout utility is misreported as a kernel
// failure instead of missing harness evidence.
@Test func scriptToolRequirementsFollowTheToolsEachScriptInvokes() throws {
  let root = tarwinRoot()
  for entry in hostSuiteEntries {
    guard case .script(let path) = entry.execution else { continue }
    let text = try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
    let invokesLLDB = text.contains("TARWIN_LLDB") || text.contains("lldb")
    let invokesTimeout = text.split(separator: "\n").contains { line in
      !line.hasPrefix("#")
        && (line.contains("run-plan.sh") || line.hasPrefix("timeout ") || line.contains(" timeout "))
    }
    // QEMU is also composed indirectly by the conformance integration
    // wrappers, so only a direct emulator invocation proves the requirement
    // from this one script; absence here never proves the converse.
    let directlyInvokesQEMU = text.split(separator: "\n").contains { line in
      !line.hasPrefix("#") && line.contains("qemu-system-")
    }
    #expect(invokesLLDB == entry.requirements.contains(.lldb), Comment(rawValue: entry.id))
    #expect(invokesTimeout == entry.requirements.contains(.timeout), Comment(rawValue: entry.id))
    if directlyInvokesQEMU { #expect(entry.requirements.contains(.qemu), Comment(rawValue: entry.id)) }
  }
}

// The freestanding stage-two diagnostics compile their guest before booting
// it. Every wrapper that invokes one submits the whole diagnostic as one
// machine-wide queue job; otherwise a conformance entry bypasses the shared
// build host's compile limit merely because the compiler invocation happens
// inside a child script rather than in SwiftPM.
@Test func stageTwoHarnessGuestDiagnosticsAreQueued() throws {
  let root = tarwinRoot()
  var checked: Set<String> = []
  for entry in hostSuiteEntries {
    guard case .script(let path) = entry.execution, path.hasPrefix("conformance/")
    else { continue }
    let text = try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
    guard text.contains("StageTwoHarness") else { continue }
    checked.insert(entry.id)
    #expect(text.contains("swiftq.sh"), Comment(rawValue: entry.id))
    for line in text.components(separatedBy: "\n") {
      let trimmed = line.trimmingCharacters(in: .whitespaces)
      guard !trimmed.hasPrefix("#"),
        trimmed.contains("StageTwoHarness/run.sh") || trimmed.contains("sh \"$runner\"")
      else { continue }
      #expect(trimmed.contains("tarwin_conformance_swiftq"), Comment(rawValue: entry.id + ": " + trimmed))
    }
  }
  #expect(checked.isSuperset(of: [
    "integration.qemu-stage-two", "integration.qemu-storage", "integration.qemu-metal-guest",
  ]))
}

// The end-to-end boot scripts compile Embedded Swift through foreign harness
// scripts — the tarboot SoC and UEFI chains, the kernel composition, the
// stage0 kernel object and the architecture probes — whose compiler is the
// real toolchain binary rather than the queue-routing shim, because the
// freestanding cross-compile must be the exact swift.org toolchain. Every
// invocation of one is submitted as one machine-wide queue job through
// runharness or tarwin_conformance_swiftq; otherwise a boot validator
// bypasses the shared build host's compile limit merely because the compiler
// invocation happens inside a child script rather than in SwiftPM.
@Test func endToEndCompileBearingHarnessInvocationsAreQueued() throws {
  let root = tarwinRoot()
  let e2e = root.appendingPathComponent("conformance/e2e")
  let scripts = try FileManager.default.contentsOfDirectory(atPath: e2e.path)
    .filter { $0.hasSuffix(".sh") }
  var checked = 0
  for name in scripts {
    let text = try String(contentsOf: e2e.appendingPathComponent(name), encoding: .utf8)
    let lines = text.components(separatedBy: "\n")
    var continuation: Set<Int> = []
    for (index, line) in lines.enumerated() {
      if continuation.contains(index) { continue }
      var invocation = line.trimmingCharacters(in: .whitespaces)
      var next = index + 1
      while invocation.hasSuffix("\\"), next < lines.count {
        continuation.insert(next)
        invocation = String(invocation.dropLast()) + " "
          + lines[next].trimmingCharacters(in: .whitespaces)
        next += 1
      }
      if invocation.hasPrefix("#") || invocation.hasPrefix("export ") || invocation.hasPrefix("local ") {
        continue
      }
      // Pure assignments and the array element carrying the compiler into an
      // invocation's environment are not invocation sites.
      let assignment = try NSRegularExpression(pattern: "^[A-Za-z_][A-Za-z_0-9]*=")
      let invocationRange = NSRange(invocation.startIndex..<invocation.endIndex, in: invocation)
      if assignment.firstMatch(in: invocation, range: invocationRange) != nil { continue }
      let compilesEmbedded = invocation.contains("\"EMBEDDED_SWIFTC=")
        || invocation.contains("EMBEDDED_SWIFTC=$swiftc ")
        || invocation.contains("SWIFTC=\"$swiftc\"")
        || invocation.contains("build-kernel.sh") || invocation.contains("kernel-object.sh")
        || invocation.contains("soc/build.sh")
      guard compilesEmbedded else { continue }
      // Only command lines are invocation sites; the array element carrying
      // the compiler into an invocation's environment is not one.
      let commandWord = try NSRegularExpression(
        pattern: "\\b(run|runharness|env|sh|bash|compile|tarwin_conformance_swiftq)\\b")
      guard commandWord.firstMatch(in: invocation, range: invocationRange) != nil else { continue }
      if invocation.contains("runharness") || invocation.contains("tarwin_conformance_swiftq")
        || invocation.hasPrefix("compile")
      {
        checked += 1
        continue
      }
      Issue.record(Comment(rawValue: "\(name): \(invocation)"))
    }
  }
  #expect(checked >= 7)
}

// A guest script's traceability must name every catalogued case in the plan
// it invokes. Otherwise a passing script can be mistaken for evidence of only
// part of what it actually ran, and the omitted case disappears from manual
// suite selection even though the harness exercises it.
@Test func qemuGuestScriptPlanKeysAreTraceable() throws {
  let root = tarwinRoot()
  let catalog = Set(cases())
  let keyExpression = try NSRegularExpression(pattern: #"\b[a-z][a-z0-9-]*(?:\.[a-z0-9-]+)+\b"#)
  for entry in hostSuiteEntries {
    guard case .script(let path) = entry.execution,
      path.hasPrefix("conformance/check-"), path.hasSuffix("-guest.sh")
    else { continue }
    let text = try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
    // Some wrappers compose a lower-level storage or Metal runner instead of
    // invoking the plan executor themselves; those runners have their own
    // entries and are checked there.
    guard text.contains("run-plan.sh") else { continue }
    let lines = text.components(separatedBy: "\n")
    var planned = Set<String>()
    for (index, line) in lines.enumerated() {
      let trimmed = line.trimmingCharacters(in: .whitespaces)
      guard !trimmed.hasPrefix("#"), line.contains("run-plan.sh") else { continue }
      var invocation = line
      var next = index + 1
      while invocation.trimmingCharacters(in: .whitespaces).hasSuffix("\\"), next < lines.count {
        invocation += " " + lines[next]
        next += 1
      }
      let range = NSRange(invocation.startIndex..<invocation.endIndex, in: invocation)
      for match in keyExpression.matches(in: invocation, range: range) {
        guard let tokenRange = Range(match.range, in: invocation) else { continue }
        let token = String(invocation[tokenRange])
        if catalog.contains(token) { planned.insert(token) }
      }
    }
    let traced = Set(entry.relatedCases)
    #expect(!planned.isEmpty, Comment(rawValue: entry.id))
    #expect(
      planned == traced,
      Comment(
        rawValue: entry.id + ": untraced "
          + planned.subtracting(traced).sorted().joined(separator: ",") + "; unrun "
          + traced.subtracting(planned).sorted().joined(separator: ",")))
  }
}

// Nothing before a guest's first test execution has observed the kernel.
// A refusal there is missing harness evidence (exit 2), never a failed kernel
// assertion (exit 1); signal traps are process control, not evidence.
@Test func guestPreflightFailuresUseTheUnavailableExitStatus() throws {
  let root = tarwinRoot()
  for entry in hostSuiteEntries {
    guard case .script(let path) = entry.execution,
      path.hasPrefix("conformance/check-"), path.hasSuffix("-guest.sh")
    else { continue }
    let text = try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
    let lines = text.components(separatedBy: "\n")
    let firstExecution = lines.firstIndex { line in
      let trimmed = line.trimmingCharacters(in: .whitespaces)
      return !trimmed.hasPrefix("#")
        && (line.contains("run-plan.sh") || line.contains("StageTwoHarness/run.sh")
          || line.contains("\"$runner\""))
    } ?? lines.count
    let exitExpression = try NSRegularExpression(pattern: #"\bexit\s+([0-9]+)\b"#)
    for line in lines[..<firstExecution] {
      let trimmed = line.trimmingCharacters(in: .whitespaces)
      if trimmed.hasPrefix("trap ") { continue }
      let range = NSRange(trimmed.startIndex..<trimmed.endIndex, in: trimmed)
      for match in exitExpression.matches(in: trimmed, range: range) {
        guard let statusRange = Range(match.range(at: 1), in: trimmed) else { continue }
        #expect(String(trimmed[statusRange]) == "2", Comment(rawValue: entry.id + ": " + trimmed))
      }
    }
  }
}

@Test func portableHostedPagerIntegrationIsNotAppleOnly() throws {
  let entry = try #require(hostSuiteEntry(id: "memory.hosted-integration"))
  #expect(!entry.requirements.contains(.apple))
}

@Test func hostedKernelSuiteRunsTheProductionKernelTarget() throws {
  let entry = try #require(hostSuiteEntry(id: "integration.tarwind-kernel"))
  #expect(
    entry.execution == .swiftTest(
      packagePath: "../tessera/build/tarwin-hosted", filter: "TarwindKernelTests"))
  #expect(entry.requirements == [.apple])
  let package = tarwinRoot().appendingPathComponent(entry.packagePath).standardizedFileURL
  #expect(hostExactCaseFileExists(atPath: package.appendingPathComponent("Package.swift").path))
  #expect(hostSuiteEntries(suite: "system-calls").contains(entry))
  for suite in entry.additionalSuites {
    #expect(hostSuiteEntries(suite: suite).contains(entry), Comment(rawValue: suite))
  }
}

@Test func nativeHostedUserModeBackendSuitesAreWired() {
  let root = tarwinRoot()
  let ids = [
    "syscall.libtessera-native-backend",
    "ipc.libtessera-port-rings",
    "syscall.libtessera-random-backend",
    "loader.libtessera-hosted-image",
  ]
  #expect(ids.map { hostWiringProjection($0, root: root) } == [
    [
      "syscall.libtessera-native-backend", "swift-test", "system-calls",
      "../libtessera/app/Backend/Tarwin", "NativeEntryTests",
      "syscall.valid-index,syscall.invalid-index,objects.types-rights-signals,objects.handle-lifetime,train.native-abi",
      "objects-ipc", "", "present",
    ],
    [
      "ipc.libtessera-port-rings", "swift-test", "objects-ipc",
      "../libtessera/app/Backend/Tarwin/ring-backend", "NativeRingTests",
      "ipc.port,ipc.ring,train.native-abi", "system-calls", "", "present",
    ],
    [
      "syscall.libtessera-random-backend", "swift-test", "system-calls",
      "../libtessera/app/Backend/Tarwin/random-backend", "NativeRandomTests",
      "syscall.valid-index,syscall.invalid-index,train.native-abi", "", "", "present",
    ],
    [
      "loader.libtessera-hosted-image", "swift-test", "loader-signing",
      "../libtessera/app/Backend/Tarwin/hosted/TarwinHostedImage", "TarwinHostedImageTests",
      "loader.image-integrity,loader.page-integrity,train.native-abi",
      "system-calls,platform", "", "present",
    ],
  ])
}

@Test func blockKernelIntegrationSuitesAreWired() {
  let root = tarwinRoot()
  let ids = ["block.kernel-ports", "block.qos-kernel"]
  #expect(ids.map { hostWiringProjection($0, root: root) } == [
    [
      "block.kernel-ports", "swift-test", "storage", "tarwin-block/kernel-ports",
      "TarwinBlockKernelTests", "ipc.port,objects.handle-lifetime,platform.completion-rings",
      "objects-ipc,platform", "", "present",
    ],
    [
      "block.qos-kernel", "swift-test", "storage", "tarwin-block/qos/kernel",
      "TarwinBlockQosKernelTests", "storage.qos", "scheduling", "", "present",
    ],
  ])
}

@Test func gpuSuiteWiringCoversEverySpecGpuCase() {
  let required: Set<String> = [
    "gpu.memory-charging", "gpu.device-local-aperture", "gpu.fences",
    "gpu.doorbell-revocation", "gpu.address-spaces", "gpu.user-mode-queues",
    "gpu.presentation-deadline", "gpu.device-interface",
  ]
  let entries = hostSuiteEntries(suite: "gpu")
  #expect(entries.contains { $0.id == "device.gpu" })
  #expect(entries.contains { $0.packagePath == "tarwin-gpu" && $0.filter == "TarwinGPUTests" })
  #expect(required.isSubset(of: Set(entries.flatMap(\.relatedCases))))
}

@Test func harnessSelfTestsAreWiredWithoutAcceptanceTraceability() {
  let root = tarwinRoot()
  let ids = [
    "harness.acceptance", "harness.host-suites", "harness.guest-evidence",
    "harness.process-control", "harness.qemu-matrix", "harness.qemu-suite-adapter",
    "harness.spec-audit-foundation-verification", "harness.spec-audit-systems-verification",
    "harness.validation-documentation-verification", "harness.compile-queue",
    "harness.libtessera-compile-queue", "harness.libtessera-embedded-matrix",
  ]
  #expect(ids.map { hostWiringProjection($0, root: root) } == [
    ["harness.acceptance", "swift-test", "harness", "conformance", "AcceptanceTests", "", "", "", "present"],
    ["harness.host-suites", "swift-test", "harness", "conformance", "HostSuitesTests", "", "", "", "present"],
    ["harness.guest-evidence", "swift-test", "harness", "conformance", "GuestEvidenceTests", "", "", "", "present"],
    ["harness.process-control", "swift-test", "harness", "conformance", "ProcessControlTests", "", "", "", "present"],
    ["harness.qemu-matrix", "swift-test", "harness", "conformance", "QemuMatrixTests", "", "", "", "present"],
    ["harness.qemu-suite-adapter", "swift-test", "harness", "conformance", "QemuSuiteAdapterTests", "", "", "", "present"],
    [
      "harness.spec-audit-foundation-verification", "swift-test", "harness",
      "documentation/spec-audit/foundation/verification", "FoundationSpecAuditVerificationTests",
      "", "", "", "present",
    ],
    [
      "harness.spec-audit-systems-verification", "swift-test", "harness",
      "documentation/spec-audit/systems/verification", "SystemsSpecAuditVerificationTests",
      "", "", "", "present",
    ],
    [
      "harness.validation-documentation-verification", "swift-test", "harness",
      "documentation/validation/verification", "TarwinDocumentationIndexVerificationTests",
      "", "", "", "present",
    ],
    [
      "harness.compile-queue", "script", "harness",
      "conformance/tests/CompileQueueProbe", "run.sh", "", "", "", "present",
    ],
    [
      "harness.libtessera-compile-queue", "script", "harness",
      "libtessera/Tests/CompileQueueProbe", "run.sh", "", "", "", "present",
    ],
    [
      "harness.libtessera-embedded-matrix", "script", "harness",
      "libtessera/Tests/EmbeddedMatrixProbe", "run.sh", "", "", "", "present",
    ],
  ])
  #expect(Set(hostSuiteEntries(suite: "harness").map(\.id)) == Set(ids))
}

@Test func registryCoversEverySwiftPMTestTarget() throws {
  let root = tarwinRoot()
  // Coverage is package,target pair exact. Two packages may use the same
  // conventional test-target name; wiring one must never make the other
  // disappear from the backlog.
  let wired = Set(hostSuiteEntries.map { $0.packagePath + ":" + $0.filter })
  let expression = try NSRegularExpression(pattern: "\\.testTarget\\s*\\(\\s*name:\\s*\"([^\"]+)\"")
  var missing: [String] = []
  guard
    let enumerator = FileManager.default.enumerator(
      at: root, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
  else {
    Issue.record("cannot enumerate tarwin packages")
    return
  }
  for case let manifest as URL in enumerator where manifest.lastPathComponent == "Package.swift" {
    let text = try String(contentsOf: manifest, encoding: .utf8)
    let range = NSRange(text.startIndex..<text.endIndex, in: text)
    let package = manifest.deletingLastPathComponent().path.replacingOccurrences(
      of: root.path + "/", with: "")
    for match in expression.matches(in: text, range: range) {
      guard let nameRange = Range(match.range(at: 1), in: text) else { continue }
      let name = String(text[nameRange])
      if !wired.contains(package + ":" + name) {
        missing.append(package + ":" + name)
      }
    }
  }
  #expect(missing.isEmpty, Comment(rawValue: missing.sorted().joined(separator: ",")))
}

@Test func argumentParsingSelectsEntriesAndSuitesWithoutDuplicates() {
  guard case .run(let root, let output, let entries) = parseHostSuiteArguments([
    "/tarwin", "/out", "--suite", "objects-ipc", "--entry", "objects.core", "--entry",
    "syscall.core",
  ])
  else {
    Issue.record("expected run invocation")
    return
  }
  #expect(root == "/tarwin")
  #expect(output == "/out")
  #expect(entries.contains { $0.id == "objects.core" })
  #expect(entries.contains { $0.id == "syscall.core" })
  #expect(entries.filter { $0.id == "objects.core" }.count == 1)
  #expect(parseHostSuiteArguments(["--list"]) == .list)
  if case .usage = parseHostSuiteArguments(["/tarwin", "/out", "--suite", "missing"]) {
    return
  }
  Issue.record("unknown suite must be a usage error")
}

@Test func duplicateRegistryEntriesRefuseSelectionInsteadOfShadowing() {
  let first = HostSuiteEntry(
    "harness.duplicate", suite: "harness", package: "first", filter: "FirstTests",
    relatedCases: [])
  let second = HostSuiteEntry(
    "harness.duplicate", suite: "harness", package: "second", filter: "SecondTests",
    relatedCases: [])
  let registry = [first, second]
  #expect(hostSuiteDuplicateEntryIDs(registry) == ["harness.duplicate"])
  guard case .usage(let message) = parseHostSuiteArguments(
    ["/tarwin", "/out", "--entry", "harness.duplicate"], registry: registry)
  else {
    Issue.record("a duplicate entry selection must not run either registration")
    return
  }
  #expect(message == "duplicate host-suite entries: harness.duplicate")
  guard case .usage(let allMessage) = parseHostSuiteArguments(
    ["/tarwin", "/out", "--all"], registry: registry)
  else {
    Issue.record("--all must not deduplicate a corrupt registry silently")
    return
  }
  #expect(allMessage == message)
}

@Test func scaleSelectionRunsTheMassiveScaleTarget() {
  guard case .run(_, _, let entries) = parseHostSuiteArguments(["/tarwin", "/out", "--suite", "scale"])
  else {
    Issue.record("scale must be a selectable host suite")
    return
  }
  #expect(entries.count == 1)
  #expect(entries.contains { entry in
    entry.id == "scale.massive" && entry.packagePath == "conformance/scale"
      && entry.filter == "ScaleConformanceTests" && entry.additionalSuites.contains("objects-ipc")
  })
}

@Test func x64VectorContextProbeIsWiredWithItsEmulatorRequirements() throws {
  let entry = try #require(hostSuiteEntry(id: "probe.x64.vector-context"))
  #expect(
    entry.suite == "scheduling" && entry.packagePath == "tarwin-arch-x64/tests/VectorContextProbe"
      && entry.filter == "run.sh" && entry.relatedCases == ["sched.kernel-floating-point", "sched.lazy-extended-vector"]
      && entry.additionalSuites == ["platform"] && entry.requirements == [.qemu, .timeout])
}

@Test func rv64SyscallEntryProbeIsWiredWithItsEmulatorRequirements() throws {
  let entry = try #require(hostSuiteEntry(id: "probe.rv64.syscall-entry"))
  #expect(
    entry.suite == "platform" && entry.packagePath == "tarwin-arch-rv64/tests/SyscallEntryProbe"
      && entry.filter == "run.sh" && entry.relatedCases == ["train.kernel-profile"]
      && entry.additionalSuites.isEmpty && entry.requirements == [.qemu, .timeout])
}

@Test func counterProbesForAllThreeArchitecturesAreWiredWithEmulatorRequirements() throws {
  let ids = [
    "probe.trace.aarch64-counters", "probe.trace.rv64-counters", "probe.trace.x64-counters",
  ]
  let actual = try ids.map { id -> [String] in
    let entry = try #require(hostSuiteEntry(id: id))
    return [
      entry.suite, entry.packagePath, entry.filter, entry.relatedCases.joined(separator: ","),
      entry.additionalSuites.joined(separator: ","), entry.requirements.map(\.rawValue).joined(separator: ","),
    ]
  }
  let cases = "trace.counters-ownership,trace.counter-callchains"
  #expect(actual == [
    ["probes", "tarwin-trace/counters/tests/Aarch64CounterProbe", "run.sh", cases, "", "qemu,timeout"],
    ["probes", "tarwin-trace/counters/tests/Rv64CounterProbe", "run.sh", cases, "", "qemu,timeout"],
    ["probes", "tarwin-trace/counters/tests/X64CounterProbe", "run.sh", cases, "", "qemu,timeout"],
  ])
}

@Test func allSelectionIncludesEveryRegisteredEntry() {
  guard case .run(_, _, let entries) = parseHostSuiteArguments(["/tarwin", "/out", "--all"])
  else {
    Issue.record("expected all run invocation")
    return
  }
  #expect(entries.count == hostSuiteEntries.count)
  #expect(Set(entries.map(\.id)) == Set(hostSuiteEntries.map(\.id)))
}

@Test func swiftTestCountRequiresAnActualRun() {
  #expect(swiftTestRunCount(in: "✔ Test run with 21 tests in 0 suites passed after 1.0 seconds.") == 21)
  #expect(
    swiftTestRunCount(
      in: "✔ Test run with 2 tests passed after 1.0 seconds.\n✔ Test run with 3 tests passed after 1.0 seconds.")
      == 5)
  #expect(swiftTestRunCount(in: "✔ Test run with 0 tests in 0 suites passed after 0.0 seconds.") == 0)
  #expect(swiftTestRunCount(in: "build complete") == nil)
  #expect(swiftTestRunCount(in: "Test run with 2 tests in 0 suites passed after 1.0 seconds.") == nil)
  #expect(swiftTestRunCount(in: "Executed 2 tests, with 0 failures in 0.1 seconds") == nil)
  #expect(swiftTestRunCount(in: "✔ Test run with ١٢ tests in 0 suites passed after 1.0 seconds.") == nil)
  #expect(
    swiftTestRunCount(
      in: "✔ Test run with 999999999999999999999999999999999999999 tests in 0 suites passed after 1.0 seconds.")
      == nil)
}

@Test func xctestRunCountComesFromTheFinalAggregateNotPerSuiteLines() {
  let log = """
    Test Suite 'ProcessTests' passed at 2026-12-02 01:10:37.154
    \t Executed 7 tests, with 0 failures (0 unexpected) in 0.001 (0.001) seconds
    Test Suite 'ResourceAndEntitlementTests' passed at 2026-12-02 01:10:37.155
    \t Executed 2 tests, with 0 failures (0 unexpected) in 0.0 (0.0) seconds
    Test Suite 'Selected tests' passed at 2026-12-02 01:10:37.168
    \t Executed 39 tests, with 0 failures (0 unexpected) in 0.736 (0.736) seconds
    """
  #expect(swiftTestRunCount(in: log) == 39)
  let failed = """
    Test Suite 'Selected tests' failed at 2026-12-02 01:10:37.168
    \t Executed 12 tests, with 1 failure (0 unexpected) in 0.1 (0.1) seconds
    """
  #expect(swiftTestRunCount(in: failed) == 12)
  let empty = """
    Test Suite 'Selected tests' passed at 2026-12-02 01:10:37.168
    \t Executed 0 tests, with 0 failures (0 unexpected) in 0.0 (0.0) seconds
    """
  #expect(swiftTestRunCount(in: empty) == 0)
}

@Test func mixedFrameworkRunCountAddsBothFormats() {
  let log = """
    Test Suite 'Selected tests' passed at 2026-12-02 01:10:37.168
    \t Executed 39 tests, with 0 failures (0 unexpected) in 0.736 (0.736) seconds
    ✔ Test run with 4 tests in 0 suites passed after 0.001 seconds.
    """
  #expect(swiftTestRunCount(in: log) == 43)
}

@Test func skippedTestsAreNotHostedEvidence() {
  #expect(swiftTestHasSkippedTests(in: "➜ Test externalReference() skipped: \"fixture missing\""))
  #expect(swiftTestHasSkippedTests(in: "Test Case '-[FATTests.Volume testExternal]' skipped (0.001 seconds)."))
  #expect(!swiftTestHasSkippedTests(in: "✔ Test run with 2 tests in 0 suites passed after 0.1 seconds."))
  #expect(!swiftTestHasSkippedTests(in: "✔ Test logFilterSkipsWork() passed after 0.001 seconds."))
}

// A package's on-target probe is a `run.sh` beside its sources. Most sit in
// a probe directory below the package's test folder; a subsystem probe can
// also live beside the subsystem it exercises, as the live recovery probe
// does. Every one is an entry of its own, or is run by a conformance script
// that is, so a probe a package adds cannot stay outside the runner.
@Test func registryCoversEveryOnTargetProbeScript() throws {
  let root = tarwinRoot()
  var wired: Set<String> = []
  for entry in hostSuiteEntries {
    guard case .script(let path) = entry.execution else { continue }
    wired.insert(path)
    guard path.hasPrefix("conformance/") else { continue }
    // What a conformance script runs is wired through it.
    let text = try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
    let expression = try NSRegularExpression(pattern: "([A-Za-z0-9-]+/[Tt]ests/[A-Za-z0-9]+)(/run\\.sh)?")
    for match in expression.matches(in: text, range: NSRange(text.startIndex..<text.endIndex, in: text)) {
      guard let range = Range(match.range(at: 1), in: text) else { continue }
      wired.insert(String(text[range]) + "/run.sh")
    }
  }
  var missing: [String] = []
  guard
    let enumerator = FileManager.default.enumerator(
      at: root, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
  else {
    Issue.record("cannot enumerate tarwin packages")
    return
  }
  for case let script as URL in enumerator where script.lastPathComponent == "run.sh" {
    let path = script.path.replacingOccurrences(of: root.path + "/", with: "")
    let probeDirectory = script.deletingLastPathComponent().lastPathComponent
    let folders = path.split(separator: "/").dropLast(2)
    guard !path.hasPrefix("conformance/"), let folder = folders.last,
      probeDirectory.contains("Probe") || folder == "tests" || folder == "Tests"
    else { continue }
    if !wired.contains(path) { missing.append(path) }
  }
  #expect(missing.isEmpty, Comment(rawValue: missing.sorted().joined(separator: ",")))
}

@Test func liveRecoveryProbeIsWiredWithItsEmulatorRequirements() throws {
  let entry = try #require(hostSuiteEntry(id: "probe.panic.live-recovery"))
  #expect(
    entry.suite == "boot-update" && entry.packagePath == "tarwin-panic/recovery/LiveRecoveryProbe"
      && entry.filter == "run.sh" && entry.relatedCases == ["boot.recovery", "trace.crash-report"]
      && entry.additionalSuites.isEmpty && entry.requirements == [.qemu, .timeout])
}

@Test func scriptShellFollowsTheScriptsFirstLine() {
  #expect(hostScriptShell(firstLine: "#!/bin/sh") == "sh")
  #expect(hostScriptShell(firstLine: "#!/bin/bash") == "bash")
  #expect(hostScriptShell(firstLine: "#!/usr/bin/env bash") == "bash")
  #expect(hostScriptShell(firstLine: "#! /usr/bin/env -S bash -eu") == "bash")
  #expect(hostScriptShell(firstLine: "set -eu") == "sh")
  #expect(hostScriptShell(firstLine: "#!/opt/tools/bashful") == "sh")
  #expect(hostScriptShell(firstLine: "") == "sh")
}

@Test func packageProbesAreScriptEntriesOfTheirOwnPackage() {
  for entry in hostSuiteEntries {
    guard case .script(let path) = entry.execution, !path.hasPrefix("conformance/") else { continue }
    #expect(path.hasSuffix("/run.sh"), Comment(rawValue: entry.id))
    #expect(entry.packagePath != "conformance", Comment(rawValue: entry.id))
  }
}

@Test func libtesseraProbesClassifyAMissingNativeBackendAsUnavailable() throws {
  let root = tarwinRoot()
  let embedded = try String(
    contentsOf: root.appendingPathComponent("libtessera/Tests/embedded.sh"), encoding: .utf8)
  #expect(embedded.contains("libtessera/app/Backend/Tarwin is not present"))
  #expect(embedded.contains("NOT RUN"))
  #expect(embedded.contains("exit 2"))
  for path in ["libtessera/Tests/check-embedded.sh", "libtessera/Tests/TargetProbe/run.sh"] {
    let script = try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
    #expect(script.contains(". \"$tests/embedded.sh\""), Comment(rawValue: path))
  }
  let outcome = hostScriptOutcome(
    expired: false, termination: .exit(2),
    output: "LibTessera native backend: NOT RUN (libtessera/app/Backend/Tarwin is not present)\n")
  #expect(outcome.status == .notVerified)
}

@Test func libtesseraCompileQueueIsCompleteHarnessEvidence() throws {
  let root = tarwinRoot()
  let helper = try String(
    contentsOf: root.appendingPathComponent("libtessera/Tests/compile-queue.sh"), encoding: .utf8)
  for needle in [
    "libtessera_compile()",
    ". \"$tests/../../conformance/swiftq.sh\"",
    "tarwin_conformance_compile \"$@\"",
  ] {
    #expect(helper.contains(needle), Comment(rawValue: needle))
  }
  #expect(!helper.contains("libtessera_queue"))
  #expect(!helper.contains("TARWIN_EMBEDDED_TOOLCHAIN_"))

  let embedded = try String(
    contentsOf: root.appendingPathComponent("libtessera/Tests/embedded.sh"), encoding: .utf8)
  #expect(embedded.contains(". \"$tests/compile-queue.sh\""))
  #expect(embedded.components(separatedBy: "libtessera_compile ").count - 1 == 1)
  #expect(embedded.contains("libtessera_compile \"$swiftc\" -target \"$target\""))
  #expect(embedded.contains("COMPILE $target:$name"))
  #expect(embedded.contains("built_module_failures=\"$built_module_failures $target:$name\""))
  #expect(embedded.contains("[ -z \"$built_module_failures\" ]"))

  let embeddedCheck = try String(
    contentsOf: root.appendingPathComponent("libtessera/Tests/check-embedded.sh"), encoding: .utf8)
  #expect(embeddedCheck.components(separatedBy: "libtessera_compile ").count - 1 == 7)
  #expect(embeddedCheck.contains("PREFLIGHT $target:embedded-preflight"))
  #expect(embeddedCheck.contains("preflight_failures=\"$preflight_failures $target:embedded-preflight\""))
  #expect(embeddedCheck.contains("LibTessera Embedded Swift preflight FAILED for:$preflight_failures"))
  #expect(embeddedCheck.contains("LibTessera Embedded Swift compile FAILED for:$failures"))
  #expect(embeddedCheck.contains("exit 2"))
  #expect(!embeddedCheck.contains("nice -n 10 \"$clang\""))
  #expect(!embeddedCheck.contains("\n    \"$lld\" "))
  #expect(!embeddedCheck.contains("\n    \"$nm\" "))

  let targetProbe = try String(
    contentsOf: root.appendingPathComponent("libtessera/Tests/TargetProbe/run.sh"), encoding: .utf8)
  #expect(targetProbe.components(separatedBy: "libtessera_compile ").count - 1 == 11)
  #expect(targetProbe.contains("libtessera_compile \"${HOST_SWIFTC:-$swiftc}\" -parse-as-library"))
  #expect(!targetProbe.contains("nice -n 10 \"$clang\""))
  #expect(!targetProbe.contains("\n    \"$lld\" "))
  #expect(!targetProbe.contains("\n    \"$objcopy\" "))

  let entry = try #require(hostSuiteEntry(id: "harness.libtessera-compile-queue"))
  #expect(
    entry.suite == "harness" && entry.packagePath == "libtessera/Tests/CompileQueueProbe"
      && entry.filter == "run.sh" && entry.relatedCases.isEmpty && entry.requirements.isEmpty)
  let probe = try String(
    contentsOf: root.appendingPathComponent("libtessera/Tests/CompileQueueProbe/run.sh"),
    encoding: .utf8)
  for needle in [
    "export tests",
    "compile-pipeline commands were not each admitted",
    "harness tool rewrite produced the wrong admissions",
    "TARWIN_SWIFTQ was not honoured",
    "missing swiftq exited",
    "missing-equipment refusal passed",
  ] {
    #expect(probe.contains(needle), Comment(rawValue: needle))
  }
}

@Test func libtesseraEmbeddedMatrixProbeIsCompleteHarnessEvidence() throws {
  let root = tarwinRoot()
  let entry = try #require(hostSuiteEntry(id: "harness.libtessera-embedded-matrix"))
  #expect(
    entry.suite == "harness" && entry.packagePath == "libtessera/Tests/EmbeddedMatrixProbe"
      && entry.filter == "run.sh" && entry.relatedCases.isEmpty && entry.requirements.isEmpty)
  let probe = try String(
    contentsOf: root.appendingPathComponent("libtessera/Tests/EmbeddedMatrixProbe/run.sh"),
    encoding: .utf8)
  for needle in [
    "SWIFTQ_HELD=yes",
    "FAIL_COMPILE_ROWS=",
    "did not continue its compile matrix",
    "an independent rv64 row was reported as a failure",
    "x64 source rows ran after their preflight failure",
    "mixed preflight and compile failures exited",
    "the mixed run did not report the implementation row",
    "LibTessera Embedded Swift preflight FAILED for:",
    "missing counter-ordering barrier exited",
    "x86_64-unknown-none-elf:LibTesseraCounter",
    "target:module rows, independent targets, preflight classification and counter ordering passed",
  ] {
    #expect(probe.contains(needle), Comment(rawValue: needle))
  }
}

@Test func conformanceCompileQueueIsCompleteHarnessEvidence() throws {
  let root = tarwinRoot()
  let helper = try String(
    contentsOf: root.appendingPathComponent("conformance/swiftq.sh"), encoding: .utf8)
  for needle in [
    "tarwin_conformance_compile()", "TARWIN_SCRIPT_QUEUE", "SWIFTQ_HELD", "TARWIN_SWIFTQ",
    "TARWIN_EMBEDDED_TOOLCHAIN_SWIFT", "TARWIN_EMBEDDED_TOOLCHAIN_SWIFTC",
    "TARWIN_EMBEDDED_TOOLCHAIN_CLANG", "TARWIN_EMBEDDED_TOOLCHAIN_LD_LLD",
    "TARWIN_EMBEDDED_TOOLCHAIN_LLD_LINK", "TARWIN_EMBEDDED_TOOLCHAIN_LLVM_NM",
    "TARWIN_EMBEDDED_TOOLCHAIN_LLVM_OBJCOPY", "TARWIN_EMBEDDED_TOOLCHAIN_LLVM_OBJDUMP",
    "exit 2",
  ] {
    #expect(helper.contains(needle), Comment(rawValue: needle))
  }

  let entry = try #require(hostSuiteEntry(id: "harness.compile-queue"))
  #expect(
    entry.suite == "harness" && entry.packagePath == "conformance/tests/CompileQueueProbe"
      && entry.filter == "run.sh" && entry.relatedCases.isEmpty && entry.requirements.isEmpty)
  let probe = try String(
    contentsOf: root.appendingPathComponent("conformance/tests/CompileQueueProbe/run.sh"),
    encoding: .utf8)
  for needle in [
    "compile-pipeline commands were not each admitted",
    "harness tool rewrite produced the wrong admissions",
    "absolute tool rewrite produced the wrong admissions",
    "did not execute the tool inside the admission",
    "TARWIN_SWIFTQ was not honoured",
    "missing swiftq exited",
    "missing-equipment refusal passed",
  ] {
    #expect(probe.contains(needle), Comment(rawValue: needle))
  }

  let nativeHit = try String(
    contentsOf: root.appendingPathComponent("tarwin-probe/tests/NativeHitProbe/run.sh"),
    encoding: .utf8)
  #expect(nativeHit.components(separatedBy: "tarwin_conformance_compile clang ").count - 1 == 3)
  #expect(nativeHit.components(separatedBy: "tarwin_conformance_compile swiftc ").count - 1 == 1)
  #expect(nativeHit.components(separatedBy: "tarwin_conformance_compile ld.lld ").count - 1 == 1)
  #expect(nativeHit.components(separatedBy: "tarwin_conformance_compile swift ").count - 1 == 2)
  #expect(!nativeHit.contains("\n  $cc "))
  #expect(!nativeHit.contains("\n  ld.lld "))
  #expect(!nativeHit.contains("cc=\"clang"))

  let freestanding = try String(
    contentsOf: root.appendingPathComponent("conformance/check-embedded.sh"), encoding: .utf8)
  #expect(freestanding.contains("tarwin_conformance_compile \"$compiler\" \"$@\""))
  #expect(!freestanding.contains("tarwin_conformance_swiftq \"$compiler\""))

  let guestBuild = try String(
    contentsOf: root.appendingPathComponent("conformance/guest/build.sh"), encoding: .utf8)
  #expect(guestBuild.components(separatedBy: "tarwin_conformance_compile \"$swiftc\"").count - 1 == 2)
  #expect(guestBuild.components(separatedBy: "tarwin_conformance_compile \"$clang\"").count - 1 == 8)
  #expect(guestBuild.components(separatedBy: "tarwin_conformance_compile \"$lld\"").count - 1 == 1)
  #expect(!guestBuild.contains("tarwin_conformance_swiftq \"$swiftc\""))
  #expect(!guestBuild.contains("tarwin_conformance_swiftq \"$clang\""))
  #expect(!guestBuild.contains("tarwin_conformance_swiftq \"$lld\""))

  let e2eToolchain = try String(
    contentsOf: root.appendingPathComponent("conformance/e2e/toolchain.sh"), encoding: .utf8)
  #expect(e2eToolchain.components(separatedBy: "tarwin_conformance_compile \"$swiftc\" \"$@\"").count - 1 == 2)
  #expect(!e2eToolchain.contains("tarwin_conformance_swiftq \"$swiftc\" \"$@\""))

  let bootGuest = try String(
    contentsOf: root.appendingPathComponent("conformance/e2e/build-guest.sh"), encoding: .utf8)
  #expect(bootGuest.components(separatedBy: "tarwin_conformance_compile \"$bin/clang\"").count - 1 == 4)
  #expect(bootGuest.components(separatedBy: "tarwin_conformance_compile \"$bin/ld.lld\"").count - 1 == 1)
  #expect(bootGuest.components(separatedBy: "tarwin_conformance_compile \"$bin/lld-link\"").count - 1 == 1)
  #expect(!bootGuest.contains("tarwin_conformance_swiftq \"$bin/clang\""))
  #expect(!bootGuest.contains("tarwin_conformance_swiftq \"$bin/ld.lld\""))
  #expect(!bootGuest.contains("tarwin_conformance_swiftq \"$bin/lld-link\""))

  let kernelBootSet = try String(
    contentsOf: root.appendingPathComponent("conformance/e2e/assemble-kernel-boot-set.sh"), encoding: .utf8)
  #expect(kernelBootSet.contains("tarwin_conformance_compile \"$bin/clang\""))
  #expect(kernelBootSet.contains("tarwin_conformance_compile \"$bin/ld.lld\""))
  #expect(!kernelBootSet.contains("tarwin_conformance_swiftq \"$bin/clang\""))
  #expect(!kernelBootSet.contains("tarwin_conformance_swiftq \"$bin/ld.lld\""))

  let stopGuest = try String(
    contentsOf: root.appendingPathComponent("conformance/check-stop-guest.sh"), encoding: .utf8)
  #expect(stopGuest.contains("tarwin_conformance_compile \"$nm\" \"$work/check.$arch.elf\""))
  #expect(!stopGuest.contains("site=0x$(\"$nm\" "))

  for (name, buildCount, testCount) in [
    ("conformance/check-dump-guest.sh", 0, 1),
    ("conformance/check-metal-guest.sh", 2, 0),
    ("conformance/check-metal-host.sh", 2, 0),
    ("conformance/check-stop-guest.sh", 0, 1),
    ("conformance/e2e/assemble-boot-set.sh", 2, 0),
    ("conformance/e2e/assemble-kernel-boot-set.sh", 2, 0),
    ("conformance/e2e/check-composition-boundaries.sh", 2, 0),
    ("conformance/e2e/check-w0-boundaries.sh", 2, 0),
    ("conformance/e2e/compose-kernel.sh", 2, 0),
    ("conformance/e2e/run.sh", 4, 0),
    ("conformance/guest/build.sh", 3, 0),
    ("conformance/guest/run-plan.sh", 0, 1),
    ("conformance/hosted-e2e/check.sh", 4, 1),
    ("conformance/hosted-kernel-conformance-common.sh", 2, 0),
    ("tarwin-probe/probe-kernel/check-embedded.sh", 2, 0),
  ] {
    let text = try String(contentsOf: root.appendingPathComponent(name), encoding: .utf8)
    #expect(
      text.components(separatedBy: "tarwin_conformance_compile swift build").count - 1 == buildCount,
      Comment(rawValue: "\(name) SwiftPM build admissions"))
    #expect(
      text.components(separatedBy: "tarwin_conformance_compile swift test").count - 1 == testCount,
      Comment(rawValue: "\(name) SwiftPM test admissions"))
    #expect(
      !text.contains("tarwin_conformance_swiftq swift build")
        && !text.contains("tarwin_conformance_swiftq swift test"),
      Comment(rawValue: "\(name) SwiftPM admission bypasses the compile boundary"))
  }
}

@Test func scriptEnvironmentIsWhatTheScriptRefusesToRunWithout() {
  let text = """
    #!/bin/sh
    swiftc=${TOOL:?set TOOL}
    arch=${1:?architecture}
    out=${OUT:-build}
    fw="${FIRMWARE_DIR?}" again=${TOOL:?}
    echo "${plain} $HOME ${#TOOL}"
    """
  #expect(hostScriptRequiredEnvironment(text) == ["TOOL", "FIRMWARE_DIR"])
  #expect(hostScriptRequiredEnvironment("echo ${").isEmpty)
  // What a branch needs is not what every run needs.
  let branched = """
    code=${FIRMWARE:?set FIRMWARE}
    if [ -n "${KEY:-}" ]; then
      sign --cert "${CERT:?set CERT}"
    fi
    """
  #expect(hostScriptRequiredEnvironment(branched) == ["FIRMWARE", "CERT"])
  #expect(hostScriptRequiredEnvironment(branched, unconditionalOnly: true) == ["FIRMWARE"])
  // The branch's variable is found when the shell stops for it.
  let refusal = "run.sh: 3: CERT: set CERT\n"
  #expect(
    hostScriptRefusedForEnvironment(script: branched, output: refusal, environment: ["FIRMWARE": "f"])
      == "CERT")
  #expect(
    hostScriptRefusedForEnvironment(
      script: branched, output: refusal, environment: ["FIRMWARE": "f", "CERT": "c"]) == nil)
  #expect(
    hostScriptRefusedForEnvironment(
      script: branched, output: "probe: 2 rows failed\n", environment: [:]) == nil)
}

@Test func aScriptThatSaysItRanNothingIsNotAPass() {
  let ran = hostScriptOutcome(expired: false, termination: .exit(0), output: "probe: 4 rows passed\n")
  #expect(ran.status == .pass)
  // The rv64 probes' report of an emulator without the extension under test.
  let notRun = hostScriptOutcome(
    expired: false, termination: .exit(0),
    output: "rv64 firmware idle: NOT RUN, no qemu-system-riscv64\n")
  #expect(notRun.status == .notVerified)
  #expect(notRun.reason != ran.reason)
  // The x64 feature-detection probes' bounded absence path exits zero after
  // executing no measured behavior.
  let absent = hostScriptOutcome(
    expired: false, termination: .exit(0),
    output: "x64 vector context: AVX-512 XSAVE evidence absent on this processor model; positive execution not claimed\n")
  #expect(absent.status == .notVerified)
  #expect(absent.reason == notRun.reason)
  // Partial optional-boundary lines are not whole-probe absence: the x64
  // idle probes use exactly this form after executing their required waits
  // on a processor without the optional MONITOR boundary.
  let partialMonitor = hostScriptOutcome(
    expired: false, termination: .exit(0),
    output: "x64 MONITOR/MWAIT idle: refusals, early wake and waits taking the interrupt passed; waits holding the interrupt pending NOT RUN (no host CPU with MONITOR)\n")
  #expect(partialMonitor.status == .pass)
  let partialIdle = hostScriptOutcome(
    expired: false, termination: .exit(0),
    output: "x64 idle waits: ports, halt waits, the trap on HLT and the port wait's contract passed; the trap on MWAIT NOT RUN (no MONITOR on this CPU); no processor idle port stopped the CPU (QEMU has none)\n")
  #expect(partialIdle.status == .pass)
  // The root-gate spelling remains missing evidence even with leading
  // harness output whitespace and for every punctuation form the probes use.
  #expect(
    hostScriptOutcome(
      expired: false, termination: .exit(0),
      output: "  x64 system reset: NOT RUN, firmware reset-register evidence absent\n"
    ).status == .notVerified)
  #expect(
    hostScriptOutcome(
      expired: false, termination: .exit(0),
      output: "rv64 probe: NOT RUN(no clang assembles rv64 baremetal objects)\n"
    ).status == .notVerified)
  #expect(hostScriptOutcome(expired: false, termination: .exit(0), output: " \n").status == .notVerified)
  #expect(hostScriptOutcome(expired: false, termination: .exit(77), output: "x").status == .notVerified)
  #expect(hostScriptOutcome(expired: false, termination: .exit(2), output: "x").status == .notVerified)
  // A failure is a failure whatever the output says.
  #expect(hostScriptOutcome(expired: false, termination: .exit(1), output: "NOT RUN").status == .fail)
  #expect(hostScriptOutcome(expired: false, termination: .signaled(9), output: "x").status == .fail)
  #expect(hostScriptOutcome(expired: true, termination: .exit(0), output: "x").status == .fail)
}

@Test func aScriptIsGivenAWorkDirectoryExactlyWhenItRefusesToRunWithoutAnArgument() throws {
  #expect(hostScriptRequiresArgument("work=${1:?usage}"))
  #expect(!hostScriptRequiresArgument("arch=${1:-all} tool=${TOOL:?}"))
  let root = tarwinRoot()
  for entry in hostSuiteEntries {
    guard case .script(let path) = entry.execution else { continue }
    let text = try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
    #expect(hostScriptRequiresArgument(text) == entry.takesWorkDirectory, Comment(rawValue: entry.id))
  }
}

@Test func aRunWithAKnownIssueIsCountedAndIsNotAPass() {
  let log = """
    ━ Test hostile() recorded a known issue at T.swift:59:5: Expectation failed: x
    ━ Test hostile() passed after 0.201 seconds with 1 known issue.
    ✔ Test other() passed after 0.555 seconds.
    ━ Test run with 4 tests in 0 suites passed after 0.555 seconds with 1 known issue.
    """
  #expect(swiftTestRunCount(in: log) == 4)
  #expect(swiftTestHasKnownIssues(in: log))
  #expect(!swiftTestHasKnownIssues(in: "✔ Test run with 4 tests in 0 suites passed after 0.5 seconds."))
  // What a test prints is not the framework's line.
  #expect(!swiftTestHasKnownIssues(in: "the list of known issues is empty"))
}


private func writeExecutable(_ text: String, at url: URL) throws {
  try text.write(to: url, atomically: true, encoding: .utf8)
  try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
}

@Test func swiftqDiscoveryUsesPathAndOverrideWithoutFallingBackToDirectCompilation() throws {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  let bin = root.appendingPathComponent("bin")
  try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: root) }
  let swiftq = bin.appendingPathComponent("swiftq")
  let custom = bin.appendingPathComponent("customq")
  for file in [swiftq, custom] { try writeExecutable("#!/bin/sh\nexit 0\n", at: file) }

  #expect(hostSwiftQCommand(environment: ["PATH": bin.path]) == swiftq.path)
  #expect(hostSwiftQCommand(environment: ["PATH": bin.path, "TARWIN_SWIFTQ": "customq"]) == custom.path)
  #expect(hostSwiftQCommand(environment: ["TARWIN_SWIFTQ": custom.path]) == custom.path)
  #expect(hostSwiftQCommand(environment: ["PATH": bin.path, "TARWIN_SWIFTQ": "missingq"]) == nil)
  #expect(hostSwiftQCommand(environment: ["PATH": root.appendingPathComponent("empty").path]) == nil)
}

@Test func swiftTestsAreSubmittedThroughTheQueueRatherThanExecutedDirectly() throws {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
  defer { try? FileManager.default.removeItem(at: root) }
  let nice = root.appendingPathComponent("nice")
  let swiftq = root.appendingPathComponent("swiftq")
  try writeExecutable("""
    #!/bin/sh
    shift 2
    exec "$@"
    """, at: nice)
  try writeExecutable("""
    #!/bin/sh
    printf '%s\n' "$@" >"$CAPTURE/arguments"
    printf '%s\n' '✔ Test run with 1 tests in 0 suites passed after 0.001 seconds.'
    """, at: swiftq)

  let entry = HostSuiteEntry(
    "queue.fake", suite: "objects-ipc", package: "conformance", filter: "FakeTests",
    relatedCases: ["ipc.ring"])
  let result = runSwiftTest(
    entry: entry, package: "/package-under-test", output: root,
    swiftq: swiftq.path, swift: "/swift-under-test", nice: nice.path,
    environment: ["CAPTURE": root.path])
  #expect(result.status == .pass)
  let arguments = try String(contentsOf: root.appendingPathComponent("arguments"), encoding: .utf8)
    .split(separator: "\n").map(String.init)
  #expect(arguments == [
    "run", "/swift-under-test", "test", "--package-path", "/package-under-test",
    "--filter", "FakeTests", "-j", "2",
  ])
}

@Test func scriptsAreStartedThroughNiceWithTheirDiscoveredShell() throws {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
  defer { try? FileManager.default.removeItem(at: root) }
  let nice = root.appendingPathComponent("nice")
  let probe = root.appendingPathComponent("probe.sh")
  try writeExecutable("""
    #!/bin/sh
    printf '%s\\n' "$@" >"$CAPTURE/arguments"
    printf 'script harness ran\\n'
    """, at: nice)
  try writeExecutable("#!/bin/sh\nexit 1\n", at: probe)

  let entry = HostSuiteEntry(
    script: "script.fake", suite: "objects-ipc", path: "conformance/fake.sh",
    relatedCases: ["ipc.ring"])
  let result = runScript(
    entry: entry, script: probe.path, output: root, nice: nice.path,
    environment: ["CAPTURE": root.path])
  #expect(result.status == .pass)
  let arguments = try String(contentsOf: root.appendingPathComponent("arguments"), encoding: .utf8)
    .split(separator: "\n").map(String.init)
  #expect(arguments == ["-n", "10", "sh", probe.path])
}

// Exact-case existence is what keeps wiring honest across volume types: a
// case-insensitive host volume must not pass a registry path whose real
// casing differs, because the same path is broken on the case-sensitive
// systems the suites also run on.
@Test func exactCaseFileExistsRejectsCaseVariants() throws {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  let nested = root.appendingPathComponent("ProbeDir")
  try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: root) }
  let script = nested.appendingPathComponent("run.sh")
  try "#!/bin/sh\n".write(to: script, atomically: false, encoding: .utf8)

  #expect(hostExactCaseFileExists(atPath: script.path))
  #expect(hostExactCaseFileExists(atPath: nested.path + "/../ProbeDir/run.sh"))
  #expect(hostExactCaseFileExists(atPath: nested.path + "/./run.sh"))
  #expect(!hostExactCaseFileExists(atPath: nested.appendingPathComponent("Run.sh").path))
  #expect(!hostExactCaseFileExists(atPath: root.appendingPathComponent("probedir/run.sh").path))
  #expect(!hostExactCaseFileExists(atPath: nested.path + "/../probedir/run.sh"))
  #expect(!hostExactCaseFileExists(atPath: nested.appendingPathComponent("absent.sh").path))
  #expect(!hostExactCaseFileExists(atPath: root.appendingPathComponent("absent-dir/run.sh").path))
}

@Test func section6EntriesDeclareTheirValidationReportAsEvidence() throws {
  let entries = try ["boot.section6-chain", "boot.section6-scenarios", "boot.section6-probes"]
    .map { try #require(hostSuiteEntry(id: $0)) }
  #expect(entries.allSatisfy { $0.workEvidenceFiles == ["section6-validation.tsv"] })
}

@Test func boundaryCheckEntriesDeclareTheirValidationReportAsEvidence() throws {
  let composition = try #require(hostSuiteEntry(id: "platform.composition-boundaries"))
  let w0 = try #require(hostSuiteEntry(id: "boot.w0-boundaries"))
  #expect(composition.workEvidenceFiles == ["composition-validation.tsv"])
  #expect(w0.workEvidenceFiles == ["w0-validation.tsv"])
}

@Test func declaredScriptEvidenceIsCopiedBeforeScratchIsRemoved() throws {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: root) }
  let output = root.appendingPathComponent("output")
  try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
  let script = root.appendingPathComponent("evidence.sh")
  try """
    #!/bin/sh
    printf 'area\\tchain\\tarch\\tpassed\\n' > "$1/section6-validation.tsv"
    echo evidence-complete
    """.write(to: script, atomically: true, encoding: .utf8)
  let entry = HostSuiteEntry(
    script: "test.evidence", suite: "boot-update", path: "conformance/e2e/check-section6-boot-chain.sh",
    relatedCases: ["boot.rollback"], takesWorkDirectory: true,
    workEvidenceFiles: ["section6-validation.tsv"])
  let nice = root.appendingPathComponent("nice")
  try writeExecutable("""
    #!/bin/sh
    shift 2
    exec "$@"
    """, at: nice)
  let result = runScript(
    entry: entry, script: script.path, output: output, nice: nice.path,
    environment: ProcessInfo.processInfo.environment)
  #expect(
    result.status == .pass
      && !FileManager.default.fileExists(
        atPath: output.appendingPathComponent("test.evidence.work").path)
      && FileManager.default.fileExists(
        atPath: output.appendingPathComponent(
          "test.evidence.evidence/section6-validation.tsv").path))
}

@Test func aPassWithoutDeclaredEvidenceIsNotVerified() throws {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: root) }
  let output = root.appendingPathComponent("output")
  try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
  let script = root.appendingPathComponent("silent-evidence.sh")
  try """
    #!/bin/sh
    echo the-script-finished
    """.write(to: script, atomically: true, encoding: .utf8)
  let entry = HostSuiteEntry(
    script: "test.missing-evidence", suite: "boot-update",
    path: "conformance/e2e/check-section6-boot-chain.sh",
    relatedCases: ["boot.rollback"], takesWorkDirectory: true,
    workEvidenceFiles: ["section6-validation.tsv"])
  let nice = root.appendingPathComponent("nice")
  try writeExecutable("""
    #!/bin/sh
    shift 2
    exec "$@"
    """, at: nice)
  let result = runScript(
    entry: entry, script: script.path, output: output, nice: nice.path,
    environment: ProcessInfo.processInfo.environment)
  #expect(result.status == .notVerified && result.reason == "missing-work-evidence")
}
