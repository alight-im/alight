import KCore
internal import _Volatile

/// The exact reason one x64 ACPI multiprocessor-wakeup start cannot be issued
/// or cannot complete. Validation is total before the first mailbox write.
/// Once the wake command has been published a timeout is terminal boot
/// evidence: ACPI supplies no cancellation, so another doorbell mechanism
/// could start the same processor twice.
public enum X64WakeupMailboxStartFailure: Error, Equatable {
  /// The caller-presented window cannot be the naturally aligned first page
  /// of the mailbox. The composition owns the firmware mapping; validation
  /// never dereferences a partial or misaligned substitute for it.
  case invalidMailboxMemory
  /// The caller-presented mapping does not name the mailbox the immutable
  /// binding admitted. A different page is not the firmware doorbell however
  /// similar its bytes look.
  case mailboxMappingMismatch(mappedPhysical: UInt64, admittedPhysical: UInt64)
  /// The command word changed after binding and is no longer Noop at the
  /// point of use. A live transaction cannot be displaced or rewritten.
  case mailboxCommandNotNoop(command: UInt16)
  /// x64 startup inventory uses the target processor's x2APIC identifier as
  /// its hardware identity. The all-ones identifier is the broadcast
  /// shorthand and wider values cannot be encoded in the mailbox.
  case targetHardwareIDNotAPICID(hardwareID: UInt64)
  /// The shared low-memory transition page is absent, unaligned or outside
  /// the architectural below-1-MiB window.
  case malformedTrampolinePage(address: UInt64)
  /// ACPI does not require the entry itself to be page aligned, but the
  /// trampoline code must be contained in its one copied physical page. An
  /// entry outside that page is not this transition.
  case wakeupEntryOutsideTrampolinePage(entryPhysical: UInt64, trampolinePhysical: UInt64)
  /// Firmware did not clear the command word within the ten-second processor
  /// startup budget. The count is the number of volatile command reads the
  /// composition made after publishing the request.
  case acknowledgmentTimeout(polls: UInt64)
}

/// The x64 ACPI multiprocessor-wakeup doorbell transaction. This type writes
/// the architectural mailbox fields directly because the copied trampoline's
/// ACPI entry is an offset inside its low-memory page, not a page-aligned
/// address. The command word is published last after a release fence and is
/// polled with volatile loads until firmware clears it. The object performs
/// no allocation and owns neither the mapping nor the trampoline.
public enum X64WakeupMailboxTransaction {
  /// Byte length of the architectural mailbox page.
  public static let bytes = 4096
  /// Byte offset of the little-endian 16-bit command word; written last and
  /// cleared by firmware as its acknowledgment.
  public static let commandOffset = 0
  /// Byte offset of the two bytes ACPI reserves beside the command word.
  public static let commandReservedOffset = 2
  /// Byte offset of the little-endian 32-bit target x2APIC identifier.
  public static let apicIDOffset = 4
  /// Byte offset of the little-endian 64-bit wakeup vector: the physical
  /// address of the trampoline's ACPI entry point.
  public static let wakeupVectorOffset = 8
  /// Byte offset of the operating system's reserved area in the mailbox.
  public static let osReservedOffset = 16
  /// Byte offset of the firmware-reserved area in the mailbox.
  public static let firmwareReservedOffset = 2048
  /// The command value requesting that firmware wake the target processor.
  public static let commandWake: UInt16 = 1
  /// IM-039's processor-online budget. IM-056 deliberately uses the same
  /// budget for firmware's mailbox acknowledgment rather than inventing a
  /// second startup concurrency shape.
  public static let acknowledgmentTimeoutNanoseconds: UInt64 = 10_000_000_000

  @inline(__always)
  private static func register<Value>(
    _ type: Value.Type, in base: UnsafeMutableRawPointer, at offset: Int
  ) -> VolatileMappedRegister<Value> {
    VolatileMappedRegister<Value>(
      unsafeBitPattern: UInt(bitPattern: base) + UInt(offset))
  }

  @inline(__always)
  private static func commandRegister(
    in base: UnsafeMutableRawPointer
  ) -> VolatileMappedRegister<UInt16> {
    register(UInt16.self, in: base, at: commandOffset)
  }

  /// Issue one wake request and wait for firmware's acknowledgment.
  ///
  /// `mailbox` must be the composition-owned mapping of the exact physical
  /// mailbox page carried by `binding`; `mappedMailboxPhysical` makes that
  /// mapping evidence explicit rather than letting a same-shaped substitute
  /// page become startup authority. `request` is the startup controller's
  /// immutable inventory request. `trampolinePhysical` is the copied
  /// transition page and `entryPhysical` its ACPI entry inside that page.
  /// `now` is the architecture's monotonic nanosecond clock. The returned
  /// count is the number of volatile command reads needed to observe the
  /// acknowledgment, including the successful read.
  @_semantics("tarwin.context.any")
  @unsafe public static func start(
    into mailbox: UnsafeMutableRawBufferPointer,
    binding: X64WakeupMailboxBinding,
    mappedMailboxPhysical: UInt64,
    request: CPUStartupRequest,
    trampolinePhysical: UInt64,
    entryPhysical: UInt64,
    now: () -> UInt64
  ) -> Result<UInt64, X64WakeupMailboxStartFailure> {
    guard mailbox.count >= bytes, let base = mailbox.baseAddress,
      UInt(bitPattern: base) % 4096 == 0
    else { return .failure(.invalidMailboxMemory) }
    let admittedPhysical = binding.mailbox.mailboxAddress
    guard mappedMailboxPhysical == admittedPhysical else {
      return .failure(.mailboxMappingMismatch(
        mappedPhysical: mappedMailboxPhysical, admittedPhysical: admittedPhysical))
    }
    guard request.hardwareID < UInt64(UInt32.max) else {
      return .failure(.targetHardwareIDNotAPICID(hardwareID: request.hardwareID))
    }
    guard trampolinePhysical != 0, trampolinePhysical & 4095 == 0,
      trampolinePhysical < 1 << 20
    else { return .failure(.malformedTrampolinePage(address: trampolinePhysical)) }
    guard entryPhysical >= trampolinePhysical,
      entryPhysical - trampolinePhysical < UInt64(bytes)
    else {
      return .failure(.wakeupEntryOutsideTrampolinePage(
        entryPhysical: entryPhysical, trampolinePhysical: trampolinePhysical))
    }

    let command = commandRegister(in: base)
    let firstCommand = command.load()
    guard firstCommand == 0 else {
      return .failure(.mailboxCommandNotNoop(command: firstCommand))
    }

    register(UInt32.self, in: base, at: apicIDOffset)
      .store(UInt32(truncatingIfNeeded: request.hardwareID).littleEndian)
    register(UInt64.self, in: base, at: wakeupVectorOffset)
      .store(entryPhysical.littleEndian)
    register(UInt16.self, in: base, at: commandReservedOffset).store(0)
    kernelMemoryFenceRelease()
    command.store(commandWake.littleEndian)

    let started = now()
    var polls: UInt64 = 0
    while true {
      polls &+= 1
      if command.load() == 0 {
        kernelMemoryFenceAcquire()
        return .success(polls)
      }
      if now() &- started >= acknowledgmentTimeoutNanoseconds {
        return .failure(.acknowledgmentTimeout(polls: polls))
      }
    }
  }
}
