/// Slot layout of the guest-hypervisor register page for one inner vCPU.
/// System-register slot numbers in the guest are exactly these slots at
/// `nestedRegisterBase + slot`; every slot is one little-endian 64-bit word.
///
/// The layout is fixed across the three hardware architectures so the same
/// kernel emulation serves FEAT_NV2, VMCS shadowing/nested SVM and nested H:
///
/// - 0: format and control
/// - 1: inner-exit interception mask of the guest hypervisor
/// - 2: program counter
/// - 3: interrupt vector
/// - 4: interrupt-return link program counter
/// - 5: interrupt-return link mask state (zero or one)
/// - 6: virtual counter offset
/// - 7: fixed-point counter multiplier, 2^32 meaning the machine rate
/// - 8: translation mode (0 direct, 1 aarch64 stage one, 2 x64, 3 rv64)
/// - 9: packed stage-one configuration (`NestedStageOneDescription`)
/// - 10: stage-one root intermediate physical address
/// - 11: count of instructions the inner vCPU has executed
/// - 12...15: list registers
/// - 16...46: general registers 0...30
/// - 47...50: exit cause, qualification, address and instruction register
/// - 51: x64 user protection-key register PKRU; zero and reserved on the
///   other architectures
/// - 52...53: aarch64 high-half (TTBR1) packed stage-one configuration and
///   root intermediate physical address; zero and reserved when bit 13 of the
///   control word is clear or the architecture is not aarch64
///
/// The exit fields are output state written before control returns to either
/// consumer. Cause zero means no exit is recorded; every architectural exit
/// cause is nonzero.
/// Format/control bits 0...7 hold the format version, one. Bit 8 is the
/// current interrupt mask, bit 9 enables port I/O instructions, bit 10 asks
/// for a maintenance exit when the last list interrupt ends, bit 11 is the
/// inner privilege (zero user, one supervisor), bit 12 exposes nested
/// virtualization to the inner guest, bit 13 admits the aarch64 high-half
/// translation bank in slots 52...53 (reserved zero on x64 and rv64), and
/// bits 16...23 hold the outer architecture's `NestedArchitecture` value
/// plus one. Every other bit is reserved zero. A list register is interrupt
/// number in bits 0...31 and
/// state in bits 32...33 (0 empty, 1 pending, 2 active); every other bit is
/// reserved zero and interrupt number 1,023 (the spurious value) is invalid.
public enum NestedRegisterLayout {
  public static let formatControl: UInt64 = 0
  public static let interceptMask: UInt64 = 1
  public static let programCounter: UInt64 = 2
  public static let interruptVector: UInt64 = 3
  public static let linkPC: UInt64 = 4
  public static let linkMask: UInt64 = 5
  public static let counterOffset: UInt64 = 6
  public static let counterScale: UInt64 = 7
  public static let translationMode: UInt64 = 8
  public static let stage1Configuration: UInt64 = 9
  public static let stage1Root: UInt64 = 10
  public static let executed: UInt64 = 11
  public static let firstListRegister: UInt64 = 12
  public static let firstGeneralRegister: UInt64 = 16
  public static let exitCause: UInt64 = 47
  public static let exitQualification: UInt64 = 48
  public static let exitAddress: UInt64 = 49
  public static let exitInstructionRegister: UInt64 = 50
  public static let x64ProtectionKey: UInt64 = 51
  public static let stage1HighHalfConfiguration: UInt64 = 52
  public static let stage1HighHalfRoot: UInt64 = 53
  public static let usedSlots: UInt64 = 54

  public static let versionMask: UInt64 = 0xff
  public static let version: UInt64 = 1
  public static let interruptsMasked: UInt64 = 1 << 8
  public static let portIO: UInt64 = 1 << 9
  public static let maintenance: UInt64 = 1 << 10
  public static let supervisor: UInt64 = 1 << 11
  public static let nestedExposed: UInt64 = 1 << 12
  public static let stage1HighHalf: UInt64 = 1 << 13
  public static let architectureShift: UInt64 = 16
  public static let architectureMask: UInt64 = 0xff << architectureShift
  public static let validControlBits: UInt64 = versionMask | interruptsMasked | portIO
    | maintenance | supervisor | nestedExposed | stage1HighHalf | architectureMask
}

public struct NestedControlError: Error, Equatable, Sendable {
  public let slot: UInt64
  public let value: UInt64
  public let reason: Reason

  public enum Reason: UInt8, Sendable {
    case missingSlots
    case badVersion
    case reservedBits
    case architectureMismatch
    case badBoolean
    case badCounterScale
    case badTranslationMode
    case badStageOneConfiguration
    case badListRegister
    case badStageOneRoot
    /// Architecturally well-formed control asks for a feature the machine
    /// did not admit for this outer virtual machine.
    case unadmittedFeature
  }

  public init(slot: UInt64, value: UInt64, reason: Reason) {
    self.slot = slot
    self.value = value
    self.reason = reason
  }
}

public struct NestedControlState: Equatable, Sendable {
  public var architecture: NestedArchitecture
  public var interceptMask: UInt64
  public var translationMode: UInt64
  public var stage1Configuration: UInt64
  public var stage1Root: UInt64
  public var exitCause: UInt64 = 0
  public var exitQualification: UInt64 = 0
  public var exitAddress: UInt64 = 0
  public var exitInstructionRegister: UInt64 = 0
  /// PKRU of an x64 inner vCPU. It is control state rather than a TVISA
  /// general register: an inner guest changes it only when its hypervisor
  /// handles the architectural system-register exit and writes this page.
  public var x64ProtectionKey: UInt64 = 0
  /// Whether slots 52...53 describe the aarch64 high-half stage-one bank.
  /// The packed words are zero whenever this is false; validation never lets
  /// reserved high-half state ride along inertly.
  public var stage1HighHalfEnabled = false
  public var stage1HighHalfConfiguration: UInt64 = 0
  public var stage1HighHalfRoot: UInt64 = 0
  public var state: TVISAGuestState

  public init(
    architecture: NestedArchitecture,
    interceptMask: UInt64 = 0,
    translationMode: UInt64 = 0,
    stage1Configuration: UInt64 = 0,
    stage1Root: UInt64 = 0,
    state: TVISAGuestState = TVISAGuestState()
  ) {
    self.architecture = architecture
    self.interceptMask = interceptMask
    self.translationMode = translationMode
    self.stage1Configuration = stage1Configuration
    self.stage1Root = stage1Root
    self.state = state
  }

  private var controlWord: UInt64 {
    var value = NestedRegisterLayout.version
      | (UInt64(architecture.rawValue) + 1) << NestedRegisterLayout.architectureShift
    if state.interruptsMasked { value |= NestedRegisterLayout.interruptsMasked }
    return value
  }

  private func fullControlWord(portIO: Bool, nestedExposed: Bool) -> UInt64 {
    var value = controlWord
    if portIO { value |= NestedRegisterLayout.portIO }
    if state.maintenanceRequested { value |= NestedRegisterLayout.maintenance }
    if privilege == .supervisor { value |= NestedRegisterLayout.supervisor }
    if nestedExposed { value |= NestedRegisterLayout.nestedExposed }
    if stage1HighHalfEnabled { value |= NestedRegisterLayout.stage1HighHalf }
    return value
  }

  /// The privilege at which the inner vCPU's stage-one walker runs.
  public var privilege: NestedPrivilege = .user
  public var portIOEnabled = false
  public var nestedExposed = false

  private static func encodedList(_ entry: TVISAListRegisterState) -> UInt64 {
    switch entry {
    case .empty: return 0
    case .pending(let interrupt): return UInt64(interrupt) | 1 << 32
    case .active(let interrupt): return UInt64(interrupt) | 2 << 32
    }
  }

  private static func decodedList(_ value: UInt64) -> TVISAListRegisterState? {
    let interrupt = UInt32(truncatingIfNeeded: value)
    guard interrupt < UInt32(TVISAGuestState.spuriousInterrupt), value >> 34 == 0 else { return nil }
    switch (value >> 32) & 3 {
    case 0:
      guard interrupt == 0 else { return nil }
      return .empty
    case 1: return .pending(interrupt)
    case 2: return .active(interrupt)
    default: return nil
    }
  }

  public func encoded(slot: UInt64) -> UInt64? {
    switch slot {
    case NestedRegisterLayout.formatControl:
      return fullControlWord(portIO: portIOEnabled, nestedExposed: nestedExposed)
    case NestedRegisterLayout.interceptMask: return interceptMask
    case NestedRegisterLayout.programCounter: return state.pc
    case NestedRegisterLayout.interruptVector: return state.interruptVector
    case NestedRegisterLayout.linkPC: return state.linkPC
    case NestedRegisterLayout.linkMask: return state.linkInterruptsMasked ? 1 : 0
    case NestedRegisterLayout.counterOffset: return state.counterOffset
    case NestedRegisterLayout.counterScale: return state.counterScale
    case NestedRegisterLayout.translationMode: return translationMode
    case NestedRegisterLayout.stage1Configuration: return stage1Configuration
    case NestedRegisterLayout.stage1Root: return stage1Root
    case NestedRegisterLayout.executed: return state.executed
    case 12...15:
      return Self.encodedList(state.listRegisters[Int(slot - NestedRegisterLayout.firstListRegister)])
    case 16...46:
      return state.registers[Int(slot - NestedRegisterLayout.firstGeneralRegister)]
    case 47: return exitCause
    case 48: return exitQualification
    case 49: return exitAddress
    case 50: return exitInstructionRegister
    case NestedRegisterLayout.x64ProtectionKey: return x64ProtectionKey
    case NestedRegisterLayout.stage1HighHalfConfiguration:
      return stage1HighHalfEnabled ? stage1HighHalfConfiguration : 0
    case NestedRegisterLayout.stage1HighHalfRoot:
      return stage1HighHalfEnabled ? stage1HighHalfRoot : 0
    default:
      return nil
    }
  }

  /// Reads and validates the complete control state. Validation is whole-page
  /// before it is used: malformed control never selects a partial inner CPU.
  public static func load<M: NestedPhysicalMemory, S: NestedStageTwoSpace>(
    page: NestedRegisterPage,
    expectedArchitecture: NestedArchitecture,
    stage2: S,
    memory: M
  ) -> Result<NestedControlState, EitherFault> {
    guard page.slotCount >= NestedRegisterLayout.usedSlots else {
      return .failure(.control(NestedControlError(slot: 0, value: page.slotCount, reason: .missingSlots)))
    }
    let hostBase: UInt64
    switch page.translatedPage(operation: .read, stage2: stage2, memory: memory) {
    case .failure(let fault): return .failure(.memory(fault))
    case .success(let host): hostBase = host
    }
    var words = InlineArray<54, UInt64>(repeating: 0)
    for slot in 0..<Int(NestedRegisterLayout.usedSlots) {
      let (host, overflow) = hostBase.addingReportingOverflow(UInt64(slot) * 8)
      guard !overflow else { return .failure(.memory(.memoryMissing(hostBase))) }
      guard let value = memory.load64(host) else {
        return .failure(.memory(.memoryMissing(host)))
      }
      words[slot] = value
    }
    switch decode(words: words, expectedArchitecture: expectedArchitecture) {
    case .failure(let error): return .failure(.control(error))
    case .success(let control): return .success(control)
    }
  }

  public static func decode(
    words: InlineArray<54, UInt64>, expectedArchitecture: NestedArchitecture
  ) -> Result<NestedControlState, NestedControlError> {
    func error(_ slot: UInt64, _ reason: NestedControlError.Reason) -> NestedControlError {
      NestedControlError(slot: slot, value: words[Int(slot)], reason: reason)
    }
    let control = words[Int(NestedRegisterLayout.formatControl)]
    guard control & NestedRegisterLayout.versionMask == NestedRegisterLayout.version else {
      return .failure(error(NestedRegisterLayout.formatControl, .badVersion))
    }
    guard control & ~NestedRegisterLayout.validControlBits == 0 else {
      return .failure(error(NestedRegisterLayout.formatControl, .reservedBits))
    }
    let encodedArchitecture = (control & NestedRegisterLayout.architectureMask)
      >> NestedRegisterLayout.architectureShift
    guard encodedArchitecture != 0, encodedArchitecture - 1 == UInt64(expectedArchitecture.rawValue) else {
      return .failure(error(NestedRegisterLayout.formatControl, .architectureMismatch))
    }
    // Version one defines causes one through maintenance. Cause zero is the
    // no-exit value and bits above the last architectural cause name no exit;
    // accepting either would let a future mask change meaning under an old
    // control image rather than failing the image closed.
    let interceptBits = (UInt64(1) << UInt64(NestedExitCause.maintenance + 1)) - 2
    guard words[Int(NestedRegisterLayout.interceptMask)] & ~interceptBits == 0 else {
      return .failure(error(NestedRegisterLayout.interceptMask, .reservedBits))
    }
    guard words[Int(NestedRegisterLayout.linkMask)] <= 1 else {
      return .failure(error(NestedRegisterLayout.linkMask, .badBoolean))
    }
    guard words[Int(NestedRegisterLayout.counterScale)] != 0 else {
      return .failure(error(NestedRegisterLayout.counterScale, .badCounterScale))
    }
    let mode = words[Int(NestedRegisterLayout.translationMode)]
    let requiredMode: UInt64
    switch expectedArchitecture {
    case .aarch64: requiredMode = 1
    case .x64VMX, .x64SVM: requiredMode = 2
    case .rv64: requiredMode = 3
    }
    guard mode == 0 || mode == requiredMode else {
      return .failure(error(NestedRegisterLayout.translationMode, .badTranslationMode))
    }
    if mode != 0 {
      let stage1Configuration = words[Int(NestedRegisterLayout.stage1Configuration)]
      let stage1Root = words[Int(NestedRegisterLayout.stage1Root)]
      guard NestedStageOneDescription.hasValidRoot(
        mode: mode, packedConfiguration: stage1Configuration,
        rootIntermediateAddress: stage1Root)
      else {
        return .failure(error(NestedRegisterLayout.stage1Root, .badStageOneRoot))
      }
      guard NestedStageOneDescription(
        mode: mode, packedConfiguration: stage1Configuration,
        rootIntermediateAddress: stage1Root) != nil
      else {
        return .failure(error(NestedRegisterLayout.stage1Configuration, .badStageOneConfiguration))
      }
    }

    let highHalfEnabled = control & NestedRegisterLayout.stage1HighHalf != 0
    let highHalfConfiguration = words[Int(NestedRegisterLayout.stage1HighHalfConfiguration)]
    let highHalfRoot = words[Int(NestedRegisterLayout.stage1HighHalfRoot)]
    if highHalfEnabled {
      // Bit 13 has no x64 or rv64 meaning. Direct translation likewise has no
      // stage-one bank to extend, so both shapes are malformed rather than a
      // silently ignored TTBR1 image.
      guard expectedArchitecture == .aarch64 else {
        return .failure(error(NestedRegisterLayout.formatControl, .reservedBits))
      }
      guard mode == 1 else {
        return .failure(error(NestedRegisterLayout.translationMode, .badTranslationMode))
      }
      guard NestedStageOneDescription.hasValidRoot(
        mode: 1, packedConfiguration: highHalfConfiguration,
        rootIntermediateAddress: highHalfRoot)
      else {
        return .failure(error(NestedRegisterLayout.stage1HighHalfRoot, .badStageOneRoot))
      }
      guard NestedStageOneDescription(
        mode: 1, packedConfiguration: highHalfConfiguration,
        rootIntermediateAddress: highHalfRoot) != nil
      else {
        return .failure(error(
          NestedRegisterLayout.stage1HighHalfConfiguration, .badStageOneConfiguration))
      }
    } else {
      // Once assigned, these slots are reserved-zero when the feature bit is
      // clear. Refusing stray state keeps a later accidental feature write
      // from activating an old, unvalidated TTBR1 image.
      guard highHalfConfiguration == 0 else {
        return .failure(error(NestedRegisterLayout.stage1HighHalfConfiguration, .reservedBits))
      }
      guard highHalfRoot == 0 else {
        return .failure(error(NestedRegisterLayout.stage1HighHalfRoot, .reservedBits))
      }
    }
    var state = TVISAGuestState()
    for index in 0..<4 {
      let slot = NestedRegisterLayout.firstListRegister + UInt64(index)
      guard let entry = decodedList(words[Int(slot)]) else {
        return .failure(error(slot, .badListRegister))
      }
      state.listRegisters[index] = entry
    }
    for index in 0..<TVISAInstruction.registerCount {
      state.registers[index] = words[Int(NestedRegisterLayout.firstGeneralRegister) + index]
    }
    state.pc = words[Int(NestedRegisterLayout.programCounter)]
    state.interruptVector = words[Int(NestedRegisterLayout.interruptVector)]
    state.linkPC = words[Int(NestedRegisterLayout.linkPC)]
    state.linkInterruptsMasked = words[Int(NestedRegisterLayout.linkMask)] != 0
    state.counterOffset = words[Int(NestedRegisterLayout.counterOffset)]
    state.counterScale = words[Int(NestedRegisterLayout.counterScale)]
    state.executed = words[Int(NestedRegisterLayout.executed)]
    state.interruptsMasked = control & NestedRegisterLayout.interruptsMasked != 0
    state.maintenanceRequested = control & NestedRegisterLayout.maintenance != 0

    var controlState = NestedControlState(
      architecture: expectedArchitecture,
      interceptMask: words[Int(NestedRegisterLayout.interceptMask)],
      translationMode: mode,
      stage1Configuration: words[Int(NestedRegisterLayout.stage1Configuration)],
      stage1Root: words[Int(NestedRegisterLayout.stage1Root)],
      state: state)
    controlState.privilege = control & NestedRegisterLayout.supervisor != 0 ? .supervisor : .user
    controlState.portIOEnabled = control & NestedRegisterLayout.portIO != 0
    controlState.nestedExposed = control & NestedRegisterLayout.nestedExposed != 0
    controlState.exitCause = words[Int(NestedRegisterLayout.exitCause)]
    controlState.exitQualification = words[Int(NestedRegisterLayout.exitQualification)]
    controlState.exitAddress = words[Int(NestedRegisterLayout.exitAddress)]
    controlState.exitInstructionRegister = words[Int(NestedRegisterLayout.exitInstructionRegister)]
    let protectionKey = words[Int(NestedRegisterLayout.x64ProtectionKey)]
    switch expectedArchitecture {
    case .x64VMX, .x64SVM:
      guard protectionKey <= UInt64(UInt32.max) else {
        return .failure(error(NestedRegisterLayout.x64ProtectionKey, .reservedBits))
      }
    case .aarch64, .rv64:
      guard protectionKey == 0 else {
        return .failure(error(NestedRegisterLayout.x64ProtectionKey, .reservedBits))
      }
    }
    controlState.x64ProtectionKey = protectionKey
    controlState.stage1HighHalfEnabled = highHalfEnabled
    controlState.stage1HighHalfConfiguration = highHalfEnabled ? highHalfConfiguration : 0
    controlState.stage1HighHalfRoot = highHalfEnabled ? highHalfRoot : 0
    return .success(controlState)
  }

  /// Writes the complete state back. Every slot is translated and its backing
  /// word proven before the first store; if a backing store nevertheless
  /// fails, slots already written are restored before the failure is reported.
  /// The serialized-vCPU rule makes that rollback invisible outside the run:
  /// a failed writeback leaves the register page exactly as it was, never a
  /// mixture of two inner-CPU states.
  public func store<M: NestedPhysicalMemory, S: NestedStageTwoSpace>(
    page: NestedRegisterPage, stage2: S, memory: M
  ) -> NestedFault? {
    guard page.slotCount >= NestedRegisterLayout.usedSlots else { return .limit }
    let hostBase: UInt64
    switch page.translatedPage(operation: .write, stage2: stage2, memory: memory) {
    case .failure(let fault): return fault
    case .success(let host): hostBase = host
    }
    var hosts = InlineArray<54, UInt64>(repeating: 0)
    var values = InlineArray<54, UInt64>(repeating: 0)
    var oldValues = InlineArray<54, UInt64>(repeating: 0)
    for slot in 0..<Int(NestedRegisterLayout.usedSlots) {
      guard let value = encoded(slot: UInt64(slot)) else { return .invalidState }
      let (host, overflow) = hostBase.addingReportingOverflow(UInt64(slot) * 8)
      guard !overflow else { return .memoryMissing(hostBase) }
      guard let old = memory.load64(host) else { return .memoryMissing(host) }
      hosts[slot] = host
      values[slot] = value
      oldValues[slot] = old
    }

    for slot in 0..<Int(NestedRegisterLayout.usedSlots) {
      guard memory.store64(hosts[slot], values[slot]) else {
        for written in 0..<slot {
          // This restore cannot fail in memory that honors the serialized
          // lane: each of these words just accepted a write through the same
          // backing. If the primitive does fail there is no second fault the
          // caller could act on; the vCPU is already quarantined by the
          // writeback failure returned here.
          _ = memory.store64(hosts[written], oldValues[written])
        }
        return .memoryMissing(hosts[slot])
      }
    }
    return nil
  }
}

/// Loading a control page distinguishes an ordinary memory access fault from
/// malformed virtualization control. The former belongs to the outer guest's
/// stage-two handling; the latter is a nested-entry failure.
public enum EitherFault: Error, Equatable, Sendable {
  case memory(NestedFault)
  case control(NestedControlError)
}
