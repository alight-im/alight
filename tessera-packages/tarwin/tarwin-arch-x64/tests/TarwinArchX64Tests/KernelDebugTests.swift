import TarwinArchX64
import Testing

private let kernelBase = x64KernelHalfBase(la57: false)

/// A software model of DR7 matching, written from the architectural field
/// definitions rather than from the encoder under test.
private func modelDebugMatch(
  address: UInt64, control: UInt64, slot: Int,
  accessAddress: UInt64, bytes: UInt64, isStore: Bool, isExecute: Bool
) -> Bool {
  guard control & (UInt64(1) << (slot * 2)) != 0 else { return false }
  let rw = (control >> (16 + slot * 4)) & 3
  let length: UInt64 = 1 << ((control >> (18 + slot * 4)) & 3)
  if isExecute {
    guard rw == 0, length == 1 else { return false }
    return accessAddress == address
  }
  guard rw == 1 || rw == 3 else { return false }
  if rw == 1 && !isStore { return false }
  guard bytes != 0, accessAddress <= UInt64.max - (bytes - 1) else { return false }
  return accessAddress <= address + length - 1 && accessAddress + bytes - 1 >= address
}

@Test func kernelBreakpointMatchesKernelExecutionAtItsAddressOnly() throws {
  #expect(X64KernelBreakpoint(address: 0x1000) == nil)
  #expect(X64KernelBreakpoint(address: 0x0000_8000_0000_0000) == nil)
  let breakpoint = try #require(X64KernelBreakpoint(address: kernelBase + 0x12345))
  for slot in 0..<4 {
    let control = breakpoint.controlRegister(slot: slot)
    #expect(modelDebugMatch(
      address: breakpoint.valueRegister, control: control, slot: slot,
      accessAddress: kernelBase + 0x12345, bytes: 1, isStore: false, isExecute: true))
    for probe in [kernelBase + 0x12344, kernelBase + 0x12346] {
      #expect(!modelDebugMatch(
        address: breakpoint.valueRegister, control: control, slot: slot,
        accessAddress: probe, bytes: 1, isStore: false, isExecute: true))
    }
    // The execution encoding never reports a data access.
    #expect(!modelDebugMatch(
      address: breakpoint.valueRegister, control: control, slot: slot,
      accessAddress: kernelBase + 0x12345, bytes: 1, isStore: true, isExecute: false))
  }
  #expect(breakpoint.controlRegister(slot: -1) == 0)
  #expect(breakpoint.controlRegister(slot: 4) == 0)
}

@Test func kernelWatchpointReportsExactlyTheOverlappingAccesses() throws {
  for length in [UInt64(1), 2, 4, 8] {
    for access in [X64WatchedAccess.store, .any] {
      let address = kernelBase + 0x4000
      let watchpoint = try #require(
        X64KernelWatchpoint(address: address, length: length, access: access))
      for slot in 0..<4 {
        let control = watchpoint.controlRegister(slot: slot)
        for delta in UInt64(0)..<(length + 16) {
          let probe = address - 8 + delta
          for bytes in [UInt64(1), 2, 4, 8] {
            for isStore in [false, true] {
              let overlap = probe + bytes > address && probe < address + length
              let direction = access == .any || isStore
              #expect(modelDebugMatch(
                address: watchpoint.valueRegister, control: control, slot: slot,
                accessAddress: probe, bytes: bytes, isStore: isStore, isExecute: false)
                == (overlap && direction))
              #expect(watchpoint.matches(accessAddress: probe, bytes: bytes, isStore: isStore)
                == (overlap && direction))
            }
          }
        }
      }
    }
  }
}

@Test func kernelWatchpointRefusesRangesTheHardwareCannotExpress() {
  let base = kernelBase + 0x5000
  #expect(X64KernelWatchpoint(address: base + 1, length: 2, access: .store) == nil)
  #expect(X64KernelWatchpoint(address: base, length: 3, access: .store) == nil)
  #expect(X64KernelWatchpoint(address: base, length: 16, access: .store) == nil)
  #expect(X64KernelWatchpoint(address: 0x1000, length: 1, access: .store) == nil)
  #expect(X64KernelWatchpoint(address: .max, length: 2, access: .store) == nil)

  // Canonicality follows the paging mode rather than one hard-wired kernel
  // boundary: this is upper-half LA57 kernel memory but a noncanonical hole
  // in four-level paging.
  let la57Only: UInt64 = 0xff00_0000_0000_5000
  #expect(X64KernelWatchpoint(address: la57Only, length: 8, access: .store, la57: true) != nil)
  #expect(X64KernelWatchpoint(address: la57Only, length: 8, access: .store, la57: false) == nil)
  #expect(X64KernelBreakpoint(address: la57Only, la57: true) != nil)
  #expect(X64KernelBreakpoint(address: la57Only, la57: false) == nil)
}

@Test func debugSetSharesFourRegistersAcrossBreakpointsAndWatchpoints() throws {
  var set = X64KernelDebugSet()
  #expect(!set.isMatching)
  #expect(set.debugControl == 0)
  let breakpoints = try (0..<2).map {
    try #require(X64KernelBreakpoint(address: kernelBase + 0x1000 + UInt64($0) * 0x20))
  }
  let watchpoints = try (0..<3).map {
    try #require(X64KernelWatchpoint(
      address: kernelBase + 0x4000 + UInt64($0) * 8, length: 8, access: .store))
  }
  var outcomes = [
    set.insert(breakpoints[0]),
    set.insert(breakpoints[0]),
    set.insert(watchpoints[0]),
    set.insert(breakpoints[1]),
    set.insert(watchpoints[1]),
    set.insert(watchpoints[2]),
  ]
  let matchingAfterFilling = set.isMatching
  #expect(outcomes == [true, true, true, true, true, false])
  #expect(matchingAfterFilling)

  // A read/write watch of the same bytes is a different watchpoint, and a
  // write-only one cannot be removed by asking for it.
  let anyAccess = try #require(X64KernelWatchpoint(
    address: kernelBase + 0x4000, length: 8, access: .any))
  outcomes = [
    set.remove(anyAccess),
    set.remove(watchpoints[0]),
    set.insert(anyAccess),
    set.insert(watchpoints[0]),
    set.remove(anyAccess),
    set.insert(watchpoints[0]),
  ]
  #expect(outcomes == [false, true, true, false, true, true])

  var controls: [UInt64] = []
  for slot in 0..<4 {
    let registers = set.registers(slot)
    if registers.control != 0 { controls.append(registers.control) }
  }
  let combined = controls.reduce(0, |)
  let published = set.debugControl
  let low = set.registers(-1)
  let high = set.registers(4)
  #expect(controls.count == 4)
  #expect(published == combined)
  #expect(low == (0, 0))
  #expect(high == (0, 0))

  outcomes = []
  for breakpoint in breakpoints { outcomes.append(set.remove(breakpoint)) }
  outcomes.append(set.remove(watchpoints[0]))
  outcomes.append(set.remove(watchpoints[1]))
  let empty = !set.isMatching
  let emptyControl = set.debugControl
  #expect(outcomes == [true, true, true, true])
  #expect(empty)
  #expect(emptyControl == 0)
}

@Test func kernelDebugStatusPreservesSimultaneousEvidence() throws {
  var set = X64KernelDebugSet()
  let breakpointInsert = set.insert(try #require(
    X64KernelBreakpoint(address: kernelBase + 0x2000)))
  let watchpointInsert = set.insert(try #require(X64KernelWatchpoint(
    address: kernelBase + 0x6000, length: 4, access: .store)))
  #expect(breakpointInsert)
  #expect(watchpointInsert)

  // B0 and B1 together with BS: a step completed after the two register
  // conditions were also reported. Neither fact may erase the others.
  let status = X64KernelDebugStatus(
    rawValue: 0x1 | 0x2 | 1 << 14, control: set.debugControl)
  #expect(status.stepping)
  #expect(status.breakpointSlots == 1)
  #expect(status.watchpointSlots == 2)
  #expect(status.hasDebuggerEvidence)
  #expect(!status.unknown)

  // The unsupported I/O RW encoding is not silently called a watchpoint, and
  // an empty status is malformed evidence rather than a debugger stop.
  let ioControl = set.debugControl & ~(UInt64(0xf) << 20) | (2 << 20)
  let io = X64KernelDebugStatus(rawValue: 2, control: ioControl)
  #expect(io.watchpointSlots == 0)
  #expect(io.unknown)
  #expect(X64KernelDebugStatus(rawValue: 0, control: set.debugControl).unknown)
}

@Test func kernelDebugTrapClassificationStaysSeparateFromOrdinaryDispatch() {
  #expect(x64KernelDebugTrap(
    vector: UInt64(X64ExceptionVector.breakpoint.rawValue), fromUser: false, dr6: 0, dr7: 0)
    == .breakInstruction)
  guard case .debugException(let status)? = x64KernelDebugTrap(
    vector: UInt64(X64ExceptionVector.debug.rawValue), fromUser: false,
    dr6: 1 << 14, dr7: 0)
  else {
    Issue.record("missing debug exception classification")
    return
  }
  #expect(status.stepping)
  #expect(x64KernelDebugTrap(
    vector: UInt64(X64ExceptionVector.debug.rawValue), fromUser: true,
    dr6: 1 << 14, dr7: 0) == nil)
  #expect(x64KernelDebugTrap(
    vector: UInt64(X64ExceptionVector.pageFault.rawValue), fromUser: false,
    dr6: 1 << 14, dr7: 0) == nil)

  // In the release-image dispatch the same kernel evidence remains a panic;
  // classification is a debug-image addition, not a change to ordinary fault
  // handling.
  let copyFaults = X64ExpectedUserCopyFaults(
    load8Access: 0x1000, load8Fixup: 0x1010,
    store8Access: 0x1020, store8Fixup: 0x1030,
    copyinHeadAccess: 0x2000, copyinChunkAccess: 0x2010,
    copyinTailAccess: 0x2020, copyinFixup: 0x2040,
    copyoutHeadAccess: 0x3000, copyoutChunkAccess: 0x3010,
    copyoutTailAccess: 0x3020, copyoutFixup: 0x3040)
  #expect(x64ExceptionDisposition(
    vector: UInt64(X64ExceptionVector.debug.rawValue), errorCode: 0,
    instructionPointer: kernelBase, fromUser: false, copyFaults: copyFaults)
    == .kernelPanic)
}

private func withFrame(
  user: Bool, flags: UInt64 = 0x202, _ body: (inout X64TrapFrame) -> Void
) {
  let bytes = UnsafeMutableRawBufferPointer.allocate(
    byteCount: X64TrapLayout.allocationSize, alignment: X64TrapLayout.alignment)
  defer { bytes.deallocate() }
  bytes.initializeMemory(as: UInt8.self, repeating: 0)
  func store(_ offset: Int, _ value: UInt64) {
    bytes.baseAddress!.storeBytes(of: value, toByteOffset: offset, as: UInt64.self)
  }
  store(X64TrapLayout.fromUser, user ? 1 : 0)
  store(X64TrapLayout.rflags, flags)
  store(X64TrapLayout.rip, user ? 0x1_0000_0000 : kernelBase + 0x1000)
  store(X64TrapLayout.rsp, user ? 0x1_0000_1000 : kernelBase + 0x8000)
  store(X64TrapLayout.cs, user ? 0x1b : 0x08)
  store(X64TrapLayout.ss, user ? 0x23 : 0x10)
  guard var frame = X64TrapFrame(bytes: bytes) else {
    Issue.record("missing trap frame view")
    return
  }
  body(&frame)
}

@Test func debuggerWritesKeepTheFrameResumable() {
  withFrame(user: false, flags: 0x202 | 1 << 14) { frame in
    var outcomes: [Bool] = []
    for index in 0..<16 {
      let value = index == 7 ? kernelBase + 0x9000 : UInt64(index) + 100
      outcomes.append(frame.setDebuggerRegister(index, value, la57: false))
    }
    outcomes.append(frame.setDebuggerRegister(16, 1, la57: false))
    outcomes.append(frame.setDebuggerRegister(-1, 1, la57: false))
    let register0 = frame.integerRegister(0)
    let register7AfterRegisters = frame.integerRegister(7)
    #expect(outcomes == [Bool](repeating: true, count: 16) + [false, false])
    #expect(register0 == 100)
    #expect(register7AfterRegisters == kernelBase + 0x9000)

    outcomes = [
      frame.setDebuggerProgramCounter(kernelBase + 0x12345, la57: false),
      frame.setDebuggerProgramCounter(0x1000, la57: false),
      frame.setDebuggerStackPointer(kernelBase + 0xa001, la57: false),
      frame.setDebuggerStackPointer(0x0000_8000_0000_0000, la57: false),
    ]
    let programCounter = frame.instructionPointer
    let stackPointer = frame.integerRegister(7)
    #expect(outcomes == [true, false, true, false])
    #expect(programCounter == kernelBase + 0x12345)
    #expect(stackPointer == kernelBase + 0xa001)

    // Arm TF and change condition bits while NT and the other fixed
    // protection/processor bits stay exactly as the exception saved them.
    let original = frame.flags
    let stepped = original | 1 << 8 | 1 << 0 | 1 << 6
    let steppedWrite = frame.setDebuggerFlags(stepped)
    let steppedReadback = frame.flags
    let changedProtection = (stepped & ~(UInt64(1) << 14)) | 1 << 15
    let protectionWrite = frame.setDebuggerFlags(changedProtection)
    let fixedOneWrite = frame.setDebuggerFlags(stepped & ~2)
    let finalFlags = frame.flags
    #expect(steppedWrite)
    #expect(steppedReadback == stepped)
    #expect(!protectionWrite)
    #expect(!fixedOneWrite)
    #expect(finalFlags == stepped)
  }

  withFrame(user: true) { frame in
    let outcomes = [
      frame.setDebuggerProgramCounter(0x1_0000_2001, la57: false),
      frame.setDebuggerProgramCounter(kernelBase, la57: false),
      frame.setDebuggerStackPointer(0x1_0000_3001, la57: false),
      frame.setDebuggerStackPointer(kernelBase, la57: false),
    ]
    let resumable = frame.canResumeUser(la57: false)
    #expect(outcomes == [true, false, true, false])
    #expect(resumable)
  }
}

// Insert/remove cost is the fixed four-register scan whatever the session's
// edit history is: hundreds of thousands of edits do not make the next edit
// scan accumulated state.
@Test func debugSetEditCostIsIndependentOfHistory() throws {
  let breakpoint = try #require(X64KernelBreakpoint(address: kernelBase + 0x2000))
  let watchpoint = try #require(X64KernelWatchpoint(
    address: kernelBase + 0x6000, length: 8, access: .store))
  var set = X64KernelDebugSet()
  let clock = ContinuousClock()
  func edits(_ count: Int) -> Duration {
    clock.measure {
      for _ in 0..<count {
        guard set.insert(breakpoint), set.insert(watchpoint),
          set.remove(breakpoint), set.remove(watchpoint)
        else {
          Issue.record("debug edit failed")
          return
        }
      }
    }
  }
  let early = edits(2_000)
  _ = edits(100_000)
  let late = edits(2_000)
  print("x64 debug-set edit round: \(early / 2_000) early, \(late / 2_000) after 100,000 rounds")
  #expect(late < early * 8 + .milliseconds(5))
}
