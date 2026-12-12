import Foundation
import Testing

// The freestanding compile gate is part of the conformance harness: it must
// cover the kernel modules that exist, in dependency order, without dropping
// a failing module or relaxing the kernel profile. This is a static wiring
// test; the shell script itself performs the three-target compiler runs.
@Test func embeddedCompileGateCoversKernelModulesInDependencyOrder() throws {
  let scriptURL = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()  // AcceptanceTests
    .deletingLastPathComponent()  // tests
    .deletingLastPathComponent()  // conformance
    .appendingPathComponent("check-embedded.sh")
  let script = try String(contentsOf: scriptURL, encoding: .utf8)

  for target in ["aarch64-none-none-elf", "x86_64-unknown-none-elf", "riscv64-none-none-eabi"] {
    #expect(script.contains(target))
  }
  for flag in [
    "-no-allocations", "-parse-as-library", "-enable-experimental-feature Embedded",
    "-enable-experimental-feature Extern", "-enable-experimental-feature RawLayout", "-enable-experimental-feature Volatile",
    "-enable-builtin-module",
  ] {
    #expect(script.contains(flag))
  }
  #expect(script.contains(". \"$root/conformance/swiftq.sh\""))
  #expect(script.contains("tarwin_conformance_compile \"$compiler\" \"$@\""))
  #expect(script.contains("echo \"COMPILE $target:$module\""))
  #expect(!script.contains("/home/"))
  #expect(!script.contains("/Users/"))

  // Dependency order. Modules whose only use is hosted user-space machinery
  // (task transport, read-only FAT/exFAT servers, tvmm and tool executables)
  // are deliberately absent; wire and helper modules compiled into kernel
  // mechanisms are not optional.
  #expect(script.contains("for module in TarwinABI TarwinSyscall; do"))
  #expect(script.contains("tarwin-syscall/Sources/$module"))
  for binding in [
    "aarch64-*) archpath=tarwin-arch-aarch64/Sources/TarwinArchAarch64",
    "x86_64-*) archpath=tarwin-arch-x64/Sources/TarwinArchX64",
    "riscv64-*) archpath=tarwin-arch-rv64/Sources/TarwinArchRv64",
  ] {
    #expect(script.contains(binding))
  }
  let orderedPaths = [
    "kcore/Sources/KCore $archpath",
    "tarwin-time/Sources/TarwinTime",
    "tarwin-sched/Sources/TarwinSched",
    "tarwin-object/Sources/TarwinObject",
    "tarwin-syscall/providers/Sources/TarwinObjectCalls",
    "tarwin-sync/Sources/TarwinSync",
    "tarwin-sync/Sources/TarwinSyncObjects",
    "tarwin-syscall/providers/Sources/TarwinSyncCalls",
    "tarwin-syscall/providers/Sources/TarwinKernelCalls",
    "tarwin-syscall/providers/Sources/TarwinCallKernel",
    "tarwin-mm/Sources/TarwinMM",
    "tarwin-boot/Sources/TarwinBoot",
    "../tessera/build/tarwin/Sources/TarwinBootstrap",
    "tarwin-security/Sources/TarwinSecurity",
    "tarwin-loader/Sources/TarwinLoader",
    "tarwin-security/random/Sources/TarwinRandomCore",
    "tarwin-security/random/Sources/TarwinKernelRandom",
    "tarwin-security/random/Sources/TarwinProcessKeys",
    "tarwin-security/random/Sources/TarwinRandomCalls",
    "tarwin-task/Sources/TarwinTaskCore",
    "tarwin-ipc/Sources/TarwinIPC",
    "tarwin-ipc/Sources/TarwinIPCChannels",
    "tarwin-syscall/channel-calls/Sources/TarwinChannelCalls",
    "tarwin-ipc/Sources/TarwinIPCObservers",
    "tarwin-hv/Sources/TarwinHV",
    "tarwin-hv/Sources/TarwinHVCalls",
    "tarwin-probe/Sources/TarwinProbe",
    "tarwin-probe/Sources/TarwinProbeEntries",
    "tarwin-probe/Sources/TarwinProbeSecurity",
    "tarwin-probe/probe-kernel/Sources/TarwinProbeKernel",
    "tarwin-probe/verified/Sources/TarwinProbeVerified",
    "tarwin-trace/Sources/TarwinTrace",
    "tarwin-trace/debug-image/Sources/TarwinDebugImage",
    "tarwin-device/Sources/TarwinIoCompletion",
    "tarwin-device/Sources/TarwinDevice",
    "tarwin-block/Sources/TarwinBlockWire",
    "tarwin-block/Sources/TarwinBlock",
    "tarwin-net/Sources/TarwinNetWire",
    "tarwin-net/Sources/TarwinNet",
    "tarwin-gpu/Sources/TarwinGPU",
    "tarwin-power/Sources/TarwinPower",
    "trfs/Sources/TarwinFsWire",
    "trfs/Sources/TRFS",
  ]
  var previous = script.startIndex
  for path in orderedPaths {
    guard let range = script.range(of: path) else {
      Issue.record("missing compile-gate module path: \(path)")
      continue
    }
    #expect(range.lowerBound >= previous, Comment(rawValue: "out of dependency order: \(path)"))
    previous = range.lowerBound
  }

  // tarboot is separate from the kernel linkage layers but is still kernel-profile
  // freestanding code. Because its loader half is a subdirectory, the gate must
  // compile both globs as one module after TarwinBoot rather than dropping it
  // into the generic one-directory loop.
  let tarwinBootOrder = script.range(of: "tarwin-boot/Sources/TarwinBoot")
  let tarbootOrder = script.range(of: "tarboot/Sources/Tarboot/*.swift")
  #expect(tarwinBootOrder != nil)
  #expect(tarbootOrder != nil)
  if let tarwinBootOrder, let tarbootOrder {
    #expect(tarbootOrder.lowerBound > tarwinBootOrder.lowerBound)
  }
  #expect(script.contains("tarboot/Sources/Tarboot/BootLoader/*.swift"))
  #expect(script.contains("-module-name Tarboot"))
  #expect(script.contains("TARBOOT_EFI_PE_COFF"))

  // The guest's exact limit search is compiled from the one shared source
  // rather than copied into GuestCases, because host behavioral tests and the
  // freestanding evidence generator must measure the same boundary algorithm.
  let guestScript = try String(
    contentsOf: scriptURL.deletingLastPathComponent().appendingPathComponent("guest/build.sh"),
    encoding: .utf8)
  #expect(guestScript.contains("../Sources/LimitSearch/*.swift"))

  // Signed native-probe evidence must enter the production verified
  // integration rather than a hook-local dispatcher/meter approximation. The
  // guest therefore compiles the probe object kernel and the verified machine
  // integration, and the native case binds exact-population instruction-meter
  // evidence to `meteredHit`. Pre-entry meter refusals are not invisible
  // composition failures: the target evidence must count them at the armed
  // hook point.
  #expect(guestScript.contains("tarwin-probe/probe-kernel/Sources/TarwinProbeKernel"))
  #expect(guestScript.contains("$root/$path/Sandbox.swift"))
  #expect(guestScript.contains("$root/$path/Machine.swift"))
  #expect(guestScript.contains("$root/$path/Integration.swift"))
  let probesNative = try String(
    contentsOf: scriptURL.deletingLastPathComponent()
      .appendingPathComponent("guest/Sources/GuestCases/ProbesNative.swift"), encoding: .utf8)
  #expect(probesNative.contains("VerifiedProbeKernelIntegration"))
  #expect(probesNative.contains("ProbeInstructionMeterSource"))
  #expect(probesNative.contains("integration.meteredHit"))
  #expect(probesNative.contains("hookPoint.pointee.failureCount == 2"))
  #expect(probesNative.contains("armed(cpus: 0)"))
  #expect(probesNative.contains("armed(cpus: kernelCpus - 1)"))
  #expect(
    probesNative.contains("completed instruction-meter evidence admits only the exact CPU population"))

  // PR-053's filter lookup evidence is exact on target as well as at the
  // object boundary: each compiled filter declares its shared lookup map and
  // a per-CPU array in manifest order, the probe sources read the hit CPU's
  // copy, and the native cases rewrite every fixed kernel CPU's copy in turn
  // rather than proving only that CPU zero differs from CPU one.
  #expect(
    guestScript.contains(
      #"probe_image guard packet "$here/probes/guard.swift" --map array:4:8 --map percpu:4:8"#))
  #expect(
    guestScript.contains(
      #"probe_image deliver endpoint "$here/probes/deliver.swift" --map hash:8:24 --map percpu:4:8"#))
  let packetProbe = try String(
    contentsOf: scriptURL.deletingLastPathComponent()
      .appendingPathComponent("guest/probes/guard.swift"), encoding: .utf8)
  let endpointProbe = try String(
    contentsOf: scriptURL.deletingLastPathComponent()
      .appendingPathComponent("guest/probes/deliver.swift"), encoding: .utf8)
  #expect(packetProbe.contains("let localPolicy = ProbeArrayMap(1)"))
  #expect(
    packetProbe.contains("if localPolicy.load(1) != 0 && proto == filteredProtocol { return .drop }"))
  #expect(endpointProbe.contains("let localPolicy = ProbeArrayMap(1)"))
  #expect(endpointProbe.contains("if localPolicy.load(1) == 0 { return .drop }"))
  #expect(
    probesNative.contains("the compiled filter reads the per-CPU lookup copy of the CPU it runs on"))
  #expect(probesNative.contains("everyCpuCopyExact"))
  #expect(probesNative.contains("policy.setLocalPolicy(0, cpu: selected)"))
  #expect(probesNative.contains("verdict(proto: 17, port: 80, cpu: selected) != pass"))
  #expect(probesNative.contains("initialLocalPolicyDistinct && cpu0Withheld && cpu1Delivered"))

  // The target measurement behind probe.trivial-ns is the statistic sealed
  // into the physical performance definitions: seven interleaved repetitions
  // of 4,096 hits, with rounds, repetitions and the resulting hit-overhead
  // figure explicit in the capture. A guest that silently changes the shape
  // must fail wiring rather than produce incompatible performance evidence.
  #expect(probesNative.contains("private let overheadRounds: UInt64 = 4096"))
  #expect(probesNative.contains("private let overheadRepetitions: UInt64 = 7"))
  #expect(probesNative.contains(#"figures.note("rounds", overheadRounds)"#))
  #expect(probesNative.contains(#"figures.note("repetitions", overheadRepetitions)"#))
  // The verified-cost figure is not decoration: the physical controller
  // cross-checks it as one consistent value across the ten-trial series
  // because one collection measures one signed probe image. A guest that
  // drops or renames the row must fail wiring here rather than produce
  // performance evidence the controller cannot machine-check.
  #expect(probesNative.contains(#"figures.note("verified-worst-case-instructions", result.cost)"#))
  #expect(probesNative.contains("while repetition < overheadRepetitions"))
  #expect(probesNative.contains("point.pointee.observe(\n          cpu: 0,"))
  #expect(probesNative.contains(#"figures.note("unarmed-total-nanoseconds", result.unarmedBest)"#))
  #expect(probesNative.contains(#"figures.note("armed-total-nanoseconds", result.armedBest)"#))
  #expect(probesNative.contains("hit-overhead-nanoseconds"))
  // The statistic's seven samples are repetitions, so the raw capture must
  // retain both round totals of every repetition rather than only the best
  // derived pair. The clock start/end rows are the controller's machine
  // evidence that those pairs really alternated: wiring must retain the
  // storage, measurement handoff and exact row names rather than emitting
  // totals as an unsupported interleaving claim. The shared fixed figure
  // buffer is part of that contract too: the probe emits fifty rows (eight
  // shape/best rows plus six clock/total rows for each repetition), so a
  // smaller silent-truncating buffer would make otherwise correct target
  // execution produce incomplete performance evidence.
  let behaviorHealth = try String(
    contentsOf: scriptURL.deletingLastPathComponent()
      .appendingPathComponent("guest/Sources/GuestCases/BehaviorHealth.swift"), encoding: .utf8)
  #expect(behaviorHealth.contains("InlineArray<50, StaticString>(repeating: \"\")"))
  #expect(behaviorHealth.contains("InlineArray<50, UInt64>(repeating: 0)"))
  #expect(behaviorHealth.contains("guard count < 50 else"))
  #expect(behaviorHealth.contains("private(set) var overflowed = false"))
  #expect(behaviorHealth.contains("figureCaptureMeasured: true"))
  #expect(behaviorHealth.contains("figureCaptureComplete: !figures.overflowed"))
  #expect(behaviorHealth.contains("let figuresFailed = figureCaptureMeasured && !figureCaptureComplete"))
  #expect(behaviorHealth.contains("checks.failed || !heapRestored || figuresFailed"))
  #expect(behaviorHealth.contains("context.expect(figureCaptureComplete, \"every measured figure of the case was recorded\")"))
  let probeFigureNotes = probesNative.components(separatedBy: "figures.note(").count - 1
  #expect(probeFigureNotes == 50)
  let objectsAndIPC = try String(
    contentsOf: scriptURL.deletingLastPathComponent()
      .appendingPathComponent("guest/Sources/GuestCases/ObjectsAndIPC.swift"), encoding: .utf8)
  // Figure overflow is carried beside the health outcome and written directly
  // by the figure-aware runner, so fixing the probe capture must not enlarge
  // the shared fixed observation table or stack footprint of every case.
  #expect(objectsAndIPC.contains("InlineArray<96, StaticString>(repeating: \"\")"))
  #expect(objectsAndIPC.contains("InlineArray<96, Bool>(repeating: false)"))
  #expect(objectsAndIPC.contains("if count < 96"))
  #expect(probesNative.contains("var repetitionsMeasured: UInt64 = 0"))
  #expect(probesNative.contains("var positiveRoundTotals = true"))
  #expect(probesNative.contains("var unarmedTotals = InlineArray<7, UInt64>(repeating: 0)"))
  #expect(probesNative.contains("var armedTotals = InlineArray<7, UInt64>(repeating: 0)"))
  #expect(probesNative.contains("var unarmedStarts = InlineArray<7, UInt64>(repeating: 0)"))
  #expect(probesNative.contains("var unarmedEnds = InlineArray<7, UInt64>(repeating: 0)"))
  #expect(probesNative.contains("var armedStarts = InlineArray<7, UInt64>(repeating: 0)"))
  #expect(probesNative.contains("var armedEnds = InlineArray<7, UInt64>(repeating: 0)"))
  #expect(probesNative.contains("result.unarmedTotals[slot] = unarmed"))
  #expect(probesNative.contains("result.armedTotals[slot] = armed"))
  #expect(probesNative.contains("result.unarmedStarts[slot] = unarmedStart"))
  #expect(probesNative.contains("result.unarmedEnds[slot] = unarmedEnd"))
  #expect(probesNative.contains("result.armedStarts[slot] = armedStart"))
  #expect(probesNative.contains("result.armedEnds[slot] = armedEnd"))
  #expect(probesNative.contains("result.repetitionsMeasured == overheadRepetitions"))
  for repetition in 1...7 {
    #expect(
      probesNative.contains(
        "unarmed-repetition-\(repetition)-total-nanoseconds"),
      Comment(rawValue: "missing unarmed repetition \(repetition)"))
    #expect(
      probesNative.contains(
        "armed-repetition-\(repetition)-total-nanoseconds"),
      Comment(rawValue: "missing armed repetition \(repetition)"))
    for side in ["unarmed", "armed"] {
      for boundary in ["start", "end"] {
        #expect(
          probesNative.contains(
            "\(side)-repetition-\(repetition)-\(boundary)-nanoseconds"),
          Comment(rawValue: "missing \(side) \(boundary) repetition \(repetition)"))
      }
    }
  }

  // The guest frame registry must expose the generic Hypervisor mechanism
  // cases whose behavior vocabulary the controller already seals. Otherwise a
  // plan that names them receives no frame and reports incomplete rather than
  // executing the state machines on target.
  let guestCases = try String(
    contentsOf: scriptURL.deletingLastPathComponent()
      .appendingPathComponent("guest/Sources/GuestCases/Cases.swift"), encoding: .utf8)
  #expect(guestCases.contains("cases.append(contentsOf: hypervisorCases())"))
  let hypervisorCases = try String(
    contentsOf: scriptURL.deletingLastPathComponent()
      .appendingPathComponent("guest/Sources/GuestCases/Hypervisor.swift"), encoding: .utf8)
  for key in [
    "hv.access", "hv.creator-thread", "hv.cancel-running", "hv.timer-offset", "hv.dirty-log",
    "hv.map-protect-unmap", "hv.device-assignment",
  ] {
    #expect(hypervisorCases.contains("GuestCase(\"" + key + "\""), Comment(rawValue: key))
  }
  #expect(hypervisorCases.contains("health: \"tarwin-hypervisor-health\""))
  #expect(hypervisorCases.contains("hypervisorExitCases()"))

  // The exit-decoding, register-transfer and interrupt-routing mechanism
  // cases live beside the lifecycle cases so every architecture-independent
  // hypervisor decoder the controller seals has an on-target frame.
  let hypervisorExitCases = try String(
    contentsOf: scriptURL.deletingLastPathComponent()
      .appendingPathComponent("guest/Sources/GuestCases/HypervisorExits.swift"), encoding: .utf8)
  for key in [
    "hv.register-sets", "hv.interrupt-routing", "hv.remote-shootdown", "hv.exit.mmio", "hv.exit.hypercall",
    "hv.exit.system-register", "hv.exit.wait", "hv.exit.shutdown-reset",
  ] {
    #expect(hypervisorExitCases.contains("GuestCase(\"" + key + "\""), Comment(rawValue: key))
  }
  // `hv.timer-offset` has exactly one implementation in the inventory. A
  // second registration would be silent shadowing: the transcript must instead
  // fail that planned key rather than choose one registrant.
  #expect(
    hypervisorCases.components(separatedBy: "GuestCase(\"hv.timer-offset\"").count == 2)
  #expect(!hypervisorExitCases.contains("GuestCase(\"hv.timer-offset\""))
  let guestTranscript = try String(
    contentsOf: scriptURL.deletingLastPathComponent()
      .appendingPathComponent("guest/Sources/GuestSuite/Transcript.swift"), encoding: .utf8)
  #expect(guestTranscript.contains("FAILED duplicate guest-case registration"))
  #expect(guestTranscript.contains("registrations > 1"))

  // Host-suite identifiers are the same kind of capability name. A duplicate
  // registration corrupts the inventory, so non-list invocations must refuse
  // selection instead of silently running the first registrant.
  let hostRegistry = try String(
    contentsOf: scriptURL.deletingLastPathComponent()
      .appendingPathComponent("Sources/HostSuites/Registry.swift"), encoding: .utf8)
  let hostRunner = try String(
    contentsOf: scriptURL.deletingLastPathComponent()
      .appendingPathComponent("Sources/HostSuites/Runner.swift"), encoding: .utf8)
  #expect(hostRegistry.contains("hostSuiteDuplicateEntryIDs"))
  #expect(hostRunner.contains("hostSuiteDuplicateEntryIDs(registry)"))
  #expect(hostRunner.contains("duplicate host-suite entries:"))

  // Probe authority is exact on target, not just in host object-boundary
  // tests: a filter needs Network, while Network supplied to an observing
  // hook is refusal evidence rather than an extra capability.
  let probeCases = try String(
    contentsOf: scriptURL.deletingLastPathComponent()
      .appendingPathComponent("guest/Sources/GuestCases/Probes.swift"), encoding: .utf8)
  #expect(probeCases.contains("without the Network resource no packet or endpoint filter attaches"))
  #expect(probeCases.contains("network authority supplied to an observing hook does not attach"))
  #expect(probeCases.contains("spuriousNetwork"))

  // The native wire carries that authority shape explicitly end to end: the
  // library sends eight words, the kernel decoder accepts exactly eight, and
  // the object boundary rejects a missing filter authority or a spurious
  // observing-hook authority before image bytes are copied.
  let nativeProbes = try String(
    contentsOf: scriptURL.deletingLastPathComponent()
      .deletingLastPathComponent()
      .appendingPathComponent("libtessera/Sources/LibTesseraNative/Probes.swift"), encoding: .utf8)
  let probeAttachCalls = try String(
    contentsOf: scriptURL.deletingLastPathComponent()
      .deletingLastPathComponent()
      .appendingPathComponent("tarwin-probe/probe-kernel/Sources/TarwinProbeKernel/ProbeAttachCalls.swift"),
    encoding: .utf8)
  let kernelProbeContext = try String(
    contentsOf: scriptURL.deletingLastPathComponent()
      .deletingLastPathComponent()
      .appendingPathComponent("tarwin-probe/probe-kernel/Sources/TarwinProbeKernel/KernelProbeContext.swift"),
    encoding: .utf8)
  #expect(nativeProbes.contains("TarwinCall.probeAttach, count: 8"))
  #expect(nativeProbes.contains("filter == network.isValid"))
  #expect(nativeProbes.contains("network.raw"))
  #expect(probeAttachCalls.contains("number == TarwinCall.probeAttach ? 8 : nil"))
  #expect(probeAttachCalls.contains("network: words[7]"))
  #expect(kernelProbeContext.contains("probeHookUsesNetworkAuthority(family) == (network != 0)"))

  // The crash-report case must execute the transport's producer and canonical
  // crash-handler pump on target rather than only naming the acceptance key in
  // a plan. Otherwise corrupt or incomplete ring evidence would still score as
  // an implemented frame whose finite sequence never ran.
  let traceCases = try String(
    contentsOf: scriptURL.deletingLastPathComponent()
      .appendingPathComponent("guest/Sources/GuestCases/Trace.swift"), encoding: .utf8)
  #expect(traceCases.contains("GuestCase(\"trace.crash-report\""))
  #expect(traceCases.contains("CrashReportRingProducer"))
  #expect(traceCases.contains("CrashReportHandlerRing"))
  #expect(traceCases.contains("behavior: \"crash-report\""))
  #expect(traceCases.contains("crashValidationMatches"))

  // The simultaneous measurement must saturate the mechanism before any
  // actor probes one beyond it, and every probe must finish before release.
  // Without those happens-before edges an early probe can succeed while
  // another actor is still legitimately filling the mechanism, making a
  // correct kernel look overcommitted and leaking the extra admission.
  let limitEngine = try String(
    contentsOf: scriptURL.deletingLastPathComponent()
      .appendingPathComponent("guest/Sources/GuestCases/LimitEngine.swift"),
    encoding: .utf8)
  let admissionsBarrier = try #require(
    limitEngine.range(of: "while admissionsFinished.loadAcquire() < UInt32(actors)"))
  let beyondProbe = try #require(limitEngine.range(of: "let beyond = admit(1)"))
  let probeBarrier = try #require(
    limitEngine.range(of: "while probesFinished.loadAcquire() < UInt32(actors)"))
  let concurrentRelease = try #require(limitEngine.range(of: "var left = mine"))
  #expect(admissionsBarrier.lowerBound < beyondProbe.lowerBound)
  #expect(beyondProbe.lowerBound < probeBarrier.lowerBound)
  #expect(probeBarrier.lowerBound < concurrentRelease.lowerBound)

  for hosted in [
    "tarwin-task/Sources/TarwinTaskTransport",
    "tarwin-task/Sources/TarwinTaskHost",
    "trfs/Sources/TarwinReadOnlyFS",
    "trfs/Sources/TarwinFAT",
    "trfs/Sources/TarwinExFAT",
    "tvmm/Sources",
  ] {
    #expect(!script.contains(hosted), Comment(rawValue: "hosted module in kernel compile gate: \(hosted)"))
  }
}

// The package-local probe gate is the same complete compile evidence, not a
// stale partial shell duplicate. It builds the portable tool once in private
// scratch storage, both that build and the embedded compiler invocations
// inside the tool are admitted by the machine-wide queue, fake-compiler
// execution exercises success and failure matrices before the real gate, and
// independent target evidence is not hidden by the first module failure.
@Test func probeEmbeddedCompileGateRunsCompleteQueuedTool() throws {
  let conformance = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()  // AcceptanceTests
    .deletingLastPathComponent()  // tests
    .deletingLastPathComponent()  // conformance
  let tarwin = conformance.deletingLastPathComponent()
  let script = try String(
    contentsOf: tarwin.appendingPathComponent("tarwin-probe/probe-kernel/check-embedded.sh"),
    encoding: .utf8)
  #expect(script.contains(". \"$root/conformance/swiftq.sh\""))
  #expect(script.contains("tarwin_conformance_compile swift build"))
  #expect(script.contains("--package-path \"$root/tarwin-probe/probe-kernel/embedded-check\""))
  #expect(script.contains("--scratch-path \"$out/build\""))
  #expect(script.contains("--product tarwin-probe-embedded-check"))
  #expect(script.contains("--show-bin-path"))
  #expect(script.contains(")/tarwin-probe-embedded-check\""))
  #expect(script.contains("-j 1"))
  #expect(script.contains("TARWIN_SWIFTQ=${TARWIN_SWIFTQ:-swiftq}"))
  #expect(script.contains("FAKE_PROBE_MODE=success"))
  #expect(script.contains("FAKE_PROBE_MODE=matrix"))
  #expect(script.contains("aarch64-none-none-elf:TarwinProbe"))
  #expect(script.contains("x86_64-unknown-none-elf:TarwinProbeEntries"))
  #expect(script.contains("riscv64-none-none-eabi:embedded-preflight"))
  #expect(script.contains("stopped before $target:$module"))
  #expect(!script.contains("compile_module"))

  let tool = try String(
    contentsOf: tarwin.appendingPathComponent(
      "tarwin-probe/probe-kernel/embedded-check/Sources/TarwinProbeEmbeddedCheck/EmbeddedCheck.swift"),
    encoding: .utf8)
  #expect(tool.contains("environment[\"TARWIN_SWIFTQ\"]"))
  #expect(tool.contains("swiftq is required for Swift compile invocations"))
  #expect(tool.contains("\"run\", compiler.path"))
  #expect(tool.contains("runQueuedCompiler"))
  #expect(tool.contains("failures.append(\"\\(target):\\(module.name)\")"))
  #expect(tool.contains("freestanding compile failed for"))
  #expect(!tool.contains("process.executableURL = compiler"))
  for module in [
    "TarwinProbeSecurity", "TarwinProbeEntries", "TarwinProbeKernel", "TarwinProbeVerified",
  ] {
    #expect(tool.contains("name: \"\(module)\""), Comment(rawValue: module))
  }
}

// Shared-machine discipline is part of the harness contract. Every Swift
// compile, build or test a conformance script starts goes through the
// machine-wide queue. Emulators, debuggers and already-built executables are
// ordinary child processes instead; the static check also keeps a bare full
// `swift test` from returning under the guise of a conformance check.
@Test func conformanceScriptsQueueSwiftWorkAndFilterTests() throws {
  let conformance = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()  // AcceptanceTests
    .deletingLastPathComponent()  // tests
    .deletingLastPathComponent()  // conformance
  let helper = try String(
    contentsOf: conformance.appendingPathComponent("swiftq.sh"), encoding: .utf8)
  #expect(helper.contains("command -v swiftq"))
  #expect(helper.contains("\"$tarwin_conformance_queue\" run \"$@\""))
  #expect(helper.contains("TARWIN_SWIFTQ"))

  let enumerator = FileManager.default.enumerator(
    at: conformance, includingPropertiesForKeys: nil)!
  var scripts: [String] = []
  for case let url as URL in enumerator {
    let path = url.path
    if url.lastPathComponent == ".build" { enumerator.skipDescendants(); continue }
    if url.pathExtension == "sh" { scripts.append(path) }
  }
  for required in [
    "check-embedded.sh", "guest/build.sh", "hosted-e2e/check.sh", "e2e/run.sh",
  ] {
    #expect(scripts.contains(conformance.path + "/" + required), Comment(rawValue: required))
  }
  for path in scripts {
    let name = path.replacingOccurrences(of: conformance.path + "/", with: "")
    let text = try String(contentsOf: URL(fileURLWithPath: path), encoding: .utf8)
    #expect(!text.contains("/home/"), Comment(rawValue: name))
    #expect(!text.contains("/Users/"), Comment(rawValue: name))
    let logicalText = text.replacingOccurrences(of: "\\\n", with: " ")
    for line in logicalText.components(separatedBy: .newlines) {
      let trimmed = line.trimmingCharacters(in: .whitespaces)
      guard !trimmed.isEmpty, !trimmed.hasPrefix("#") else { continue }
      if trimmed.contains("swift test") || trimmed.contains("swift build")
        || trimmed.contains("make-system-image.swift")
      {
        #expect(
          trimmed.contains("tarwin_conformance_compile"),
          Comment(rawValue: "Swift invocation outside the compile boundary in \(name): \(trimmed)"))
      }
      if let helper = trimmed.range(of: "tarwin_conformance_swiftq")
        ?? trimmed.range(of: "tarwin_conformance_compile")
      {
        // The queue entry point is a shell function in the same script, not an
        // executable. Putting it behind nice, env or timeout makes the shell
        // look for a nonexistent external command before any compile is
        // queued, so the validation can never run.
        let beforeHelper = trimmed[..<helper.lowerBound]
        for launcher in ["nice ", "env ", "timeout "] {
          #expect(
            !beforeHelper.contains(launcher),
            Comment(rawValue: "external launcher before shell queue function in \(name): \(trimmed)"))
        }
      }
      if trimmed.contains("StageTwoHarness/run.sh") || trimmed.contains("VMXStageTwoProbe/bochs.sh") {
        // These owner harnesses compile their freestanding Swift probes inside
        // the same script that boots them. A direct shell invocation would
        // bypass the machine-wide compile queue, so the whole diagnostic is
        // submitted as one queued job.
        #expect(
          trimmed.contains("tarwin_conformance_swiftq"),
          Comment(rawValue: "unqueued compile-bearing harness in \(name): \(trimmed)"))
      }
      if trimmed.contains("swift test") {
        #expect(trimmed.contains("--filter"), Comment(rawValue: "\(name): \(trimmed)"))
        #expect(trimmed.contains("-j 2"), Comment(rawValue: "\(name): \(trimmed)"))
      }
      if trimmed.contains("swift build"), !trimmed.contains("--show-bin-path") {
        #expect(trimmed.contains("-j 2"), Comment(rawValue: "\(name): \(trimmed)"))
      }
    }
  }

  // The helper is visible through the root scripts that compile directly and
  // through the end-to-end toolchain every boot-validation script sources.
  for name in [
    "check-embedded.sh", "check-entry-assembly.sh", "check-guest-entry.sh", "check-metal-guest.sh",
    "check-metal-host.sh", "guest/build.sh", "guest/run-plan.sh", "hosted-e2e/check.sh",
  ] {
    let text = try String(
      contentsOf: conformance.appendingPathComponent(name), encoding: .utf8)
    #expect(text.contains("swiftq.sh"), Comment(rawValue: name))
  }
  let toolchain = try String(
    contentsOf: conformance.appendingPathComponent("e2e/toolchain.sh"), encoding: .utf8)
  #expect(toolchain.contains("../swiftq.sh"))
  #expect(toolchain.contains("tarwin_conformance_compile \"$swiftc\" \"$@\""))
}
