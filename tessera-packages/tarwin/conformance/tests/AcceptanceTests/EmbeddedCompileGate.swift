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
  #expect(script.contains("command -v nice"))
  #expect(script.contains("\"$nicecmd\" -n 10 \"$compiler\" \"$@\""))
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
    "tarwin-probe/Sources/TarwinProbeSecurity",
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

// Shared-machine discipline is part of the harness contract. These scripts
// compile Swift and boot emulators; an uncapped child can saturate the eight
// cores every agent shares. The static check also keeps a bare full `swift
// test` from returning under the guise of a conformance check.
@Test func conformanceScriptsCapMachineUseAndFilterTests() throws {
  let conformance = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()  // AcceptanceTests
    .deletingLastPathComponent()  // tests
    .deletingLastPathComponent()  // conformance
  let scripts = [
    "check-embedded.sh",
    "check-guest-entry.sh",
    "check-metal-guest.sh",
    "check-storage-guest.sh",
    "hosted-e2e/check.sh",
  ]
  for name in scripts {
    let text = try String(
      contentsOf: conformance.appendingPathComponent(name), encoding: .utf8)
    #expect(text.contains("command -v nice"), Comment(rawValue: name))
    #expect(text.contains("-n 10"), Comment(rawValue: name))
    #expect(!text.contains("/home/"), Comment(rawValue: name))
    #expect(!text.contains("/Users/"), Comment(rawValue: name))
    for line in text.components(separatedBy: .newlines) {
      let trimmed = line.trimmingCharacters(in: .whitespaces)
      guard !trimmed.isEmpty, !trimmed.hasPrefix("#") else { continue }
      if trimmed.contains("swift test") {
        #expect(trimmed.contains("--filter"), Comment(rawValue: "\(name): \(trimmed)"))
        #expect(trimmed.contains("-j 2"), Comment(rawValue: "\(name): \(trimmed)"))
        #expect(trimmed.contains("$nicecmd"), Comment(rawValue: "\(name): \(trimmed)"))
      }
      if trimmed.contains("swift build"), !trimmed.contains("--show-bin-path") {
        #expect(trimmed.contains("-j 2"), Comment(rawValue: "\(name): \(trimmed)"))
        #expect(trimmed.contains("$nicecmd"), Comment(rawValue: "\(name): \(trimmed)"))
      }
      if trimmed.contains("StageTwoHarness/run.sh") || trimmed.contains("VMXStageTwoProbe/bochs.sh")
        || trimmed.contains("make-system-image.swift")
      {
        #expect(trimmed.contains("$nicecmd"), Comment(rawValue: "\(name): \(trimmed)"))
      }
    }
  }
}
