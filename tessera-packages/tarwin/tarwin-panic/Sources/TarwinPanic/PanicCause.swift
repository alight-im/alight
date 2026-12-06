// Tarwin §30.1 and §35: why the kernel panics. A cause is a fixed-size value
// built without allocation at the point of failure. Its `TARWIN-P` code is
// the diagnostic the panic record (§28.4) carries; the remaining words say
// which of §30.1's conditions occurred and where.

/// The `TARWIN-P<NNNN>` diagnostics of section 35.
public enum PanicCode: UInt16, Sendable, Equatable {
  case unexpectedKernelFault = 1
  case assertionFailed = 2
  case memoryCorruption = 3
  case lockOrderCycle = 4
  case systemCriticalProcessLost = 5
  case lockupDetected = 6
  case uncorrectableMemoryError = 7

  /// Bytes in the ASCII spelling `TARWIN-P<NNNN>`.
  @_semantics("tarwin.context.any")
  public static var spellingLength: Int { 12 }

  /// Emit the ASCII spelling of section 35, one byte per index, in order.
  @_semantics("tarwin.context.any")
  public func spell(_ put: (Int, UInt8) -> Void) {
    // "TARWIN-P"
    put(0, 0x54)
    put(1, 0x41)
    put(2, 0x52)
    put(3, 0x57)
    put(4, 0x49)
    put(5, 0x4e)
    put(6, 0x2d)
    put(7, 0x50)
    var value = rawValue
    var index = 11
    while index >= 8 {
      put(index, 0x30 + UInt8(value % 10))
      value /= 10
      index -= 1
    }
  }
}

/// Whether the running kernel is a release or a debug image (boot information
/// block security state, bit 1).
public enum KernelImageKind: UInt8, Sendable, Equatable {
  case release = 0
  case debug = 1
}

/// Which of section 30.1's conditions raised the panic.
public enum PanicReason: UInt8, Sendable, Equatable {
  /// A fault taken in kernel mode that no copy-routine fixup covers (§18.3).
  case kernelFault = 1
  /// A kernel trap site executed; the site names its own `TARWIN-P` code.
  case kernelTrap = 2
  /// A failed internal assertion.
  case assertion = 3
  /// Memory tagging reported a kernel tag-check fault.
  case tagCheck = 4
  /// The kernel allocator found a damaged object, free list or quarantine.
  case allocatorCorruption = 5
  /// Lock-order validation found a cycle (§15.3).
  case lockOrderCycle = 6
  /// A system-critical process exited or was terminated.
  case criticalProcessExited = 7
  /// `tessera.init` could not restart a system-critical service (§30.2).
  case criticalServiceNotRestarted = 8
  /// Memory pressure would have had to jetsam a system-critical process (§13.8).
  case criticalProcessJetsam = 9
  /// A CPU did not schedule for the soft-lockup interval (§30.2).
  case softLockup = 10
  /// A CPU did not take interrupts for the hard-lockup interval (§30.2).
  case hardLockup = 11
  /// An uncorrectable memory error in kernel memory (§18.4).
  case uncorrectableMemoryError = 12
  /// A kernel frame found its stack guard changed before returning (§25.2).
  case stackGuard = 13

  /// The code this reason reports. A kernel trap carries its site's code, so
  /// it has no single one.
  @_semantics("tarwin.context.any")
  var fixedCode: PanicCode? {
    switch self {
    case .kernelFault: return .unexpectedKernelFault
    case .kernelTrap: return nil
    case .assertion: return .assertionFailed
    case .tagCheck, .allocatorCorruption, .stackGuard: return .memoryCorruption
    case .lockOrderCycle: return .lockOrderCycle
    case .criticalProcessExited, .criticalServiceNotRestarted, .criticalProcessJetsam:
      return .systemCriticalProcessLost
    case .softLockup, .hardLockup: return .lockupDetected
    case .uncorrectableMemoryError: return .uncorrectableMemoryError
    }
  }
}

/// One panic cause. `subject` and `detail` depend on the reason and are
/// documented at each constructor; unused words are zero.
public struct PanicCause: Sendable, Equatable {
  public let code: PanicCode
  public let reason: PanicReason
  /// The CPU the condition concerns: the faulting CPU, or the stalled one.
  public let cpu: UInt32
  /// Kernel program counter of the failure, or 0 when it has none.
  public let pc: UInt64
  /// Faulting or damaged address, or 0.
  public let address: UInt64
  public let subject: UInt64
  public let detail: UInt64

  @_semantics("tarwin.context.any")
  init(
    _ code: PanicCode, _ reason: PanicReason, cpu: UInt32, pc: UInt64 = 0, address: UInt64 = 0,
    subject: UInt64 = 0, detail: UInt64 = 0
  ) {
    self.code = code
    self.reason = reason
    self.cpu = cpu
    self.pc = pc
    self.address = address
    self.subject = subject
    self.detail = detail
  }

  /// An unexpected kernel fault. `subject` is the architecture's fault
  /// syndrome (ESR_EL1, the x64 vector and error code, scause).
  @_semantics("tarwin.context.any")
  public static func kernelFault(
    cpu: UInt32, pc: UInt64, address: UInt64, syndrome: UInt64
  ) -> PanicCause {
    PanicCause(.unexpectedKernelFault, .kernelFault, cpu: cpu, pc: pc, address: address,
      subject: syndrome)
  }

  /// A kernel trap site. `siteCode` is the number from the image's trap-site
  /// table; a number that is not a section 35 panic code is itself evidence
  /// of a damaged table and is reported as an unexpected kernel fault, with
  /// the number kept in `detail`.
  @_semantics("tarwin.context.any")
  public static func kernelTrap(cpu: UInt32, pc: UInt64, siteCode: UInt16) -> PanicCause {
    PanicCause(PanicCode(rawValue: siteCode) ?? .unexpectedKernelFault, .kernelTrap, cpu: cpu,
      pc: pc, detail: UInt64(siteCode))
  }

  /// A failed assertion. `subject` identifies the assertion site (the build's
  /// assertion identifier).
  @_semantics("tarwin.context.any")
  public static func assertion(cpu: UInt32, pc: UInt64, site: UInt64) -> PanicCause {
    PanicCause(.assertionFailed, .assertion, cpu: cpu, pc: pc, subject: site)
  }

  /// A kernel tag-check fault. `subject` is the fault syndrome.
  @_semantics("tarwin.context.any")
  public static func tagCheck(
    cpu: UInt32, pc: UInt64, address: UInt64, syndrome: UInt64
  ) -> PanicCause {
    PanicCause(.memoryCorruption, .tagCheck, cpu: cpu, pc: pc, address: address,
      subject: syndrome)
  }

  /// Allocator-detected corruption. `subject` is the allocation type
  /// identifier of the damaged zone and `detail` the allocator's check that
  /// failed.
  @_semantics("tarwin.context.any")
  public static func allocatorCorruption(
    cpu: UInt32, pc: UInt64, address: UInt64, type: UInt64, check: UInt64
  ) -> PanicCause {
    PanicCause(.memoryCorruption, .allocatorCorruption, cpu: cpu, pc: pc, address: address,
      subject: type, detail: check)
  }

  /// A kernel frame whose stack guard no longer matched when it was about to
  /// return (§25.2). The frame's saved state cannot be trusted, so `pc` is
  /// zero unless the failure entry was handed the checking code's address;
  /// the capture's backtrace starts in the frame that failed.
  @_semantics("tarwin.context.any")
  public static func stackGuard(cpu: UInt32, pc: UInt64 = 0) -> PanicCause {
    PanicCause(.memoryCorruption, .stackGuard, cpu: cpu, pc: pc)
  }

  /// A lock-order cycle between two lock classes. Only debug images build
  /// lock-order validation; a report on a release image cannot come from the
  /// validator, so there it is an unexpected kernel fault.
  @_semantics("tarwin.context.any")
  public static func lockOrderCycle(
    image: KernelImageKind, cpu: UInt32, pc: UInt64, held: UInt64, acquiring: UInt64
  ) -> PanicCause {
    PanicCause(image == .debug ? .lockOrderCycle : .unexpectedKernelFault, .lockOrderCycle,
      cpu: cpu, pc: pc, subject: held, detail: acquiring)
  }

  /// A system-critical process was lost. `subject` is the process's kernel
  /// object identifier and `detail` its termination reason.
  @_semantics("tarwin.context.any")
  public static func criticalProcessExited(
    cpu: UInt32, process: UInt64, terminationReason: UInt64
  ) -> PanicCause {
    PanicCause(.systemCriticalProcessLost, .criticalProcessExited, cpu: cpu, subject: process,
      detail: terminationReason)
  }

  /// A system-critical service could not be restarted. `subject` is the
  /// service identifier and `detail` the number of restarts attempted.
  @_semantics("tarwin.context.any")
  public static func criticalServiceNotRestarted(
    cpu: UInt32, service: UInt64, attempts: UInt64
  ) -> PanicCause {
    PanicCause(.systemCriticalProcessLost, .criticalServiceNotRestarted, cpu: cpu,
      subject: service, detail: attempts)
  }

  /// Jetsam would have had to take a system-critical process. `subject` is
  /// that process and `detail` the footprint that could not be reclaimed.
  @_semantics("tarwin.context.any")
  public static func criticalProcessJetsam(
    cpu: UInt32, process: UInt64, footprint: UInt64
  ) -> PanicCause {
    PanicCause(.systemCriticalProcessLost, .criticalProcessJetsam, cpu: cpu, subject: process,
      detail: footprint)
  }

  /// A lockup. `cpu` is the stalled CPU, `subject` the CPU that detected it
  /// and `detail` how long it had stalled, in nanoseconds.
  @_semantics("tarwin.context.any")
  public static func lockup(
    _ kind: LockupKind, cpu: UInt32, detectedBy observer: UInt32, stalledNanoseconds: UInt64
  ) -> PanicCause {
    PanicCause(.lockupDetected, kind == .soft ? .softLockup : .hardLockup, cpu: cpu,
      subject: UInt64(observer), detail: stalledNanoseconds)
  }

  /// An uncorrectable error in kernel memory. `address` is the physical
  /// address when the machine-check evidence proves one, `subject` the
  /// architecture's primary error-status word and `detail` its auxiliary
  /// syndrome word (zero when the architecture or record has none). The
  /// architecture-specific panic-fault package defines which registers those
  /// words are; keeping them separate preserves evidence that does not fit
  /// the physical-address field.
  @_semantics("tarwin.context.any")
  public static func uncorrectableMemoryError(
    cpu: UInt32, physicalAddress: UInt64, record: UInt64, detail: UInt64 = 0
  ) -> PanicCause {
    PanicCause(.uncorrectableMemoryError, .uncorrectableMemoryError, cpu: cpu,
      address: physicalAddress, subject: record, detail: detail)
  }
}

/// What a fault taken in kernel mode means (§18.3).
public enum KernelFaultDisposition: Sendable, Equatable {
  /// The faulting instruction belongs to a copy routine; resume at its fixup.
  case resume(at: UInt64)
  case panic(PanicCause)
}

/// Kernel faults are either expected faults in copy routines or panics.
/// `fixup` looks the faulting program counter up in the image's fixup table
/// and returns the recovery address when the instruction is a registered
/// user-copy access.
@_semantics("tarwin.context.any")
public func classifyKernelFault(
  cpu: UInt32, pc: UInt64, address: UInt64, syndrome: UInt64, fixup: (UInt64) -> UInt64?
) -> KernelFaultDisposition {
  if let target = fixup(pc) { return .resume(at: target) }
  return .panic(.kernelFault(cpu: cpu, pc: pc, address: address, syndrome: syndrome))
}

// MARK: Encoding

/// The canonical bytes of a cause, as logged under category `panic` before
/// the panic record takes the tail of the kernel log, and as kept by
/// `PanicState` for a nested panic:
///
///      0  u32  magic "TPNC"
///      4  u8   revision (1)
///      5  u8   reason
///      6  u16  code
///      8  u32  cpu
///     12  u32  CRC-32 of bytes 0..<12 and 16..<56
///     16  u64  Monotonic time of the panic, nanoseconds
///     24  u64  pc
///     32  u64  address
///     40  u64  subject
///     48  u64  detail
///
/// All integers little-endian.
public enum PanicCauseEncoding {
  @_semantics("tarwin.context.any")
  public static var byteCount: Int { 56 }
  @_semantics("tarwin.context.any")
  static var revision: UInt8 { 1 }

  @_semantics("tarwin.context.any")
  static func word(_ cause: PanicCause, _ time: UInt64, _ index: Int) -> UInt64 {
    switch index {
    case 0:
      return 0x434e_5054 | UInt64(revision) << 32 | UInt64(cause.reason.rawValue) << 40
        | UInt64(cause.code.rawValue) << 48
    case 1: return UInt64(cause.cpu)
    case 2: return time
    case 3: return cause.pc
    case 4: return cause.address
    case 5: return cause.subject
    default: return cause.detail
    }
  }

  @_semantics("tarwin.context.any")
  static func checksum(_ byte: (Int) -> UInt8) -> UInt32 {
    var crc: UInt32 = 0xffff_ffff
    var index = 0
    while index < byteCount {
      if index < 12 || index >= 16 { crc = crc32Step(crc, byte(index)) }
      index += 1
    }
    return crc ^ 0xffff_ffff
  }

  /// Write the 56 canonical bytes of `cause`.
  @_semantics("tarwin.context.any")
  public static func encode(_ cause: PanicCause, time: UInt64, _ put: (Int, UInt8) -> Void) {
    @_semantics("tarwin.context.any")
    func unchecked(_ index: Int) -> UInt8 {
      UInt8(truncatingIfNeeded: word(cause, time, index / 8) >> (UInt64(index % 8) * 8))
    }
    let crc = checksum(unchecked)
    var index = 0
    while index < byteCount {
      if index >= 12 && index < 16 {
        put(index, UInt8(truncatingIfNeeded: crc >> (UInt32(index - 12) * 8)))
      } else {
        put(index, unchecked(index))
      }
      index += 1
    }
  }

  /// Decode canonical bytes. Returns nil unless the magic, revision,
  /// checksum, reason and code are all valid and the code is one the reason
  /// can report.
  @_semantics("tarwin.context.any")
  public static func decode(
    byteCount count: Int, _ get: (Int) -> UInt8
  ) -> (cause: PanicCause, time: UInt64)? {
    guard count == byteCount else { return nil }
    @_semantics("tarwin.context.any")
    func word(_ index: Int) -> UInt64 {
      var value: UInt64 = 0
      var byte = 0
      while byte < 8 {
        value |= UInt64(get(index * 8 + byte)) << (UInt64(byte) * 8)
        byte += 1
      }
      return value
    }
    let head = word(0)
    guard head & 0xffff_ffff == 0x434e_5054, UInt8(truncatingIfNeeded: head >> 32) == revision,
      let reason = PanicReason(rawValue: UInt8(truncatingIfNeeded: head >> 40)),
      let code = PanicCode(rawValue: UInt16(truncatingIfNeeded: head >> 48))
    else { return nil }
    let second = word(1)
    guard UInt32(truncatingIfNeeded: second >> 32) == checksum(get) else { return nil }
    if let fixed = reason.fixedCode, fixed != code {
      // The one reason with two codes: a lock-order report on a release image.
      guard reason == .lockOrderCycle, code == .unexpectedKernelFault else { return nil }
    }
    let cause = PanicCause(code, reason, cpu: UInt32(truncatingIfNeeded: second), pc: word(3),
      address: word(4), subject: word(5), detail: word(6))
    return (cause, word(2))
  }
}

@_semantics("tarwin.context.any")
func crc32Step(_ crc: UInt32, _ byte: UInt8) -> UInt32 {
  var value = crc ^ UInt32(byte)
  var bit = 0
  while bit < 8 {
    value = value & 1 == 0 ? value >> 1 : (value >> 1) ^ 0xedb8_8320
    bit += 1
  }
  return value
}
