import TarwinABI
import TarwinHV
import TarwinHVCalls
import TarwinObject
import TarwinSyscall
import Testing

private typealias Provider = IntegerRegisterCalls<RegisterFixture>
private let get = TarwinCall.virtualCpuGetRegisters
private let set = TarwinCall.virtualCpuSetRegisters

private func withFixture(
  _ isa: CallISA = .rv64, kind: UInt32 = TarwinKind.virtualCpu,
  rights: UInt64 = 516, userWords: Int = 33, _ body: (inout Provider, UInt64, UnsafeMutableBufferPointer<UInt64>) -> Void
) {
  let cells = UnsafeMutableBufferPointer<HandleCell>.allocate(capacity: 1)
  var table = HandleTable(storage: cells, salt: 9)!
  let header = UnsafeMutablePointer<ObjectHeader>.allocate(capacity: 1)
  header.initialize(
    to: ObjectHeader(source: KoidSource(), ownerJob: 1, kind: kind, maximumRights: rights)!)
  guard case .installed(let name) = table.install(header, rights: rights) else {
    preconditionFailure()
  }
  precondition(header.pointee.release() == .stillLive)
  defer {
    table.drain { _ in }
    #expect(header.pointee.release() == .alreadyReleased)
    header.deinitialize(count: 1)
    header.deallocate()
    cells.deinitialize()
    cells.deallocate()
  }
  var backing = Array(repeating: UInt64.max, count: 40)
  var user = Array(repeating: UInt64.max - 1, count: userWords)
  backing.withUnsafeMutableBufferPointer { b in
    let bank: GuestIntegerRegisters
    switch isa {
    case .aarch64:
      bank = .arm64(x0Through30: .init(rebasing: b[..<31]), spEL1: b.baseAddress! + 35)!
    case .rv64: bank = .rv64(x0Through31: .init(rebasing: b[..<32]))!
    case .x64:
      bank = .x64(
        spills: .init(rebasing: b[..<14]), rax: b.baseAddress! + 34, rsp: b.baseAddress! + 35)!
    }
    user.withUnsafeMutableBufferPointer { u in
      withUnsafeMutablePointer(to: &table) { t in
        var provider = Provider(
          RegisterFixture(table: t, cpu: .init(header), bank: bank, memory: u))
        body(&provider, name, b)
      }
    }
  }
}

private func call(
  _ number: UInt64, _ handle: UInt64, _ p: inout Provider, selector: UInt64 = 0,
  va: UInt64 = 0x1ff8, count: UInt64? = nil, caller: CallISA = .aarch64, error: UInt32 = 0
) {
  p.context.events = []
  let r = CallRegisters(handle, selector, va, count ?? UInt64(p.context.bank.count))
  let pc: UInt64 = caller == .rv64 ? 0x8000 : 0x8000 + caller.instructionWidth
  withUnsafeTemporaryAllocation(of: UInt64.self, capacity: 4) { scratch in
    let d = dispatchCall(
      isa: caller, savedPC: pc, libraryCode: 0x8000..<0x9000,
      userRange: p.context.userRange, number: number, registers: r, scratch: scratch, provider: &p)
    guard case .returned(let result) = d else {
      Issue.record("did not return")
      return
    }
    #expect(result.status == syscallStatus(error, 1))
    #expect(result.detail == 0 && result.first == 0 && result.second == 0)
  }
}

@Test func registerDispatchUsesGuestLayoutNotCallerLayout() {
  for guest in [CallISA.rv64, .aarch64, .x64] {
    withFixture(guest) { p, name, b in
      let slots: [Int?]
      switch guest {
      case .rv64: slots = [nil] + (1..<32).map(Optional.some)
      case .aarch64: slots = (Array(0..<31) + [35]).map(Optional.some)
      case .x64: slots = [34, 1, 2, 0, 35, 5, 3, 4, 6, 7, 8, 9, 10, 11, 12, 13]
      }
      for caller in [CallISA.aarch64, .x64, .rv64] {
        for i in b.indices { b[i] = UInt64(i) << 49 }
        let expected = slots.map { $0.map { b[$0] } ?? 0 }
        let originalUser = Array(p.context.memory)
        p.context.readable = false
        p.context.writable = true
        call(get, name, &p, caller: caller)
        #expect(Array(p.context.memory) == expected + originalUser.dropFirst(slots.count))
        #expect(p.context.events == [.lookup, .pinOutput, .lock, .unlock, .write, .unpin])
        var expectedBank = Array(b)
        for (i, slot) in slots.enumerated() {
          p.context.memory[i] = UInt64(i) << 40
          if let slot { expectedBank[slot] = p.context.memory[i] }
        }
        p.context.readable = true
        p.context.writable = false
        call(set, name, &p, caller: caller)
        #expect(Array(b) == expectedBank)
        #expect(p.context.events == [.lookup, .pinInput, .read, .lock, .unlock, .unpin])
      }
    }
  }
}

@Test func handleErrorsPrecedeBufferAccess() {
  for number in [get, set] {
    withFixture { p, handle, _ in
      call(number, handle ^ (1 << 20), &p, selector: 2, va: 0, error: 2)
      #expect(p.context.events == [.lookup])
    }
    withFixture(kind: TarwinKind.virtualMachine) { p, handle, _ in
      call(number, handle, &p, va: 0, error: 3)
      #expect(p.context.events == [.lookup])
    }
    withFixture(rights: number == get ? 512 : 4) { p, handle, _ in
      call(number, handle, &p, error: 4)
      #expect(p.context.events == [.lookup])
    }
  }
}

@Test func refusedTransfersDoNotPublishOrPartiallyCommit() {
  withFixture { p, handle, b in
    let before = Array(b)
    let user = Array(p.context.memory)
    for number in [get, set] {
      call(number, handle, &p, selector: 4, error: 10)
      #expect(p.context.events == [.lookup])
      for count in [UInt64(0), 16, 31, 33, 256, .max] {
        call(number, handle, &p, count: count, error: 1)
        #expect(p.context.events == [.lookup])
      }
      for va in [UInt64(0), 0xff8, 0x1ff9, 0x2f08] {
        call(number, handle, &p, va: va, error: 1)
        #expect(p.context.events == [.lookup])
      }
      p.context.userRange = 0..<UInt64.max
      call(number, handle, &p, va: .max - 7, error: 1)
      #expect(p.context.events == [.lookup])
      p.context.userRange = 0x1000..<0x3000
      let pinOnly: [RegisterEvent] = [.lookup, number == get ? .pinOutput : .pinInput]
      p.context.secondPage = false
      call(number, handle, &p, error: 1)
      #expect(p.context.events == pinOnly)
      p.context.secondPage = true
      p.context.writable = number != get
      p.context.readable = number != set
      call(number, handle, &p, error: 1)
      #expect(p.context.events == pinOnly)
      p.context.writable = true
      p.context.readable = true
      p.context.runAtPin = true
      call(number, handle, &p, error: 22)
      #expect(
        p.context.events
          == (number == get
            ? [.lookup, .pinOutput, .lock, .unlock, .unpin]
            : [.lookup, .pinInput, .read, .lock, .unlock, .unpin]))
      _ = p.context.state.finish(.hypercall)
      p.context.runAtPin = false
      p.context.lockStatus = .outOfMemory
      call(number, handle, &p, error: 30)
      #expect(
        p.context.events
          == (number == get
            ? [.lookup, .pinOutput, .lock, .unlock, .unpin]
            : [.lookup, .pinInput, .read, .lock, .unlock, .unpin]))
      p.context.lockStatus = .ok
    }
    call(set, handle, &p, error: 1)  // RV x0 in the caller buffer is nonzero.
    #expect(p.context.events == [.lookup, .pinInput, .read, .lock, .unlock, .unpin])
    #expect(Array(b) == before && Array(p.context.memory) == user)
  }
}

@Test func handleClosedAfterLookupIsRetainedThroughSnapshot() {
  withFixture(rights: 4) { p, name, _ in
    p.context.revokeAtPin = name
    call(get, name, &p)
    #expect(
      p.context.events == [.lookup, .pinOutput, .lock, .unlock, .write, .unpin]
        && p.context.retired == 1)
    call(get, name, &p, error: 2)
    #expect(p.context.events == [.lookup] && p.context.retired == 1)
  }
}

@Test func manageOnlyDoesNotNeedReadAndNeverWritesCallerMemory() {
  withFixture(.x64, rights: 512) { p, name, b in
    let before = Array(p.context.memory)
    p.context.writable = false
    call(set, name, &p)
    #expect(b[34] == before[0] && b[35] == before[4])
    #expect(Array(p.context.memory) == before)
  }
}

// MARK: - Register sets 1 (program state) and 2 (exit completion)

private func mmioLoad() -> ExitRecord {
  ExitRecord(
    reason: .mmio, address: 0x900_0000, width: 4, write: false, data: 0, registerIndex: 3)
}

@Test func programStateRoundTripsAndRefusesHypervisorPrivilege() {
  withFixture(.aarch64) { p, name, _ in
    var slots: [UInt64] = [0x4008_0000, 0x3c5]
    slots.withUnsafeMutableBufferPointer { state in
      p.context.program = state.baseAddress
      call(get, name, &p, selector: 1, count: 2)
      #expect(p.context.memory[0] == 0x4008_0000 && p.context.memory[1] == 0x3c5)

      p.context.memory[0] = 0x4100_0000
      p.context.memory[1] = 0x3c5
      call(set, name, &p, selector: 1, count: 2)
      #expect(state[0] == 0x4100_0000 && state[1] == 0x3c5)

      // EL2h, AArch32, a reserved bit and a misaligned PC never reach the
      // save area.
      for (pc, flags): (UInt64, UInt64) in [
        (0x4200_0000, 0x3c9), (0x4200_0000, 0x3d3), (0x4200_0000, 0x3c5 | 1 << 40),
        (0x4200_0002, 0x3c5),
      ] {
        p.context.memory[0] = pc
        p.context.memory[1] = flags
        call(set, name, &p, selector: 1, count: 2, error: 1)
        #expect(state[0] == 0x4100_0000 && state[1] == 0x3c5)
      }
      // The word count is the set's, not the integer bank's.
      call(get, name, &p, selector: 1, error: 1)
    }
  }
}

@Test func flagsValidationIsPerArchitecture() {
  typealias R = GuestProgramRegisters
  #expect(R.validFlags(0x2, architecture: .x64))
  #expect(R.validFlags(0x246, architecture: .x64))
  #expect(!R.validFlags(0x0, architecture: .x64))  // bit 1 always reads one
  #expect(!R.validFlags(0x2 | 1 << 17, architecture: .x64))  // virtual 8086
  #expect(!R.validFlags(0x2 | 1 << 3, architecture: .x64))
  #expect(R.validFlags(1 << 8, architecture: .rv64) && R.validFlags(0, architecture: .rv64))
  #expect(!R.validFlags(1 << 7, architecture: .rv64))
  #expect(R.validProgramCounter(0x8000_0002, architecture: .rv64))
  #expect(!R.validProgramCounter(0x8000_0001, architecture: .rv64))
  #expect(R.validProgramCounter(0xfff1, architecture: .x64))
}

@Test func runningCpuAndUnwiredBackingRefuseProgramState() {
  withFixture(.aarch64) { p, name, _ in
    // No program-state slots wired: the set is unavailable, not invented.
    call(get, name, &p, selector: 1, count: 2, error: 10)
    call(set, name, &p, selector: 2, count: 1, error: 10)
    call(get, name, &p, selector: 4, count: 1, error: 10)
    var slots: [UInt64] = [0x4008_0000, 0x3c5]
    slots.withUnsafeMutableBufferPointer { state in
      p.context.program = state.baseAddress
      p.context.runAtPin = true
      p.context.memory[0] = 0x4100_0000
      p.context.memory[1] = 0x3c5
      call(set, name, &p, selector: 1, count: 2, error: 22)
      #expect(state[0] == 0x4008_0000)
    }
  }
}

@Test func completionValueIsAcceptedOnlyForAPendingLoadAndConsumedOnce() {
  withFixture(.aarch64) { p, name, _ in
    var slots: [UInt64] = [0x4008_0000, 0x3c5]
    slots.withUnsafeMutableBufferPointer { state in
      p.context.program = state.baseAddress
      p.context.memory[0] = 0xdead_beef
      // Nothing pending: there is no access to complete.
      call(set, name, &p, selector: 2, count: 1, error: 1)
      call(get, name, &p, selector: 2, count: 1, error: 1)

      p.context.completion.exited(mmioLoad(), instructionLength: 4)
      #expect(p.context.completion.resume() == .incomplete)  // no value yet
      call(set, name, &p, selector: 2, count: 1)
      p.context.memory[0] = 0
      call(get, name, &p, selector: 2, count: 1)
      #expect(p.context.memory[0] == 0xdead_beef)
      #expect(p.context.completion.resume() == .load(value: 0xdead_beef, length: 4))
      #expect(p.context.completion.resume() == .enter)  // consumed
      call(set, name, &p, selector: 2, count: 1, error: 1)
    }
  }
}

@Test func exitKindsDecideWhatTheNextRunOwesTheGuest() {
  func after(_ record: ExitRecord, length: UInt8 = 4) -> ExitCompletion {
    var c = ExitCompletion()
    c.exited(record, instructionLength: length)
    return c
  }
  func plain(_ reason: GuestExit, write: Bool = false) -> ExitRecord {
    ExitRecord(reason: reason, address: 0, width: 4, write: write, data: 0, registerIndex: 0)
  }
  var store = after(plain(.mmio, write: true), length: 3)
  #expect(store.resume() == .advance(length: 3))
  var hypercall = after(
    ExitRecord(
      reason: .hypercall, address: 0, width: 0, write: false, data: 0, registerIndex: 0,
      hypercall: HypercallInfo(kind: .hvc, immediate: 0)), length: 0)
  #expect(hypercall.resume() == .advance(length: 0))
  var wait = after(plain(.wait))
  #expect(wait.resume() == .advance(length: 4))
  var read = after(plain(.systemRegister))
  #expect(read.resume() == .incomplete)
  for reason in [GuestExit.exception, .debug, .shutdown, .reset, .canceled] {
    var none = after(plain(reason))
    #expect(none.resume() == .enter)
  }

  let scalarIn = X64PortIOInfo(
    port: 0x3f8, width: 1, input: true, string: false, repeated: false, immediatePort: false,
    count: 1, memoryAddress: 0, data: 0)
  var input = after(
    ExitRecord(
      reason: .portIo, address: 0x3f8, width: 1, write: false, data: 0, registerIndex: 0,
      portIO: scalarIn), length: 1)
  #expect(input.resume() == .incomplete)
  let supplied = input.supply(0x41)
  #expect(supplied && input.resume() == .load(value: 0x41, length: 1))
}

@Test func rewritingProgramStateAbandonsTheStoppedInstruction() {
  withFixture(.aarch64) { p, name, _ in
    var slots: [UInt64] = [0x4008_0000, 0x3c5]
    slots.withUnsafeMutableBufferPointer { state in
      p.context.program = state.baseAddress
      p.context.completion.exited(mmioLoad(), instructionLength: 4)
      // CPU reset or CPU_ON from the VMM: the new entry point must not be
      // advanced by, or wait on, the abandoned access.
      p.context.memory[0] = 0x4400_0000
      p.context.memory[1] = 0x3c5
      call(set, name, &p, selector: 1, count: 2)
      #expect(p.context.completion.resume() == .enter && state[0] == 0x4400_0000)
    }
  }
}

// MARK: - x64 system state (set 3)

private func descriptor(_ selector: UInt64, _ attributes: UInt64, limit: UInt64 = 0xffff) -> UInt64 {
  selector | attributes << 16 | limit << 32
}

/// A flat 64-bit kernel state: paging, PAE, long mode, 64-bit CS.
private func longMode() -> [UInt64] {
  var words = [UInt64](repeating: 0, count: 24)
  words.withUnsafeMutableBufferPointer { X64SystemRegisters.reset(into: $0) }
  words[0] = 0x8000_0011
  words[1] = 0x10_0000
  words[2] = 1 << 5
  words[3] = 1 << 8 | 1 << 10 | 1 << 11
  words[8] = descriptor(8, 0x29b)
  words[9] = 0
  return words
}

@Test func systemStateRoundTripsResetAndLongModeAndIsX64Only() {
  withFixture(.x64) { p, name, _ in
    // Without an x64 save area (another architecture) the set does not exist.
    call(get, name, &p, selector: 3, count: 24, error: 10)

    var area = [UInt64](repeating: 0, count: 24)
    area.withUnsafeMutableBufferPointer { saved in
      X64SystemRegisters.reset(into: saved)
      p.context.system = saved.baseAddress
      call(get, name, &p, selector: 3, count: 24)
      let reset = Array(p.context.memory[..<24])
      #expect(reset == Array(saved))
      // What the kernel hands out is something it accepts back.
      call(set, name, &p, selector: 3, count: 24)

      let long = longMode()
      for i in 0..<24 { p.context.memory[i] = long[i] }
      call(set, name, &p, selector: 3, count: 24)
      #expect(Array(saved) == long)

      // Wrong count, and a running vCPU, change nothing.
      for i in 0..<24 { p.context.memory[i] = reset[i] }
      call(set, name, &p, selector: 3, count: 16, error: 1)
      p.context.runAtPin = true
      call(set, name, &p, selector: 3, count: 24, error: 22)
      p.context.runAtPin = true
      call(get, name, &p, selector: 3, count: 24, error: 22)
      #expect(Array(saved) == long)
    }
  }
}

@Test func systemStateTheProcessorWouldRefuseNeverReachesTheSaveArea() throws {
  var area = [UInt64](repeating: 0, count: 24)
  try area.withUnsafeMutableBufferPointer { saved in
    let registers = try #require(
      X64SystemRegisters(words: saved.baseAddress!, cr4Allowed: 0x0037_07ff, physicalBits: 40))
    func accepts(_ change: (inout [UInt64]) -> Void) -> Bool {
      var words = longMode()
      change(&words)
      return words.withUnsafeMutableBufferPointer { registers.valid($0) }
    }
    #expect(accepts { _ in })
    // Kernel-owned and reserved control bits.
    #expect(!accepts { $0[3] |= 1 << 12 })  // EFER.SVME
    #expect(!accepts { $0[2] |= 1 << 13 })  // CR4.VMXE
    #expect(!accepts { $0[2] |= 1 << 14 })  // CR4.SMXE
    #expect(!accepts { $0[0] |= 1 << 40 })
    // Inconsistent modes.
    #expect(!accepts { $0[0] &= ~1 })  // paging without protection
    #expect(!accepts { $0[3] &= ~(1 << 10) })  // LME+PG without LMA
    #expect(!accepts { $0[2] = 0 })  // long mode without PAE
    #expect(!accepts { $0[0] |= 1 << 29 })  // NW without CD
    // Addresses outside the guest's space.
    #expect(!accepts { $0[1] = 1 << 40 })
    #expect(!accepts { $0[1] |= 1 })  // PCID without CR4.PCIDE
    #expect(accepts {
      $0[2] |= 1 << 17
      $0[1] |= 1
    })
    #expect(!accepts { $0[4] = 0x8000_0000_0000 })  // non-canonical GDTR base
    #expect(!accepts { $0[5] = 0x1_0000 })
    #expect(!accepts { $0[9 + 2 * 3] = 0x8000_0000_0000 })  // FS base
    // Segments.
    #expect(!accepts { $0[8] = descriptor(8, 0x69b) })  // L and D together
    #expect(!accepts { $0[8] = descriptor(8, 0x293) })  // CS is data
    #expect(!accepts { $0[8] = descriptor(8, 0x21b) })  // CS not present
    #expect(!accepts { $0[8 + 2 * 6] = descriptor(0, 0x83) })  // 16-bit TSS in long mode
    #expect(!accepts { $0[8 + 2 * 5] = descriptor(0x10, 0xf3) })  // SS.DPL 3 under CS.DPL 0
    #expect(!accepts { $0[8 + 2 * 1] = descriptor(0x10, 0x99) })  // DS execute-only
    #expect(!accepts { $0[8] |= 1 << 28 })  // attribute bits past G

    // A machine that was not given a feature cannot set its CR4 bit, and
    // the kernel-owned bits cannot be offered at all.
    let narrow = try #require(
      X64SystemRegisters(words: saved.baseAddress!, cr4Allowed: 1 << 5, physicalBits: 40))
    var pcid = longMode()
    pcid[2] |= 1 << 17
    #expect(!pcid.withUnsafeMutableBufferPointer { narrow.valid($0) })
    #expect(
      X64SystemRegisters(words: saved.baseAddress!, cr4Allowed: 1 << 13, physicalBits: 40) == nil)

    // Protected mode without long mode: 32-bit bases and CR3.
    var protected = [UInt64](repeating: 0, count: 24)
    protected.withUnsafeMutableBufferPointer { X64SystemRegisters.reset(into: $0) }
    protected[0] |= 1
    protected[8] = descriptor(8, 0xc9b, limit: 0xf_ffff)
    protected[9] = 0
    #expect(protected.withUnsafeMutableBufferPointer { registers.valid($0) })
    protected[9] = 1 << 32
    #expect(!protected.withUnsafeMutableBufferPointer { registers.valid($0) })
  }
}

/// Validation is a fixed amount of work per call however many times the
/// state has been rewritten.
@Test func systemStateValidationCostDoesNotGrowAtScale() throws {
  var area = [UInt64](repeating: 0, count: 24)
  try area.withUnsafeMutableBufferPointer { saved in
    let registers = try #require(
      X64SystemRegisters(words: saved.baseAddress!, cr4Allowed: 0x0037_07ff, physicalBits: 40))
    var words = longMode()
    let cpu = VirtualCpuState(creator: 1)
    var times: [UInt64] = []
    var accepted = 0
    let clock = ContinuousClock()
    for _ in 0..<10 {
      let start = clock.now
      for i in 0..<100_000 {
        words[1] = UInt64(i & 0xffff) << 12
        let status = words.withUnsafeMutableBufferPointer {
          registers.transfer(TarwinCall.virtualCpuSetRegisters, cpu: cpu, words: $0)
        }
        if status == .ok { accepted += 1 }
      }
      let d = clock.now - start
      times.append(UInt64(d.components.seconds) * 1_000_000_000 + UInt64(d.components.attoseconds / 1_000_000_000))
    }
    print("x64 system state set batch times (ns per 100000): \(times)")
    #expect(accepted == 1_000_000)
    let early = times[..<5].sorted()[2], late = times[5...].sorted()[2]
    #expect(late <= max(early * 2, 5_000_000))
  }
}

// MARK: - x64 complete context (sets 4, 5 and 6)

/// The three sets of one vCPU, as a snapshot reads them.
private func readContext(_ p: inout Provider, _ name: UInt64) -> [[UInt64]] {
  [(4, 24), (5, 36), (6, 512)].map { set, count in
    call(get, name, &p, selector: UInt64(set), count: UInt64(count))
    return Array(p.context.memory[..<count])
  }
}

private func writeContext(
  _ p: inout Provider, _ name: UInt64, selector: UInt64, _ words: [UInt64], error: UInt32 = 0
) {
  for i in words.indices { p.context.memory[i] = words[i] }
  call(set, name, &p, selector: selector, count: UInt64(words.count), error: error)
}

@Test func rv64InterruptControllerSetTransfersTheCompleteImsicFile() throws {
  withFixture(.rv64, userWords: RVInterruptFileState.wordCount) { p, name, _ in
    // The selector exists only when the backing has an interrupt file, and
    // its width is the backing's architecture-specific width rather than
    // the x64 local-APIC width.
    call(get, name, &p, selector: 5, count: UInt64(RVInterruptFileState.wordCount), error: 10)
    p.context.interruptFile = GuestInterruptFile(lastID: 127)
    #expect(p.context.interruptFile?.post(9) == true)
    #expect(p.context.interruptFile?.setEnabled(9, true) == true)
    #expect(
      p.context.interruptFile?.writeIndirect(IMSICIndirectRegister.eidelivery, value: 1, mask: 1)
        == true)

    call(get, name, &p, selector: 5, count: UInt64(RVInterruptFileState.wordCount))
    #expect(p.context.memory[RVInterruptFileState.lastIdentityWord] == 127)
    #expect(p.context.memory[RVInterruptFileState.deliveryWord] == 1)
    #expect(p.context.memory[RVInterruptFileState.pendingWordBase] == UInt64(1) << 9)
    #expect(p.context.memory[RVInterruptFileState.enabledWordBase] == UInt64(1) << 9)

    // Replace the live file with a different valid image through the same
    // system call. The restored file then behaves architecturally: its
    // lowest eligible pending identity is claimed by TOPEI.
    p.context.interruptFile = GuestInterruptFile(lastID: 127)
    p.context.memory[RVInterruptFileState.pendingWordBase] = UInt64(1) << 12
    p.context.memory[RVInterruptFileState.enabledWordBase] = UInt64(1) << 12
    p.context.memory[RVInterruptFileState.thresholdWord] = 0
    call(set, name, &p, selector: 5, count: UInt64(RVInterruptFileState.wordCount))
    #expect(p.context.interruptFile?.top() == 12)
    #expect(p.context.interruptFile?.claim() == 12)
    #expect(p.context.interruptFile?.top() == 0)

    // Malformed restoration is a call-level invalid result and leaves the
    // file untouched.
    #expect(p.context.interruptFile?.post(20) == true)
    let before = p.context.interruptFile?.capture()
    p.context.memory[RVInterruptFileState.pendingWordBase] |= 1
    call(set, name, &p, selector: 5, count: UInt64(RVInterruptFileState.wordCount), error: 1)
    #expect(p.context.interruptFile?.capture() == before)
  }
}

@Test func rv64ContextSetsTransferValidatedSystemAndVectorState() throws {
  withFixture(.rv64, userWords: 64) { p, name, _ in
    var backing = [UInt64](repeating: 0, count: 64)
    backing.withUnsafeMutableBufferPointer { storage in
      p.context.rvContext = storage.baseAddress
      RVExtendedRegisters.reset(into: .init(rebasing: storage[0..<16]))
      RVVectorState.reset(into: .init(rebasing: storage[16..<50]))

      // The widths are the rv64 layouts, not the x64 ones.
      call(get, name, &p, selector: 4, count: UInt64(X64ExtendedRegisters.wordCount), error: 1)
      call(get, name, &p, selector: 4, count: UInt64(RVExtendedRegisters.wordCount))
      #expect(p.context.memory[RVExtendedRegisters.status] == 2 << 32)

      // A legal VS-mode image installs as a whole: Sv39 translation, the
      // timer compare of a machine with Sstc, supervisor timer enabled.
      for index in 0..<64 { p.context.memory[index] = 0 }
      p.context.memory[RVExtendedRegisters.status] = 2 << 32
      p.context.memory[RVExtendedRegisters.atp] = 8 << 60 | 0x1234
      p.context.memory[RVExtendedRegisters.timecmp] = 1_000_000
      p.context.memory[RVExtendedRegisters.ie] = 1 << 6
      call(set, name, &p, selector: 4, count: UInt64(RVExtendedRegisters.wordCount))
      #expect(storage[RVExtendedRegisters.atp] == 8 << 60 | 0x1234)
      #expect(storage[RVExtendedRegisters.timecmp] == 1_000_000)

      // Implemented ASID width is machine evidence through the same call:
      // nine bits admit tag 511 and refuse bit nine as hardware-zero state.
      p.context.rvAsidBits = 9
      p.context.memory[RVExtendedRegisters.atp] = 8 << 60 | 511 << 44 | 0x1234
      call(set, name, &p, selector: 4, count: UInt64(RVExtendedRegisters.wordCount))
      #expect(storage[RVExtendedRegisters.atp] == 8 << 60 | 511 << 44 | 0x1234)
      p.context.memory[RVExtendedRegisters.atp] |= 1 << 53
      call(set, name, &p, selector: 4, count: UInt64(RVExtendedRegisters.wordCount), error: 1)
      #expect(storage[RVExtendedRegisters.atp] == 8 << 60 | 511 << 44 | 0x1234)

      // An unreachable image — SD clear while FS is dirty — is refused at
      // the call and the installed state is untouched.
      p.context.memory[RVExtendedRegisters.status] = 2 << 32 | 3 << 13
      call(set, name, &p, selector: 4, count: UInt64(RVExtendedRegisters.wordCount), error: 1)
      #expect(storage[RVExtendedRegisters.status] == 2 << 32)

      // Vector state: an undefined rounding mode never reaches the backing.
      for index in 0..<34 { p.context.memory[index] = 0 }
      p.context.memory[RVVectorState.fcsr] = 4 << 5
      call(set, name, &p, selector: 6, count: UInt64(RVVectorState.wordCount))
      #expect(storage[16 + RVVectorState.fcsr] == 4 << 5)
      p.context.memory[RVVectorState.fcsr] = 7 << 5
      call(set, name, &p, selector: 6, count: UInt64(RVVectorState.wordCount), error: 1)
      #expect(storage[16 + RVVectorState.fcsr] == 4 << 5)
    }
  }
}

@Test func aarch64ContextSetsTransferValidatedSystemAndVectorState() throws {
  withFixture(.aarch64, userWords: ArmVectorState.wordCount) { p, name, _ in
    var backing = [UInt64](
      repeating: 0, count: ArmExtendedRegisters.wordCount + ArmVectorState.wordCount)
    backing.withUnsafeMutableBufferPointer { storage in
      p.context.armContext = storage.baseAddress
      ArmExtendedRegisters.reset(into: .init(rebasing: storage[0..<ArmExtendedRegisters.wordCount]))
      ArmVectorState.reset(into: .init(rebasing: storage[
        ArmExtendedRegisters.wordCount..<(ArmExtendedRegisters.wordCount + ArmVectorState.wordCount)]))

      // The widths are the aarch64 layouts, not the x64 or rv64 ones.
      call(get, name, &p, selector: 4, count: UInt64(X64ExtendedRegisters.wordCount), error: 1)
      call(get, name, &p, selector: 4, count: UInt64(ArmExtendedRegisters.wordCount))
      #expect(p.context.memory[ArmExtendedRegisters.tcr] == 32 | 32 << 16 | 2 << 30)

      // CPACR.ZEN is bits 17:16. A complete SVE2 machine accepts them while
      // the adjacent reserved pair 19:18 is refused without touching state.
      for index in 0..<ArmExtendedRegisters.wordCount { p.context.memory[index] = 0 }
      p.context.memory[ArmExtendedRegisters.tcr] = 32 | 32 << 16 | 2 << 30
      p.context.memory[ArmExtendedRegisters.cpacr] = 3 << 16
      call(set, name, &p, selector: 4, count: UInt64(ArmExtendedRegisters.wordCount))
      #expect(storage[ArmExtendedRegisters.cpacr] == 3 << 16)
      p.context.memory[ArmExtendedRegisters.cpacr] = 3 << 18
      call(set, name, &p, selector: 4, count: UInt64(ArmExtendedRegisters.wordCount), error: 1)
      #expect(storage[ArmExtendedRegisters.cpacr] == 3 << 16)

      // Vector state installs as a whole. FPCR bit three is outside the
      // architectural control mask and never reaches the backing.
      for index in 0..<ArmVectorState.wordCount { p.context.memory[index] = 0 }
      p.context.memory[ArmVectorState.fpcr] = 1 << 22
      call(set, name, &p, selector: 6, count: UInt64(ArmVectorState.wordCount))
      #expect(storage[ArmExtendedRegisters.wordCount + ArmVectorState.fpcr] == 1 << 22)
      p.context.memory[ArmVectorState.fpcr] = 1 << 3
      call(set, name, &p, selector: 6, count: UInt64(ArmVectorState.wordCount), error: 1)
      #expect(storage[ArmExtendedRegisters.wordCount + ArmVectorState.fpcr] == 1 << 22)
    }
  }
}

@Test func aarch64ScalableVectorSetTransfersMachineLengthState() throws {
  let configuration = try #require(
    ArmScalableVectorConfiguration(maximumVectorLengthBits: 128, maximumStreamingVectorLengthBits: 128))
  let count = ArmScalableVectorState.wordCount(configuration: configuration)
  let vector = ArmScalableVectorState.activeVectorImageRange(configuration: configuration)
  let za = try #require(ArmScalableVectorState.zaImageRange(configuration: configuration))
  withFixture(.aarch64, userWords: count) { p, name, _ in
    // Selector seven is unavailable until the aarch64 backing supplies both
    // the storage and the machine-fixed length evidence.
    call(get, name, &p, selector: 7, count: UInt64(count), error: 10)
    call(get, name, &p, selector: 7, count: UInt64(count - 1), error: 10)

    var backing = [UInt64](repeating: 0, count: count)
    backing.withUnsafeMutableBufferPointer { storage in
      // The stopped vCPU begins at architectural reset; the restore below
      // atomically changes it into streaming mode with ZA active.
      ArmScalableVectorState.reset(into: storage, configuration: configuration)
      p.context.armScalableVector = storage.baseAddress
      p.context.armScalableConfiguration = configuration

      call(get, name, &p, selector: 7, count: UInt64(count))
      #expect(p.context.memory[vector.lowerBound / 8] == 16)
      #expect(p.context.memory[za.lowerBound / 8] == 0)
      #expect(p.context.memory[ArmScalableVectorState.svcr] == 0)

      // Payload data migrates bit for bit across the mode transition. The
      // first z byte begins at byte 64 of the canonical image; byte offset
      // 96 of the whole surface is therefore word twelve.
      for index in 0..<count { p.context.memory[index] = 0 }
      p.context.memory[vector.lowerBound / 8] = 16
      p.context.memory[za.lowerBound / 8] = 16
      p.context.memory[ArmScalableVectorState.zcr] = 0
      p.context.memory[ArmScalableVectorState.smcr] = ArmScalableVectorState.smcrEZT0
      p.context.memory[12] = 0x1122_3344_5566_7788
      p.context.memory[ArmScalableVectorState.svcr] = 3
      call(set, name, &p, selector: 7, count: UInt64(count))
      #expect(storage[12] == 0x1122_3344_5566_7788)
      #expect(storage[ArmScalableVectorState.svcr] == 3)

      // A length word disagreeing with machine evidence is malformed input;
      // the transactional call leaves the whole installed image untouched.
      p.context.memory[vector.lowerBound / 8] = 32
      call(set, name, &p, selector: 7, count: UInt64(count), error: 1)
      #expect(storage[12] == 0x1122_3344_5566_7788)
      #expect(storage[vector.lowerBound / 8] == 16)

      // Once offered, the exact machine-fixed width is enforced before the
      // caller's buffer is pinned.
      call(get, name, &p, selector: 7, count: UInt64(count - 1), error: 1)
    }
  }
}

@Test func aarch64InterruptControllerSetTransfersTheRedistributorSlice() throws {
  withFixture(.aarch64, userWords: ArmGicv3CpuState.wordCount) { p, name, _ in
    // Without a vGIC backing the selector is unavailable; with one its
    // width is the aarch64 per-vCPU slice, not the x64 or rv64 widths.
    call(get, name, &p, selector: 5, count: UInt64(ArmGicv3CpuState.wordCount), error: 10)
    p.context.gic = VGicv3(cpuCount: 1) { _ in 0 }
    #expect(p.context.gic?.setRedistributorEnabled(0, true) == true)
    #expect(p.context.gic?.setPrivateEnabled(0, 9, true) == true)
    #expect(p.context.gic?.setPrivatePriority(0, 9, 0x40) == true)
    #expect(p.context.gic?.receiveSGI(0, 9) == true)

    call(get, name, &p, selector: 5, count: UInt64(ArmGicv3CpuState.wordCount))
    #expect(p.context.memory[ArmGicv3CpuState.pending] == UInt64(1) << 9)
    #expect(p.context.memory[ArmGicv3CpuState.enabled] == UInt64(1) << 9)
    #expect(p.context.memory[ArmGicv3CpuState.flags] & 1 == 1)
    // Line 9's priority is byte 1 of the second priority word.
    #expect(p.context.memory[ArmGicv3CpuState.priorities + 1] >> 8 & 0xff == 0x40)

    // A malformed image — a level-triggered line pending against its low
    // input — is refused at the call and leaves the controller untouched.
    let before = p.context.gic?.captureCpuInterruptState(0)
    p.context.memory[ArmGicv3CpuState.edge] = 0
    p.context.memory[ArmGicv3CpuState.pending] = 1 << 20
    call(set, name, &p, selector: 5, count: UInt64(ArmGicv3CpuState.wordCount), error: 1)
    #expect(p.context.gic?.captureCpuInterruptState(0) == before)

    // A valid image installs as a whole and the controller then delivers
    // exactly what the state machine computes for it.
    var image = ArmGicv3CpuState()
    image.words[ArmGicv3CpuState.edge] = 0xffff_ffff
    image.words[ArmGicv3CpuState.group1] = 0xffff_ffff
    image.words[ArmGicv3CpuState.pending] = 1 << 7
    image.words[ArmGicv3CpuState.enabled] = 1 << 7
    image.words[ArmGicv3CpuState.flags] = 1
    withUnsafeTemporaryAllocation(of: UInt64.self, capacity: ArmGicv3CpuState.wordCount) { words in
      image.copy(into: words)
      for index in 0..<ArmGicv3CpuState.wordCount { p.context.memory[index] = words[index] }
    }
    call(set, name, &p, selector: 5, count: UInt64(ArmGicv3CpuState.wordCount))
    #expect(p.context.gic?.captureCpuInterruptState(0) == image)
  }
}

@Test func contextSetsMoveAStoppedCpuToAnotherAndAreX64Only() throws {
  var first = [UInt64](repeating: 0, count: 1048), second = first
  try first.withUnsafeMutableBufferPointer { source in
    try second.withUnsafeMutableBufferPointer { target in
      X64ExtendedRegisters.reset(into: .init(rebasing: source[..<24]))
      X64ExtendedRegisters.reset(into: .init(rebasing: target[..<24]))
      // A vCPU that has run: system-call registers, an AVX-enabled XCR0, a
      // debug register, a pending page fault, a paravirtual clock, an APIC
      // in x2APIC mode with interrupts requested and in service and its
      // timer part-way through a period, and vector registers in use.
      typealias R = X64ExtendedRegisters
      source[R.lstar] = 0xffff_ffff_8100_0000
      source[R.star] = 0x0023_0010_0000_0000
      source[R.kernelGsBase] = 0xffff_8880_0000_0000
      source[R.xcr0] = 7
      source[R.cr2] = 0x7fff_1234_5678
      source[R.dr0] = 0x40_0000
      source[R.tsc] = 987_654_321_000
      source[R.event] = 1 << 31 | 3 << 8 | 1 << 11 | 14 | 6 << 32
      source[R.clock] = 0x5000 | 1
      source[R.clockOrigin] = 55
      source[24] = 0x037f
      source[24 + 3] = 0x1f80
      source[24 + 64] = 3
      source[24 + 20] = 0x1122_3344_5566_7788
      var apic = try #require(X64LocalApicRegisters(identifier: 0, bootProcessor: true))
      let step1 = apic.writeBase(apic.base | 1 << 10)
      #expect(step1)
      let step2 = apic.writeMsr(0x80f, value: 0x1ff)
      #expect(step2 == .done)
      let step3 = apic.writeMsr(0x832, value: 1 << 17 | 0xec)
      #expect(step3 == .done)
      let step4 = apic.writeMsr(0x83e, value: 3)
      #expect(step4 == .done)
      let step5 = apic.writeMsr(0x838, value: 1000)
      #expect(step5 == .done)
      let step6 = apic.accept(vector: 0x41, levelTriggered: false)
      #expect(step6)
      let step7 = apic.acknowledge()
      #expect(step7 == 0x41)
      let step8 = apic.accept(vector: 0x31, levelTriggered: true)
      #expect(step8)
      apic.advanceTimer(elapsedBusCycles: 16 * 300, tsc: 0)

      withFixture(.x64, userWords: 512) { p, name, _ in
        // Without the storage (another architecture) the sets do not exist.
        for (set, count) in [(4, 24), (5, 36), (6, 512)] {
          call(get, name, &p, selector: UInt64(set), count: UInt64(count), error: 10)
        }
        p.context.context = source.baseAddress
        p.context.apic = apic
        let saved = readContext(&p, name)

        // A fresh vCPU of another machine takes the three sets...
        p.context.context = target.baseAddress
        p.context.apic = X64LocalApicRegisters(identifier: 0, bootProcessor: true)
        for (index, words) in saved.enumerated() {
          writeContext(&p, name, selector: UInt64(4 + index), words)
        }
        // ...and is then the same vCPU: it reads back identically, and its
        // APIC goes on as the first would have.
        let identical = readContext(&p, name) == saved
        #expect(identical)
        var restored = p.context.apic!
        // The period ends for both at the same tick, and the timer's
        // vector (0xec) outranks what is in service.
        restored.advanceTimer(elapsedBusCycles: 16 * 699, tsc: 0)
        #expect(restored.deliverable == nil)
        restored.advanceTimer(elapsedBusCycles: 16, tsc: 0)
        apic.advanceTimer(elapsedBusCycles: 16 * 700, tsc: 0)
        #expect(restored.deliverable == 0xec && apic.deliverable == 0xec)
        #expect(restored.timer.currentCount == apic.timer.currentCount)
        let step9 = restored.acknowledge()
        #expect(step9 == 0xec)
        let step10 = restored.writeMsr(0x80b, value: 0)
        #expect(step10 == .endOfInterrupt(vector: 0xec, levelTriggered: false))
        // Vector 0x31 waits behind 0x41 in service until its end of interrupt.
        #expect(restored.deliverable == nil)
        let step11 = restored.writeMsr(0x80b, value: 0)
        let original = apic.writeMsr(0x80b, value: 0)
        #expect(step11 == original)
        let step12 = restored.acknowledge()
        #expect(step12 == 0x31)

        // A wrong count, a running vCPU and one that still owes its exit a
        // completion change nothing.
        p.context.apic = restored
        let before = readContext(&p, name)
        writeContext(&p, name, selector: 4, Array(saved[0][..<16]), error: 1)
        p.context.runAtPin = true
        writeContext(&p, name, selector: 4, saved[0], error: 22)
        p.context.runAtPin = false
        p.context.state = VirtualCpuState(creator: 7)
        p.context.completion.exited(
          ExitRecord(reason: .mmio, address: 0x1000, width: 4, write: false, data: 0, registerIndex: 0),
          instructionLength: 3)
        for (set, count) in [(4, 24), (5, 36), (6, 512)] {
          call(get, name, &p, selector: UInt64(set), count: UInt64(count), error: 22)
        }
        let step13 = p.context.completion.supply(1)
        #expect(step13)
        writeContext(&p, name, selector: 5, saved[1], error: 22)
        _ = p.context.completion.resume()
        let unchanged = readContext(&p, name) == before
        #expect(unchanged)
      }
    }
  }
}

@Test func contextStateTheProcessorWouldRefuseIsNeverInstalled() throws {
  var storage = [UInt64](repeating: 0, count: 1048)
  storage.withUnsafeMutableBufferPointer { area in
    X64ExtendedRegisters.reset(into: .init(rebasing: area[..<24]))
    withFixture(.x64, userWords: 512) { p, name, _ in
      p.context.context = area.baseAddress
      p.context.apic = X64LocalApicRegisters(identifier: 3, bootProcessor: false)
      let good = readContext(&p, name)
      typealias R = X64ExtendedRegisters
      func refused(_ set: Int, _ change: (inout [UInt64]) -> Void) {
        var words = good[set - 4]
        change(&words)
        writeContext(&p, name, selector: UInt64(set), words, error: 1)
      }
      // Set 4: a non-canonical system-call target, an undefined PAT type,
      // XCR0 with AVX but no SSE or a component not offered, debug-register
      // reserved bits, a pending event VM entry rejects, a halted CPU with
      // an event in delivery, a clock record past the address width.
      refused(4) { $0[R.lstar] = 0x8000_0000_0000_0000 }
      refused(4) { $0[R.pat] = 0x0007_0406_0007_0403 }
      refused(4) { $0[R.xcr0] = 5 }
      refused(4) { $0[R.xcr0] = 0x207 }
      refused(4) { $0[R.dr0 + 2] = 1 << 50 }
      refused(4) { $0[R.dr7] = 1 << 32 | 0x400 }
      refused(4) { $0[R.dr6] = 0 }
      refused(4) { $0[R.event] = 1 << 31 | 3 << 8 | 14 }
      refused(4) { $0[R.event] = 1 << 31 | 7 << 8 | 32 }
      refused(4) { $0[R.event] = 0x30 }
      refused(4) {
        $0[R.activity] = R.halted
        $0[R.event] = 1 << 31 | 0x30
      }
      refused(4) { $0[R.activity] = R.halted | R.awaitingStartup }
      refused(4) { $0[R.clock] = 1 << 45 | 1 }
      refused(4) { $0[R.stealTime] = 0x5008 | 1 }
      // Set 5: another CPU's base, x2APIC without the enable, a vector
      // below 16 in service, a timer mode that does not exist, a current
      // count above its reload value, state in a disabled APIC.
      refused(5) { $0[0] |= 1 << 8 }
      refused(5) { $0[0] = $0[0] & ~(1 << 11) | 1 << 10 }
      refused(5) { $0[24] = 1 << 3 }
      refused(5) { $0[8] = 3 << 17 | 0x40 }
      refused(5) {
        $0[16] = 10
        $0[17] = 11
      }
      refused(5) { $0[1] = 1 << 40 }
      refused(5) {
        $0[0] &= ~(1 << 11)
        $0[20] = 1 << 40
      }
      // Set 6: a compacted image, a component the guest is not offered, a
      // reserved header word, a reserved MXCSR bit, bytes past the area.
      refused(6) { $0[65] = 1 << 63 }
      refused(6) { $0[64] = 1 << 9 }
      refused(6) { $0[67] = 1 }
      refused(6) { $0[3] = 1 << 16 }
      refused(6) { $0[200] = 1 }
      let intact = readContext(&p, name) == good
      #expect(intact)
    }
  }
}

/// Reading and writing the whole context is a fixed amount of work per
/// call, however many times it has been done.
@Test func contextTransferCostDoesNotGrowAtScale() throws {
  var storage = [UInt64](repeating: 0, count: 1048)
  storage.withUnsafeMutableBufferPointer { area in
    X64ExtendedRegisters.reset(into: .init(rebasing: area[..<24]))
    withFixture(.x64, userWords: 512) { p, name, _ in
      p.context.context = area.baseAddress
      p.context.apic = X64LocalApicRegisters(identifier: 0, bootProcessor: true)
      var times: [UInt64] = []
      let clock = ContinuousClock()
      for _ in 0..<10 {
        let start = clock.now
        for round in 0..<2_000 {
          let saved = readContext(&p, name)
          var extended = saved[0]
          extended[X64ExtendedRegisters.tsc] = UInt64(round)
          writeContext(&p, name, selector: 4, extended)
          writeContext(&p, name, selector: 5, saved[1])
          writeContext(&p, name, selector: 6, saved[2])
        }
        let d = clock.now - start
        times.append(
          UInt64(d.components.seconds) * 1_000_000_000
            + UInt64(d.components.attoseconds / 1_000_000_000))
      }
      print("x64 context get+set batch times (ns per 2000 vCPU contexts): \(times)")
      let early = times[..<5].sorted()[2], late = times[5...].sorted()[2]
      #expect(late <= max(early * 2, 50_000_000))
    }
  }
}

@Test func rv64VectorUnitSetTransfersMachineLengthStateAtomically() throws {
  let vlenb = 16
  let count = try #require(RVVectorUnitState.wordCount(vlenb: vlenb))
  withFixture(.rv64, userWords: count) { p, name, _ in
    call(get, name, &p, selector: GuestRegisterSet.vectorUnit, count: UInt64(count), error: 10)

    var backing = [UInt64](repeating: 0xaaaa, count: count)
    backing.withUnsafeMutableBufferPointer { storage in
      p.context.rvVectorUnit = storage.baseAddress
      RVVectorUnitState.reset(into: storage, vlenb: vlenb)

      call(get, name, &p, selector: GuestRegisterSet.vectorUnit, count: UInt64(count))
      #expect(p.context.memory[0] == 0)
      #expect(p.context.memory[vlenb * 4] == 0)
      #expect(p.context.memory[vlenb * 4 + 3] == 0)

      var image = [UInt64](repeating: 0, count: count)
      image[0] = 0x0123_4567_89ab_cdef
      image[count - 5] = 0xfedc_ba98_7654_3210
      let control = vlenb * 4
      image[control] = 0  // SEW 8, LMUL 1: VLMAX is sixteen elements.
      image[control + 1] = 16
      image[control + 2] = 2
      image[control + 3] = 7
      for index in image.indices { p.context.memory[index] = image[index] }
      call(set, name, &p, selector: GuestRegisterSet.vectorUnit, count: UInt64(count))
      #expect(Array(storage) == image)

      var malformed = image
      malformed[control] = 4  // Reserved vlmul.
      for index in image.indices { p.context.memory[index] = malformed[index] }
      call(set, name, &p, selector: GuestRegisterSet.vectorUnit, count: UInt64(count), error: 1)
      #expect(Array(storage) == image)

      call(get, name, &p, selector: GuestRegisterSet.vectorUnit, count: UInt64(count - 1), error: 1)
    }
  }
}
