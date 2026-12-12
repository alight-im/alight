/// Canonical snapshot and restoration of one stopped aarch64 vCPU's virtual
/// GICv3 CPU-interface state.
///
/// The interface's architectural state is more than its list registers:
/// ICH_VMCR_EL2 carries the guest-visible enables, priority mask and binary
/// points; ICH_HCR_EL2 carries hypervisor controls and the machine-maintained
/// EOIcount; the active-priority registers carry the running preemption
/// history; and the implemented ICH_LRn_EL2 registers carry pending/active
/// interrupt payloads. This file binds exactly those pieces into one
/// fixed-width value whose validation is all-or-nothing. Distributor,
/// redistributor, ITS, direct-injection residency and physical backing state
/// are deliberately outside it: they have different owners and lifetimes.
///
/// The format is architecture evidence, not a transport container. Byte
/// order, authentication, machine identity and migration policy belong to
/// the snapshot composition. In particular the capability word is retained
/// so a receiving composition can prove that the image was made for the
/// machine-wide interface shape it intends to restore; this package does not
/// silently narrow or widen interrupt state.

/// Whether one VMCR value is representable machine state for the supplied
/// virtual-interface capabilities. Priority-mask bits unimplemented by the
/// machine must be zero. The three-bit binary-point fields are intentionally
/// preserved without a write-policy minimum: the clamping helper in
/// `VirtualGICv3.swift` models a guest interface write, while this snapshot
/// restores the hypervisor control register image itself bit for bit.
@_semantics("tarwin.context.any")
public func armVirtualGICVMControlAdmitted(
  _ control: ArmVirtualGICVMControl,
  capabilities: ArmVirtualGICCapabilities
) -> Bool {
  capabilities.priorityIsCanonical(control.priorityMask)
}

/// Exact CPU-interface state of one stopped vCPU. `capabilities` is fixed
/// machine-shape evidence. Control values and architectural banks are mutable
/// only through operations on this value, so a bank captured for another
/// machine shape can never be substituted behind the snapshot format's back.
/// The bank operations themselves retain their architectural all-or-nothing
/// and fixed-capacity rules.
public struct ArmVirtualGICCpuInterfaceState: Equatable, Sendable {
  public let capabilities: ArmVirtualGICCapabilities
  public private(set) var vmControl: ArmVirtualGICVMControl
  public private(set) var hypervisorControl: ArmVirtualGICHypervisorControl
  public private(set) var listRegisters: ArmVirtualGICListRegisterBank
  public private(set) var activePriorities: ArmVirtualGICActivePriorities

  /// Construct one coherent stopped-interface state. Every component must
  /// belong to the same capability shape. List registers and active
  /// priorities are already exact architectural values; this initializer
  /// rejects cross-machine mixtures and control state that cannot exist on
  /// the implementation.
  @_semantics("tarwin.context.any")
  public init?(
    capabilities: ArmVirtualGICCapabilities,
    vmControl: ArmVirtualGICVMControl,
    hypervisorControl: ArmVirtualGICHypervisorControl,
    listRegisters: ArmVirtualGICListRegisterBank,
    activePriorities: ArmVirtualGICActivePriorities
  ) {
    guard listRegisters.capabilities == capabilities,
      activePriorities.capabilities == capabilities,
      armVirtualGICVMControlAdmitted(vmControl, capabilities: capabilities),
      armVirtualGICHypervisorControlAdmitted(
        controlWriteValue: hypervisorControl.controlWriteValue,
        capabilities: capabilities)
    else { return nil }
    self.capabilities = capabilities
    self.vmControl = vmControl
    self.hypervisorControl = hypervisorControl
    self.listRegisters = listRegisters
    self.activePriorities = activePriorities
  }

  /// Replace the complete VMCR image with another canonical image for the
  /// same machine shape. False leaves the existing image untouched.
  @_semantics("tarwin.context.any")
  @discardableResult
  public mutating func replaceVMControl(
    _ candidate: ArmVirtualGICVMControl
  ) -> Bool {
    guard armVirtualGICVMControlAdmitted(candidate, capabilities: capabilities)
    else { return false }
    vmControl = candidate
    return true
  }

  /// Replace the complete HCR image, including its exact machine-maintained
  /// EOIcount. This is the operation used when folding a stopped machine
  /// readback into canonical state; ordinary control updates should use
  /// `replaceHypervisorControlBits` so the count is not accidentally reset.
  @_semantics("tarwin.context.any")
  @discardableResult
  public mutating func replaceHypervisorControl(
    _ candidate: ArmVirtualGICHypervisorControl
  ) -> Bool {
    guard armVirtualGICHypervisorControlAdmitted(
      controlWriteValue: candidate.controlWriteValue,
      capabilities: capabilities)
    else { return false }
    hypervisorControl = candidate
    return true
  }

  /// Replace only writable maintenance-control bits while preserving the
  /// machine-maintained EOIcount exactly. Feature-controlled bits are
  /// admitted against this interface's ICH_VTR evidence before mutation.
  @_semantics("tarwin.context.any")
  @discardableResult
  public mutating func replaceHypervisorControlBits(
    _ controlWriteValue: UInt64
  ) -> Bool {
    guard armVirtualGICHypervisorControlAdmitted(
      controlWriteValue: controlWriteValue,
      capabilities: capabilities)
    else { return false }
    hypervisorControl = hypervisorControl.replacingControlBits(controlWriteValue)
    return true
  }

  /// Write one architectural list register through this interface's own
  /// machine shape. False leaves the bank untouched. Passing nil clears the
  /// slot exactly; unimplemented slots and noncanonical interrupt state are
  /// refused by the bank.
  @_semantics("tarwin.context.any")
  @discardableResult
  public mutating func writeListRegister(
    _ index: Int, _ value: ArmVirtualGICListRegister?
  ) -> Bool {
    listRegisters.write(index, value)
  }

  /// Install one canonical interrupt in the first architecturally empty
  /// implemented list register. The returned index is architectural state:
  /// holes are never compacted behind hardware's back.
  @_semantics("tarwin.context.any")
  @discardableResult
  public mutating func installListRegisterFirstEmpty(
    _ value: ArmVirtualGICListRegister
  ) -> Int? {
    listRegisters.installFirstEmpty(value)
  }

  /// Fold a complete raw machine list-register readback into this state
  /// all-or-nothing. False means the readback was malformed or belonged to a
  /// different machine shape and the existing bank is unchanged.
  @_semantics("tarwin.context.any")
  @discardableResult
  public mutating func foldRawMachineListRegisters(
    _ rawRegisters: UnsafeBufferPointer<UInt64>
  ) -> Bool {
    unsafe listRegisters.foldRawMachineBank(rawRegisters)
  }

  /// Perform the architectural virtual-interrupt acknowledgement scan over
  /// this coherent state. A spurious outcome performs no mutation; an
  /// acknowledgement marks exactly one list register active and sets its
  /// active-priority bit as one transition.
  @_semantics("tarwin.context.any")
  @discardableResult
  public mutating func acknowledgeVirtualInterrupt(
    group1: Bool
  ) -> ArmVirtualGICAcknowledgeOutcome {
    armVirtualGICAcknowledge(
      group1: group1, vmcr: vmControl,
      listRegisters: &listRegisters, activePriorities: &activePriorities)
  }

  /// Perform the architectural virtual end-of-interrupt transition over the
  /// list-register and active-priority halves of this state. The returned
  /// outcome remains the exact evidence for any EOIcount maintenance
  /// obligation: this helper does not invent a count update when the
  /// architectural scan reports missing active evidence.
  @_semantics("tarwin.context.any")
  @discardableResult
  public mutating func endVirtualInterrupt(
    group1: Bool, virtualInterruptID: UInt32
  ) -> ArmVirtualGICEndOfInterruptOutcome {
    armVirtualGICEndOfInterrupt(
      group1: group1, virtualInterruptID: virtualInterruptID, vmcr: vmControl,
      listRegisters: &listRegisters, activePriorities: &activePriorities)
  }

  /// Perform the separate virtual deactivation write over this state's list
  /// registers. Active-priority state is deliberately untouched, exactly as
  /// the architectural DIR operation requires.
  @_semantics("tarwin.context.any")
  @discardableResult
  public mutating func deactivateVirtualInterrupt(
    _ virtualInterruptID: UInt32
  ) -> ArmVirtualGICDeactivationOutcome {
    armVirtualGICDeactivate(
      virtualInterruptID: virtualInterruptID, vmcr: vmControl,
      listRegisters: &listRegisters)
  }

  /// Fixed-width canonical image of the complete stopped CPU-interface
  /// state. Unimplemented list-register slots and active-priority words are
  /// encoded as zero, and trailing format words are zero so future growth is
  /// detectable rather than silent truncation.
  @_semantics("tarwin.context.any")
  public var snapshot: ArmVirtualGICCpuInterfaceSnapshot {
    var words = InlineArray<32, UInt64>(repeating: 0)
    typealias Layout = ArmVirtualGICCpuInterfaceSnapshotLayout
    words[Layout.version] = Layout.formatVersion
    words[Layout.capabilities] = capabilities.rawValue
    words[Layout.vmControl] = vmControl.rawValue
    words[Layout.hypervisorControl] = hypervisorControl.rawValue
    for index in 0..<16 {
      words[Layout.listRegisterBase + index] = listRegisters.rawRegister(index) ?? 0
    }
    let group0 = activePriorities.words(group1: false)
    let group1 = activePriorities.words(group1: true)
    words[Layout.activeGroup0Base] = UInt64(group0.0)
    words[Layout.activeGroup0Base + 1] = UInt64(group0.1)
    words[Layout.activeGroup0Base + 2] = UInt64(group0.2)
    words[Layout.activeGroup0Base + 3] = UInt64(group0.3)
    words[Layout.activeGroup1Base] = UInt64(group1.0)
    words[Layout.activeGroup1Base + 1] = UInt64(group1.1)
    words[Layout.activeGroup1Base + 2] = UInt64(group1.2)
    words[Layout.activeGroup1Base + 3] = UInt64(group1.3)
    return ArmVirtualGICCpuInterfaceSnapshot(validatedWords: words, decodedState: self)
  }
}

/// Word indices of the fixed virtual-GIC CPU-interface snapshot. All list
/// registers use their exact architectural ICH_LRn_EL2 images, including
/// invalid nonzero software EOI-maintenance payloads. Active-priority words
/// are architectural 32-bit lanes zero-extended into snapshot words.
public enum ArmVirtualGICCpuInterfaceSnapshotLayout {
  public static let version = 0
  public static let capabilities = 1
  public static let vmControl = 2
  public static let hypervisorControl = 3
  public static let listRegisterBase = 4
  public static let activeGroup0Base = 20
  public static let activeGroup1Base = 24
  public static let reservedBase = 28
  public static let wordCount = 32
  public static let formatVersion: UInt64 = 1
}

/// Validated canonical snapshot of one stopped virtual-GIC CPU interface.
/// Validation rejects malformed register encodings, cross-width list state,
/// noncanonical priorities, feature-controlled HCR bits unsupported by the
/// capability evidence, nonzero state in unimplemented machine lanes and
/// nonzero trailing format words. A valid value can therefore be restored as
/// one whole state rather than filtered piece by piece.
public struct ArmVirtualGICCpuInterfaceSnapshot: Equatable, Sendable {
  /// Exact words in `ArmVirtualGICCpuInterfaceSnapshotLayout` order.
  public let words: InlineArray<32, UInt64>
  private let decodedState: ArmVirtualGICCpuInterfaceState

  @_semantics("tarwin.context.any")
  public static func == (left: Self, right: Self) -> Bool {
    for index in 0..<ArmVirtualGICCpuInterfaceSnapshotLayout.wordCount {
      guard left.words[index] == right.words[index] else { return false }
    }
    return true
  }

  @_semantics("tarwin.context.any")
  fileprivate init(
    validatedWords words: InlineArray<32, UInt64>,
    decodedState: ArmVirtualGICCpuInterfaceState
  ) {
    self.words = words
    self.decodedState = decodedState
  }

  /// Decode the complete state if and only if every word is canonical for
  /// one machine shape. This is static evidence validation; it does not
  /// touch a live vCPU or machine register.
  @_semantics("tarwin.context.any")
  fileprivate static func decode(
    _ words: InlineArray<32, UInt64>
  ) -> ArmVirtualGICCpuInterfaceState? {
    typealias Layout = ArmVirtualGICCpuInterfaceSnapshotLayout
    guard words[Layout.version] == Layout.formatVersion,
      let capabilities = ArmVirtualGICCapabilities(rawValue: words[Layout.capabilities]),
      let vmControl = ArmVirtualGICVMControl(rawValue: words[Layout.vmControl]),
      let hypervisorControl = ArmVirtualGICHypervisorControl(
        rawValue: words[Layout.hypervisorControl])
    else { return nil }
    for index in Layout.reservedBase..<Layout.wordCount {
      guard words[index] == 0 else { return nil }
    }

    var listRegisters = ArmVirtualGICListRegisterBank(capabilities: capabilities)
    for index in 0..<16 {
      let raw = words[Layout.listRegisterBase + index]
      if index >= Int(capabilities.listRegisterCount) {
        guard raw == 0 else { return nil }
        continue
      }
      guard raw != 0 else { continue }
      guard let register = ArmVirtualGICListRegister(rawValue: raw),
        register.admitted(by: capabilities),
        listRegisters.write(index, register)
      else { return nil }
    }

    guard let activePriorities = ArmVirtualGICActivePriorities(
      capabilities: capabilities,
      readGroup0: { index in
        guard index >= 0, index < 4 else { return UInt64.max }
        return words[Layout.activeGroup0Base + index]
      },
      readGroup1: { index in
        guard index >= 0, index < 4 else { return UInt64.max }
        return words[Layout.activeGroup1Base + index]
      })
    else { return nil }

    return ArmVirtualGICCpuInterfaceState(
      capabilities: capabilities,
      vmControl: vmControl,
      hypervisorControl: hypervisorControl,
      listRegisters: listRegisters,
      activePriorities: activePriorities)
  }

  /// Validate one complete fixed-width image. The image is not normalized:
  /// even a bit the destination machine cannot represent causes rejection,
  /// because dropping it would manufacture a different interrupt state.
  @_semantics("tarwin.context.any")
  public init?(words: InlineArray<32, UInt64>) {
    guard let decodedState = Self.decode(words) else { return nil }
    self.words = words
    self.decodedState = decodedState
  }

  /// Validate and copy one fixed word buffer in transfer order. This is the
  /// boundary a register-set implementation calls before pinning or
  /// publishing input: malformed input is refused before any live vCPU object
  /// is entered, and successful input becomes one immutable canonical value.
  @_semantics("tarwin.context.any")
  public init?(words: UnsafeBufferPointer<UInt64>) {
    guard words.count == ArmVirtualGICCpuInterfaceSnapshotLayout.wordCount
    else { return nil }
    var fixed = InlineArray<32, UInt64>(repeating: 0)
    for index in 0..<ArmVirtualGICCpuInterfaceSnapshotLayout.wordCount {
      unsafe fixed[index] = words[index]
    }
    guard let decodedState = Self.decode(fixed) else { return nil }
    self.words = fixed
    self.decodedState = decodedState
  }

  /// Validate one fixed word buffer in transfer order without retaining it.
  @_semantics("tarwin.context.any")
  public static func valid(_ words: UnsafeBufferPointer<UInt64>) -> Bool {
    unsafe Self(words: words) != nil
  }

  /// Copy the canonical thirty-two words into caller-owned transfer storage.
  /// False for the wrong count; nothing is written in that case.
  @_semantics("tarwin.context.any")
  @discardableResult
  public func copyWords(into output: UnsafeMutableBufferPointer<UInt64>) -> Bool {
    guard output.count == ArmVirtualGICCpuInterfaceSnapshotLayout.wordCount
    else { return false }
    for index in 0..<ArmVirtualGICCpuInterfaceSnapshotLayout.wordCount {
      unsafe output[index] = words[index]
    }
    return true
  }

  /// Restore the complete architectural interface state as a value. This is
  /// all-or-nothing by construction: admission already rejected malformed
  /// images before any live object can be touched.
  @_semantics("tarwin.context.any")
  public func restore() -> ArmVirtualGICCpuInterfaceState {
    decodedState
  }
}
