// §23.2-§23.4 on rv64: one virtual CPU's run path.
//
// `RVGuestCpu.run` is the policy half of an HS/VS world switch. Hardware
// owns the register bank switch, G-stage translation and trap delivery; this
// type owns the machine-independent decisions immediately around entry. It
// completes the exit the VMM answered, publishes htimedelta/vstimecmp and
// the virtual interrupt bits, enters through `RVProcessor`, imports the
// architectural timer state and classifies the synchronous trap exactly.
// The processor port is deliberately narrow so the same policy runs on a
// logical hart in HS-mode and in host tests that replay architectural traps.

/// HS trap state consumed by the rv64 run path. Numeric values are private
/// to the processor port; the test processor uses the same namespace so a
/// replayed trap cannot become a second architectural model.
public enum RVHypervisorField {
  public static let hstatus: UInt32 = 1
  public static let stval: UInt32 = 2
  public static let htval: UInt32 = 3
  public static let htinst: UInt32 = 4
  public static let cause: UInt32 = 5
  public static let sepc: UInt32 = 6
  public static let vsstatus: UInt32 = 7
  public static let vsatp: UInt32 = 8
  public static let timeDelta: UInt32 = 9
  public static let timeCompare: UInt32 = 10
  /// Hypervisor-interrupt-pending state. Bits 2, 6 and 10 are VSSIP, VSTIP
  /// and VSEIP; the run path writes only VSTIP and VSEIP and preserves the
  /// rest of the word exactly.
  public static let interruptPending: UInt32 = 11

  public static let vstip: UInt64 = 1 << 6
  public static let vseip: UInt64 = 1 << 10
}

/// How one attempted VS entry ended at the rv64 hardware boundary.
public enum RVEntryResult: Equatable, Sendable {
  /// A synchronous trap whose cause/stval/htval/htinst fields are valid.
  case trap
  /// The host needs this hart. No guest exit is owed and the stopped state
  /// may be entered again.
  case hostInterrupt
  /// The run was canceled by the vCPU's outer run-control owner.
  case canceled
  /// Entry or architectural-state consistency failed closed.
  case failed
}

/// The rv64 processor boundary used by `RVGuestCpu`.
///
/// `enter` consumes and replaces the x0...x31 image pointed to by
/// `registers`; x0 remains hard-wired zero. Implementations preserve the
/// serialized-vCPU rule: no other actor may mutate that image while entry is
/// live. `.failed` is an entry or consistency failure and quarantines the
/// vCPU, never a guest-visible exit.
public protocol RVProcessor {
  mutating func read(_ field: UInt32) -> UInt64
  mutating func write(_ field: UInt32, _ value: UInt64)
  /// Enter the guest until the next synchronous trap, cancellation or host
  /// event. `.trap` means the architectural trap fields are valid.
  mutating func enter(registers: UnsafeMutablePointer<UInt64>) -> RVEntryResult
  /// The machine time CSR input before htimedelta is applied.
  func machineTime() -> UInt64
  /// Fetch one little-endian instruction half from executable guest virtual
  /// text under the stopped vCPU's own translations. Nil means absent or not
  /// executable; no fallback read of unrelated memory is permitted.
  func fetchInstruction(pc: UInt64) -> UInt16?
  /// The kernel's pinned mapping of a guest record that does not cross a
  /// page, for the paravirtual records the kernel writes.
  func guestRecord(physical: UInt64, length: Int) -> UnsafeMutableRawPointer?
  /// True when the access lies in no guest memory mapping, so it is the
  /// VMM's device access to emulate.
  func isDevice(physical: UInt64, width: UInt64) -> Bool
  /// A G-stage violation on mapped memory the kernel can satisfy itself (a
  /// write-tracked page). True when the access may simply be retried.
  mutating func resolve(violation physical: UInt64, write: Bool) -> Bool
}

/// Immutable machine facts of one rv64 virtual CPU.
public struct RVGuestConfiguration: Sendable {
  /// This vCPU's index in the machine.
  public var index: Int
  /// Total vCPU count used to validate paravirtual processor hints.
  public var cpuCount: Int
  /// Implemented guest physical-address bits, 32 through 57.
  public var physicalBits: UInt8
  /// Frequency of the machine time counter in hertz, used only for the
  /// kernel's steal-time accounting conversion.
  public var timeHz: UInt64
  /// Initial htimedelta bit pattern. Virtual time is machine time plus this
  /// value modulo 2^64.
  public var timeDelta: UInt64
  /// The machine-time value at which scheduling time accounting reads zero.
  public var clockOrigin: UInt64
  /// The instruction-set groups the machine was created with.
  public var features: RVGuestFeatures

  public init(
    index: Int, cpuCount: Int, physicalBits: UInt8, timeHz: UInt64,
    timeDelta: UInt64, clockOrigin: UInt64, features: RVGuestFeatures = .all
  ) {
    self.index = index
    self.cpuCount = cpuCount
    self.physicalBits = physicalBits
    self.timeHz = timeHz
    self.timeDelta = timeDelta
    self.clockOrigin = clockOrigin
    self.features = features
  }
}

/// A scheduler or inter-processor effect produced by an rv64 paravirtual
/// call. These are machine-owner hints; the guest-visible register result
/// has already been committed when the effect is reported.
public enum RVGuestEffect: Equatable, Sendable {
  /// Paravirtual hints (HV-019): wake `cpu` from its halt; prefer `cpu`.
  case kick(cpu: Int)
  case yield(cpu: Int)
}

/// The result of one serialized rv64 `run` invocation.
public enum RVRunOutcome {
  /// What `VirtualCpu.run` returns to the VMM.
  case exit(ExitRecord)
  /// The host needs the hart (an interrupt for it arrived, or the slice
  /// ended). Nothing is owed to the VMM; `run` again continues the guest.
  case preempted
  /// A load or CSR-read exit is pending and the VMM supplied no value.
  case incomplete
  /// Processor entry or architectural state failed closed. The vCPU does
  /// not run again.
  case failed
}

/// One complete CSR instruction of the SYSTEM major opcode. `value` and
/// `mask` are the write-side form of the architectural operation: the new
/// CSR value is `(old & ~mask) | (value & mask)`. For CSRRS the mask is the
/// source and the value all ones; for CSRRC the mask is the source and the
/// value zero; CSRRW writes the source through an all-ones mask.
private struct RVCSRAccess {
  let csr: UInt64
  let destination: Int
  let value: UInt64
  let mask: UInt64

  var writes: Bool { mask != 0 }

  static func decode(_ instruction: UInt64, readGPR: (UInt64) -> UInt64) -> RVCSRAccess? {
    guard instruction >> 32 == 0, instruction & 0x7f == 0x73 else { return nil }
    let kind = (instruction >> 12) & 7
    guard kind != 0 && kind != 4 else { return nil }
    let csr = instruction >> 20
    let destination = Int((instruction >> 7) & 31)
    let sourceSelector = (instruction >> 15) & 31
    let source = kind >= 5 ? sourceSelector : readGPR(sourceSelector)
    let value: UInt64
    let mask: UInt64
    switch kind & 3 {
    case 1:
      value = source
      mask = UInt64.max
    case 2:
      value = UInt64.max
      mask = source
    default:
      value = 0
      mask = source
    }
    return RVCSRAccess(csr: csr, destination: destination, value: value, mask: mask)
  }
}

/// One rv64 virtual CPU's stop/run policy. `registers` is private pinned
/// storage of x0...x31 and outlives the vCPU object.
///
/// The initial program state is VS-mode at zero with `sstatus.SPP` set in
/// the same flags shape register set 1 carries. As on real hardware there is
/// no guest architectural reset vector meaningful before the VMM installs
/// one; machine entry state is a boot-protocol decision, not invented here.
public struct RVGuestCpu {
  public static let registerWords = 32

  public let configuration: RVGuestConfiguration
  private let registers: UnsafeMutablePointer<UInt64>

  /// Register set 1: `sepc` and the privileged flags word of the stopped
  /// guest. Bit 8 of `pstate` is the VS-mode bit used by
  /// `GuestProgramRegisters`.
  public var pc: UInt64 = 0
  public var pstate: UInt64 = 1 << 8
  /// Register set 2.
  public var completion = ExitCompletion()
  /// The explicit htimedelta/vstimecmp state. It is public for the stopped
  /// machine owner's state transfer; transitions inside a run remain
  /// serialized on this vCPU.
  public var timer = RVVirtualTimer()
  public var steal = StealTimeAccount()
  public private(set) var failed = false

  private var access: RVMMIOAccess?
  private var systemRegisterTarget: Int?
  private var interruptSelector: UInt64 = 0
  private var timerLine = false
  private var stealTimeRecord: UInt64?
  private var kicked = false
  private var halted = false

  public init?(
    configuration: RVGuestConfiguration,
    registers: UnsafeMutablePointer<UInt64>
  ) {
    guard configuration.index >= 0, configuration.index < configuration.cpuCount,
      configuration.cpuCount <= 512,
      configuration.timeHz != 0,
      configuration.physicalBits >= 32 && configuration.physicalBits <= 57
    else { return nil }
    self.configuration = configuration
    self.registers = registers
    timer = RVVirtualTimer(timeDelta: configuration.timeDelta, compare: 0)
  }

  // MARK: Register access

  private func register(_ index: UInt64) -> UInt64 {
    index == 0 ? 0 : registers[Int(index)]
  }

  private func setRegister(_ index: UInt64, _ value: UInt64) {
    guard index != 0 else { return }
    registers[Int(index)] = value
  }

  private mutating func advance(_ bytes: UInt64 = 4) {
    pc &+= bytes
  }

  private func nanoseconds(sinceOrigin time: UInt64) -> UInt64 {
    let product = (time &- configuration.clockOrigin).multipliedFullWidth(by: 1_000_000_000)
    guard product.high < configuration.timeHz else { return .max }
    return configuration.timeHz.dividingFullWidth(product).quotient
  }

  /// A paravirtual kick addressed to this vCPU: its halt ends.
  public mutating func kick() { kicked = true }

  /// Register or disable the SBI steal-time record. The address was already
  /// validated architecturally by the hypercall decoder.
  private mutating func setStealTimeRecord(_ address: UInt64?) {
    stealTimeRecord = address
  }

  // MARK: Timer and interrupt publication

  private func exportTimer<P: RVProcessor>(_ p: inout P) {
    p.write(RVHypervisorField.timeDelta, timer.timeDelta)
    p.write(RVHypervisorField.timeCompare, timer.compare)
  }

  private func publishInterruptLines<P: RVProcessor>(_ p: inout P, file: GuestInterruptFile) {
    var pending = p.read(RVHypervisorField.interruptPending)
    if timerLine { pending |= RVHypervisorField.vstip }
    else { pending &= ~RVHypervisorField.vstip }
    if file.lineAsserted { pending |= RVHypervisorField.vseip }
    else { pending &= ~RVHypervisorField.vseip }
    p.write(RVHypervisorField.interruptPending, pending)
  }

  /// Import htimedelta and vstimecmp after an entry. Hardware may have
  /// accepted writes while the guest ran. Level publication is the same
  /// atomic transition used for software CSR emulation.
  private mutating func importTimer<P: RVProcessor>(_ p: inout P, at time: UInt64) {
    let delta = p.read(RVHypervisorField.timeDelta)
    let compare = p.read(RVHypervisorField.timeCompare)
    var line = timerLine
    _ = timer.writeTimeDelta(delta, at: time) {
      line = $0
      return true
    }
    _ = timer.writeCompare(compare, at: time) {
      line = $0
      return true
    }
    timerLine = line
  }

  private mutating func serviceTimer<P: RVProcessor>(_ p: inout P, at time: UInt64) {
    var line = timerLine
    _ = timer.update(at: time) {
      line = $0
      return true
    }
    timerLine = line
    exportTimer(&p)
  }

  // MARK: Exits

  private enum Step {
    case resume
    case exit(ExitRecord, length: UInt8)
    case preempted
    case failed
  }

  private func plain(_ kind: GuestExit, _ address: UInt64 = 0, data: UInt64 = 0) -> ExitRecord {
    ExitRecord(reason: kind, address: address, width: 0, write: false, data: data, registerIndex: 0)
  }

  private static let timeCSR: UInt64 = 0xc01
  // A VS guest executes the supervisor CSR numbers; hardware virtualization,
  // not the instruction encoding, makes them htimedelta/vstimecmp and the
  // VS interrupt file. Kernel-owned trap decode therefore uses 0x14d/0x150
  // and their neighbors, never the HS shadow CSR numbers 0x24d/0x250.
  private static let stimecmpCSR: UInt64 = 0x14d
  private static let siselectCSR: UInt64 = 0x150
  private static let siregCSR: UInt64 = 0x151
  private static let stopeiCSR: UInt64 = 0x15c
  private static let stopiCSR: UInt64 = 0xdb0

  private static func kernelCSR(_ csr: UInt64) -> Bool {
    csr == timeCSR || csr == stimecmpCSR || csr == siselectCSR || csr == siregCSR
      || csr == stopeiCSR || csr == stopiCSR
  }

  private func trapInstruction<P: RVProcessor>(_ p: inout P, htinst: UInt64) -> UInt64? {
    // Prefer executable guest text: htinst is a transformed image in which
    // register fields needed for exact CSR emulation may already have been
    // replaced. A virtual-instruction trap means the instruction existed in
    // VS text, so this fetch is evidence rather than a speculative read.
    if pc & 1 == 0, pc <= UInt64.max - 4,
      let low = p.fetchInstruction(pc: pc), low & 3 == 3,
      let high = p.fetchInstruction(pc: pc + 2)
    {
      return UInt64(high) << 16 | UInt64(low)
    }
    guard htinst != 0, htinst >> 32 == 0, htinst & 1 == 1 else { return nil }
    return htinst | 2
  }

  /// Handle the timer and IMSIC registers the kernel owns. Nil means the CSR
  /// is not kernel-owned; false means the access violates the register's
  /// architectural writability or indirect-window shape. True means the
  /// complete CSR operation was consumed exactly.
  private mutating func kernelCSRAccess<P: RVProcessor>(
    _ operation: RVCSRAccess, _ p: inout P, file: inout GuestInterruptFile
  ) -> Bool? {
    guard Self.kernelCSR(operation.csr) else { return nil }
    let time = p.machineTime()
    var old: UInt64
    var writeValue: UInt64?
    switch operation.csr {
    case Self.timeCSR:
      guard !operation.writes else { return false }
      old = timer.virtualTime(at: time)
    case Self.stimecmpCSR:
      old = timer.compare
      let next = (old & ~operation.mask) | (operation.value & operation.mask)
      if operation.writes {
        writeValue = next
      }
    case Self.siselectCSR:
      old = interruptSelector
      let next = (old & ~operation.mask) | (operation.value & operation.mask)
      if operation.writes {
        // The selector is architectural state independent of whether the
        // value currently names an implemented indirect register. The exact
        // failure belongs to the subsequent SIREG access, not to selecting.
        interruptSelector = next
      }
    case Self.siregCSR:
      guard let before = file.readModifyWriteIndirect(
        interruptSelector, value: operation.value, mask: operation.mask)
      else { return false }
      old = before
    case Self.stopeiCSR:
      old = file.writeTopEI(mask: operation.mask)
    case Self.stopiCSR:
      guard !operation.writes else { return false }
      old = file.topEI()
    default:
      return nil
    }

    if operation.csr == Self.stimecmpCSR, let compare = writeValue {
      var line = timerLine
      guard timer.writeCompare(compare, at: time, signal: {
        line = $0
        return true
      }) else { return false }
      timerLine = line
    }
    if operation.destination != 0 {
      setRegister(UInt64(operation.destination), old)
    }
    exportTimer(&p)
    publishInterruptLines(&p, file: file)
    advance()
    return true
  }

  /// An SBI ECALL that is not one of Tarwin's kernel-handled paravirtual
  /// calls is the §23.3 hypercall exit. Kernel-handled calls complete in
  /// registers and never reach the VMM.
  private mutating func hypercall(
    _ record: ExitRecord, effect: (RVGuestEffect) -> Void
  ) -> Step {
    switch rvParavirtualCall(
      a7: register(17), a6: register(16), a0: register(10), a1: register(11),
      a2: register(12), cpuCount: UInt64(configuration.cpuCount),
      physicalBits: configuration.physicalBits)
    {
    case .complete(let first, let second):
      setRegister(10, first)
      setRegister(11, second)
    case .stealTime(let address, let result):
      setStealTimeRecord(address)
      setRegister(10, result)
      setRegister(11, 0)
    case .kick(let target):
      effect(.kick(cpu: Int(target)))
      setRegister(10, 0)
      setRegister(11, 0)
    case .yield(let target):
      effect(.yield(cpu: Int(target)))
      setRegister(10, 0)
      setRegister(11, 0)
      advance()
      return .preempted
    case .stealTimeAddress, .forward:
      return .exit(record, length: 4)
    }
    advance()
    return .resume
  }

  /// A G-stage data fault: write-tracked memory the kernel resolves, or an
  /// explicit scalar VS load/store decoded into one MMIO effect. Other
  /// instruction shapes remain guest exceptions rather than guessed effects.
  private mutating func memory<P: RVProcessor>(cause: UInt64, _ p: inout P) -> Step {
    let stval = p.read(RVHypervisorField.stval)
    let htval = p.read(RVHypervisorField.htval)
    let address = (htval << 2) | (stval & 3)
    if p.resolve(violation: address, write: cause == 23) { return .resume }
    let processor = p
    guard
      let decoded = RVMMIOAccess(
        cause: cause, hstatus: p.read(RVHypervisorField.hstatus),
        stval: stval, htval: htval, htinst: p.read(RVHypervisorField.htinst),
        pc: pc, vsatp: p.read(RVHypervisorField.vsatp),
        readGPR: { register($0) },
        fetch: { processor.fetchInstruction(pc: $0) },
        registered: { processor.isDevice(physical: $0, width: $1) })
    else {
      return .exit(
        ExitRecord(
          reason: .exception, address: address, width: 0, write: cause == 23,
          data: cause, registerIndex: 0), length: 0)
    }
    let record = decoded.exit(readGPR: { register($0) })
    access = decoded
    let length = decoded.nextPC &- pc
    guard length == 2 || length == 4 else { return .failed }
    return .exit(record, length: UInt8(length))
  }

  private mutating func handle<P: RVProcessor>(
    cause: UInt64, _ p: inout P, file: inout GuestInterruptFile,
    effect: (RVGuestEffect) -> Void
  ) -> Step {
    if cause == 21 || cause == 23 { return memory(cause: cause, &p) }
    if cause == 20 {
      let address = (p.read(RVHypervisorField.htval) << 2)
        | (p.read(RVHypervisorField.stval) & 3)
      return .exit(
        ExitRecord(
          reason: .exception, address: address, width: 0, write: false,
          data: cause, registerIndex: 0), length: 0)
    }

    let pending = file.lineAsserted || timerLine
    let htinst = p.read(RVHypervisorField.htinst)
    let trappedInstruction = cause == 22 ? trapInstruction(&p, htinst: htinst) : nil
    if let record = rvSystemExit(
      cause: cause, hstatus: p.read(RVHypervisorField.hstatus), pc: pc,
      stval: trappedInstruction ?? htinst, interruptPending: pending,
      fetch: { p.fetchInstruction(pc: $0) },
      allow: { csr, _ in !Self.kernelCSR(csr) },
      readGPR: { register($0) })
    {
      switch record.reason {
      case .hypercall:
        return hypercall(record, effect: effect)
      case .wait:
        advance()
        if pending || kicked {
          kicked = false
          return .resume
        }
        halted = true
        return .exit(record, length: 0)
      case .systemRegister:
        systemRegisterTarget = Int(record.registerIndex)
        return .exit(record, length: 4)
      default:
        return .exit(record, length: 4)
      }
    }

    if cause == 22,
      let instruction = trappedInstruction,
      let operation = RVCSRAccess.decode(instruction, readGPR: { register($0) }),
      Self.kernelCSR(operation.csr),
      let handled = kernelCSRAccess(operation, &p, file: &file)
    {
      if handled { return .resume }
      return .exit(plain(.exception, cause, data: htinst), length: 0)
    }

    // WFI with an interrupt already pending completes as a no-op rather
    // than sleeping. `rvSystemExit` deliberately leaves that case here.
    if cause == 22, pending,
      let instruction = trappedInstruction, instruction == 0x1050_0073
    {
      advance()
      return .resume
    }

    // Synchronous traps the kernel does not classify as a §23.3 exit remain
    // exact guest exceptions. The cause is evidence in the data word; the
    // target-register field stays zero because this is neither MMIO nor a
    // system-register exit.
    return .exit(plain(.exception, cause, data: htinst), length: 0)
  }

  // MARK: Running

  private mutating func publishSteal<P: RVProcessor>(_ p: inout P) {
    guard let address = stealTimeRecord,
      let record = p.guestRecord(physical: address, length: StealTimeAccount.recordSize)
    else { return }
    if !steal.publish(to: record, format: .sbi, barrier: {}) { stealTimeRecord = nil }
  }

  /// Run the guest until an exit is owed to the VMM, the host needs the
  /// hart, or `slice` machine-time ticks have passed. The caller armed the
  /// run (`VirtualCpuState.begin`) and passes this vCPU's serialized IMSIC
  /// guest interrupt file.
  public mutating func run<P: RVProcessor>(
    _ p: inout P, interruptFile file: inout GuestInterruptFile, slice: UInt64,
    effect: (RVGuestEffect) -> Void
  ) -> RVRunOutcome {
    guard !failed else { return .failed }
    switch completion.resume() {
    case .incomplete: return .incomplete
    case .enter: break
    case .advance(let length):
      if length != 0 { advance(UInt64(length)) }
    case .load(let value, let length):
      if let access {
        access.completeLoad(value) { register, word in
          setRegister(register, word)
        }
      } else if let target = systemRegisterTarget {
        setRegister(UInt64(target), value)
      }
      if length != 0 { advance(UInt64(length)) }
    }
    access = nil
    systemRegisterTarget = nil
    publishSteal(&p)
    if halted {
      halted = false
      kicked = false
    }

    let start = p.machineTime()
    steal.scheduled(at: nanoseconds(sinceOrigin: start))
    var outcome = RVRunOutcome.preempted
    entryLoop: while true {
      let now = p.machineTime()
      let used = now &- start
      if used >= slice { break }
      serviceTimer(&p, at: now)
      publishInterruptLines(&p, file: file)
      p.write(RVHypervisorField.sepc, pc)
      p.write(RVHypervisorField.vsstatus, pstate)
      switch p.enter(registers: registers) {
      case .trap:
        break
      case .hostInterrupt:
        break entryLoop
      case .canceled:
        outcome = .exit(canceledExit())
        break entryLoop
      case .failed:
        failed = true
        return .failed
      }
      pc = p.read(RVHypervisorField.sepc)
      pstate = p.read(RVHypervisorField.vsstatus)
      importTimer(&p, at: p.machineTime())
      let cause = p.read(RVHypervisorField.cause)
      let step = handle(cause: cause, &p, file: &file, effect: effect)
      if case .resume = step { continue }
      switch step {
      case .exit(let record, let length):
        completion.exited(record, instructionLength: length)
        outcome = .exit(record)
      case .failed:
        failed = true
        outcome = .failed
      case .resume, .preempted:
        outcome = .preempted
      }
      break
    }
    let end = p.machineTime()
    // A guest stopped at WFI is idle rather than runnable while its creator
    // waits; every other preempted or exiting vCPU was ready to continue.
    steal.descheduled(at: nanoseconds(sinceOrigin: end), runnable: !halted)
    publishSteal(&p)
    return outcome
  }
}
