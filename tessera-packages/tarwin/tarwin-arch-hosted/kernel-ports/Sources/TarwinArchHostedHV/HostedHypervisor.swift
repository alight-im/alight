import KCore
import TarwinArchHostedMachine
import TarwinHV
import TarwinHVNested
import TarwinSyscall

// Section 23 virtualization over the hosted machine. The machine supplies
// real stage-two translation, translation-cache invalidation, instruction
// execution, cancellation, confidential-memory measurement and exit
// evidence. tarwin-hv supplies the create admission, mapping lifecycle,
// run-state ownership, confidential lifecycle and fixed exit ABI. This port
// composes those production rules with the hardware model; it does not
// maintain a second copy of the rules. As with the hardware contracts they
// adapt, mapping mutations are called under the virtual machine owner's
// address-space writer lock.

extension HostedVirtualizationUnit {
  /// Machine-wide create capabilities as tarwin-hv's admission consumes
  /// them. Optional architecture CPU-feature groups are zero because the
  /// hosted instruction model implements none of the optional vector,
  /// cryptographic or tagging closures those bits name. Nested confidential
  /// guests are absent: the machine deliberately refuses nested state on a
  /// confidential CPU. The architectural interrupt-controller capability is
  /// present even without direct injection: list registers are part of the
  /// machine's virtualization model, while interrupt files are only the
  /// optional direct-delivery acceleration.
  public func hostedGuestCapabilities(for architecture: GuestArchitecture) -> GuestCapabilities {
    let nestedArchitecture: NestedArchitecture?
    switch architecture {
    case .aarch64: nestedArchitecture = .aarch64
    case .x64: nestedArchitecture = .x64VMX
    case .rv64: nestedArchitecture = .rv64
    }
    return GuestCapabilities(
      stageTwo: true, interruptController: true, architecturalTimer: true,
      nested: hasNestedVirtualization, confidential: hasConfidentialGuests,
      attestation: hasConfidentialGuests, nestedConfidential: false,
      addressBits: UInt64(guestAddressBits), cpuFeatures: 0,
      nestedArchitecture: hasNestedVirtualization ? nestedArchitecture : nil)
  }

  /// The nested hardware coordinator for this unit and one guest
  /// architecture, or nil where nested virtualization is absent.
  ///
  /// The control architecture comes from the same machine capability object
  /// create admission consumes, never from a caller's parallel claim. The
  /// coordinator's register-page granule is this unit's stage-two granule,
  /// port-I/O is present exactly when the hosted hardware has it, and counter
  /// scaling follows the unit's counter-scaling capability. Callers still own
  /// the outer-intercept mask: it is a VMM policy input, not a hardware fact.
  public func hostedNestedCoordinator(
    for architecture: GuestArchitecture,
    registerPageBase: UInt64,
    outerInterceptMask: UInt64 = 0
  ) -> NestedOuterHardwareCoordinator? {
    guard hasNestedVirtualization,
      let controlArchitecture = hostedGuestCapabilities(for: architecture).nestedArchitecture
    else { return nil }
    return NestedOuterHardwareCoordinator(
      architecture: controlArchitecture,
      registerPageBase: registerPageBase,
      registerPageBytes: UInt64(pageBytes),
      outerInterceptMask: outerInterceptMask,
      supportsPortIO: hasPortIO,
      supportsCounterScaling: hasCounterScaling)
  }

  /// Admission of one create configuration through production tarwin-hv.
  /// Authority and the live-machine population are inputs of the kernel's
  /// object layer; this port never manufactures either.
  public func admitHostedGuest(
    _ configuration: VirtualMachineConfiguration, hasEntitlement: Bool, hasResource: Bool,
    liveMachines: UInt64
  ) -> HvError {
    TarwinHV.admitGuest(
      hostedGuestCapabilities(for: configuration.architecture), configuration, hasEntitlement,
      hasResource, liveMachines)
  }
}

/// One admitted virtual machine on hosted virtualization hardware. The
/// stage-two space is the machine's real translation input; every mapping
/// mutation below passes first through tarwin-hv's `GuestExtent` lifecycle.
public final class HostedVirtualMachine: @unchecked Sendable {
  public let unit: HostedVirtualizationUnit
  public let configuration: VirtualMachineConfiguration
  public let identifier: UInt16
  public let space: HostedGuestSpace
  /// The measured confidential lifecycle, present exactly when the admitted
  /// configuration is confidential. Ordinary stage-two mappings still exist
  /// for such a machine, but only in its architectural shared upper half.
  public let confidential: HostedConfidentialMachinePort?
  private var extents: [UInt64: GuestExtent] = [:]

  /// Creates a machine only after production admission accepts it. Nil is
  /// the exact admission refusal in object form; callers that need the
  /// refusal distinction call `admitHostedGuest` first and use this only
  /// for `.ok`. `confidentialRadixNodeCapacity` pins the fixed metadata
  /// storage available to a confidential machine's private-page index; it is
  /// memory-accounting input, not a behavioral mode.
  public init?(
    unit: HostedVirtualizationUnit, identifier: UInt16,
    configuration: VirtualMachineConfiguration, hasEntitlement: Bool, hasResource: Bool,
    liveMachines: UInt64,
    confidentialRadixNodeCapacity: Int = HostedConfidentialMachinePort.defaultRadixNodeCapacity
  ) {
    guard Int(identifier) < unit.identifierCount,
      unit.admitHostedGuest(
        configuration, hasEntitlement: hasEntitlement, hasResource: hasResource,
        liveMachines: liveMachines) == .ok,
      let admittedSpace = unit.makeSpace(addressBits: Int(configuration.addressBits))
    else { return nil }
    if configuration.confidential {
      // A narrower confidential VM has a narrower architectural
      // private/shared split. The machine model implements that width
      // exactly and measures the split, so admission must not substitute
      // the unit's wider geometry for the configuration it accepted.
      guard let confidential = HostedConfidentialMachinePort(
        unit: unit, addressBits: Int(configuration.addressBits),
        radixNodeCapacity: confidentialRadixNodeCapacity)
      else { return nil }
      self.confidential = confidential
    } else {
      confidential = nil
    }
    self.unit = unit
    self.configuration = configuration
    self.identifier = identifier
    space = admittedSpace
  }

  private func pageCount(of length: UInt64) -> Int? {
    let page = UInt64(space.pageBytes)
    guard length != 0, length % page == 0, length / page <= UInt64(Int.max) else { return nil }
    return Int(length / page)
  }

  private func access(from permissions: UInt64) -> HostedGuestAccess? {
    guard permissions != 0, permissions <= 7 else { return nil }
    return HostedGuestAccess(rawValue: UInt8(permissions))
  }

  private func install(_ guest: UInt64, _ length: UInt64, _ token: UInt64, _ permissions: UInt64)
    -> Bool
  {
    guard let count = pageCount(of: length), let access = access(from: permissions),
      let host = UnsafeMutableRawPointer(bitPattern: UInt(token))
    else { return false }
    return space.map(guest, host: host, pageCount: count, access: access)
  }

  private func detach(_ guest: UInt64, _ length: UInt64) -> Bool {
    guard let count = pageCount(of: length) else { return false }
    return space.unmap(guest, pageCount: count) == count
  }

  private func invalidate(_ guest: UInt64, _ length: UInt64) -> Bool {
    guard let count = pageCount(of: length) else { return false }
    return unit.invalidateBroadcast(identifier: identifier, address: guest, pageCount: count)
  }

  /// Maps one backing extent through production `GuestExtent.map`. `host`
  /// must be page-aligned memory whose owning object remains pinned until
  /// `unmapMemory` completes the detach/shootdown lifecycle. The pin token
  /// is that hosted backing address: the machine already owns the memory
  /// for the lifetime of a test composition, while production validation
  /// still sees a nonzero pin and exact unpinned retirement.
  @discardableResult
  public func mapMemory(
    guest: UInt64, host: UnsafeMutableRawPointer, length: UInt64, objectSize: UInt64,
    permissions: UInt64 = 3, rights: UInt64 = 7
  ) -> Bool {
    guard extents[guest] == nil else { return false }
    if let geometry = confidential?.geometry,
      !geometry.isSharedRange(base: guest, length: length)
    {
      return false
    }
    var extent = GuestExtent()
    let mapped = TarwinHV.changeMapping(
      TarwinCall.virtualMachineMap, &extent, guest, 0, length, space.addressLimit, objectSize,
      UInt64(space.pageBytes), permissions, rights,
      { _, _ in UInt64(UInt(bitPattern: host)) },
      { guest, length, token, permissions in
        self.install(guest, length, token, permissions)
      },
      { _ in },
      { self.detach($0, $1) },
      { self.invalidate($0, $1) })
    guard mapped else { return false }
    extents[guest] = extent
    return true
  }

  /// Retires the extent at `guest` through production `changeMapping` and
  /// its detach, broadcast-shootdown and unpin ordering. `length` is the
  /// caller's exact unmap length: production rejects a partial or mismatched
  /// interval rather than silently retiring a different extent. A unit
  /// without broadcast invalidation cannot complete this composition by
  /// itself and therefore reports failure rather than pretending IPI
  /// delivery was completion.
  @discardableResult
  public func unmapMemory(guest: UInt64, length: UInt64) -> Bool {
    guard var extent = extents[guest] else { return false }
    let retired = TarwinHV.changeMapping(
      TarwinCall.virtualMachineUnmap, &extent, guest, 0, length, space.addressLimit, 0,
      UInt64(space.pageBytes), 0, 0,
      { _, _ in 0 },
      { _, _, _, _ in false },
      { _ in },
      { self.detach($0, $1) },
      { self.invalidate($0, $1) })
    if retired { extents.removeValue(forKey: guest) } else { extents[guest] = extent }
    return retired
  }

  /// Changes the write-trap state of one RW extent through production
  /// `GuestExtent.trapWrites`. The hosted space has access replacement as
  /// its table-detach primitive: removing write access is the detach, the
  /// machine's translation cache retains stale writable translations until
  /// the port invalidates, and the reinstall restores exactly the access
  /// production requested.
  @discardableResult
  public func setWriteTrapped(guest: UInt64, enabled: Bool) -> Bool {
    guard var extent = extents[guest] else { return false }
    let changed = extent.trapWrites(
      enabled,
      detach: { address, length in
        guard let count = self.pageCount(of: length) else { return false }
        return self.space.protect(address, pageCount: count, access: .read)
      },
      invalidate: { self.invalidate($0, $1) },
      install: { address, length, _, permissions in
        guard let count = self.pageCount(of: length), let access = self.access(from: permissions)
        else { return false }
        return self.space.protect(address, pageCount: count, access: access)
      })
    extents[guest] = extent
    return changed
  }

  /// Reads the hardware dirty marks of a range. With `clear`, invalidation
  /// is completed before the marks are taken back; clearing without that
  /// ordering would lose a later write in a CPU that had cached the old
  /// translation, exactly as the machine model documents.
  @discardableResult
  public func collectDirty(
    guest: UInt64, pageCount: Int, clear: Bool, into bitmap: UnsafeMutableBufferPointer<UInt64>
  ) -> Int? {
    let found = space.collectDirty(guest, pageCount: pageCount, clear: false, into: bitmap)
    guard clear, found != nil else { return found }
    guard unit.invalidateBroadcast(identifier: identifier, address: guest, pageCount: pageCount)
    else { return nil }
    return space.collectDirty(guest, pageCount: pageCount, clear: true, into: bitmap)
  }

  /// Makes one machine interrupt file when the hosted unit has direct
  /// injection. The file is the hardware object: posting and masking can
  /// happen from any thread, and residency is established by entering the
  /// CPU it is attached to rather than by copying file state in the port.
  public func makeInterruptFile(interruptCount: Int = 256) -> HostedGuestInterruptFile? {
    unit.makeInterruptFile(interruptCount: interruptCount)
  }

  /// Makes one ordinary virtual CPU object. Index validation and the
  /// machine-wide 512-vCPU bound remain production tarwin-hv's.
  ///
  /// A confidential machine has no ordinary mutable-state CPUs: its vCPUs
  /// are formed with their measured entry point by `makeConfidentialCPU`.
  public func makeCPU(index: UInt64, present: Bool, count: UInt64, creator: UInt64)
    -> HostedVirtualCPU?
  {
    guard confidential == nil else { return nil }
    guard TarwinHV.admitVcpu(index, present, count) == .ok else { return nil }
    return HostedVirtualCPU(machine: self, index: index, creator: creator)
  }

  /// Donate one pinned frame as measured or zeroed private memory of this
  /// confidential machine. The production lifecycle decides whether the
  /// operation is valid for the current construction/active phase; the
  /// frame remains pinned caller memory until an exact reclaim.
  @discardableResult
  public func populateConfidentialMemory(
    guest: UInt64, frame: UnsafeMutableRawPointer, source: UnsafeRawPointer? = nil
  ) -> ConfidentialPopulationOutcome {
    guard let confidential else { return .invalid }
    return confidential.populatePrivatePage(address: guest, frame: frame, source: source)
  }

  /// Reclaim one donated private page. Active-machine reclaims leave the
  /// anti-substitution tombstone in both the lifecycle index and hardware.
  @discardableResult
  public func reclaimConfidentialMemory(guest: UInt64) -> Bool {
    confidential?.reclaimPrivatePage(address: guest) ?? false
  }

  /// Close confidential construction and finalize measurement.
  @discardableResult
  public func activateConfidentialGuest() -> Bool {
    confidential?.activate() ?? false
  }

  /// The production confidential lifecycle phase, or nil for an ordinary VM.
  public var confidentialPhase: ConfidentialGuestPhase? {
    confidential?.machine.phase
  }

  /// End confidential execution. Private memory remains donated until it is
  /// explicitly reclaimed or the whole machine port is destroyed.
  @discardableResult
  public func destroyConfidentialGuest() -> Bool {
    confidential?.destroy() ?? false
  }

  /// Reclaim every private frame still held after confidential destruction.
  /// False means teardown is incomplete; ownership is never silently dropped.
  @discardableResult
  public func reclaimAllConfidentialMemory() -> Bool {
    confidential?.reclaimAll() ?? false
  }

  /// Hardware-authenticated attestation evidence for one exact challenge.
  /// Production lifecycle activation and the platform key govern the result;
  /// the host kernel neither reads private memory nor fabricates measurement.
  public func confidentialAttestationReport(
    challenge: TVISAAttestationChallenge
  ) -> TVISAAttestationReport? {
    confidential?.attestationReport(challenge: challenge)
  }

  /// Run the machine-independent fixed-shape guest attestation transfer.
  /// Hosted direct execution normally performs its `attest` instruction in
  /// hardware; this composition is the same lifecycle operation for nested
  /// or intercepted confidential-attestation paths and keeps memory-failure
  /// evidence architecturally distinct.
  public func confidentialGuestAttestation(
    challengeAddress: UInt64, reportAddress: UInt64
  ) -> ConfidentialAttestationOutcome? {
    confidential?.guestAttestation(
      challengeAddress: challengeAddress, reportAddress: reportAddress)
  }

  /// Make the next measured confidential vCPU at its architectural entry.
  /// Production vCPU admission owns the machine-wide index shape, including
  /// sparse machine-object numbering. That object index is not measurement
  /// input: confidential measurement records the creation order and entry
  /// exactly, so a sparse index neither reorders nor splices construction.
  public func makeConfidentialCPU(
    index: UInt64, present: Bool, count: UInt64, creator: UInt64, entry: UInt64
  ) -> HostedVirtualCPU? {
    guard let confidential, TarwinHV.admitVcpu(index, present, count) == .ok else { return nil }
    let created = confidential.makeConfidentialCPU(entry: entry)
    guard created.outcome == .created, let hardware = created.cpu else { return nil }
    return HostedVirtualCPU(machine: self, index: index, creator: creator, hardware: hardware)
  }
}

/// One guest CPU whose ownership transitions are production
/// `VirtualCpuState` and whose execution is the hosted hardware's guest
/// instruction stream.
public final class HostedVirtualCPU: @unchecked Sendable {
  public let owner: HostedVirtualMachine
  public let index: UInt64
  public let hardware: HostedGuestCPU
  private var state: VirtualCpuState
  private let stateLock: KernelMutex<HostedSleepBackend>
  private let sleepBackend: HostedSleepBackend
  private let wakeWord: KernelAtomicUInt32

  init(machine: HostedVirtualMachine, index: UInt64, creator: UInt64, hardware: HostedGuestCPU? = nil) {
    owner = machine
    self.index = index
    self.hardware = hardware ?? HostedGuestCPU()
    state = VirtualCpuState(creator: creator)
    let backend = HostedSleepBackend()
    sleepBackend = backend
    stateLock = KernelMutex(backend: backend)
    wakeWord = KernelAtomicUInt32(0)
  }

  /// One serialized production creator-state transition. The lock is never
  /// held across guest execution: arming, finishing and cancellation each
  /// take it separately exactly as tarwin-hv's run composition requires.
  private func withState<R>(_ body: (inout VirtualCpuState) -> R) -> R {
    precondition(stateLock.lock(), "the hosted owner-token table is exhausted")
    let result = body(&state)
    stateLock.unlock()
    return result
  }

  /// Whether the machine-side interrupt state can deliver now. This is a
  /// bounded scan of at most the file's architectural 1023 interrupt bits;
  /// it is not a scan of machine or interrupt history.
  private func interruptPending() -> Bool {
    for index in 0..<HostedGuestCPU.listRegisterCount {
      if case .some(.pending(_)) = hardware.listRegister(index) { return true }
    }
    guard let file = hardware.interruptFile else { return false }
    var scan: UInt32 = 0
    while let pending = file.nextPending(from: scan) {
      if !file.isMasked(pending) { return true }
      scan = pending + 1
    }
    return false
  }

  /// Counted publication of a creator wake. The increment is before the
  /// parking-lot wake, so a wake racing a thread's commit to sleep changes
  /// the watched word and makes that wait return before sleeping.
  private func wakeCreator() {
    _ = wakeWord.wrappingAddSeqCst(1)
    _ = unsafe sleepBackend.wake(wordAddress: wakeWord.waitQueueAddress, count: 1)
  }

  /// Whether production creator state currently has the creator asleep for
  /// a waiting guest with no deliverable interrupt. This is observation of
  /// the same state machine, never a separate hosted copy.
  public var isCreatorBlockedForInterrupt: Bool { withState { $0.blocked } }

  /// Production notification that an interrupt controller made something
  /// deliverable. True exactly when this vCPU had a creator blocked in the
  /// idle-aware run loop and that creator was woken. Posting the interrupt
  /// itself remains the controller/device caller's operation.
  @discardableResult
  public func interruptArrived() -> Bool {
    let wake = withState { $0.interruptArrived() }
    if wake { wakeCreator() }
    return wake
  }

  /// The hypercall kind the machine's abstract hypercall instruction means
  /// for the admitted architecture.
  private var hypercallKind: HypercallKind {
    switch owner.configuration.architecture {
    case .aarch64: .hvc
    case .x64: .vmcall
    case .rv64: .sbiEcall
    }
  }

  /// Converts hosted architectural exit evidence into tarwin-hv's fixed
  /// exit record. Host-internal exits that are not guest ABI evidence —
  /// maintenance, a physical host interrupt, the instruction budget and a
  /// nested-entry request — have no fabricated representation here; the
  /// caller treats them as a canceled hosted composition rather than as a
  /// guest exit the VMM never caused.
  private func exitRecord(_ exit: HostedGuestExit) -> ExitRecord? {
    switch exit {
    case .stageTwoFault(let fault):
      guard fault.access != .execute else {
        return ExitRecord(
          reason: .exception, address: fault.address, width: 0, write: false, data: 0,
          registerIndex: 0)
      }
      return ExitRecord(
        reason: .mmio, address: fault.address, width: UInt64(fault.width),
        write: fault.access == .write, data: fault.value, registerIndex: UInt64(fault.register))
    case .hypercall(let immediate):
      let encodedImmediate = owner.configuration.architecture == .aarch64 ? UInt64(immediate) : 0
      return ExitRecord(
        reason: .hypercall, address: 0, width: 0, write: false, data: 0, registerIndex: 0,
        hypercall: HypercallInfo(kind: hypercallKind, immediate: encodedImmediate))
    case .systemRegister(let id, let isWrite, let register):
      return ExitRecord(
        reason: .systemRegister, address: UInt64(id), width: 8, write: isWrite,
        data: isWrite ? (hardware.register(register) ?? 0) : 0,
        registerIndex: UInt64(register))
    case .portIO(let access):
      let input = !access.isWrite
      let info = X64PortIOInfo(
        port: access.port, width: UInt8(access.width), input: input, string: false,
        repeated: false, immediatePort: false, count: 1, memoryAddress: 0,
        data: input ? 0 : access.value)
      return ExitRecord(
        reason: .portIo, address: UInt64(access.port), width: UInt64(access.width),
        write: access.isWrite, data: input ? 0 : access.value, registerIndex: 0, portIO: info)
    case .waitForInterrupt:
      return ExitRecord(reason: .wait, address: 0, width: 0, write: false, data: 0, registerIndex: 0)
    case .exception:
      return ExitRecord(
        reason: .exception, address: hardware.programCounter ?? 0, width: 0, write: false,
        data: 0, registerIndex: 0)
    case .breakpoint:
      return ExitRecord(
        reason: .debug, address: hardware.programCounter ?? 0, width: 0, write: false,
        data: 0, registerIndex: 0)
    case .shutdown:
      return ExitRecord(
        reason: .shutdown, address: 0, width: 0, write: false, data: 0, registerIndex: 0)
    case .reset:
      return ExitRecord(
        reason: .reset, address: 0, width: 0, write: false, data: 0, registerIndex: 0)
    case .canceled:
      return canceledExit()
    case .hostInterrupt, .maintenance, .budget, .nestedEntry:
      return nil
    }
  }

  /// Runs the guest through production idle-aware ownership composition.
  /// Wrong-thread, busy and cancellation decisions are production
  /// `VirtualCpuState`; when the last exit was wait-for-interrupt and no
  /// machine-side interrupt is deliverable, production blocks the creator
  /// instead of spinning. The hosted parking-lot wake is counted, so a wake
  /// racing the block transition cannot be lost. The call must already
  /// execute on a hosted machine CPU with its ordinary interrupts masked
  /// whenever it enters, because the hardware enter operation is the real
  /// world switch rather than a simulated state transition.
  public func run(thread: UInt64, instructionBudget: UInt64 = .max) -> Result<ExitRecord, HvError> {
    if let phase = owner.confidentialPhase, phase != .active {
      // A confidential vCPU is hardware-measured construction input until
      // activation and execution evidence only while active. Unlike an
      // ordinary absent enter, that lifecycle refusal is known before the
      // production creator is armed, so it is an invalid-state error rather
      // than a cancellation of a run that never had a valid world switch.
      return .failure(.invalid)
    }
    var blockGeneration: UInt32 = 0
    return TarwinHV.runIdleAwareCpu(
      TarwinCall.virtualCpuRun, thread: thread,
      arm: { thread in
        self.withState { state in
          let pending = state.waiting ? self.interruptPending() : false
          let action = state.begin(thread, interruptPending: pending)
          if case .block = action { blockGeneration = self.wakeWord.loadSeqCst() }
          return action
        }
      },
      block: {
        _ = unsafe self.sleepBackend.wait32(
          wordAddress: self.wakeWord.waitQueueAddress, expected: blockGeneration,
          ownerToken: self.sleepBackend.currentOwnerToken() ?? 0)
      },
      enter: {
        guard let exit = self.owner.unit.enter(
          self.hardware, space: self.owner.space, identifier: self.owner.identifier,
          instructionBudget: instructionBudget)
        else { return canceledExit() }
        return self.exitRecord(exit) ?? canceledExit()
      },
      finish: { reason in self.withState { $0.finish(reason) } })
  }

  /// Production idle-aware request-exit composition: creator-state latching
  /// decides whether the request is only remembered, must kick hardware in a
  /// running guest, or must wake a creator blocked outside the guest.
  @discardableResult
  public func requestExit() -> Bool {
    TarwinHV.interruptIdleAwareRun(
      TarwinCall.virtualCpuRequestExit,
      request: { self.withState { $0.requestExitEffect() } },
      kick: { self.hardware.requestExit() },
      wake: { self.wakeCreator() })
  }

  /// Attaches a direct-injection interrupt file, or detaches it with nil.
  /// Attachment is a hardware operation of a stopped vCPU; it fails while
  /// the CPU is in the guest, exactly as register and list-register access
  /// does. The file's wired doorbell remains configurable on the object
  /// itself because the machine, not the architecture-neutral vCPU state,
  /// owns line validity.
  @discardableResult
  public func attachInterruptFile(_ file: HostedGuestInterruptFile?) -> Bool {
    hardware.setInterruptFile(file)
  }

  /// Injects one Group 1 aarch64 interrupt through production
  /// `ArmVirtualIRQ`: production owns the architectural INTID acceptance
  /// and empty-list-register choice, while the hosted machine owns the
  /// pending/active list-register state the guest later acknowledges.
  ///
  /// The vCPU must be stopped because its list-register bank is hardware
  /// state. False is the exact composition failure: the machine is not an
  /// aarch64 guest, the INTID is architecturally invalid for software
  /// injection, no list register is empty, or the hardware bank is in the
  /// guest.
  @discardableResult
  public func injectArmInterrupt(_ interrupt: UInt32, priority: UInt8) -> Bool {
    guard owner.configuration.architecture == .aarch64,
      let virtualIRQ = ArmVirtualIRQ(interrupt: interrupt, priority: priority)
    else { return false }
    var empty: UInt64 = 0
    for index in 0..<HostedGuestCPU.listRegisterCount {
      guard let state = hardware.listRegister(index) else { return false }
      if state == .empty { empty |= UInt64(1) << UInt64(index) }
    }
    return virtualIRQ.inject(
      count: HostedGuestCPU.listRegisterCount, empty: empty,
      write: { index, value in
        // Production's architectural list value carries the virtual INTID in
        // its low 32 bits; the machine models priority and state separately,
        // so only that architected interrupt number is installed here.
        hardware.setListRegister(index, .pending(UInt32(truncatingIfNeeded: value)))
      })
  }
}
