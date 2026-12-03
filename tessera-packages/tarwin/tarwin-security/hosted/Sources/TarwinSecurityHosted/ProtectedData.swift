import KCore
import TarwinArchHostedMachine
import TarwinSecurity

// The protected data of one hosted kernel (Tarwin.md section 25.2): the
// code-signing state of every loaded image instance, the entitlement record
// of every process and the rights of resources, in pages the kernel can only
// read. Every change is a store through `GatedWriter` with the hosted port's
// interrupt mask and per-CPU writable alias (section 25.2.1), judged from
// the words the pages hold.
//
// One `GatedWriter` belongs to each CPU. Stores from different CPUs are
// ordered by one spin lock, taken with interrupts masked: a store's decision
// (which slot is free, what a record held before it is narrowed) is then
// made from words no other CPU is changing. Reads take no lock: a record's
// defining word is stored last when it becomes live and first when it is
// cleared, so a reader sees the record before or after a store.
//
// Every operation touches one record. None costs more as the tables fill or
// grow.

/// A store that the gate refuses is reported in the operation's own result.
private protocol GateRefusable {
  static func gateRefused(_ outcome: GatedWriteOutcome) -> Self
}

extension GatedWriteOutcome: GateRefusable {
  fileprivate static func gateRefused(_ outcome: GatedWriteOutcome) -> Self { outcome }
}
extension CodeSigningNaming: GateRefusable {
  fileprivate static func gateRefused(_ outcome: GatedWriteOutcome) -> Self { .refused(outcome) }
}
extension EntitlementInstallation: GateRefusable {
  fileprivate static func gateRefused(_ outcome: GatedWriteOutcome) -> Self { .refused(outcome) }
}

public final class HostedProtectedData: @unchecked Sendable {
  public let machine: HostedMachine
  private let gate: HostedProtectedGate
  private let memory: HostedProtectedMemory

  /// The three runs of protected words, for reading.
  public let codeSigningPages: HostedProtectedRecordPages
  public let entitlementPages: HostedProtectedRecordPages
  public let resourcePages: HostedProtectedRecordPages

  public let resources: ProtectedResourceDirectory

  // The tables' free chains are ordinary kernel memory and change only under
  // the store lock. The tables are held by pointer because a reader uses
  // only their slot count, which never changes, while another CPU may be
  // changing a chain.
  private let codeSigning: UnsafeMutablePointer<ProtectedCodeSigningTable>
  private let entitlements: UnsafeMutablePointer<ProtectedEntitlementTable>
  private let imageLinks: UnsafeMutableBufferPointer<UInt32>
  private let processLinks: UnsafeMutableBufferPointer<UInt32>
  /// One writer per CPU, used only by that CPU.
  private let writers: UnsafeMutablePointer<GatedWriter>

  /// Protected data for `imageCapacity` loaded image instances,
  /// `processCapacity` processes and the resource directory `resources`.
  /// Nil when a capacity is zero, the directory does not fit in one host
  /// page, or the host cannot provide the pages.
  public init?(
    machine: HostedMachine, imageCapacity: Int, processCapacity: Int,
    resources layout: ResourceRightsDirectoryLayout
  ) {
    let word = MemoryLayout<UInt64>.size
    let limit = Int(UInt32.max) - 1
    guard imageCapacity > 0, imageCapacity <= limit, processCapacity > 0,
      processCapacity <= limit,
      let probe = HostedProtectedMemory(machine: machine, pageCount: 1)
    else { return nil }
    let page = probe.pageBytes
    guard let directory = ProtectedResourceDirectory(layout: layout, pageWordCount: page / word)
    else { return nil }
    func pages(_ words: Int) -> Int { (words * word + page - 1) / page }
    let imagePages = pages(imageCapacity * CodeSigningRecord.wordCount)
    let processPages = pages(processCapacity * EntitlementRecord.wordCount)
    guard
      let memory = HostedProtectedMemory(
        machine: machine, pageCount: imagePages + processPages + 1)
    else { return nil }

    let imageLinks = UnsafeMutableBufferPointer<UInt32>.allocate(capacity: imageCapacity)
    let processLinks = UnsafeMutableBufferPointer<UInt32>.allocate(capacity: processCapacity)
    guard let images = ProtectedCodeSigningTable(links: imageLinks),
      let processes = ProtectedEntitlementTable(links: processLinks)
    else {
      imageLinks.deallocate()
      processLinks.deallocate()
      return nil
    }
    let gate = HostedProtectedGate(machine: machine)
    self.machine = machine
    self.gate = gate
    self.memory = memory
    self.imageLinks = imageLinks
    self.processLinks = processLinks
    resources = directory
    codeSigningPages = HostedProtectedRecordPages(
      gate: gate, memory: memory, firstByte: 0, wordCount: images.wordCount, ordersStores: false)
    entitlementPages = HostedProtectedRecordPages(
      gate: gate, memory: memory, firstByte: imagePages * page, wordCount: processes.wordCount,
      ordersStores: false)
    resourcePages = HostedProtectedRecordPages(
      gate: gate, memory: memory, firstByte: (imagePages + processPages) * page,
      wordCount: directory.wordCount, ordersStores: false)
    codeSigning = .allocate(capacity: 1)
    codeSigning.initialize(to: images)
    entitlements = .allocate(capacity: 1)
    entitlements.initialize(to: processes)
    writers = .allocate(capacity: machine.cpuCount)
    writers.initialize(repeating: GatedWriter(), count: machine.cpuCount)
  }

  deinit {
    codeSigning.deinitialize(count: 1)
    codeSigning.deallocate()
    entitlements.deinitialize(count: 1)
    entitlements.deallocate()
    writers.deinitialize(count: machine.cpuCount)
    writers.deallocate()
    imageLinks.deallocate()
    processLinks.deallocate()
  }

  public var imageCapacity: Int { codeSigning.pointee.capacity }
  public var processCapacity: Int { entitlements.pointee.capacity }

  /// True once a CPU could not close its writable alias. That CPU is left
  /// with interrupts masked and every later store is refused with
  /// `aliasCloseFailed`; the kernel must panic.
  public var aliasLeftOpen: Bool { gate.aliasLeftOpen }

  /// Runs one store of the calling CPU under the store lock. Refused with
  /// `aliasOpenFailed` on a thread that executes for no CPU of the machine,
  /// which has no alias.
  private func store<R: GateRefusable>(_ body: (inout GatedWriter) -> R) -> R {
    guard let cpu = machine.currentCPU else { return .gateRefused(.aliasOpenFailed) }
    let state = machine.maskInterrupts()
    gate.acquire()
    if gate.aliasLeftOpen {
      gate.release()
      machine.restoreInterrupts(state)
      return .gateRefused(.aliasCloseFailed)
    }
    let result = body(&writers[cpu])
    gate.release()
    // After a failed close the writer left this CPU masked; it stays so.
    if !gate.aliasLeftOpen { machine.restoreInterrupts(state) }
    return result
  }

  private func counted(_ body: () -> Int) -> Int {
    let state = machine.maskInterrupts()
    gate.acquire()
    let count = body()
    gate.release()
    machine.restoreInterrupts(state)
    return count
  }

  // MARK: Code-signing state

  public var liveImageCount: Int { counted { codeSigning.pointee.liveCount } }

  /// Records a newly authenticated image as `loading`.
  public func nameImage(
    source: CodeSigningSource, identity: CodeSigningIdentity, canonicalByteCount: UInt64,
    train: UInt32
  ) -> CodeSigningNaming {
    store {
      codeSigning.pointee.name(
        source: source, identity: identity, canonicalByteCount: canonicalByteCount, train: train,
        writer: &$0, pages: codeSigningPages)
    }
  }

  public func markExecutable(_ image: CodeSigningReference) -> GatedWriteOutcome {
    store { codeSigning.pointee.markExecutable(image, writer: &$0, pages: codeSigningPages) }
  }

  public func invalidate(_ image: CodeSigningReference) -> GatedWriteOutcome {
    store { codeSigning.pointee.invalidate(image, writer: &$0, pages: codeSigningPages) }
  }

  public func unload(_ image: CodeSigningReference) -> GatedWriteOutcome {
    store { codeSigning.pointee.unload(image, writer: &$0, pages: codeSigningPages) }
  }

  public func record(of image: CodeSigningReference) -> CodeSigningRecord? {
    codeSigning.pointee.record(image, pages: codeSigningPages)
  }

  /// Whether pages of exactly this image instance may be published
  /// executable. Asked on every page-in.
  public func permitsExecution(
    _ image: CodeSigningReference, identity: CodeSigningIdentity
  ) -> Bool {
    codeSigning.pointee.permitsExecution(image, identity: identity, pages: codeSigningPages)
  }

  /// Gives a page-in the record of `image` and the calling CPU's writer, in
  /// the form `NativeExecutableSegment.prepareProtected` takes: the pages'
  /// word 0 is the record's first word. Verification runs outside the store
  /// lock; a store the body makes (marking the image invalid) takes it. Nil,
  /// without running `body`, when the slot does not hold that instance or
  /// the calling thread executes for no CPU of the machine.
  public func withImageRecord<R>(
    _ image: CodeSigningReference,
    _ body: (inout GatedWriter, HostedProtectedRecordPages) -> R
  ) -> R? {
    guard let cpu = machine.currentCPU, record(of: image) != nil else { return nil }
    let pages = HostedProtectedRecordPages(
      gate: gate, memory: memory,
      firstByte: codeSigningPages.firstByte
        + Int(image.slot) * CodeSigningRecord.wordCount * MemoryLayout<UInt64>.size,
      wordCount: CodeSigningRecord.wordCount, ordersStores: true)
    return body(&writers[cpu], pages)
  }

  // MARK: Entitlement records

  public var liveProcessCount: Int { counted { entitlements.pointee.liveCount } }

  /// Records a starting process's entitlements: what its executable's signed
  /// note grants, within its job's ceiling.
  public func installEntitlements(
    owner: UInt64, signed: KernelEntitlements, jobCeiling: UInt64
  ) -> EntitlementInstallation {
    store {
      entitlements.pointee.install(
        owner: owner, signed: signed, jobCeiling: jobCeiling, writer: &$0,
        pages: entitlementPages)
    }
  }

  public func entitlements(slot: UInt32, owner: UInt64) -> KernelEntitlements {
    entitlements.pointee.effective(slot: slot, owner: owner, pages: entitlementPages)
  }

  public func granted(_ entitlement: KernelEntitlement, slot: UInt32, owner: UInt64) -> Bool {
    entitlements.pointee.granted(entitlement, slot: slot, owner: owner, pages: entitlementPages)
  }

  public func narrowEntitlements(
    slot: UInt32, owner: UInt64, jobCeiling: UInt64
  ) -> GatedWriteOutcome {
    store {
      entitlements.pointee.narrow(
        slot: slot, owner: owner, jobCeiling: jobCeiling, writer: &$0, pages: entitlementPages)
    }
  }

  public func removeEntitlements(slot: UInt32, owner: UInt64) -> GatedWriteOutcome {
    store {
      entitlements.pointee.remove(slot: slot, owner: owner, writer: &$0, pages: entitlementPages)
    }
  }

  // MARK: Rights of resources

  public var resourcesSealed: Bool { resources.isSealed(pages: resourcePages) }

  public func createResource(kind: UInt32, object: UInt64, rights: UInt64) -> GatedWriteOutcome {
    store {
      resources.create(
        kind: kind, object: object, rights: rights, writer: &$0, pages: resourcePages)
    }
  }

  /// End of kernel boot: no resource is made after this.
  public func sealResources() -> GatedWriteOutcome {
    store { resources.seal(writer: &$0, pages: resourcePages) }
  }

  public func resourceRights(kind: UInt32, object: UInt64) -> UInt64 {
    resources.rights(kind: kind, object: object, pages: resourcePages)
  }

  public func resourcePermits(
    kind: UInt32, object: UInt64, handleRights: UInt64, required: UInt64
  ) -> Bool {
    resources.permits(
      kind: kind, object: object, handleRights: handleRights, required: required,
      pages: resourcePages)
  }

  public func narrowResource(kind: UInt32, object: UInt64, to rights: UInt64) -> GatedWriteOutcome {
    store {
      resources.narrow(kind: kind, object: object, to: rights, writer: &$0, pages: resourcePages)
    }
  }

  public func destroyResource(kind: UInt32, object: UInt64) -> GatedWriteOutcome {
    store { resources.destroy(kind: kind, object: object, writer: &$0, pages: resourcePages) }
  }
}
