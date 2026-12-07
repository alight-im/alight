import KCore
import TarwinArchHostedMachine
import TarwinBoot

// Tarwin.md sections 6.6 and 6.7 on the hosted machine: firmware holds
// every secondary processor, the boot processor asks firmware to start it,
// and the first thing that processor does is enable the architecture's
// security controls. `tarwin-boot` owns inventory validation, startup order,
// the one-shot security-first state machine and the bounded drive. This
// port supplies the machine edge of that production algorithm: the ACPI
// bytes are the hosted firmware's own GICC inventory, the PSCI-shaped start
// operation is the hosted machine's real start firmware, and the evidence
// words are fixed per-processor atomic memory rather than a closure-valued
// test double.

/// A physical-address byte source over the contiguous memory image produced
/// by `HostedMachine.acpiTables`.
///
/// `HostedACPITables.bytes` starts at the tables' physical address rather
/// than at physical address zero. tarwin-boot's ACPI discovery is indexed by
/// physical address, so this adapter supplies the missing physical indexing
/// without copying or reformatting a byte. Bytes below the tables' base are
/// absent device memory in the hosted composition and read as zero; the
/// root-chain validators only accept checksummed bytes inside the published
/// table extents. `byteCount` is the physical end of the table window, as a
/// pinned memory source indexed by physical address reports it.
public struct HostedACPIPhysicalSource: ByteSource {
  public let tables: HostedACPITables

  public init(tables: HostedACPITables) {
    self.tables = tables
  }

  @_semantics("tarwin.context.any")
  public func byteCount() -> UInt64 {
    tables.address &+ UInt64(tables.bytes.count)
  }

  @_semantics("tarwin.context.any")
  public func byteAt(_ offset: UInt64) -> UInt8 {
    guard offset >= tables.address else { return 0 }
    let relative = offset - tables.address
    guard relative < UInt64(tables.bytes.count) else { return 0 }
    return tables.bytes[Int(relative)]
  }
}

/// Admit the processor inventory of hosted ACPI tables with tarwin-boot's
/// production root-chain and MADT validators.
///
/// This is a convenience composition of the two production boundaries: the
/// hosted machine publishes immutable ACPI bytes, and `admitACPIProcessors`
/// validates the RSDP, XSDT, MADT checksum chain and every processor record
/// before writing `storage`. The hosted machine's ACPI form is the
/// aarch64/PSCI shape: processor UIDs and MPIDR values are the machine's
/// CPU indices, with the firmware-selected boot processor first. Failure is
/// tarwin-boot's exact discovery evidence; the adapter neither retries nor
/// interprets it.
public func admitHostedACPIProcessors(
  _ tables: HostedACPITables,
  family: ProcessorFamily,
  into storage: UnsafeMutableBufferPointer<FirmwareProcessor>
) -> Result<ACPIProcessorInventoryEvidence, ACPIProcessorDiscoveryFailure> {
  admitACPIProcessors(
    HostedACPIPhysicalSource(tables: tables), rsdp: tables.rootPointer,
    family: family, into: storage)
}

/// What the hosted secondary entry observed before installing its security
/// controls.
///
/// These facts are validation evidence for section 6.6's bare entry state.
/// They are published through the same per-processor atomic memory as the
/// startup evidence; they are not a side channel a caller can use to skip
/// tarwin-boot's startup controller.
public struct HostedCPUStartupEntryFacts: Equatable, Sendable {
  /// The entry ran with ordinary interrupts masked.
  public let interruptsMasked: Bool
  /// No per-CPU base had been installed before the entry ran.
  public let perCPUBaseZero: Bool
  /// Every hosted execution control was clear before the entry ran.
  public let executionControlsClear: Bool
  /// The entry installed its complete security-control set and read it back.
  public let securityControlsInstalled: Bool

  public init(
    interruptsMasked: Bool,
    perCPUBaseZero: Bool,
    executionControlsClear: Bool,
    securityControlsInstalled: Bool
  ) {
    self.interruptsMasked = interruptsMasked
    self.perCPUBaseZero = perCPUBaseZero
    self.executionControlsClear = executionControlsClear
    self.securityControlsInstalled = securityControlsInstalled
  }
}

/// The exact failure of one hosted firmware start operation.
public enum HostedCPUStartupIssueFailure: Error, Equatable {
  /// tarwin-boot's production PSCI CPU_ON transaction refused or failed the
  /// operation. Validation failures happened before the machine's doorbell
  /// was invoked; firmware refusals carry the exact PSCI return evidence the
  /// hosted firmware supplied to that transaction.
  case transaction(AArch64PSCIStartFailure)
}

/// Fixed atomic evidence memory for the hosted secondary-entry trampoline.
///
/// Each inventory index owns one security-publication word and one
/// kernel-entry word. The security word is release-stored first; the entry
/// word is release-stored only after it. Acquire readers therefore cannot see
/// kernel entry without the complete security publication: the entry-word
/// acquire edge orders the earlier security-word write before any fact read.
/// Keeping this memory fixed and indexed is part of the port contract:
/// neither startup nor evidence lookup scans the processor population,
/// allocates after boot begins or serializes the CPUs through a host lock.
private final class HostedCPUStartupEvidence: @unchecked Sendable {
  private let storage: UnsafeMutableRawBufferPointer
  private let words: UnsafeMutableBufferPointer<KernelAtomicUInt64>
  let processorCount: Int

  init?(processorCount: Int) {
    guard processorCount > 0,
      processorCount <= FirmwareProcessor.maximumCount,
      processorCount <= Int.max / (2 * MemoryLayout<UInt64>.size)
    else { return nil }
    let wordCount = processorCount * 2
    let byteCount = wordCount * MemoryLayout<UInt64>.size
    let storage = UnsafeMutableRawBufferPointer.allocate(
      byteCount: byteCount, alignment: MemoryLayout<UInt64>.alignment)
    let words = unsafe storage.bindMemory(to: KernelAtomicUInt64.self)
    guard let base = words.baseAddress else {
      storage.deallocate()
      return nil
    }
    for index in 0..<wordCount {
      unsafe base.advanced(by: index).initialize(to: KernelAtomicUInt64(0))
    }
    self.storage = storage
    self.words = unsafe UnsafeMutableBufferPointer(start: base, count: wordCount)
    self.processorCount = processorCount
  }

  deinit {
    if let base = words.baseAddress {
      unsafe base.deinitialize(count: words.count)
    }
    storage.deallocate()
  }

  private func word(
    _ inventoryIndex: Int, entry: Bool
  ) -> UnsafeMutablePointer<KernelAtomicUInt64>? {
    guard inventoryIndex >= 0, inventoryIndex < processorCount,
      let base = unsafe words.baseAddress
    else { return nil }
    return unsafe base.advanced(by: inventoryIndex * 2 + (entry ? 1 : 0))
  }

  /// Publish the security-first handshake in its two real phases. In the
  /// security word the low bits are tarwin-boot's feature encoding and bit
  /// 15 marks publication. In the entry word bit 16 marks the subsequent
  /// kernel-entry publication and bits 17...20 are the validation facts. A
  /// failed control installation publishes an empty feature set rather than
  /// vanishing: tarwin-boot then rejects the exact evidence instead of the
  /// port hiding it as a timeout.
  func publish(
    inventoryIndex: Int,
    features: CPUStartupSecurityFeatureSet,
    facts: HostedCPUStartupEntryFacts
  ) {
    let securityBits = UInt64(features.rawValue) | (UInt64(1) << 15)
    var entryBits = UInt64(1) << 16
    if facts.interruptsMasked { entryBits |= UInt64(1) << 17 }
    if facts.perCPUBaseZero { entryBits |= UInt64(1) << 18 }
    if facts.executionControlsClear { entryBits |= UInt64(1) << 19 }
    if facts.securityControlsInstalled { entryBits |= UInt64(1) << 20 }
    guard let securityWord = word(inventoryIndex, entry: false),
      let entryWord = word(inventoryIndex, entry: true)
    else { return }
    unsafe securityWord.pointee.storeRelease(securityBits)
    unsafe entryWord.pointee.storeRelease(entryBits)
  }

  func securityFeatures(inventoryIndex: Int) -> CPUStartupSecurityFeatureSet? {
    guard let securityWord = word(inventoryIndex, entry: false) else { return nil }
    let bits = unsafe securityWord.pointee.loadAcquire()
    guard bits & (UInt64(1) << 15) != 0 else { return nil }
    let raw = UInt32(truncatingIfNeeded: bits)
    var features = CPUStartupSecurityFeatureSet()
    // The hosted ACPI/PSCI composition is the aarch64 shape. Reconstruct
    // the evidence rather than exposing raw mutation of tarwin-boot's set:
    // only these three bits can ever be published by this port.
    if raw & (1 << 0) != 0 { features.insert(.pan) }
    if raw & (1 << 1) != 0 { features.insert(.bti) }
    if raw & (1 << 2) != 0 { features.insert(.pacKeys) }
    return features
  }

  func entryFacts(inventoryIndex: Int) -> HostedCPUStartupEntryFacts? {
    guard let entryWord = word(inventoryIndex, entry: true) else { return nil }
    let bits = unsafe entryWord.pointee.loadAcquire()
    guard bits & (UInt64(1) << 16) != 0 else { return nil }
    return HostedCPUStartupEntryFacts(
      interruptsMasked: bits & (UInt64(1) << 17) != 0,
      perCPUBaseZero: bits & (UInt64(1) << 18) != 0,
      executionControlsClear: bits & (UInt64(1) << 19) != 0,
      securityControlsInstalled: bits & (UInt64(1) << 20) != 0)
  }
}

/// The hosted machine edge of tarwin-boot's secondary-CPU startup drive.
///
/// Construction declares one secondary entry point with the machine's start
/// firmware. The entry is the hosted validation equivalent of the bare-metal
/// trampoline: it observes that firmware delivered the CPU in the section
/// 6.6 state, enables the hosted controls corresponding to PAN, BTI and PAC
/// before any ordinary kernel work, publishes that exact security evidence,
/// and only then publishes kernel-entry evidence. `issue` maps a validated
/// request's MPIDR back to the hosted CPU index and performs the real
/// firmware start operation. The security and entry callbacks are indexed
/// atomic-word reads, so their cost does not depend on processor count.
///
/// The drive must run while the calling thread executes for the boot CPU of
/// `machine` (`HostedMachine.run(cpu:)`, or the equivalent composition),
/// because firmware start operations are processor operations. The machine
/// needs `installStartFirmware` before construction. Nil is returned when
/// that firmware is absent, the evidence memory cannot be allocated or the
/// entry address cannot be declared. The declared entry belongs to the
/// machine for the machine's life, just as a kernel image's trampoline
/// remains declared after boot construction finishes.
public struct HostedCPUStartupPort: Sendable {
  public let machine: HostedMachine
  public let entryAddress: UInt64
  private let evidence: HostedCPUStartupEvidence

  public init?(
    machine: HostedMachine,
    entryAddress: UInt64,
    processorCount: Int
  ) {
    guard machine.startFirmware != nil,
      entryAddress != 0,
      let evidence = HostedCPUStartupEvidence(processorCount: processorCount)
    else { return nil }
    self.machine = machine
    self.entryAddress = entryAddress
    self.evidence = evidence
    guard machine.declareSecondaryEntry(at: entryAddress, { context in
      let inventoryIndex = Int(truncatingIfNeeded: context)
      // These observations are the validation harness looking at the state
      // firmware promised; the first machine mutation is installation of
      // the security controls, as a bare-metal trampoline's first
      // instructions do.
      let interruptsMasked = machine.interruptsMasked
      let perCPUBaseZero = machine.perCPUBase() == 0
      let controlsWereClear = machine.executionControls.rawValue == 0
      let controls: HostedExecutionControls = [
        .neverAccessUser,
        .branchTargets,
        .pointerSigning,
      ]
      let installed = machine.setExecutionControls(controls)
        && machine.executionControls == controls
      var features = CPUStartupSecurityFeatureSet()
      if installed {
        features.insert(.pan)
        features.insert(.bti)
        features.insert(.pacKeys)
      }
      evidence.publish(
        inventoryIndex: inventoryIndex,
        features: features,
        facts: HostedCPUStartupEntryFacts(
          interruptsMasked: interruptsMasked,
          perCPUBaseZero: perCPUBaseZero,
          executionControlsClear: controlsWereClear,
          securityControlsInstalled: installed))
    }) else { return nil }
  }

  /// Issue one validated startup request through tarwin-boot's production
  /// PSCI CPU_ON transaction and the machine's real start firmware. The
  /// transaction owns total argument validation, the release fence and the
  /// exactly-once doorbell shape; the closure below is only the hosted SMC
  /// primitive. It maps the validated target MPIDR to this machine's CPU and
  /// translates the machine answer into PSCI's signed return word. The
  /// context carried to the entry is the immutable inventory index, so
  /// evidence is owned by the same processor identity that tarwin-boot's
  /// controller is driving.
  public func issue(
    _ request: CPUStartupRequest
  ) -> Result<Void, HostedCPUStartupIssueFailure> {
    let started = AArch64PSCIStartTransaction.start(
      request: request,
      entryPoint: entryAddress,
      contextID: UInt64(truncatingIfNeeded: request.inventoryIndex)
    ) { functionID, targetMPIDR, entryPoint, contextID in
      let signedResult: Int64
      if functionID != AArch64PSCIStartTransaction.cpuOnSMC64FunctionID {
        signedResult = -1
      } else if targetMPIDR > UInt64(Int.max) {
        signedResult = -2
      } else {
        let target = Int(targetMPIDR)
        guard target >= 0, target < machine.cpuCount,
          machine.cpuPowerState(target) != nil
        else {
          signedResult = -2
          return UInt64(bitPattern: signedResult)
        }
        switch machine.startCPU(target, entry: entryPoint, context: contextID) {
        case .success: signedResult = 0
        case .notSupported: signedResult = -1
        case .invalidParameters: signedResult = -2
        case .denied: signedResult = -3
        case .alreadyOn: signedResult = -4
        case .onPending: signedResult = -5
        case .internalFailure: signedResult = -6
        case .invalidAddress: signedResult = -9
        }
      }
      return UInt64(bitPattern: signedResult)
    }
    switch started {
    case .success:
      return .success(())
    case .failure(let failure):
      return .failure(.transaction(failure))
    }
  }

  /// Read one processor's published security evidence. Nil means the entry
  /// has not yet completed its control installation and publication.
  public func securityEvidence(
    _ request: CPUStartupRequest
  ) -> CPUStartupSecurityFeatureSet? {
    evidence.securityFeatures(inventoryIndex: request.inventoryIndex)
  }

  /// Whether the processor's entry published kernel-entry evidence after
  /// its security publication.
  public func kernelEntryEvidence(_ request: CPUStartupRequest) -> Bool {
    evidence.entryFacts(inventoryIndex: request.inventoryIndex) != nil
  }

  /// The bare-entry facts one started processor published, for validation
  /// of the hosted machine side after tarwin-boot's drive has admitted it.
  public func entryFacts(
    forInventoryIndex inventoryIndex: Int
  ) -> HostedCPUStartupEntryFacts? {
    evidence.entryFacts(inventoryIndex: inventoryIndex)
  }

  /// Run tarwin-boot's production one-at-a-time startup drive over this
  /// machine edge. The timeout and ordering rules are entirely
  /// tarwin-boot's; this method supplies only issue, evidence and the
  /// machine's invariant counter.
  public func driveStartup(
    controller: inout CPUStartupController
  ) -> Result<
    SecondaryCPUStartupDriveReport,
    SecondaryCPUStartupDriveFailure<HostedCPUStartupIssueFailure>
  > {
    TarwinBoot.driveSecondaryCPUStartup(
      controller: &controller,
      issue: issue,
      securityEvidence: securityEvidence,
      kernelEntryEvidence: kernelEntryEvidence,
      now: { machine.counter() })
  }
}
