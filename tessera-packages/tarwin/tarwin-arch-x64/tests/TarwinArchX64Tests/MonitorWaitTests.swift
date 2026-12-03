import Testing

@testable import TarwinArchX64

private func capabilities(
  monitor: Bool = true, lines: (UInt32, UInt32) = (64, 64), ecx: UInt32 = 3, edx: UInt32 = 0
) -> X64MonitorWaitCapabilities {
  X64MonitorWaitCapabilities(
    cpuid1ECX: monitor ? 1 << 3 : 0, leaf5: (lines.0, lines.1, ecx, edx))
}

@Test func monitorWaitNeedsTheInstructionAndALineSize() {
  #expect(capabilities().usable)
  #expect(!capabilities(monitor: false).usable)
  // No line size reported: the wake word still gets a cache line.
  #expect(capabilities(lines: (0, 0)).usable)
  #expect(capabilities(lines: (0, 0)).wakeBlockBytes == 64)
  #expect(!capabilities(lines: (64, 96)).usable)
  #expect(!capabilities(lines: (128, 64)).usable)
  #expect(!capabilities(monitor: false).admits(.c1, delivery: .taken))
}

@Test func holdingTheInterruptPendingNeedsTheInterruptBreak() {
  // Extensions not enumerated, or enumerated without the interrupt break:
  // a CPU waiting with interrupts masked could never be woken by one.
  for ecx: UInt32 in [0, 1, 2] {
    #expect(capabilities(ecx: ecx).usable)
    #expect(!capabilities(ecx: ecx).interruptBreak)
    #expect(!capabilities(ecx: ecx).admits(.c1, delivery: .heldPending))
    #expect(capabilities(ecx: ecx).admits(.c1, delivery: .taken))
  }
  #expect(capabilities(ecx: 3).admits(.c1, delivery: .heldPending))
  // Sub-states are only meaningful when the extensions are enumerated.
  #expect(capabilities(ecx: 0, edx: 0x20).subStateCount(cState: 1) == 0)
}

@Test func hintsNameCStatesTheWayTheInstructionReadsThem() throws {
  #expect(X64IdleHint.c1.cState == 1)
  #expect(X64IdleHint.c1.subState == 0)
  let c6 = try #require(X64IdleHint(cState: 6, subState: 2))
  #expect(c6.cState == 6)
  #expect(c6.subState == 2)
  #expect(X64IdleHint(rawValue: c6.rawValue) == c6)
  let c0 = try #require(X64IdleHint(cState: 0, subState: 0))
  #expect(c0.cState == 0)
  #expect(c0 != .c1)
  #expect(X64IdleHint(cState: 1, subState: 0) == .c1)
  for cState in 0...15 {
    for subState in 0...15 {
      let hint = try #require(X64IdleHint(cState: cState, subState: subState))
      #expect(hint.cState == cState)
      #expect(hint.subState == subState)
      #expect(hint.rawValue <= 0xff)
    }
  }
  #expect(X64IdleHint(cState: 16, subState: 0) == nil)
  #expect(X64IdleHint(cState: -1, subState: 0) == nil)
  #expect(X64IdleHint(cState: 1, subState: 16) == nil)
  #expect(X64IdleHint(rawValue: 0x100) == nil)
}

@Test func onlyEnumeratedSubStatesAreAdmittedBeyondC1() throws {
  // C0: none, C1: two, C2: one, C3: none, C6: three.
  let some = capabilities(edx: 0x0300_0120)
  #expect(some.subStateCount(cState: 1) == 2)
  #expect(some.subStateCount(cState: 6) == 3)
  #expect(some.subStateCount(cState: 8) == 0)
  #expect(some.subStateCount(cState: -1) == 0)
  func hint(_ c: Int, _ s: Int) throws -> X64IdleHint {
    try #require(X64IdleHint(cState: c, subState: s))
  }
  #expect(some.admits(.c1, delivery: .heldPending))
  #expect(some.admits(try hint(1, 1), delivery: .heldPending))
  #expect(!some.admits(try hint(1, 2), delivery: .heldPending))
  #expect(some.admits(try hint(2, 0), delivery: .heldPending))
  #expect(!some.admits(try hint(2, 1), delivery: .heldPending))
  #expect(!some.admits(try hint(3, 0), delivery: .heldPending))
  #expect(some.admits(try hint(6, 2), delivery: .heldPending))
  #expect(!some.admits(try hint(6, 3), delivery: .heldPending))
  #expect(!some.admits(try hint(0, 0), delivery: .heldPending))
  // States past C7 have no enumeration.
  #expect(!some.admits(try hint(8, 0), delivery: .heldPending))
  #expect(!some.admits(try hint(15, 0), delivery: .heldPending))
  // A CPU that enumerates nothing still has the state MWAIT is defined with.
  let none = capabilities()
  #expect(none.admits(.c1, delivery: .heldPending))
  #expect(!none.admits(try hint(1, 1), delivery: .heldPending))
  #expect(!none.admits(try hint(2, 0), delivery: .heldPending))
}

@Test func deepStatesStopTheLocalTimerWithoutAnAlwaysRunningOne() throws {
  let c3 = try #require(X64IdleHint(cState: 3, subState: 0))
  let stops = X64IdleRetention(cpuid6EAX: 0, cpuid80000007EDX: 0)
  #expect(!stops.timerAlwaysRuns)
  #expect(!stops.counterAlwaysRuns)
  #expect(stops.stopsLocalTimer(c3))
  #expect(!stops.stopsLocalTimer(.c1))
  let runs = X64IdleRetention(cpuid6EAX: 1 << 2, cpuid80000007EDX: 1 << 8)
  #expect(runs.timerAlwaysRuns)
  #expect(runs.counterAlwaysRuns)
  #expect(!runs.stopsLocalTimer(c3))
}

@Test func wakeBlockCoversWholeMonitoredAndCacheLines() {
  #expect(capabilities().wakeBlockBytes == 64)
  #expect(capabilities(lines: (64, 128)).wakeBlockBytes == 128)
  #expect(capabilities(lines: (16, 32)).wakeBlockBytes == 64)
  let base: UInt64 = 0xffff_8000_0010_0000
  #expect(x64WakeBlockIsValid(address: base, bytes: 64, blockBytes: 64))
  #expect(x64WakeBlockIsValid(address: base + 128, bytes: 256, blockBytes: 128))
  #expect(!x64WakeBlockIsValid(address: base + 64, bytes: 128, blockBytes: 128))
  #expect(!x64WakeBlockIsValid(address: base + 8, bytes: 64, blockBytes: 64))
  #expect(!x64WakeBlockIsValid(address: base, bytes: 56, blockBytes: 64))
  // Lower half, non-canonical, and a block that would wrap.
  #expect(!x64WakeBlockIsValid(address: 0x10_0000, bytes: 64, blockBytes: 64))
  #expect(!x64WakeBlockIsValid(address: 0x8000_0000_0010_0000, bytes: 64, blockBytes: 64))
  #expect(!x64WakeBlockIsValid(address: 0xffff_ffff_ffff_ffc0, bytes: 128, blockBytes: 64))
}
