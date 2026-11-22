import Testing

@testable import TVMM

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

/// The kernel's side of the x64 register contract, as far as an entry
/// depends on it: the system state is admitted only in a form the processor
/// would enter, and a program counter is admitted only if the mode the vCPU
/// is in can execute there.
private final class X64ModelHypervisor: TvmmHypervisorPort {
  var integers = [UInt64](repeating: 0, count: 16)
  var program: [UInt64] = [0xfff0, 2]
  var system: [UInt64] = {
    // Real mode after reset.
    var words = [UInt64](repeating: 0, count: 24)
    words[0] = 0x6000_0010
    words[8] = 0xf000 | 0x9b << 16 | 0xffff << 32
    words[8 + 12] = 0x8b << 16 | 0xffff << 32
    return words
  }()
  var calls: [UInt64] = []
  var failSet: UInt64?
  var runs = 0

  var longMode: Bool { system[3] >> 10 & 1 != 0 && system[8] >> 25 & 1 != 0 }

  private func enterable(_ words: [UInt64]) -> Bool {
    let cr0 = words[0], cr4 = words[2], efer = words[3]
    let paging = cr0 >> 31 & 1 != 0
    let active = efer >> 10 & 1 != 0
    guard !paging || cr0 & 1 != 0, active == (efer >> 8 & 1 != 0 && paging),
      !active || cr4 >> 5 & 1 != 0
    else { return false }
    let code = words[8] >> 16 & 0xffff, task = words[8 + 12] >> 16 & 0xffff
    guard code & 0x98 == 0x98, task & 0x80 != 0, task & 0x1f == 0xb || (!active && task & 0x1f == 3)
    else { return false }
    // 64-bit code only in long mode, and never also default-32.
    if code >> 9 & 1 != 0 { guard active, code >> 10 & 1 == 0 else { return false } }
    return true
  }

  func registers(cpu: UInt64, set: UInt64, into words: UnsafeMutableBufferPointer<UInt64>)
    -> Bool
  {
    let source: [UInt64]
    switch set {
    case 0: source = integers
    case 3: source = system
    default: return false
    }
    guard words.count == source.count else { return false }
    for i in words.indices { words[i] = source[i] }
    return true
  }

  func setRegisters(cpu: UInt64, set: UInt64, from words: UnsafeBufferPointer<UInt64>) -> Bool {
    calls.append(set)
    if failSet == set { return false }
    switch set {
    case 0:
      guard words.count == 16 else { return false }
      integers = Array(words)
    case 1:
      guard words.count == 2, longMode || words[0] <= 0xffff else { return false }
      program = Array(words)
    case 3:
      guard words.count == 24, enterable(Array(words)) else { return false }
      system = Array(words)
    default: return false
    }
    return true
  }

  func run(cpu: UInt64, exit words: UnsafeMutableBufferPointer<UInt64>) -> Bool {
    runs += 1
    for i in words.indices { words[i] = i == 0 ? 8 : 0 }
    return true
  }

  func requestExit(cpu: UInt64) -> Bool { true }
}

private var x64Tables: GuestAperture { GuestAperture(base: 0x20_0000, length: 0x10000) }
private var x64Kernel: GuestAperture { GuestAperture(base: 0x100_0000, length: 0x40_0000) }

@Test func nativeX64BootCpuEntersTheKernelInTheComposedLongModeState() throws {
  let environment = try #require(
    TvmmX64BootEnvironment.compose(tables: x64Tables, identity: [x64Kernel]))
  let hv = X64ModelHypervisor()
  let cpu = TvmmNativeCpu(architecture: .x64, handle: 4, index: 0, port: hv)
  let entry: UInt64 = 0x100_0140

  // No composed state, no entry: the reset state cannot run a 64-bit kernel.
  #expect(!cpu.prepareInitialBoot(entry: entry, state: .x64(rdi: 0x30_0000), system: nil))
  #expect(hv.calls.isEmpty && cpu.run() == nil)

  hv.integers[3] = 0xdead
  #expect(
    cpu.prepareInitialBoot(entry: entry, state: .x64(rdi: 0x30_0000), system: environment.system))
  // The kernel admitted the state and, in that mode, the 64-bit entry.
  #expect(hv.longMode && hv.program[0] == entry)
  // Interrupts disabled; the handoff in RDI; nothing stale elsewhere.
  #expect(hv.program[1] >> 9 & 1 == 0 && hv.integers[7] == 0x30_0000 && hv.integers[3] == 0)
  #expect(cpu.run()?.reason == .shutdown && hv.runs == 1)

  // A stopped vCPU's system state reads back for a snapshot and can be
  // restored into another vCPU.
  let saved = try #require(cpu.systemState())
  #expect(saved == environment.system)
  let restored = TvmmNativeCpu(architecture: .x64, handle: 5, index: 0, port: X64ModelHypervisor())
  #expect(restored.setSystemState(saved) && restored.systemState() == saved)
  // The other architectures have no such set.
  let arm = TvmmNativeCpu(architecture: .aarch64, handle: 6, index: 0, port: hv)
  #expect(arm.systemState() == nil && !arm.setSystemState(saved))
  #expect(!arm.prepareInitialBoot(entry: entry, state: .aarch64(x0: 0), system: saved))
}

@Test func nativeX64BootCpuDoesNotStartWhenTheKernelRefusesAnyPartOfTheEntry() throws {
  let environment = try #require(
    TvmmX64BootEnvironment.compose(tables: x64Tables, identity: [x64Kernel]))
  for refused: UInt64 in [3, 0, 1] {
    let hv = X64ModelHypervisor()
    let cpu = TvmmNativeCpu(architecture: .x64, handle: 4, index: 0, port: hv)
    hv.failSet = refused
    #expect(
      !cpu.prepareInitialBoot(
        entry: 0x100_0140, state: .x64(rdi: 0x30_0000), system: environment.system))
    #expect(!cpu.started && cpu.run() == nil && hv.runs == 0)
    // The refusal is not sticky: the same CPU boots once the call succeeds.
    hv.failSet = nil
    #expect(
      cpu.prepareInitialBoot(
        entry: 0x100_0140, state: .x64(rdi: 0x30_0000), system: environment.system))
    #expect(cpu.started && hv.program[0] == 0x100_0140 && hv.integers[7] == 0x30_0000)
  }

  // A state the processor would not enter is refused by the kernel, and the
  // CPU stays where it was.
  var broken = environment.system.words
  broken[3] = 0  // long-mode code segment without long mode
  let hv = X64ModelHypervisor()
  let cpu = TvmmNativeCpu(architecture: .x64, handle: 4, index: 0, port: hv)
  let state = try #require(TvmmX64SystemState(words: broken))
  #expect(!cpu.prepareInitialBoot(entry: 0x100_0140, state: .x64(rdi: 0), system: state))
  #expect(!hv.longMode && !cpu.started)
  #expect(TvmmX64SystemState(words: Array(broken.dropLast())) == nil)
}

@Test func x64EntryTablesRefuseWhatFourLevelTablesCannotIdentityMap() {
  #expect(TvmmX64BootEnvironment.compose(tables: x64Tables, identity: [x64Kernel]) != nil)
  // Unaligned, empty, wrapping, and above the lower canonical half.
  for bad in [
    GuestAperture(base: 0x100_0800, length: 0x1000), GuestAperture(base: 0x100_0000, length: 0),
    GuestAperture(base: UInt64.max - 0xfff, length: 0x2000),
    GuestAperture(base: 1 << 47, length: 0x1000),
  ] {
    #expect(TvmmX64BootEnvironment.compose(tables: x64Tables, identity: [bad]) == nil)
    #expect(TvmmX64BootEnvironment.compose(tables: bad, identity: [x64Kernel]) == nil)
  }
  // Overlapping and adjacent extents are one mapping, not a conflict.
  #expect(
    TvmmX64BootEnvironment.compose(
      tables: x64Tables,
      identity: [x64Kernel, GuestAperture(base: 0x120_0000, length: 0x40_0000), x64Kernel]) != nil)
}

private func x64BootNanoseconds() -> UInt64 {
  var time = timespec()
  clock_gettime(CLOCK_MONOTONIC, &time)
  return UInt64(time.tv_sec) &* 1_000_000_000 &+ UInt64(time.tv_nsec)
}

/// The tables cost what the edges of the loaded extents cost, not what the
/// images weigh or where RAM sits: a kernel sixteen times larger, placed
/// hundreds of gigabytes up, composes into the same small extent in the same
/// time, because its interior is large pages.
@Test func x64EntryTableCostDoesNotGrowWithImageSizeOrPlacement() {
  let batch = 20
  var times: [UInt64] = []
  var tableBytes: [Int] = []
  var start = x64BootNanoseconds()
  for iteration in 0..<(batch * 10) {
    let large = iteration >= batch * 5
    let base: UInt64 = large ? 0x60_0000_0000 : 0x4000_0000
    let kernel = GuestAperture(base: base + 0x1000, length: large ? 0x4000_0000 : 0x400_0000)
    let tables = GuestAperture(base: base + 0x8000_0000, length: 0x10000)
    let handoff = GuestAperture(base: base + 0x7000_0000, length: 0x4000)
    guard let environment = TvmmX64BootEnvironment.compose(
      tables: tables, identity: [kernel, handoff])
    else {
      Issue.record("entry tables did not fit")
      return
    }
    if iteration % (batch * 5) == 0 { tableBytes.append(environment.tableBytes.count) }
    if (iteration + 1) % batch == 0 {
      let end = x64BootNanoseconds()
      times.append(end - start)
      start = end
    }
  }
  let half = times.count / 2
  let early = times[..<half].sorted()[half / 2]
  let late = times[half...].sorted()[half / 2]
  print("x64 entry-table batch times (ns per \(batch)): \(times), bytes \(tableBytes)")
  #expect(tableBytes.count == 2 && tableBytes[1] <= tableBytes[0] + 4096)
  #expect(late <= max(early * 2, 20_000_000))
}
