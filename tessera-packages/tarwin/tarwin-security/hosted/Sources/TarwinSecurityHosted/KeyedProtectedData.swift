import KCore
import TarwinArchHostedMachine
import TarwinSecurity
import TarwinSecurityKernel

// Tarwin.md section 25.2.1 gives two hardware forms of the protected-data
// gate: a per-CPU alias everywhere, and a protection key or permission
// overlay where the machine has one. `HostedProtectionKey` already carries
// exactly the runtime operations of `ProtectionKeyHardware`; activation is
// the hosted machine's initial close of the key on the calling CPU. The
// conformance forwards to those operations rather than adding a second
// implementation.
extension HostedProtectionKey: @retroactive ProtectionKeyActivationHardware {
  /// Hosted CPUs come online with every key writable, so boot activation is
  /// the same proof as closing this key on the calling CPU. The machine's
  /// register write itself validates CPU ownership and the key's shape.
  public func installWritesClosed() -> Bool { closeWrites() }
}

/// The hosted machine's keyed memory as the kernel's protected data
/// addresses it. `KeyedProtectedMemoryPort` writes directly through a
/// mutable mapping, which the hosted model never exposes: stores must go
/// through `HostedKeyedMemory.storeWord` so the host models a permission
/// fault on every CPU whose register keeps the key closed. This port keeps
/// the same per-CPU open-page discipline while forwarding those stores.
public struct HostedKeyedProtectedPort: ProtectedMemoryPort, @unchecked Sendable {
  public let key: HostedProtectionKey
  public let memory: HostedKeyedMemory
  /// One more than the open page on each CPU; zero when closed, and -1
  /// when a failed open or close leaves the key in uncertain state. Pinned
  /// by the owning `HostedKeyedProtectedData`.
  private let open: UnsafeMutableBufferPointer<Int>

  private var wordBytes: Int { MemoryLayout<UInt64>.size }

  public var cpuCount: Int { key.cpuCount }
  public var pageWordCount: Int { memory.pageBytes / wordBytes }
  public var wordCount: Int { memory.byteCount / wordBytes }
  public var protectedRunBytes: UnsafeRawBufferPointer? {
    UnsafeRawBufferPointer(start: memory.base, count: memory.byteCount)
  }
  /// The hosted key is the same machine-wide activation mechanism as a
  /// hardware protection key: boot must prove its initial close exactly once.
  public var requiresProtectionKeyAdmission: Bool { true }

  public init?(key: HostedProtectionKey, memory: HostedKeyedMemory, open: UnsafeMutableBufferPointer<Int>) {
    guard key.machine === memory.machine, key.key == memory.key, open.count == key.cpuCount
    else { return nil }
    self.key = key
    self.memory = memory
    self.open = open
    open.initialize(repeating: 0)
  }

  public func currentCPU() -> Int? { key.currentCPU() }
  public func maskInterrupts() -> UInt64 { key.maskInterrupts() }
  public func restoreInterrupts(_ state: UInt64) { key.restoreInterrupts(state) }
  public func spinPause() { key.spinPause() }

  public func load(_ word: Int) -> UInt64 {
    guard word >= 0, word < wordCount else { return 0 }
    return memory.loadWord(at: word * wordBytes) ?? 0
  }

  private func cpu() -> Int? {
    guard let cpu = key.currentCPU(), cpu >= 0, cpu < open.count else { return nil }
    return cpu
  }

  public func openAlias(forWord word: Int) -> Bool {
    guard word >= 0, word < wordCount, let cpu = cpu(), open[cpu] == 0 else { return false }
    guard key.openWrites() else { return false }
    open[cpu] = word / pageWordCount + 1
    return true
  }

  public func settleOpenFailure(forWord word: Int) -> Bool {
    guard word >= 0, word < wordCount, let cpu = cpu() else { return true }
    // A positive page belongs to an outer write and must not be closed
    // here; a negative marker is still the uncertain state.
    guard open[cpu] == 0 else { return open[cpu] > 0 }
    if key.closeWrites() { return true }
    open[cpu] = -1
    return false
  }

  public func store(_ word: Int, _ value: UInt64) -> Bool {
    guard word >= 0, word < wordCount, let cpu = cpu(), open[cpu] == word / pageWordCount + 1
    else { return false }
    return memory.storeWord(value, at: word * wordBytes)
  }

  public func closeAlias() -> Bool {
    guard let cpu = cpu(), open[cpu] != 0, key.closeWrites() else { return false }
    open[cpu] = 0
    return true
  }
}

public typealias HostedKeyedProtectedRecordPages = KernelProtectedRecordPages<HostedKeyedProtectedPort>

/// Protected data on a hosted machine with protection keys. This is the
/// same `KernelProtectedData` as `HostedProtectedData`; only the section
/// 25.2.1 opening mechanism changes, from one-page translation aliases to
/// the machine's key. The object owns every pinned allocation the kernel
/// value borrows.
public final class HostedKeyedProtectedData: @unchecked Sendable {
  public let machine: HostedMachine
  public let protectionKey: HostedProtectionKey
  public let memory: HostedKeyedMemory
  public let kernel: KernelProtectedData<HostedKeyedProtectedPort>
  /// Exact-once, machine-wide activation evidence for this data's key. The
  /// value is not handed out: it borrows the pinned storage owned below.
  private let protectionKeyAdmission: ProtectionKeyAdmission

  private let state: UnsafeMutablePointer<ProtectedDataState>
  private let imageLinks: UnsafeMutableBufferPointer<UInt32>
  private let processLinks: UnsafeMutableBufferPointer<UInt32>
  private let writers: UnsafeMutableBufferPointer<GatedWriter>
  private let open: UnsafeMutableBufferPointer<Int>
  private let admissionBitmap: UnsafeMutableBufferPointer<KernelAtomicUInt64>
  private let admissionControl: UnsafeMutablePointer<KernelAtomicUInt64>

  /// Protected data under `key` for the capacities and resource directory
  /// given, with `trustRootCapacity` image trust roots,
  /// `revocationPageCount` train-revocation pages and `pageTablePageCount`
  /// translation-table pages after the fixed records. Nil when the machine
  /// does not have the key, a capacity is zero, the directory does not fit
  /// one page, or the host cannot provide the pages.
  public init?(
    machine: HostedMachine, key keyIndex: Int = 1, imageCapacity: Int, processCapacity: Int,
    resources layout: ResourceRightsDirectoryLayout, pageTablePageCount: Int = 0,
    revocationPageCount: Int = 0, trustRootCapacity: Int = 0
  ) {
    let word = MemoryLayout<UInt64>.size
    guard let key = HostedProtectionKey(machine: machine, key: keyIndex),
      let probe = HostedKeyedMemory(machine: machine, pageCount: 1, key: keyIndex),
      let layoutWords = ProtectedDataLayout(
        imageCapacity: imageCapacity, processCapacity: processCapacity,
        pageWordCount: probe.pageBytes / word, pageTablePageCount: pageTablePageCount,
        revocationPageCount: revocationPageCount, trustRootCapacity: trustRootCapacity),
      let memory = HostedKeyedMemory(
        machine: machine, pageCount: layoutWords.wordCount / layoutWords.pageWordCount,
        key: keyIndex),
      let admissionWords = ProtectionKeyAdmission.bitmapWords(cpuCount: machine.cpuCount)
    else { return nil }
    let state = UnsafeMutablePointer<ProtectedDataState>.allocate(capacity: 1)
    // Record-table backing includes sacrificial slot zero in addition to
    // the usable capacities exposed by the layout.
    let imageLinks = UnsafeMutableBufferPointer<UInt32>.allocate(capacity: imageCapacity + 1)
    let processLinks = UnsafeMutableBufferPointer<UInt32>.allocate(capacity: processCapacity + 1)
    let writers = UnsafeMutableBufferPointer<GatedWriter>.allocate(capacity: machine.cpuCount)
    let open = UnsafeMutableBufferPointer<Int>.allocate(capacity: machine.cpuCount)
    let admissionBitmap = UnsafeMutableBufferPointer<KernelAtomicUInt64>.allocate(
      capacity: admissionWords)
    let admissionControl = UnsafeMutablePointer<KernelAtomicUInt64>.allocate(capacity: 1)
    guard let admission = ProtectionKeyAdmission(
      cpuCount: machine.cpuCount, bitmap: admissionBitmap, control: admissionControl),
      let port = HostedKeyedProtectedPort(key: key, memory: memory, open: open),
      let kernel = KernelProtectedData(
        port: port, resources: layout, state: state, imageLinks: imageLinks,
        processLinks: processLinks, writers: writers, pageTablePageCount: pageTablePageCount,
        revocationPageCount: revocationPageCount, trustRootCapacity: trustRootCapacity)
    else {
      admissionControl.deallocate()
      admissionBitmap.deallocate()
      open.deallocate()
      state.deallocate()
      imageLinks.deallocate()
      processLinks.deallocate()
      writers.deallocate()
      return nil
    }
    self.machine = machine
    protectionKey = key
    self.memory = memory
    self.kernel = kernel
    protectionKeyAdmission = admission
    self.state = state
    self.imageLinks = imageLinks
    self.processLinks = processLinks
    self.writers = writers
    self.open = open
    self.admissionBitmap = admissionBitmap
    self.admissionControl = admissionControl
  }

  deinit {
    state.deinitialize(count: 1)
    state.deallocate()
    writers.deinitialize()
    writers.deallocate()
    open.deallocate()
    admissionControl.deallocate()
    admissionBitmap.deallocate()
    imageLinks.deallocate()
    processLinks.deallocate()
  }

  /// Admit the calling CPU's initial protection-key close into the
  /// machine-wide boot proof. A repeated admission attempt never reopens or
  /// re-runs the register operation; runtime restoration after an idle state
  /// that lost the register remains `closeKeyOnCurrentCPU`.
  @discardableResult
  public func admitProtectionKeyOnCurrentCPU() -> ProtectionKeyCPUAdmissionOutcome {
    protectionKeyAdmission.admitCurrentCPU(protectionKey)
  }

  /// Whether every machine CPU has completed activation and none failed.
  public var protectionKeyMachineAdmitted: Bool { protectionKeyAdmission.machineAdmitted }

  /// Whether activation failure has terminally refused the machine.
  public var protectionKeyMachineFailed: Bool { protectionKeyAdmission.machineFailed }

  /// Put this data's key in its protecting state on the calling CPU.
  /// Hosted CPUs come online with every key writable, as hardware does;
  /// boot activation is `admitProtectionKeyOnCurrentCPU`, while this close
  /// is also the restoration after an idle state that lost the register.
  /// False when the caller executes for no CPU.
  @discardableResult
  public func closeKeyOnCurrentCPU() -> Bool {
    guard let value = machine.protectionKeyRegister else { return false }
    return machine.loadProtectionKeyRegister(protectionKey.closedKeys(value))
  }

  public var imageCapacity: Int { kernel.imageCapacity }
  public var processCapacity: Int { kernel.processCapacity }
  public var trustRootCapacity: Int { kernel.trustRootCapacity }
  public var aliasLeftOpen: Bool { kernel.aliasLeftOpen }
  public var codeSigningPages: HostedKeyedProtectedRecordPages { kernel.codeSigningPages }
  public var entitlementPages: HostedKeyedProtectedRecordPages { kernel.entitlementPages }
  public var handleRootPages: HostedKeyedProtectedRecordPages { kernel.handleRootPages }
  public var resourcePages: HostedKeyedProtectedRecordPages { kernel.resourcePages }
  public var trustRootPages: HostedKeyedProtectedRecordPages { kernel.trustRootPages }
  public var revocationPages: HostedKeyedProtectedRecordPages { kernel.revocationPages }
  public var pageTablePages: HostedKeyedProtectedRecordPages { kernel.pageTablePages }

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

  /// Publish the object layer's next exact handle-table root mutation.
  public func updateHandleTableRoot(
    slot: UInt32, owner: UInt64, mutation: ProtectedHandleTableRootMutation
  ) -> ProtectedHandleTableRootWrite {
    kernel.updateHandleTableRoot(slot: slot, owner: owner, mutation: mutation)
  }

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
