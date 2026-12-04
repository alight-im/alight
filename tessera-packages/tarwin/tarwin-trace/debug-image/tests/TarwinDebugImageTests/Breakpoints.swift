import Synchronization
import Testing

@testable import TarwinDebugImage

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

private func breakpointNanoseconds() -> UInt64 {
  var time = timespec()
  clock_gettime(CLOCK_MONOTONIC, &time)
  return UInt64(time.tv_sec) &* 1_000_000_000 &+ UInt64(time.tv_nsec)
}

/// Kernel memory as a breakpoint table's accessors see it, with a table
/// over storage of its own.
private final class BreakpointRig {
  var memory: [UInt8]
  let base: UInt64
  let region: UnsafeMutableRawPointer
  var table: DebugBreakpointTable
  /// Where memory that refuses writes begins; nil refuses none.
  var readOnlyFrom: UInt64? = nil

  init(architecture: DebugTargetArchitecture, breakpoints: UInt32, bytes: Int, base: UInt64 = 0x8000_0000) {
    var generator = SystemRandomNumberGenerator()
    memory = (0..<bytes).map { _ in UInt8.random(in: 0...255, using: &generator) }
    self.base = base
    let needed = DebugBreakpointTable.regionBytes(breakpoints: breakpoints)!
    region = .allocate(byteCount: Int(needed), alignment: 8)
    table = DebugBreakpointTable(
      region: region, bytes: needed, breakpoints: breakpoints, architecture: architecture)!
  }
  deinit { region.deallocate() }

  func read(_ address: UInt64) -> UInt8? {
    guard address >= base, address - base < UInt64(memory.count) else { return nil }
    return memory[Int(address - base)]
  }
  func write(_ address: UInt64, _ byte: UInt8) -> Bool {
    guard address >= base, address - base < UInt64(memory.count) else { return false }
    if let readOnlyFrom, address >= readOnlyFrom { return false }
    memory[Int(address - base)] = byte
    return true
  }
  func set(_ address: UInt64, _ kind: UInt64) -> Bool {
    table.set(address: address, kind: kind, read: read, write: write)
  }
  func clear(_ address: UInt64, _ kind: UInt64) -> Bool {
    table.clear(address: address, kind: kind, write: write)
  }
  var count: UInt32 { table.count }
  func trapped(_ programCounter: UInt64) -> UInt64? { table.trapped(programCounter: programCounter) }
  func contains(_ address: UInt64) -> Bool { table.contains(address) }
  func originalByte(_ address: UInt64) -> UInt8? { table.originalByte(at: address) }
  func writeByte(_ address: UInt64, _ byte: UInt8) -> Bool {
    table.writeByte(address, byte, memory: write)
  }
  func clearAll() -> Bool { table.clearAll(write: write) }
  func setForgetting(_ address: UInt64, _ kind: UInt64) -> Bool {
    table.set(address: address, kind: kind, read: read, write: { _, _ in true })
  }
  /// Memory as the debugger is shown it.
  func shown() -> [UInt8] {
    (0..<memory.count).map { table.readByte(base + UInt64($0), memory: read)! }
  }
}

private func kinds(_ architecture: DebugTargetArchitecture) -> [UInt64] {
  switch architecture {
  case .aarch64: return [4]
  case .x64: return [1]
  case .rv64: return [2, 4]
  }
}

@Test(arguments: [DebugTargetArchitecture.aarch64, .x64, .rv64])
func aBreakpointReplacesAnInstructionAndTheDebuggerStillSeesIt(
  architecture: DebugTargetArchitecture
) {
  for kind in kinds(architecture) {
    let rig = BreakpointRig(architecture: architecture, breakpoints: 8, bytes: 64)
    let before = rig.memory
    let address = rig.base + 16
    #expect(rig.set(address, kind))
    #expect(rig.count == 1)
    // The processor finds other bytes at the instruction, and only there.
    let length = Int(kind)
    #expect(Array(rig.memory[16..<16 + length]) != Array(before[16..<16 + length]))
    #expect(Array(rig.memory[..<16]) == Array(before[..<16]))
    #expect(Array(rig.memory[(16 + length)...]) == Array(before[(16 + length)...]))
    // The debugger reads the kernel's own bytes.
    #expect(rig.shown() == before)
    // Asked again, it is still one breakpoint.
    #expect(rig.set(address, kind))
    #expect(rig.count == 1)
    // The trap it causes is recognised from the program counter reported.
    let reported = architecture == .x64 ? address + 1 : address
    #expect(rig.trapped(reported) == address)
    #expect(rig.trapped(reported + 8) == nil)

    #expect(rig.clear(address, kind))
    #expect(rig.memory == before)
    #expect(rig.count == 0)
    #expect(rig.trapped(reported) == nil)
    #expect(!rig.clear(address, kind))
  }
}

@Test(arguments: [DebugTargetArchitecture.aarch64, .x64, .rv64])
func aWriteUnderABreakpointIsWhatClearingItPutsBack(architecture: DebugTargetArchitecture) {
  let kind = kinds(architecture)[0]
  let rig = BreakpointRig(architecture: architecture, breakpoints: 4, bytes: 32)
  let address = rig.base + 8
  #expect(rig.set(address, kind))
  let planted = rig.memory
  var expected = rig.shown()
  // The debugger writes across the breakpoint and its neighbours.
  for offset in 6..<(8 + Int(kind) + 2) {
    let byte = UInt8(truncatingIfNeeded: 0xa0 + offset)
    #expect(rig.writeByte(rig.base + UInt64(offset), byte))
    expected[offset] = byte
  }
  #expect(rig.shown() == expected)
  // The break instruction is still what the processor executes.
  #expect(Array(rig.memory[8..<8 + Int(kind)]) == Array(planted[8..<8 + Int(kind)]))
  #expect(rig.clear(address, kind))
  #expect(rig.memory == expected)
}

@Test(arguments: [DebugTargetArchitecture.aarch64, .x64, .rv64])
func aBreakpointThatCannotBeSetLeavesMemoryAsItWas(architecture: DebugTargetArchitecture) {
  for kind in kinds(architecture) {
    let rig = BreakpointRig(architecture: architecture, breakpoints: 2, bytes: 32)
    let before = rig.memory
    // A kind the architecture has no break instruction for.
    #expect(!rig.set(rig.base + 8, 3))
    #expect(!rig.set(rig.base + 8, 0))
    // Memory that is not there, in whole or in part.
    #expect(!rig.set(rig.base + 4096, kind))
    if kind > 1 {
      #expect(!rig.set(rig.base + 32 - kind / 2, kind))
      #expect(!rig.set(UInt64.max - 1, kind))
    }
    // Memory whose writes are refused, at each byte in turn.
    for refusedAt in 0..<Int(kind) {
      rig.readOnlyFrom = rig.base + 8 + UInt64(refusedAt)
      #expect(!rig.set(rig.base + 8, kind))
      rig.readOnlyFrom = nil
      #expect(rig.memory == before)
    }
    // Memory that takes the write and does not keep it is not a breakpoint.
    #expect(rig.count == 0)
    #expect(
      !rig.setForgetting(rig.base + 8, kind))
    #expect(rig.count == 0)
    // A full table.
    #expect(rig.set(rig.base, kind))
    #expect(rig.set(rig.base + 8, kind))
    let full = rig.memory
    #expect(!rig.set(rig.base + 16, kind))
    #expect(rig.memory == full)
    // A breakpoint whose bytes cannot go back stays set.
    rig.readOnlyFrom = rig.base
    #expect(!rig.clear(rig.base, kind))
    #expect(rig.count == 2)
    rig.readOnlyFrom = nil
    #expect(rig.clearAll())
    #expect(rig.memory == before)
  }
}

@Test func breakpointsNeverShareBytes() {
  let rig = BreakpointRig(architecture: .rv64, breakpoints: 8, bytes: 64)
  let before = rig.memory
  #expect(rig.set(rig.base + 8, 4))
  // Inside it, across its start, across its end, and the other kind there.
  #expect(!rig.set(rig.base + 10, 2))
  #expect(!rig.set(rig.base + 6, 4))
  #expect(!rig.set(rig.base + 10, 4))
  #expect(!rig.set(rig.base + 8, 2))
  // No instruction starts at an odd address.
  #expect(!rig.set(rig.base + 21, 2))
  // Its neighbours are free.
  #expect(rig.set(rig.base + 6, 2))
  #expect(rig.set(rig.base + 12, 2))
  #expect(rig.shown() == before)
  #expect(!rig.clear(rig.base + 8, 2))
  #expect(rig.clear(rig.base + 8, 4))
  #expect(rig.clearAll())
  #expect(rig.memory == before)

  let arm = BreakpointRig(architecture: .aarch64, breakpoints: 2, bytes: 32)
  #expect(!arm.set(arm.base + 6, 4))
  #expect(arm.count == 0)
}

@Test func aTableRefusesMemoryThatCannotHoldItsBreakpoints() {
  #expect(DebugBreakpointTable.regionBytes(breakpoints: 0) == nil)
  let needed = DebugBreakpointTable.regionBytes(breakpoints: 16)!
  let region = UnsafeMutableRawPointer.allocate(byteCount: Int(needed) + 8, alignment: 8)
  defer { region.deallocate() }
  func made(_ region: UnsafeMutableRawPointer, _ bytes: UInt64) -> Bool {
    DebugBreakpointTable(region: region, bytes: bytes, breakpoints: 16, architecture: .x64) != nil
  }
  #expect(made(region, needed))
  #expect(!made(region, needed - 1))
  #expect(!made(region + 1, needed))
}

/// Many breakpoints set, written under and cleared in random order agree
/// with a model at every turn: what the debugger is shown is memory without
/// breakpoints, and what the processor executes differs exactly where one is.
@Test(arguments: [DebugTargetArchitecture.aarch64, .x64, .rv64])
func aTableAgreesWithAModelThroughRandomChanges(architecture: DebugTargetArchitecture) {
  var generator = SystemRandomNumberGenerator()
  let rig = BreakpointRig(architecture: architecture, breakpoints: 192, bytes: 2048)
  var model = rig.memory
  var set: [UInt64: UInt64] = [:]
  func covered(_ offset: UInt64) -> Bool {
    (0..<UInt64(4)).contains { (back: UInt64) -> Bool in
      guard offset >= back, let kind = set[offset - back] else { return false }
      return kind > back
    }
  }
  for turn in 0..<6000 {
    let kind = kinds(architecture).randomElement(using: &generator)!
    let align: UInt64 = architecture == .aarch64 ? 4 : architecture == .rv64 ? 2 : 1
    let offset = UInt64.random(in: 0..<(2048 - 4), using: &generator) / align * align
    switch UInt8.random(in: 0..<4, using: &generator) {
    case 0, 1:
      let same = set[offset] == kind
      let free = (0..<kind).allSatisfy { !covered(offset + $0) }
      let expected = same || (set[offset] == nil && free && set.count < 192)
      #expect(rig.set(rig.base + offset, kind) == expected, "turn \(turn)")
      if expected { set[offset] = kind }
    case 2:
      let expected = set[offset] == kind
      #expect(rig.clear(rig.base + offset, kind) == expected, "turn \(turn)")
      if expected { set[offset] = nil }
    default:
      let byte = UInt8.random(in: 0...255, using: &generator)
      #expect(rig.writeByte(rig.base + offset, byte))
      model[Int(offset)] = byte
    }
    #expect(rig.count == UInt32(set.count))
    if turn % 97 == 0 {
      #expect(rig.shown() == model, "turn \(turn)")
      for offset in 0..<UInt64(2048) where !covered(offset) {
        #expect(rig.memory[Int(offset)] == model[Int(offset)])
      }
      for (offset, _) in set {
        #expect(rig.contains(rig.base + offset))
      }
    }
  }
  #expect(rig.clearAll())
  #expect(rig.memory == model)
  #expect(rig.count == 0)
}

/// Scale benchmark: setting, finding and clearing a breakpoint, and the
/// lookups under a memory read, cost the same with a full table of 65,536
/// as with sixteen.
@Test func breakpointCostDoesNotGrowWithTheNumberSet() {
  var perOperation: [Double] = []
  var report = ""
  for breakpoints in [16, 1024, 65536] as [UInt32] {
    let rig = BreakpointRig(architecture: .aarch64, breakpoints: breakpoints, bytes: Int(breakpoints) * 8)
    let before = rig.memory
    var address = rig.base
    for _ in 0..<(breakpoints - 1) {
      #expect(rig.set(address, 4))
      address += 8
    }
    let rounds = 200_000
    var found = 0
    let start = breakpointNanoseconds()
    for round in 0..<rounds {
      let probe = rig.base + UInt64(round % Int(breakpoints)) * 8
      if rig.set(address, 4) { found += 1 }
      if rig.trapped(probe) != nil { found += 1 }
      if rig.originalByte(probe + 5) == nil { found += 1 }
      if rig.clear(address, 4) { found += 1 }
    }
    let elapsed = breakpointNanoseconds() - start
    #expect(found >= rounds * 3)
    #expect(rig.clearAll())
    #expect(rig.memory == before)
    perOperation.append(Double(elapsed) / Double(rounds))
    report += "\n  \(breakpoints) breakpoints: \(elapsed / UInt64(rounds)) ns per set, two lookups and clear"
  }
  print("debugger breakpoint table:" + report)
  if let first = perOperation.first, let worst = perOperation.max() {
    // Generous against a shared machine and a colder cache; a scan of the
    // table would show as a multiple in the thousands.
    #expect(worst < first * 8)
  }
}
