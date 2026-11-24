#if os(Linux) && arch(x86_64)
import Foundation
import Glibc
import Testing

@testable import TVMM
@testable import TVMMHost
@testable import TVMMLinux

private let kvmAvailable: Bool = KvmCallGate() != nil

/// The processor flags a Linux guest's kernel reports, the guest made with
/// the given feature groups (nil: all the host has).
private func guestFlags(_ features: TvmmX64Features?, cpus: Int = 1) throws -> Set<Substring> {
  let kernel = try Data(contentsOf: URL(fileURLWithPath: try #require(linuxKernel)))
  let initrd = try Data(contentsOf: URL(fileURLWithPath: try #require(linuxInitrd)))
  var fromGuest: [Int32] = [0, 0]
  #expect(pipe(&fromGuest) == 0)
  final class Seen: @unchecked Sendable { var text = "" }
  let seen = Seen()
  let output = fromGuest[0]
  let reader = try #require(
    HostThread {
      var buffer = [UInt8](repeating: 0, count: 4096)
      while true {
        let count = read(output, &buffer, buffer.count)
        guard count > 0 else { return }
        seen.text += String(decoding: buffer[..<count], as: UTF8.self)
      }
    })
  var configuration = LinuxGuestConfiguration(kernel: [UInt8](kernel), memoryBytes: 256 << 20)
  configuration.cpus = cpus
  configuration.cpuFeatures = features
  configuration.initrd = [UInt8](initrd)
  configuration.commandLine = "console=hvc0 quiet panic=-1 tvmm.features"
  configuration.consoleOutput = fromGuest[1]
  let end = LinuxGuest.run(configuration)
  close(fromGuest[1])
  reader.join()
  close(fromGuest[0])
  #expect(end == .success(.shutdown))
  #expect(seen.text.contains("tvmm-guest-cpus:\(cpus):"))
  let marker = "tvmm-guest-cpu-flags:"
  let line = try #require(
    seen.text.split(whereSeparator: \.isNewline).first { $0.hasPrefix(marker) })
  return Set(line.dropFirst(marker.count).split(whereSeparator: { $0 == " " || $0 == ":" }))
}

/// The flags Linux gives each feature group's instructions.
private let groupFlags: [(TvmmX64Features, [Substring])] = [
  (.sse4, ["pni", "ssse3", "sse4_1", "sse4_2", "popcnt", "cx16"]),
  (.aes, ["aes", "pclmulqdq"]),
  (.avx, ["avx", "fma", "f16c"]),
  (.avx2, ["avx2", "bmi1", "bmi2", "movbe", "abm"]),
  (.avx512, ["avx512f", "avx512dq", "avx512bw", "avx512vl", "avx512cd"]),
  (.sha, ["sha_ni"]),
]

/// A Linux guest finds exactly the processor features its machine was
/// configured with (§24.2 "CPUs: ... feature selection", VM-052): every
/// group the host has when nothing is selected, and of a selection only
/// its groups, the base instruction set staying whatever is selected.
/// Needs the kernel image and initramfs of `tests/linux-guest`.
@Test(.enabled(if: kvmAvailable && linuxKernel != nil && linuxInitrd != nil))
func linuxGuestFindsTheProcessorFeaturesItsMachineSelects() throws {
  let gate = try #require(KvmCallGate())
  let host = TvmmX64Features(rawValue: gate.hostCpuFeatures)

  let everything = try guestFlags(nil)
  for (group, flags) in groupFlags where host.contains(group) {
    #expect(everything.isSuperset(of: flags), "\(group.rawValue)")
  }
  #expect(everything.contains("sse2") && everything.contains("lm"))

  // The widest vectors and what rests on them left out, the rest kept.
  let narrow = host.intersection([.sse4, .aes])
  let selected = try guestFlags(narrow, cpus: 2)
  for (group, flags) in groupFlags {
    if narrow.contains(group) {
      #expect(selected.isSuperset(of: flags), "\(group.rawValue)")
    } else {
      #expect(selected.isDisjoint(with: flags), "\(group.rawValue)")
    }
  }
  #expect(selected.contains("sse2") && selected.contains("lm"))
  // Encodings that need a withheld group go with it.
  #expect(selected.isDisjoint(with: ["vaes", "vpclmulqdq", "avx_vnni"]))

  // None at all: the base instruction set alone.
  let base = try guestFlags([])
  for (_, flags) in groupFlags { #expect(base.isDisjoint(with: flags)) }
  #expect(base.contains("sse2") && base.contains("lm"))
}

/// A machine is refused more processors than the host has, a feature
/// group the host lacks, and a group without the one it needs; the
/// hypervisor refuses the same create words itself.
@Test(.enabled(if: kvmAvailable && linuxKernel != nil))
func aMachineIsBoundToTheHostsProcessorsAndFeatures() throws {
  let gate = try #require(KvmCallGate())
  let kernel = try Data(contentsOf: URL(fileURLWithPath: try #require(linuxKernel)))
  func refused(_ change: (inout LinuxGuestConfiguration) -> Void) -> Bool {
    var configuration = LinuxGuestConfiguration(kernel: [UInt8](kernel), memoryBytes: 128 << 20)
    change(&configuration)
    if case .failure = LinuxGuest.run(configuration) { return true }
    return false
  }
  #expect(gate.hostCpuCount >= 1)
  #expect(refused { $0.cpus = gate.hostCpuCount + 1 })
  #expect(refused { $0.cpuFeatures = [.avx2] })
  let host = TvmmX64Features(rawValue: gate.hostCpuFeatures)
  let missing = TvmmX64Features.all.subtracting(host)
  if !missing.isEmpty {
    #expect(refused { $0.cpuFeatures = TvmmX64Features.all })
  }

  let calls = TvmmNativeHypervisor(gate: gate)
  func created(_ word: UInt64) -> Bool {
    let configuration = TvmmMachineConfiguration(
      architecture: .x64, addressBits: 48, cpuFeatures: word, nested: false,
      confidential: false)
    guard case .success(let machine) = calls.createMachine(configuration) else { return false }
    gate.close(handle: machine)
    return true
  }
  #expect(created(host.rawValue))
  #expect(created(0))
  #expect(!created(TvmmX64Features.avx2.rawValue))
  #expect(!created(1 << 40))
  if !missing.isEmpty { #expect(!created(TvmmX64Features.all.rawValue)) }
}

/// A run names the feature groups it gives its guest; a name that is no
/// group's selects nothing.
@Test
func aRunNamesTheFeatureGroupsOfItsGuest() throws {
  func named(_ extra: [String]) throws -> [String]? {
    let command = try parseCommandLine(
      ["run", "--instance", "i", "--vcpus", "1", "--memory-mib", "64", "--dir", "/tmp/i"] + extra)
    guard case .run(let spec) = command else {
      Issue.record("expected run")
      return nil
    }
    return spec.cpuFeatures
  }
  #expect(try named([]) == nil)
  #expect(TvmmX64Features(names: try #require(try named(["--cpu-features", "none"]))) == [])
  #expect(
    TvmmX64Features(names: try #require(try named(["--cpu-features", "sse4,avx"])))
      == [.sse4, .avx])
  #expect(TvmmX64Features(names: try #require(try named(["--cpu-features", "sse4,mmx9"]))) == nil)
}
#endif
