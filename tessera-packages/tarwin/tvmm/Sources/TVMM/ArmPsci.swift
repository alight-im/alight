// AArch64 PSCI 1.1 control plane for a tvmm machine. The hypervisor reports
// the HVC exit; tvmm owns the power-state transitions the guest asked for.
// Callbacks are definite pre-commit ownership boundaries: false means the
// action had no effect, true means the machine backend accepted exactly one
// complete action. External serialization is supplied by the VM device loop.

public enum ArmPsciSystemEvent: Equatable, Sendable {
  case shutdown
  /// Legacy PSCI SYSTEM_RESET. It has no reset-type or cookie operands and
  /// must not be conflated with SYSTEM_RESET2's warm-reset type.
  case systemReset
  /// SYSTEM_RESET2, with its exact architectural/vendor type and cookie.
  case systemReset2(type: UInt32, cookie: UInt64)
}

public enum ArmPsciReply: Equatable, Sendable {
  /// Return one architected x0 value and resume the calling vCPU.
  case `return`(UInt64)
  /// CPU_OFF was accepted. A successful CPU_OFF does not return to the
  /// calling vCPU; the machine backend has stopped it and only a later
  /// CPU_ON may enter it again.
  case cpuPoweredOff(Int)
  /// The system transition was accepted. The vCPU is not resumed. The second
  /// value is the exact x0 value the machine backend must leave in the
  /// stopped register bank: if a host erroneously re-enters the vCPU, PSCI
  /// requires it to observe INTERNAL_FAILURE.
  case terminal(ArmPsciSystemEvent, erroneousResumeValue: UInt64)
}

public struct ArmPsciMachine {
  public static let version: UInt64 = 0x0001_0001
  /// The device number of this machine control plane in a snapshot.
  public static let snapshotDevice = 34

  private static let fnVersion: UInt32 = 0x8400_0000
  private static let fnCpuSuspend32: UInt32 = 0x8400_0001
  private static let fnCpuSuspend64: UInt32 = 0xc400_0001
  private static let fnCpuOff: UInt32 = 0x8400_0002
  private static let fnCpuOn32: UInt32 = 0x8400_0003
  private static let fnCpuOn64: UInt32 = 0xc400_0003
  private static let fnAffinityInfo32: UInt32 = 0x8400_0004
  private static let fnAffinityInfo64: UInt32 = 0xc400_0004
  private static let fnMigrateInfoType: UInt32 = 0x8400_0006
  private static let fnSystemOff: UInt32 = 0x8400_0008
  private static let fnSystemReset: UInt32 = 0x8400_0009
  private static let fnFeatures: UInt32 = 0x8400_000a
  private static let fnSystemReset2_32: UInt32 = 0x8400_0012
  private static let fnSystemReset2_64: UInt32 = 0xc400_0012

  private static let notSupported = negativePsci(1)
  private static let invalidParameters = negativePsci(2)
  private static let alreadyOn = negativePsci(4)
  private static let internalFailure = negativePsci(6)
  private static let invalidAddress = negativePsci(9)
  private static let affinityOn: UInt64 = 0
  private static let affinityOff: UInt64 = 1
  private static let trustedOsMultiprocessor: UInt64 = 2

  /// MPIDR affinity bits: Aff0/1/2 at bits 0...23 and Aff3 at bits 32...39.
  /// MPIDR control bits (MT, U and bit 31) are not part of a PSCI affinity
  /// target. This is the architectural MPIDR_HWID_BITMASK shape.
  private static let affinityMask: UInt64 = 0x0000_00ff_00ff_ffff

  public let topology: MachineCpuTopology
  public let executable: [GuestAperture]
  public private(set) var present: [Bool]
  public private(set) var poweredOn: [Bool]
  public private(set) var terminalEvent: ArmPsciSystemEvent?

  /// The normal cold-boot shape: the first `topology.bootCount` CPUs are
  /// present and powered on, while hot-plug capacity is absent until
  /// `publishCpu` publishes it. CPU zero is always present and on.
  public init?(topology: MachineCpuTopology, executable: [GuestAperture]) {
    guard topology.architecture == .aarch64, topology.identifiersAreUnique(),
      !executable.isEmpty
    else { return nil }
    self.topology = topology
    self.executable = executable
    present = [Bool](repeating: false, count: topology.maximumCount)
    poweredOn = [Bool](repeating: false, count: topology.maximumCount)
    for index in 0..<topology.bootCount {
      present[index] = true
      poweredOn[index] = true
    }
  }

  public func cpuIsPresent(_ index: Int) -> Bool {
    index >= 0 && index < present.count && present[index]
  }

  public func cpuIsPoweredOn(_ index: Int) -> Bool {
    index >= 0 && index < poweredOn.count && poweredOn[index]
  }

  /// Publish one hot-added CPU in the architectural off state. Boot-capacity
  /// CPUs are part of the cold machine and cannot be republished.
  public mutating func publishCpu(_ index: Int) -> Bool {
    guard terminalEvent == nil, index >= topology.bootCount, index >= 0,
      index < present.count, !present[index]
    else { return false }
    present[index] = true
    poweredOn[index] = false
    return true
  }

  /// Withdraw a hot-added CPU after it has been powered off and quiesced.
  /// CPU zero is permanent machine composition, so no guest action can make
  /// the boot identifier disappear.
  public mutating func withdrawCpu(_ index: Int) -> Bool {
    guard terminalEvent == nil, index > 0, index >= topology.bootCount,
      index < present.count, present[index], !poweredOn[index]
    else { return false }
    present[index] = false
    return true
  }

  /// Re-establish the cold power state after the machine owner has completed
  /// a real architectural reset of devices and memory. Hot-added CPUs remain
  /// firmware-present but offline; reset does not destroy their backing. The
  /// terminal transition is latched until this point so no vCPU can continue
  /// the pre-reset machine while reset is still incomplete.
  public mutating func machineDidReset() {
    terminalEvent = nil
    for index in poweredOn.indices {
      poweredOn[index] = present[index] && index < topology.bootCount
    }
  }

  private static func negativePsci(_ magnitude: Int32) -> UInt64 {
    UInt64(bitPattern: Int64(-Int64(magnitude)))
  }

  private static func validAffinity(_ affinity: UInt64) -> Bool {
    affinity & ~affinityMask == 0
  }

  private func affinityOf(_ coordinate: MachineCpuCoordinate) -> UInt64 {
    UInt64(coordinate.thread)
      | UInt64(coordinate.core) << 8
      | UInt64(coordinate.socket & 0xff) << 16
      | UInt64((coordinate.socket >> 8) & 0xff) << 32
  }

  private func cpuIndex(forAffinity affinity: UInt64) -> Int? {
    guard Self.validAffinity(affinity) else { return nil }
    let thread = Int(affinity & 0xff)
    let core = Int((affinity >> 8) & 0xff)
    let socket = Int((affinity >> 16) & 0xff) | Int((affinity >> 32) & 0xff) << 8
    guard thread < topology.threadsPerCore, core < topology.coresPerSocket,
      socket < topology.sockets
    else { return nil }
    return (socket * topology.coresPerSocket + core) * topology.threadsPerCore + thread
  }

  private func affinityMatches(_ index: Int, target: UInt64, lowestLevel: UInt64) -> Bool {
    guard lowestLevel <= 3, let coordinate = topology.coordinate(index) else { return false }
    let clearBits = lowestLevel * 8
    let mask = Self.affinityMask & ~(clearBits == 0 ? 0 : (UInt64(1) << clearBits) - 1)
    return affinityOf(coordinate) & mask == target & mask
  }

  private func validEntry(_ address: UInt64) -> Bool {
    guard address & 3 == 0 else { return false }
    for extent in executable where containsSpan(extent, address, 4) { return true }
    return false
  }

  private mutating func system(
    _ event: ArmPsciSystemEvent, _ accept: (ArmPsciSystemEvent, UInt64) -> Bool
  ) -> ArmPsciReply {
    // The backend prepares the exact register-bank value an erroneous resume
    // would observe before the transition becomes visible. Otherwise a host
    // failure after acceptance could turn a terminal PSCI transition into an
    // ambiguous resumed vCPU.
    guard terminalEvent == nil, accept(event, Self.internalFailure) else {
      return .return(Self.internalFailure)
    }
    terminalEvent = event
    return .terminal(event, erroneousResumeValue: Self.internalFailure)
  }

  /// Dispatch one HVC/SMC32-or-SMC64 PSCI function. `function` is the exact
  /// guest x0 function identifier; arguments are x1...x3 before narrowing.
  /// Unsupported suspend and migration operations return NOT_SUPPORTED rather
  /// than approximating power semantics tvmm has not implemented. The caller
  /// must serialize invocations for one machine; the state transition itself
  /// is atomic with its callback by contract.
  public mutating func call(
    function: UInt32,
    cpu: Int,
    argument1: UInt64,
    argument2: UInt64,
    argument3: UInt64,
    startCpu: (Int, UInt64, UInt64) -> Bool,
    stopCpu: (Int) -> Bool,
    acceptSystem: (ArmPsciSystemEvent, UInt64) -> Bool
  ) -> ArmPsciReply {
    guard terminalEvent == nil, cpuIsPoweredOn(cpu) else {
      return .return(Self.internalFailure)
    }

    switch function {
    case Self.fnVersion:
      return .return(Self.version)

    case Self.fnFeatures:
      switch UInt32(truncatingIfNeeded: argument1) {
      case Self.fnVersion, Self.fnCpuOff, Self.fnCpuOn32, Self.fnCpuOn64,
        Self.fnAffinityInfo32, Self.fnAffinityInfo64, Self.fnMigrateInfoType,
        Self.fnSystemOff, Self.fnSystemReset, Self.fnFeatures,
        Self.fnSystemReset2_32, Self.fnSystemReset2_64:
        return .return(0)
      default:
        return .return(Self.notSupported)
      }

    case Self.fnMigrateInfoType:
      // There is no migratable uniprocessor trusted OS inside tvmm's guest.
      return .return(Self.trustedOsMultiprocessor)

    case Self.fnCpuOff:
      guard stopCpu(cpu) else { return .return(Self.internalFailure) }
      poweredOn[cpu] = false
      return .cpuPoweredOff(cpu)

    case Self.fnCpuOn32, Self.fnCpuOn64:
      let narrow = function == Self.fnCpuOn32
      let targetAffinity = narrow ? argument1 & 0xffff_ffff : argument1
      let entry = narrow ? argument2 & 0xffff_ffff : argument2
      let context = narrow ? argument3 & 0xffff_ffff : argument3
      guard let target = cpuIndex(forAffinity: targetAffinity), cpuIsPresent(target)
      else { return .return(Self.invalidParameters) }
      guard !poweredOn[target] else { return .return(Self.alreadyOn) }
      guard validEntry(entry) else { return .return(Self.invalidAddress) }
      guard startCpu(target, entry, context) else { return .return(Self.internalFailure) }
      poweredOn[target] = true
      return .return(0)

    case Self.fnAffinityInfo32, Self.fnAffinityInfo64:
      let target = function == Self.fnAffinityInfo32 ? argument1 & 0xffff_ffff : argument1
      let level = function == Self.fnAffinityInfo32 ? argument2 & 0xffff_ffff : argument2
      guard Self.validAffinity(target), level <= 3 else {
        return .return(Self.invalidParameters)
      }
      var matching = false
      for index in 0..<present.count where present[index]
        && affinityMatches(index, target: target, lowestLevel: level)
      {
        matching = true
        if poweredOn[index] { return .return(Self.affinityOn) }
      }
      return .return(matching ? Self.affinityOff : Self.invalidParameters)

    case Self.fnSystemOff:
      return system(.shutdown, acceptSystem)

    case Self.fnSystemReset:
      return system(.systemReset, acceptSystem)

    case Self.fnSystemReset2_32, Self.fnSystemReset2_64:
      let type = UInt32(truncatingIfNeeded: argument1)
      let cookie = function == Self.fnSystemReset2_32 ? argument2 & 0xffff_ffff : argument2
      // Zero is architectural warm reset; values with bit 31 set are vendor
      // reset types whose interpretation belongs to explicit machine
      // composition. Reserved nonzero non-vendor types are invalid.
      guard type == 0 || type & 0x8000_0000 != 0 else {
        return .return(Self.invalidParameters)
      }
      return system(.systemReset2(type: type, cookie: cookie), acceptSystem)

    case Self.fnCpuSuspend32, Self.fnCpuSuspend64:
      return .return(Self.notSupported)

    default:
      return .return(Self.notSupported)
    }
  }
}

extension ArmPsciMachine {
  /// The complete stopped state of this control plane: hot-plug presence,
  /// architectural power state and any latched terminal system transition.
  /// The record is fixed in the machine's CPU capacity, independent of call
  /// history. It deliberately omits the topology and executable extents as
  /// data: restoration is into the same immutable machine construction, so
  /// accepting them from the record would let foreign bytes reshape authority.
  public func stoppedState() -> [UInt8] {
    var out = StateWriter()
    out.put(1, 1)
    out.put(UInt64(topology.maximumCount), 2)
    out.put(UInt64(topology.bootCount), 2)
    switch terminalEvent {
    case nil:
      out.put(0, 1)
      out.put(0, 4)
      out.put(0, 8)
    case .shutdown:
      out.put(1, 1)
      out.put(0, 4)
      out.put(0, 8)
    case .systemReset:
      out.put(2, 1)
      out.put(0, 4)
      out.put(0, 8)
    case .systemReset2(let type, let cookie):
      out.put(3, 1)
      out.put(UInt64(type), 4)
      out.put(cookie, 8)
    }
    encodeStateBits(present, into: &out)
    encodeStateBits(poweredOn, into: &out)
    return out.bytes
  }

  /// Install a record produced by `stoppedState` into this same immutable
  /// machine shape. False means the record was refused whole: presence,
  /// power state and the terminal transition are all left exactly as they
  /// were. The receiver must be a control plane that has not run since
  /// machine construction, as with every stopped-state restore.
  public mutating func restoreStoppedState(_ bytes: [UInt8]) -> Bool {
    var input = StateReader(bytes)
    guard input.take(1) == 1,
      Int(input.take(2)) == topology.maximumCount,
      Int(input.take(2)) == topology.bootCount
    else { return false }
    let kind = input.take(1)
    let type = UInt32(truncatingIfNeeded: input.take(4))
    let cookie = input.take(8)
    guard let restoredPresent = decodeStateBits(
      expectedCount: topology.maximumCount, from: &input),
      let restoredPowered = decodeStateBits(expectedCount: topology.maximumCount, from: &input),
      input.finished
    else { return false }

    let event: ArmPsciSystemEvent?
    switch kind {
    case 0:
      guard type == 0, cookie == 0 else { return false }
      event = nil
    case 1:
      guard type == 0, cookie == 0 else { return false }
      event = .shutdown
    case 2:
      guard type == 0, cookie == 0 else { return false }
      event = .systemReset
    case 3:
      // Only forms CPU_SYSTEM_RESET2 could have admitted may return.
      guard type == 0 || type & 0x8000_0000 != 0 else { return false }
      event = .systemReset2(type: type, cookie: cookie)
    default:
      return false
    }

    // Presence is permanent for boot-capacity processors, and no processor
    // can be powered while absent. Restoring those invariants is what makes
    // a foreign record incapable of creating firmware visibility the machine
    // never had.
    for index in 0..<topology.maximumCount {
      guard !restoredPowered[index] || restoredPresent[index] else { return false }
      if index < topology.bootCount { guard restoredPresent[index] else { return false } }
    }
    present = restoredPresent
    poweredOn = restoredPowered
    terminalEvent = event
    return true
  }
}

/// Device-tree publication for the HVC PSCI control plane implemented above.
/// PSCI 1.0-and-later bindings do not carry function numbers; they are the
/// architectural SMCCC identifiers. The compatible list includes the exact
/// implemented major revision plus the backward-compatible 0.2 and original
/// forms required by the binding.
public func armPsciFirmwareNode() -> FdtNode {
  FdtNode(
    name: "psci",
    properties: [
      FdtProperty(
        name: "compatible",
        value: fdtStringList(["arm,psci-1.0", "arm,psci-0.2", "arm,psci"])),
      FdtProperty(name: "method", value: fdtString("hvc")),
    ])
}
