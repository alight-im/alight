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
  rights: UInt64 = 516, _ body: (inout Provider, UInt64, UnsafeMutableBufferPointer<UInt64>) -> Void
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
  var user = Array(repeating: UInt64.max - 1, count: 33)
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
