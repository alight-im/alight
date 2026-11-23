import KCore
import TarwinSecurity

// The protected data of one kernel (Tarwin.md section 25.2): the
// code-signing state of every loaded image instance, the entitlement record
// of every process and the rights of resources, in pages the kernel can only
// read. Every change is a store through `GatedWriter` with the port's
// interrupt mask and per-CPU writable alias (section 25.2.1), judged from
// the words the pages hold.
//
// One `GatedWriter` belongs to each CPU, and which one a store uses is
// decided with interrupts masked, so a thread that moves between CPUs never
// uses another CPU's. Stores from different CPUs are ordered by one spin
// lock taken with interrupts masked: a store's decision (which slot is free,
// what a record held before it is narrowed) is then made from words no
// other CPU is changing. A store begun on a CPU that is already inside one
// is refused as `busy` instead of waiting for itself. Reads take no lock: a
// record's defining word is stored last when it becomes live and first when
// it is cleared, so a reader sees the record before or after a store.
//
// Every operation touches one record. None costs more as the tables fill or
// grow, or with the number of CPUs.

/// A store that the gate refuses is reported in the operation's own result.
protocol GateRefusable {
  static func gateRefused(_ outcome: GatedWriteOutcome) -> Self
}

extension GatedWriteOutcome: GateRefusable {
  static func gateRefused(_ outcome: GatedWriteOutcome) -> Self { outcome }
}
extension CodeSigningNaming: GateRefusable {
  static func gateRefused(_ outcome: GatedWriteOutcome) -> Self { .refused(outcome) }
}
extension EntitlementInstallation: GateRefusable {
  static func gateRefused(_ outcome: GatedWriteOutcome) -> Self { .refused(outcome) }
}

/// Where the three tables lie in a port's run: code-signing records from
/// word 0, entitlement records from the next page boundary, and the
/// resource directory in the page after them.
public struct ProtectedDataLayout: Equatable, Sendable {
  public let imageCapacity: Int
  public let processCapacity: Int
  public let pageWordCount: Int
  public let entitlementFirstWord: Int
  public let resourceFirstWord: Int
  /// Words the port's run must have: whole pages.
  public let wordCount: Int

  /// Nil when a capacity is zero or does not fit a slot number, or a page
  /// holds no whole record.
  public init?(imageCapacity: Int, processCapacity: Int, pageWordCount: Int) {
    let limit = Int(UInt32.max) - 1
    guard imageCapacity > 0, imageCapacity <= limit, processCapacity > 0,
      processCapacity <= limit, pageWordCount > 0,
      pageWordCount % CodeSigningRecord.wordCount == 0,
      pageWordCount % EntitlementRecord.wordCount == 0
    else { return nil }
    func pages(_ words: Int) -> Int { (words + pageWordCount - 1) / pageWordCount }
    let imagePages = pages(imageCapacity * CodeSigningRecord.wordCount)
    let processPages = pages(processCapacity * EntitlementRecord.wordCount)
    self.imageCapacity = imageCapacity
    self.processCapacity = processCapacity
    self.pageWordCount = pageWordCount
    entitlementFirstWord = imagePages * pageWordCount
    resourceFirstWord = (imagePages + processPages) * pageWordCount
    wordCount = (imagePages + processPages + 1) * pageWordCount
  }
}

public struct KernelProtectedData<Port: ProtectedMemoryPort>: @unchecked Sendable {
  public let port: Port
  public let layout: ProtectedDataLayout
  private let state: UnsafeMutablePointer<ProtectedDataState>
  /// One writer per CPU, used only by that CPU with interrupts masked.
  private let writers: UnsafeMutableBufferPointer<GatedWriter>

  /// The three runs of protected words, for reading.
  public let codeSigningPages: KernelProtectedRecordPages<Port>
  public let entitlementPages: KernelProtectedRecordPages<Port>
  public let resourcePages: KernelProtectedRecordPages<Port>

  public let resources: ProtectedResourceDirectory

  /// Protected data for `imageLinks.count` loaded image instances,
  /// `processLinks.count` processes and the resource directory `resources`,
  /// over the port's run, which must hold zeroes. `state` (uninitialized),
  /// the links and `writers` (uninitialized, one per CPU of the port) are
  /// kernel memory the caller keeps pinned for the life of the kernel; every
  /// copy of the value shares them. Nil, with the memory still the caller's,
  /// when a capacity is zero, the directory does not fit in
  /// one page, the run is shorter than `ProtectedDataLayout.wordCount` or
  /// `writers` is not one per CPU.
  public init?(
    port: Port, resources directoryLayout: ResourceRightsDirectoryLayout,
    state: UnsafeMutablePointer<ProtectedDataState>,
    imageLinks: UnsafeMutableBufferPointer<UInt32>,
    processLinks: UnsafeMutableBufferPointer<UInt32>,
    writers: UnsafeMutableBufferPointer<GatedWriter>
  ) {
    guard
      let layout = ProtectedDataLayout(
        imageCapacity: imageLinks.count, processCapacity: processLinks.count,
        pageWordCount: port.pageWordCount),
      port.wordCount >= layout.wordCount, port.cpuCount > 0, writers.count == port.cpuCount,
      let directory = ProtectedResourceDirectory(
        layout: directoryLayout, pageWordCount: layout.pageWordCount),
      let images = ProtectedCodeSigningTable(links: imageLinks),
      let processes = ProtectedEntitlementTable(links: processLinks)
    else { return nil }
    let imageWords = images.wordCount
    let processWords = processes.wordCount
    state.initialize(to: ProtectedDataState(codeSigning: images, entitlements: processes))
    writers.initialize(repeating: GatedWriter())
    self.port = port
    self.layout = layout
    self.state = state
    self.writers = writers
    resources = directory
    codeSigningPages = KernelProtectedRecordPages(
      port: port, state: state, firstWord: 0, wordCount: imageWords)
    entitlementPages = KernelProtectedRecordPages(
      port: port, state: state, firstWord: layout.entitlementFirstWord, wordCount: processWords)
    resourcePages = KernelProtectedRecordPages(
      port: port, state: state, firstWord: layout.resourceFirstWord,
      wordCount: directory.wordCount)
  }

  public var imageCapacity: Int { layout.imageCapacity }
  public var processCapacity: Int { layout.processCapacity }

  /// True once a CPU could not close its writable alias. That CPU is left
  /// with interrupts masked and every later store is refused with
  /// `aliasCloseFailed`; the kernel must panic.
  public var aliasLeftOpen: Bool { state.pointee.aliasLeftOpen.loadAcquire() != 0 }

  /// Masks interrupts and takes the store lock for the calling CPU. The
  /// lock is not taken, and `refusal` says why, when the caller runs on no
  /// CPU (`aliasOpenFailed`) or this CPU is already inside a store (`busy`).
  private func enter() -> (state: Port.InterruptState, cpu: Int, refusal: GatedWriteOutcome?) {
    let interrupts = port.maskInterrupts()
    guard let cpu = port.currentCPU(), cpu >= 0, cpu < writers.count else {
      return (interrupts, 0, .aliasOpenFailed)
    }
    if state.pointee.owner.loadRelaxed() == UInt64(cpu) + 1 { return (interrupts, cpu, .busy) }
    state.pointee.lock.lock(pause: { port.spinPause() })
    state.pointee.owner.storeRelaxed(UInt64(cpu) + 1)
    return (interrupts, cpu, nil)
  }

  private func leave() {
    state.pointee.owner.storeRelaxed(0)
    state.pointee.lock.unlock()
  }

  /// Runs one store of the calling CPU under the store lock.
  private func store<R: GateRefusable>(
    _ body: (inout GatedWriter, inout ProtectedDataState) -> R
  ) -> R {
    let entry = enter()
    if let refusal = entry.refusal {
      port.restoreInterrupts(entry.state)
      return .gateRefused(refusal)
    }
    if aliasLeftOpen {
      leave()
      port.restoreInterrupts(entry.state)
      return .gateRefused(.aliasCloseFailed)
    }
    let result = body(&writers[entry.cpu], &state.pointee)
    leave()
    // After a failed close the writer left this CPU masked; it stays so.
    if !aliasLeftOpen { port.restoreInterrupts(entry.state) }
    return result
  }

  /// A count read under the store lock. A caller on no CPU cannot be inside
  /// a store, so it only waits for the lock. Nil from inside a store.
  private func counted(_ body: (borrowing ProtectedDataState) -> Int) -> Int? {
    let interrupts = port.maskInterrupts()
    defer { port.restoreInterrupts(interrupts) }
    let cpu = port.currentCPU()
    if let cpu, state.pointee.owner.loadRelaxed() == UInt64(cpu) + 1 { return nil }
    state.pointee.lock.lock(pause: { port.spinPause() })
    let count = body(state.pointee)
    state.pointee.lock.unlock()
    return count
  }

  // MARK: Code-signing state

  /// Loaded image instances. Nil from inside a store.
  public var liveImageCount: Int? { counted { $0.codeSigning.liveCount } }

  /// Records a newly authenticated image as `loading`.
  public func nameImage(
    source: CodeSigningSource, identity: CodeSigningIdentity, canonicalByteCount: UInt64,
    train: UInt32
  ) -> CodeSigningNaming {
    store { writer, state in
      state.codeSigning.name(
        source: source, identity: identity, canonicalByteCount: canonicalByteCount, train: train,
        writer: &writer, pages: codeSigningPages)
    }
  }

  public func markExecutable(_ image: CodeSigningReference) -> GatedWriteOutcome {
    store { writer, state in
      state.codeSigning.markExecutable(image, writer: &writer, pages: codeSigningPages)
    }
  }

  public func invalidate(_ image: CodeSigningReference) -> GatedWriteOutcome {
    store { writer, state in
      state.codeSigning.invalidate(image, writer: &writer, pages: codeSigningPages)
    }
  }

  public func unload(_ image: CodeSigningReference) -> GatedWriteOutcome {
    store { writer, state in
      state.codeSigning.unload(image, writer: &writer, pages: codeSigningPages)
    }
  }

  public func record(of image: CodeSigningReference) -> CodeSigningRecord? {
    state.pointee.codeSigning.record(image, pages: codeSigningPages)
  }

  /// Whether pages of exactly this image instance may be published
  /// executable. Asked on every page-in.
  public func permitsExecution(
    _ image: CodeSigningReference, identity: CodeSigningIdentity
  ) -> Bool {
    state.pointee.codeSigning.permitsExecution(image, identity: identity, pages: codeSigningPages)
  }

  // MARK: Entitlement records

  public var liveProcessCount: Int? { counted { $0.entitlements.liveCount } }

  /// Records a starting process's entitlements: what its executable's signed
  /// note grants, within its job's ceiling.
  public func installEntitlements(
    owner: UInt64, signed: KernelEntitlements, jobCeiling: UInt64
  ) -> EntitlementInstallation {
    store { writer, state in
      state.entitlements.install(
        owner: owner, signed: signed, jobCeiling: jobCeiling, writer: &writer,
        pages: entitlementPages)
    }
  }

  public func entitlements(slot: UInt32, owner: UInt64) -> KernelEntitlements {
    state.pointee.entitlements.effective(slot: slot, owner: owner, pages: entitlementPages)
  }

  public func granted(_ entitlement: KernelEntitlement, slot: UInt32, owner: UInt64) -> Bool {
    state.pointee.entitlements.granted(
      entitlement, slot: slot, owner: owner, pages: entitlementPages)
  }

  public func narrowEntitlements(
    slot: UInt32, owner: UInt64, jobCeiling: UInt64
  ) -> GatedWriteOutcome {
    store { writer, state in
      state.entitlements.narrow(
        slot: slot, owner: owner, jobCeiling: jobCeiling, writer: &writer,
        pages: entitlementPages)
    }
  }

  public func removeEntitlements(slot: UInt32, owner: UInt64) -> GatedWriteOutcome {
    store { writer, state in
      state.entitlements.remove(
        slot: slot, owner: owner, writer: &writer, pages: entitlementPages)
    }
  }

  // MARK: Rights of resources

  public var resourcesSealed: Bool { resources.isSealed(pages: resourcePages) }

  public func createResource(kind: UInt32, object: UInt64, rights: UInt64) -> GatedWriteOutcome {
    store { writer, _ in
      resources.create(
        kind: kind, object: object, rights: rights, writer: &writer, pages: resourcePages)
    }
  }

  /// End of kernel boot: no resource is made after this.
  public func sealResources() -> GatedWriteOutcome {
    store { writer, _ in resources.seal(writer: &writer, pages: resourcePages) }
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
    store { writer, _ in
      resources.narrow(kind: kind, object: object, to: rights, writer: &writer, pages: resourcePages)
    }
  }

  public func destroyResource(kind: UInt32, object: UInt64) -> GatedWriteOutcome {
    store { writer, _ in
      resources.destroy(kind: kind, object: object, writer: &writer, pages: resourcePages)
    }
  }
}
