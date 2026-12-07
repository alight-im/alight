// RISC-V SBI 2.0 power-control plane for a tvmm machine (Tarwin §24.2,
// decision VM-071). The hypervisor reports the VS-mode ECALL exit; tvmm owns
// the machine-state transition the guest asked for. As in ArmPsciMachine,
// callbacks are definite pre-commit ownership boundaries and the machine lane
// supplies serialization.

public enum RvSbiSystemEvent: Equatable, Sendable {
  case shutdown
  /// Cold or warm reboot. `type` is the architectural SRST reset type and
  /// `reason` the architectural reset reason, preserved separately rather
  /// than conflated with a vendor cookie.
  case reset(type: UInt32, reason: UInt32)
}

public enum RvSbiReply: Equatable, Sendable {
  /// Return the architectural error in a0 and value in a1, then resume the
  /// calling vCPU. Even when the architecture leaves a1 unspecified after an
  /// error, tvmm chooses one exact value so the transition is testable and
  /// no stale register byte becomes contract.
  case `return`(error: UInt64, value: UInt64)
  /// HART_STOP was accepted. A successful stop does not return to the
  /// calling vCPU; the machine backend has stopped it and only HART_START
  /// may enter it again.
  case hartStopped(Int)
  /// The system transition was accepted. The vCPU is not resumed.
  case terminal(RvSbiSystemEvent)
}

public struct RvSbiMachine {
  /// SBI 2.0, the firmware interface Tarwin's rv64 platform requires.
  public static let specificationVersion: UInt64 = 2 << 24
  /// tvmm has no entries in the small integer SBI implementation registry.
  /// Its implementation identifier is the ASCII letters T V M M, documented
  /// as Tessera's implementation-specific value rather than another
  /// implementation's registered identity.
  public static let implementationID: UInt64 = 0x5456_4d4d
  /// Implementation-version zero is the first version of this plane; the
  /// number is implementation-specific by the SBI contract.
  public static let implementationVersion: UInt64 = 0
  /// The device number of this machine control plane in a snapshot.
  public static let snapshotDevice = 35

  private static let extBase: UInt64 = 0x10
  private static let extHsm: UInt64 = 0x4853_4d
  private static let extSrst: UInt64 = 0x5352_5354

  private static let success = UInt64(0)
  private static let failed = negative(1)
  private static let notSupported = negative(2)
  private static let invalidParam = negative(3)
  private static let invalidAddress = negative(5)
  private static let alreadyStarted = negative(7)

  private static let hartStarted: UInt64 = 0
  private static let hartStoppedState: UInt64 = 1

  public let topology: MachineCpuTopology
  public let executable: [GuestAperture]
  public private(set) var present: [Bool]
  public private(set) var started: [Bool]
  public private(set) var terminalEvent: RvSbiSystemEvent?

  /// The normal cold-boot shape: the first `topology.bootCount` harts are
  /// present, but only hart zero is started. This is Tarwin's rv64 entry
  /// contract and the usual SBI machine shape: secondary boot harts exist
  /// in firmware and remain stopped until the supervisor starts them with
  /// HART_START. Hot-plug capacity is absent until the machine's
  /// firmware-visible hot-plug path publishes it; this control plane never
  /// manufactures that visibility by itself.
  public init?(topology: MachineCpuTopology, executable: [GuestAperture]) {
    guard topology.architecture == .rv64, topology.identifiersAreUnique(),
      !executable.isEmpty
    else { return nil }
    self.topology = topology
    self.executable = executable
    present = [Bool](repeating: false, count: topology.maximumCount)
    started = [Bool](repeating: false, count: topology.maximumCount)
    for index in 0..<topology.bootCount {
      present[index] = true
      started[index] = index == 0
    }
  }

  public func hartIsPresent(_ index: Int) -> Bool {
    index >= 0 && index < present.count && present[index]
  }

  public func hartIsStarted(_ index: Int) -> Bool {
    index >= 0 && index < started.count && started[index]
  }

  /// Publish one hot-added hart in HSM's stopped state. Publication is the
  /// firmware-visibility half of hot-plug; the runtime admits it only where
  /// the machine composition has such a path.
  public mutating func publishHart(_ index: Int) -> Bool {
    guard terminalEvent == nil, index >= topology.bootCount, index >= 0,
      index < present.count, !present[index]
    else { return false }
    present[index] = true
    started[index] = false
    return true
  }

  /// Withdraw one stopped hot-added hart after its firmware withdrawal has
  /// committed. Boot harts are permanent machine composition.
  public mutating func withdrawHart(_ index: Int) -> Bool {
    guard terminalEvent == nil, index > 0, index >= topology.bootCount,
      index < present.count, present[index], !started[index]
    else { return false }
    present[index] = false
    return true
  }

  /// Re-establish the cold power state after the machine owner has completed
  /// the architectural reset of memory and devices. Hot-added harts remain
  /// firmware-present but stopped. The terminal transition is latched until
  /// this point so no vCPU can continue the pre-reset machine by mistake.
  public mutating func machineDidReset() {
    terminalEvent = nil
    for index in started.indices {
      started[index] = present[index] && index == 0
    }
  }

  private static func negative(_ magnitude: Int64) -> UInt64 {
    UInt64(bitPattern: -magnitude)
  }

  private func cpuIndex(forHart hart: UInt64) -> Int? {
    // MachineCpuTopology's rv64 identifier is the flat virtual hart index,
    // so decoding is a bounds check, not a scan over history or processors.
    guard let index = Int(exactly: hart), index >= 0, index < present.count,
      topology.identifier(index) == .rv64Hart(hart)
    else { return nil }
    return index
  }

  private func validEntry(_ address: UInt64) -> Bool {
    // With the C extension in the rv64 baseline, instruction fetch can be
    // halfword-aligned. The VMM checks the executable extent and minimum
    // fetch quantum; whether a particular compressed or uncompressed first
    // instruction is valid at that address is the hart's architectural
    // execution behavior, not a fact SBI lets the implementation invent.
    guard address & 1 == 0 else { return false }
    for extent in executable where containsSpan(extent, address, 2) { return true }
    return false
  }

  private mutating func terminal(_ event: RvSbiSystemEvent) -> RvSbiReply {
    guard terminalEvent == nil else { return .terminal(terminalEvent!) }
    terminalEvent = event
    return .terminal(event)
  }

  private func hsmProbeValue(extensionID: UInt64) -> UInt64 {
    switch extensionID {
    case Self.extBase, Self.extHsm, Self.extSrst: return 1
    default: return 0
    }
  }

  /// Dispatch one SBI 2.0 ECALL. `extensionID` and `functionID` are the exact
  /// a7/a6 words and the arguments the exact a0...a5 words. Unsupported
  /// extensions and functions return SBI_ERR_NOT_SUPPORTED; no timer, fence,
  /// IPI, suspend or vendor service is approximated here because those belong
  /// to their own implemented contracts.
  public mutating func call(
    extensionID: UInt64,
    functionID: UInt64,
    cpu: Int,
    argument0: UInt64,
    argument1: UInt64,
    argument2: UInt64,
    argument3: UInt64,
    argument4: UInt64,
    argument5: UInt64,
    startHart: (Int, UInt64, UInt64) -> Bool,
    stopHart: (Int) -> Bool
  ) -> RvSbiReply {
    guard terminalEvent == nil else { return .terminal(terminalEvent!) }
    guard hartIsStarted(cpu) else { return .return(error: Self.failed, value: 0) }

    switch extensionID {
    case Self.extBase:
      guard functionID <= 6 else {
        return .return(error: Self.notSupported, value: 0)
      }
      switch functionID {
      case 0: return .return(error: Self.success, value: Self.specificationVersion)
      case 1: return .return(error: Self.success, value: Self.implementationID)
      case 2: return .return(error: Self.success, value: Self.implementationVersion)
      case 3: return .return(error: Self.success, value: hsmProbeValue(extensionID: argument0))
      case 4, 5, 6:
        // Zero is always a legal mvendorid/marchid/mimpid CSR value. A
        // virtual machine has no physical vendor or implementation number
        // to claim.
        return .return(error: Self.success, value: 0)
      default: return .return(error: Self.notSupported, value: 0)
      }

    case Self.extHsm:
      switch functionID {
      case 0:  // HART_START(hartid, start_addr, opaque)
        guard let target = cpuIndex(forHart: argument0), hartIsPresent(target) else {
          return .return(error: Self.invalidParam, value: 0)
        }
        guard !started[target] else { return .return(error: Self.alreadyStarted, value: 0) }
        guard validEntry(argument1) else { return .return(error: Self.invalidAddress, value: 0) }
        guard startHart(target, argument1, argument2) else {
          return .return(error: Self.failed, value: 0)
        }
        started[target] = true
        return .return(error: Self.success, value: 0)

      case 1:  // HART_STOP()
        guard stopHart(cpu) else { return .return(error: Self.failed, value: 0) }
        started[cpu] = false
        return .hartStopped(cpu)

      case 2:  // HART_GET_STATUS(hartid)
        guard let target = cpuIndex(forHart: argument0), hartIsPresent(target) else {
          return .return(error: Self.invalidParam, value: 0)
        }
        return .return(
          error: Self.success,
          value: started[target] ? Self.hartStarted : Self.hartStoppedState)

      default:
        // HART_SUSPEND and later HSM functions are their own power-state
        // contract. tvmm does not fabricate wake or resume behavior.
        return .return(error: Self.notSupported, value: 0)
      }

    case Self.extSrst:
      guard functionID == 0 else { return .return(error: Self.notSupported, value: 0) }
      // SRST's type and reason are 32-bit quantities even in an XLEN-bit
      // register; upper bits and reserved values are invalid, never masked.
      guard argument0 <= UInt64(UInt32.max), argument1 <= UInt64(UInt32.max)
      else { return .return(error: Self.invalidParam, value: 0) }
      let type = UInt32(argument0)
      let reason = UInt32(argument1)
      guard type <= 2, reason <= 1 else {
        return .return(error: Self.invalidParam, value: 0)
      }
      if type == 0 { return terminal(.shutdown) }
      return terminal(.reset(type: type, reason: reason))

    default:
      return .return(error: Self.notSupported, value: 0)
    }
  }
}

extension RvSbiMachine {
  /// The complete stopped state of this control plane: firmware-visible
  /// hot-plug presence, HSM started state and any latched system transition.
  /// Its size is fixed in hart capacity, independent of ECALL history. The
  /// immutable topology and executable extents are not record data: they are
  /// machine construction the receiver already proved, not foreign authority.
  public func stoppedState() -> [UInt8] {
    var out = StateWriter()
    out.put(1, 1)
    out.put(UInt64(topology.maximumCount), 2)
    out.put(UInt64(topology.bootCount), 2)
    switch terminalEvent {
    case nil:
      out.put(0, 1)
      out.put(0, 4)
      out.put(0, 4)
    case .shutdown:
      out.put(1, 1)
      out.put(0, 4)
      out.put(0, 4)
    case .reset(let type, let reason):
      out.put(2, 1)
      out.put(UInt64(type), 4)
      out.put(UInt64(reason), 4)
    }
    encodeStateBits(present, into: &out)
    encodeStateBits(started, into: &out)
    return out.bytes
  }

  /// Install a record produced by `stoppedState` into this same immutable
  /// machine shape. False refuses the record whole, leaving presence, HSM
  /// state and the terminal transition unchanged. As with every stopped
  /// state, the receiver must be one that has not run since construction.
  public mutating func restoreStoppedState(_ bytes: [UInt8]) -> Bool {
    var input = StateReader(bytes)
    guard input.take(1) == 1,
      Int(input.take(2)) == topology.maximumCount,
      Int(input.take(2)) == topology.bootCount
    else { return false }
    let kind = input.take(1)
    let type = UInt32(truncatingIfNeeded: input.take(4))
    let reason = UInt32(truncatingIfNeeded: input.take(4))
    guard let restoredPresent = decodeStateBits(
      expectedCount: topology.maximumCount, from: &input),
      let restoredStarted = decodeStateBits(expectedCount: topology.maximumCount, from: &input),
      input.finished
    else { return false }

    let event: RvSbiSystemEvent?
    switch kind {
    case 0:
      guard type == 0, reason == 0 else { return false }
      event = nil
    case 1:
      guard type == 0, reason == 0 else { return false }
      event = .shutdown
    case 2:
      // Only operands SRST could have admitted may return; shutdown travels
      // as its own kind rather than reset type zero.
      guard type >= 1, type <= 2, reason <= 1 else { return false }
      event = .reset(type: type, reason: reason)
    default:
      return false
    }

    // Boot harts are permanent machine composition and a started hart must
    // be firmware-present. Checking both before assignment keeps a malformed
    // record from manufacturing either visibility or execution ownership.
    for index in 0..<topology.maximumCount {
      guard !restoredStarted[index] || restoredPresent[index] else { return false }
      if index < topology.bootCount { guard restoredPresent[index] else { return false } }
    }
    present = restoredPresent
    started = restoredStarted
    terminalEvent = event
    return true
  }
}
