import TarwinArchHostedMachine
import TarwinSecurity
import TarwinSecurityKernel

// The protected data of one hosted kernel (Tarwin.md section 25.2): the
// kernel's own `KernelProtectedData` over the hosted machine's protected
// pages (`HostedProtectedMemory`), which the kernel can only read and a CPU
// changes only through its one-page writable alias with interrupts masked
// (section 25.2.1). This file is the hosted port's side of that boundary
// and the owner of the memory the data is pinned in; every rule about what
// may be stored is the kernel's.

/// The hosted machine's protected pages as the kernel's protected data
/// addresses them.
public struct HostedProtectedPort: ProtectedMemoryPort, Sendable {
  public let machine: HostedMachine
  public let memory: HostedProtectedMemory

  private var wordBytes: Int { MemoryLayout<UInt64>.size }

  public var cpuCount: Int { machine.cpuCount }
  public var pageWordCount: Int { memory.pageBytes / wordBytes }
  public var wordCount: Int { memory.byteCount / wordBytes }
  public var protectedRunBytes: UnsafeRawBufferPointer? {
    UnsafeRawBufferPointer(start: memory.base, count: memory.byteCount)
  }

  /// Nil on a thread that executes for no CPU of the machine, which has no
  /// alias.
  public func currentCPU() -> Int? { machine.currentCPU }
  public func maskInterrupts() -> UInt64 { machine.maskInterrupts() }
  public func restoreInterrupts(_ state: UInt64) { machine.restoreInterrupts(state) }
  public func spinPause() { hostedSpinPause() }

  public func load(_ word: Int) -> UInt64 {
    guard word >= 0, word < wordCount else { return 0 }
    return memory.loadWord(at: word * wordBytes) ?? 0
  }

  public func openAlias(forWord word: Int) -> Bool {
    guard word >= 0, word < wordCount else { return false }
    return memory.openAlias(containing: word * wordBytes) != nil
  }

  public func settleOpenFailure(forWord word: Int) -> Bool {
    // `HostedProtectedMemory.openAlias` either completes the host mapping
    // and records it on this CPU, or leaves nothing recorded or mapped.
    // Its false result is therefore certainly closed rather than unknown.
    true
  }

  public func store(_ word: Int, _ value: UInt64) -> Bool {
    guard word >= 0, word < wordCount else { return false }
    return memory.storeWord(value, at: word * wordBytes)
  }

  public func closeAlias() -> Bool { memory.closeAlias() }
}

public typealias HostedProtectedRecordPages = KernelProtectedRecordPages<HostedProtectedPort>

public final class HostedProtectedData: @unchecked Sendable {
  public let machine: HostedMachine
  /// The pages that hold the protected security records.
  public let memory: HostedProtectedMemory
  /// The kernel's protected data; everything below forwards to it.
  public let kernel: KernelProtectedData<HostedProtectedPort>

  // Kernel memory the protected data is pinned in for its life.
  private let state: UnsafeMutablePointer<ProtectedDataState>
  private let imageLinks: UnsafeMutableBufferPointer<UInt32>
  private let processLinks: UnsafeMutableBufferPointer<UInt32>
  private let writers: UnsafeMutableBufferPointer<GatedWriter>

  /// Protected data for `imageCapacity` loaded image instances,
  /// `processCapacity` processes, the resource directory `resources`,
  /// `trustRootCapacity` image trust roots, `revocationPageCount`
  /// train-revocation pages and `pageTablePageCount` translation-table pages
  /// after the fixed records. Nil when a capacity is zero, the directory
  /// does not fit in one host page, or the host cannot provide the pages.
  public init?(
    machine: HostedMachine, imageCapacity: Int, processCapacity: Int,
    resources layout: ResourceRightsDirectoryLayout, pageTablePageCount: Int = 0,
    revocationPageCount: Int = 0, trustRootCapacity: Int = 0
  ) {
    let word = MemoryLayout<UInt64>.size
    guard let probe = HostedProtectedMemory(machine: machine, pageCount: 1),
      let tables = ProtectedDataLayout(
        imageCapacity: imageCapacity, processCapacity: processCapacity,
        pageWordCount: probe.pageBytes / word, pageTablePageCount: pageTablePageCount,
        revocationPageCount: revocationPageCount, trustRootCapacity: trustRootCapacity),
      let memory = HostedProtectedMemory(
        machine: machine, pageCount: tables.wordCount / tables.pageWordCount)
    else { return nil }
    let state = UnsafeMutablePointer<ProtectedDataState>.allocate(capacity: 1)
    // Record-table backing includes sacrificial slot zero in addition to
    // the usable capacities exposed by the layout.
    let imageLinks = UnsafeMutableBufferPointer<UInt32>.allocate(capacity: imageCapacity + 1)
    let processLinks = UnsafeMutableBufferPointer<UInt32>.allocate(capacity: processCapacity + 1)
    let writers = UnsafeMutableBufferPointer<GatedWriter>.allocate(capacity: machine.cpuCount)
    guard
      let kernel = KernelProtectedData(
        port: HostedProtectedPort(machine: machine, memory: memory), resources: layout,
        state: state, imageLinks: imageLinks, processLinks: processLinks, writers: writers,
        pageTablePageCount: pageTablePageCount, revocationPageCount: revocationPageCount,
        trustRootCapacity: trustRootCapacity)
    else {
      state.deallocate()
      imageLinks.deallocate()
      processLinks.deallocate()
      writers.deallocate()
      return nil
    }
    self.machine = machine
    self.memory = memory
    self.kernel = kernel
    self.state = state
    self.imageLinks = imageLinks
    self.processLinks = processLinks
    self.writers = writers
  }

  deinit {
    state.deinitialize(count: 1)
    state.deallocate()
    writers.deinitialize()
    writers.deallocate()
    imageLinks.deallocate()
    processLinks.deallocate()
  }

  /// The seven runs of protected words, for reading.
  public var codeSigningPages: HostedProtectedRecordPages { kernel.codeSigningPages }
  public var entitlementPages: HostedProtectedRecordPages { kernel.entitlementPages }
  public var handleRootPages: HostedProtectedRecordPages { kernel.handleRootPages }
  public var resourcePages: HostedProtectedRecordPages { kernel.resourcePages }
  public var trustRootPages: HostedProtectedRecordPages { kernel.trustRootPages }
  public var revocationPages: HostedProtectedRecordPages { kernel.revocationPages }
  public var pageTablePages: HostedProtectedRecordPages { kernel.pageTablePages }
  public var resources: ProtectedResourceDirectory { kernel.resources }

  public var imageCapacity: Int { kernel.imageCapacity }
  public var processCapacity: Int { kernel.processCapacity }
  public var trustRootCapacity: Int { kernel.trustRootCapacity }

  /// True once a CPU could not close its writable alias. That CPU is left
  /// with interrupts masked and every later store is refused with
  /// `aliasCloseFailed`; the kernel must panic.
  public var aliasLeftOpen: Bool { kernel.aliasLeftOpen }

  // MARK: Code-signing state

  /// Zero from inside a store.
  public var liveImageCount: Int { kernel.liveImageCount ?? 0 }

  /// Records a newly authenticated image as `loading`.
  public func nameImage(
    source: CodeSigningSource, identity: CodeSigningIdentity, canonicalByteCount: UInt64,
    train: UInt32
  ) -> CodeSigningNaming {
    kernel.nameImage(
      source: source, identity: identity, canonicalByteCount: canonicalByteCount, train: train)
  }

  public func markExecutable(_ image: CodeSigningReference) -> GatedWriteOutcome {
    kernel.markExecutable(image)
  }

  public func invalidate(_ image: CodeSigningReference) -> GatedWriteOutcome {
    kernel.invalidate(image)
  }

  public func unload(_ image: CodeSigningReference) -> GatedWriteOutcome { kernel.unload(image) }

  public func record(of image: CodeSigningReference) -> CodeSigningRecord? {
    kernel.record(of: image)
  }

  /// Whether pages of exactly this image instance may be published
  /// executable. Asked on every page-in.
  public func permitsExecution(
    _ image: CodeSigningReference, identity: CodeSigningIdentity
  ) -> Bool {
    kernel.permitsExecution(image, identity: identity)
  }

  // MARK: Entitlement records

  /// Zero from inside a store.
  public var liveProcessCount: Int { kernel.liveProcessCount ?? 0 }

  /// Records a starting process's entitlements: what its executable's signed
  /// note grants, within its job's ceiling.
  public func installEntitlements(
    owner: UInt64, signed: KernelEntitlements, jobCeiling: UInt64
  ) -> EntitlementInstallation {
    kernel.installEntitlements(owner: owner, signed: signed, jobCeiling: jobCeiling)
  }

  public func entitlements(slot: UInt32, owner: UInt64) -> KernelEntitlements {
    kernel.entitlements(slot: slot, owner: owner)
  }

  public func granted(_ entitlement: KernelEntitlement, slot: UInt32, owner: UInt64) -> Bool {
    kernel.granted(entitlement, slot: slot, owner: owner)
  }

  public func narrowEntitlements(
    slot: UInt32, owner: UInt64, jobCeiling: UInt64
  ) -> GatedWriteOutcome {
    kernel.narrowEntitlements(slot: slot, owner: owner, jobCeiling: jobCeiling)
  }

  public func removeEntitlements(slot: UInt32, owner: UInt64) -> GatedWriteOutcome {
    kernel.removeEntitlements(slot: slot, owner: owner)
  }

  // MARK: Process security state and handle-table roots

  /// Install a starting process's entitlement record and empty handle-table
  /// root as one protected-data transition.
  public func installProcessSecurityState(
    owner: UInt64, signed: KernelEntitlements, jobCeiling: UInt64,
    handleTable storage: ProtectedHandleTableRootShape
  ) -> ProtectedProcessSecurityInstallation {
    kernel.installProcessSecurityState(
      owner: owner, signed: signed, jobCeiling: jobCeiling, handleTable: storage)
  }

  /// Remove a drained process's paired root and entitlement evidence.
  public func removeProcessSecurityState(
    slot: UInt32, owner: UInt64
  ) -> ProtectedProcessSecurityRemoval {
    kernel.removeProcessSecurityState(slot: slot, owner: owner)
  }

  /// A coherent snapshot of one process's protected handle-table root.
  public func handleTableRoot(slot: UInt32, owner: UInt64) -> ProtectedHandleTableRoot? {
    kernel.handleTableRoot(slot: slot, owner: owner)
  }

  /// Install the root of an already allocated process slot. Process creation
  /// normally uses `installProcessSecurityState` instead.
  public func installHandleTableRoot(
    slot: UInt32, owner: UInt64, storage: ProtectedHandleTableRootShape
  ) -> ProtectedHandleTableRootWrite {
    kernel.installHandleTableRoot(slot: slot, owner: owner, storage: storage)
  }

  /// Publish the object layer's next exact handle-table root mutation.
  public func updateHandleTableRoot(
    slot: UInt32, owner: UInt64, mutation: ProtectedHandleTableRootMutation
  ) -> ProtectedHandleTableRootWrite {
    kernel.updateHandleTableRoot(slot: slot, owner: owner, mutation: mutation)
  }

  /// Remove an empty root without touching entitlement evidence. Process
  /// teardown normally uses `removeProcessSecurityState` instead.
  public func removeHandleTableRoot(
    slot: UInt32, owner: UInt64
  ) -> ProtectedHandleTableRootWrite {
    kernel.removeHandleTableRoot(slot: slot, owner: owner)
  }

  // MARK: Rights of resources

  public var resourcesSealed: Bool { kernel.resourcesSealed }

  public func createResource(kind: UInt32, object: UInt64, rights: UInt64) -> GatedWriteOutcome {
    kernel.createResource(kind: kind, object: object, rights: rights)
  }

  /// Record the machine's boot resources and seal their directory as one
  /// protected-data store decision.
  public func admitBootResources(
    _ bootResources: UnsafeBufferPointer<ProtectedBootResource>
  ) -> ProtectedBootResourceAdmission {
    kernel.admitBootResources(bootResources)
  }

  /// End of kernel boot: no resource is made after this.
  public func sealResources() -> GatedWriteOutcome { kernel.sealResources() }

  public func resourceRights(kind: UInt32, object: UInt64) -> UInt64 {
    kernel.resourceRights(kind: kind, object: object)
  }

  public func resourcePermits(
    kind: UInt32, object: UInt64, handleRights: UInt64, required: UInt64
  ) -> Bool {
    kernel.resourcePermits(
      kind: kind, object: object, handleRights: handleRights, required: required)
  }

  public func narrowResource(kind: UInt32, object: UInt64, to rights: UInt64) -> GatedWriteOutcome {
    kernel.narrowResource(kind: kind, object: object, to: rights)
  }

  public func destroyResource(kind: UInt32, object: UInt64) -> GatedWriteOutcome {
    kernel.destroyResource(kind: kind, object: object)
  }

  // MARK: Image trust roots

  public func trustRootClass(ofRoot certificate: UnsafeRawBufferPointer) -> SigningRole? {
    kernel.trustRootClass(ofRoot: certificate)
  }

  public func enrollTrustRoot(
    _ certificate: UnsafeRawBufferPointer, as role: SigningRole
  ) -> ProtectedTrustRootEnrollment {
    kernel.enrollTrustRoot(certificate, as: role)
  }

  public func withdrawTrustRoot(
    _ certificate: UnsafeRawBufferPointer
  ) -> ProtectedTrustRootWithdrawal {
    kernel.withdrawTrustRoot(certificate)
  }

  // MARK: Train revocations

  public var revocationByteCapacity: Int { kernel.revocationByteCapacity }
  public var installedRevocationTrain: TarwinTrainVersion? { kernel.installedRevocationTrain }

  public func revocationBuildIdentifierRevoked(_ identifier: UnsafeRawBufferPointer) -> Bool {
    kernel.revocationBuildIdentifierRevoked(identifier)
  }

  public func revocationSerialRevoked(role: SigningRole, serial: UnsafeRawBufferPointer) -> Bool {
    kernel.revocationSerialRevoked(role: role, serial: serial)
  }

  /// Install or replace the protected train revocation member under the
  /// same monotone no-forgetting rule as the kernel composition.
  public func installRevocations(
    _ bytes: UnsafeRawBufferPointer
  ) -> ProtectedRevocationInstallation {
    kernel.installRevocations(bytes)
  }
}
