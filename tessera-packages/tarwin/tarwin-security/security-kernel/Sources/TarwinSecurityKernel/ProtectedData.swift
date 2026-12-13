import KCore
import TarwinSecurity

// The protected data of one kernel (Tarwin.md sections 25.2 and 25.3): the
// code-signing state of every loaded image instance, the entitlement record
// and handle-table root of every process, the rights of resources, the image
// trust roots and the train revocation member, in pages the kernel can only
// read. Every change is
// a store through
// `GatedWriter` with the port's
// interrupt mask and per-CPU writable alias (section 25.2.1), judged from
// the words the pages hold.
//
// One `GatedWriter` belongs to each CPU, and which one a store uses is
// decided with interrupts masked, so a thread that moves between CPUs never
// uses another CPU's. Stores from different CPUs are ordered by one spin
// lock taken with interrupts masked: a store's decision (which slot is free,
// what a record held before it is narrowed) is then made from words no
// other CPU is changing. A store begun on a CPU that is already inside one
// is refused as `busy` instead of waiting for itself. Reads take no lock:
// a record's defining word is stored last when it becomes live and first
// when it is cleared, and the security record layer validates a bounded
// coherent reread so withdrawal and same-slot reuse cannot be answered as
// one mixed incarnation.
//
// Code-signing, entitlement and resource operations touch one record. None
// of them costs more as the tables fill or grow, or with the number of CPUs.
// Revocation replacement is a bounded whole-member operation whose cost is
// proportional to the canonical member and current-entry proofs. Trust-root
// enrollment scans the fixed slots once for exact duplicates, then costs no
// more as unrelated kernel state grows.

/// A store that the gate refuses is reported in the operation's own result.
protocol GateRefusable {
  static func gateRefused(_ outcome: GatedWriteOutcome) -> Self
  /// The same result when a failed open was proved fatal because its
  /// settling close could not establish the closed state.
  func replacingOpenFailureWithCloseFailure() -> Self
}

extension GatedWriteOutcome: GateRefusable {
  static func gateRefused(_ outcome: GatedWriteOutcome) -> Self { outcome }
  func replacingOpenFailureWithCloseFailure() -> Self {
    self == .aliasOpenFailed ? .aliasCloseFailed : self
  }
}
extension CodeSigningNaming: GateRefusable {
  static func gateRefused(_ outcome: GatedWriteOutcome) -> Self { .refused(outcome) }
  func replacingOpenFailureWithCloseFailure() -> Self {
    guard case .refused(.aliasOpenFailed) = self else { return self }
    return .refused(.aliasCloseFailed)
  }
}
extension EntitlementInstallation: GateRefusable {
  static func gateRefused(_ outcome: GatedWriteOutcome) -> Self { .refused(outcome) }
  func replacingOpenFailureWithCloseFailure() -> Self {
    guard case .refused(.aliasOpenFailed) = self else { return self }
    return .refused(.aliasCloseFailed)
  }
}
extension ProtectedResourceCreation: GateRefusable {
  static func gateRefused(_ outcome: GatedWriteOutcome) -> Self { .storeFailed(outcome) }
  func replacingOpenFailureWithCloseFailure() -> Self {
    guard case .storeFailed(.aliasOpenFailed) = self else { return self }
    return .storeFailed(.aliasCloseFailed)
  }
}

/// One resource the kernel records before user code runs: its fixed kind,
/// nonzero kernel object identifier and maximum handle-rights ceiling.
public struct ProtectedBootResource: Equatable, Sendable {
  public let kind: UInt32
  public let object: UInt64
  public let rights: UInt64

  public init(kind: UInt32, object: UInt64, rights: UInt64) {
    self.kind = kind
    self.object = object
    self.rights = rights
  }
}

/// The exact result of boot resource admission. Input indexes are indexes
/// into the caller's resource array. `creationFailed` can leave earlier
/// resources recorded; that is fatal boot evidence, never a degraded state
/// in which user code may run.
public enum ProtectedBootResourceAdmission: Equatable, Sendable {
  case admitted(count: Int)
  case tooManyResources
  case protectedRunUnprovable
  case inputOverlapsProtectedRun
  case inputOverlapsControlMemory
  case invalidInput(index: Int)
  case duplicateInput(index: Int)
  case creationFailed(index: Int, ProtectedResourceCreation)
  case sealFailed(GatedWriteOutcome)
  case gateFailed(GatedWriteOutcome)
}

extension ProtectedBootResourceAdmission: GateRefusable {
  static func gateRefused(_ outcome: GatedWriteOutcome) -> Self { .gateFailed(outcome) }
  func replacingOpenFailureWithCloseFailure() -> Self {
    switch self {
    case .gateFailed(.aliasOpenFailed):
      return .gateFailed(.aliasCloseFailed)
    case .creationFailed(let index, let creation):
      return .creationFailed(index: index, creation.replacingOpenFailureWithCloseFailure())
    case .sealFailed(.aliasOpenFailed):
      return .sealFailed(.aliasCloseFailed)
    default:
      return self
    }
  }
}

/// The first boot-resource input triple violating the recording policy, or
/// nil when every triple is recordable: each kind is defined by the train,
/// each object identifier is nonzero, each rights word is within the
/// directory maximum and neither a kind nor an object is duplicated. The
/// policy is pure in the input bytes and the directory layout — it reads no
/// protected or mutable state — so a composition boundary can evaluate the
/// same policy before any constructor writes and know the later recording
/// pass cannot fail validation. The count bound is not part of this proof
/// because the input's byte extent governs memory disjointness proofs a
/// caller must make first.
func protectedBootResourceContentRefusal(
  _ bootResources: UnsafeBufferPointer<ProtectedBootResource>,
  layout: ResourceRightsDirectoryLayout
) -> ProtectedBootResourceAdmission? {
  var index = 0
  while index < bootResources.count {
    let resource = bootResources[index]
    guard resource.kind < layout.kindCount, resource.object != 0,
      resource.rights & ~layout.maximumRights == 0
    else { return .invalidInput(index: index) }
    var earlier = 0
    while earlier < index {
      let before = bootResources[earlier]
      guard before.kind != resource.kind, before.object != resource.object else {
        return .duplicateInput(index: index)
      }
      earlier += 1
    }
    index += 1
  }
  return nil
}

@inline(__always)
private func protectedControlBuffersDisjoint<Element, Other>(
  _ first: UnsafeMutableBufferPointer<Element>,
  _ second: UnsafeMutableBufferPointer<Other>
) -> Bool {
  let firstBytes = UnsafeMutableRawBufferPointer(first)
  let secondBytes = UnsafeMutableRawBufferPointer(second)
  return memoryRegionsDisjoint(
    UnsafeRawPointer(firstBytes.baseAddress), firstBytes.count,
    UnsafeRawPointer(secondBytes.baseAddress), secondBytes.count)
}

@inline(__always)
private func protectedControlStateDisjoint<Element>(
  _ state: UnsafeMutablePointer<ProtectedDataState>,
  _ buffer: UnsafeMutableBufferPointer<Element>
) -> Bool {
  let bytes = UnsafeMutableRawBufferPointer(buffer)
  return memoryRegionsDisjoint(
    UnsafeRawPointer(state), MemoryLayout<ProtectedDataState>.stride,
    UnsafeRawPointer(bytes.baseAddress), bytes.count)
}

/// Where the protected data lies in a port's run: code-signing records from
/// word 0, entitlement records from the next page boundary, per-process
/// handle-table roots from the following page boundary, the resource
/// directory in the page after them, optional trust-root pages, optional
/// revocation pages and then the pages the memory manager uses for
/// translation tables. Those mechanism regions are whole pages so a word's
/// index is enough for the port to open the right per-CPU alias; they never
/// overlap the record tables.
public struct ProtectedDataLayout: Equatable, Sendable {
  public let imageCapacity: Int
  public let processCapacity: Int
  public let pageWordCount: Int
  public let entitlementFirstWord: Int
  public let handleRootFirstWord: Int
  public let handleRootWordCount: Int
  public let resourceFirstWord: Int
  public let trustRootCapacity: Int
  /// Nil exactly when `trustRootCapacity` is zero.
  public let trustRootLayout: ProtectedTrustRootLayout?
  public let trustFirstWord: Int
  public let trustWordCount: Int
  public let revocationFirstWord: Int
  public let revocationWordCount: Int
  public let pageTableFirstWord: Int
  public let pageTableWordCount: Int
  /// Words the port's run must have: whole pages.
  public let wordCount: Int

  /// A layout with no translation-table or revocation pages.
  public init?(imageCapacity: Int, processCapacity: Int, pageWordCount: Int) {
    self.init(
      imageCapacity: imageCapacity, processCapacity: processCapacity,
      pageWordCount: pageWordCount, pageTablePageCount: 0)
  }

  /// Nil when a capacity is zero or does not fit a slot number, a page holds
  /// no whole record, a page count is negative, or the region arithmetic
  /// overflows. `trustRootCapacity` reserves fixed-size root records in whole
  /// pages after the resource directory. `revocationPageCount` reserves whole
  /// pages after those roots and before translation tables for the canonical
  /// train revocation member. Zero optional values reserve no pages.
  public init?(
    imageCapacity: Int, processCapacity: Int, pageWordCount: Int, pageTablePageCount: Int,
    revocationPageCount: Int = 0, trustRootCapacity: Int = 0
  ) {
    let limit = Int(UInt32.max) - 1
    guard imageCapacity > 0, imageCapacity <= limit, processCapacity > 0,
      processCapacity <= limit, pageWordCount > 0, pageTablePageCount >= 0,
      revocationPageCount >= 0, trustRootCapacity >= 0,
      pageWordCount % CodeSigningRecord.wordCount == 0,
      pageWordCount % EntitlementRecord.wordCount == 0,
      pageWordCount % ProtectedHandleTableRootLayout.recordWordCount == 0
    else { return nil }
    func pages(_ words: Int) -> Int {
      words / pageWordCount + (words % pageWordCount == 0 ? 0 : 1)
    }
    let trustLayout = trustRootCapacity == 0
      ? nil
      : ProtectedTrustRootLayout(rootCapacity: trustRootCapacity)
    guard trustRootCapacity == 0 || trustLayout != nil else { return nil }
    // Capacities count usable records. Backing record zero of each chained
    // table is the sacrificial speculation target and still occupies space.
    // Handle roots use the same slot numbering as those process records, so
    // their region also carries backing slot zero.
    let imageRecordWords = (imageCapacity + 1).multipliedReportingOverflow(
      by: CodeSigningRecord.wordCount)
    let processRecordWords = (processCapacity + 1).multipliedReportingOverflow(
      by: EntitlementRecord.wordCount)
    let handleRecordWords = (processCapacity + 1).multipliedReportingOverflow(
      by: ProtectedHandleTableRootLayout.recordWordCount)
    guard !imageRecordWords.overflow, !processRecordWords.overflow,
      !handleRecordWords.overflow
    else { return nil }
    let imagePages = pages(imageRecordWords.partialValue)
    let processPages = pages(processRecordWords.partialValue)
    let handlePages = pages(handleRecordWords.partialValue)
    let imageAndProcessPages = imagePages.addingReportingOverflow(processPages)
    let fixedPageSum = imageAndProcessPages.partialValue.addingReportingOverflow(handlePages)
    let fixedPages = fixedPageSum.partialValue.addingReportingOverflow(1)
    let trustPages = pages(trustLayout?.wordCount ?? 0)
    let trustPageSum = fixedPages.partialValue.addingReportingOverflow(trustPages)
    let mechanismPages = trustPageSum.partialValue.addingReportingOverflow(revocationPageCount)
    let tableWords = pageTablePageCount.multipliedReportingOverflow(by: pageWordCount)
    let recordWords = mechanismPages.partialValue.multipliedReportingOverflow(by: pageWordCount)
    let totalWords = recordWords.partialValue.addingReportingOverflow(tableWords.partialValue)
    let trustWords = trustPages.multipliedReportingOverflow(by: pageWordCount)
    let revocationWords = revocationPageCount.multipliedReportingOverflow(by: pageWordCount)
    let handleWords = handlePages.multipliedReportingOverflow(by: pageWordCount)
    let trustFirst = fixedPages.partialValue.multipliedReportingOverflow(by: pageWordCount)
    let revocationFirst = trustPageSum.partialValue.multipliedReportingOverflow(by: pageWordCount)
    let entitlementFirst = imagePages.multipliedReportingOverflow(by: pageWordCount)
    let handleFirst = imageAndProcessPages.partialValue.multipliedReportingOverflow(
      by: pageWordCount)
    let resourceFirst = fixedPageSum.partialValue.multipliedReportingOverflow(by: pageWordCount)
    guard !imageAndProcessPages.overflow, !fixedPageSum.overflow, !fixedPages.overflow,
      !trustPageSum.overflow, !mechanismPages.overflow, !tableWords.overflow,
      !recordWords.overflow, !totalWords.overflow, !trustWords.overflow,
      !revocationWords.overflow, !handleWords.overflow, !trustFirst.overflow,
      !revocationFirst.overflow, !entitlementFirst.overflow, !handleFirst.overflow,
      !resourceFirst.overflow
    else { return nil }
    self.imageCapacity = imageCapacity
    self.processCapacity = processCapacity
    self.pageWordCount = pageWordCount
    entitlementFirstWord = entitlementFirst.partialValue
    handleRootFirstWord = handleFirst.partialValue
    handleRootWordCount = handleWords.partialValue
    resourceFirstWord = resourceFirst.partialValue
    self.trustRootCapacity = trustRootCapacity
    trustRootLayout = trustLayout
    trustFirstWord = trustFirst.partialValue
    trustWordCount = trustWords.partialValue
    revocationFirstWord = revocationFirst.partialValue
    revocationWordCount = revocationWords.partialValue
    pageTableFirstWord = recordWords.partialValue
    pageTableWordCount = tableWords.partialValue
    wordCount = totalWords.partialValue
  }
}

public struct KernelProtectedData<Port: ProtectedMemoryPort>: @unchecked Sendable {
  public let port: Port
  public let layout: ProtectedDataLayout
  let state: UnsafeMutablePointer<ProtectedDataState>
  /// One writer per CPU, used only by that CPU with interrupts masked.
  let writers: UnsafeMutableBufferPointer<GatedWriter>
  /// The pinned free-chain backing of the two record tables. Retained so
  /// memory-shape proofs can name every byte of protected-data control
  /// memory rather than only the lock state and writers.
  let imageLinks: UnsafeMutableBufferPointer<UInt32>
  let processLinks: UnsafeMutableBufferPointer<UInt32>

  /// The seven runs of protected words, for reading. `pageTablePages` is not
  /// itself a translation table: it is the memory manager's region of pages
  /// that hold translation tables, indexed in 64-bit words from its first
  /// page. `handleRootPages` holds the fixed per-process handle-table roots.
  /// `trustRootPages` holds the image trust-root index and fixed-size root
  /// records. `revocationPages` is word-addressed protected storage for the
  /// train revocation member; byte zero of the member is packed in the low
  /// byte of its first data word, after the region's validity word.
  public let codeSigningPages: KernelProtectedRecordPages<Port>
  public let entitlementPages: KernelProtectedRecordPages<Port>
  public let handleRootPages: KernelProtectedRecordPages<Port>
  public let resourcePages: KernelProtectedRecordPages<Port>
  public let trustRootPages: KernelProtectedRecordPages<Port>
  public let revocationPages: KernelProtectedRecordPages<Port>
  public let pageTablePages: KernelProtectedRecordPages<Port>

  public let resources: ProtectedResourceDirectory

  /// The machine translation-format evidence installed by the boot
  /// composition for validating protected translation-table writes. Nil
  /// means only the architecture's unconditional base profile is admitted.
  public let pageTableFormat: ProtectedPageTableFormat?

  /// Validate exactly the storage-shape and control-memory-disjointness
  /// facts the failable constructor proves before its first initialization
  /// write. Machine-wide boot composition uses this preflight so overlap or
  /// shape refusal in either security subsystem is known before any pinned
  /// backing array is initialized. This is validation only: it writes no
  /// memory and establishes no authority by itself.
  static func storageShapeValid(
    port: borrowing Port,
    resources directoryLayout: ResourceRightsDirectoryLayout,
    state: UnsafeMutablePointer<ProtectedDataState>,
    imageLinks: UnsafeMutableBufferPointer<UInt32>,
    processLinks: UnsafeMutableBufferPointer<UInt32>,
    writers: UnsafeMutableBufferPointer<GatedWriter>, pageTablePageCount: Int,
    revocationPageCount: Int = 0, trustRootCapacity: Int = 0
  ) -> Bool {
    // The layout's capacity rule alone would admit `UInt32.max` backing
    // entries, while the chain's reference-number rule does not. Validate
    // the chain shape explicitly so this predicate is exactly the set of
    // inputs whose constructor cannot fail for a storage reason.
    guard imageLinks.count >= 2, imageLinks.count < Int(UInt32.max),
      processLinks.count >= 2, processLinks.count < Int(UInt32.max),
      let layout = ProtectedDataLayout(
        imageCapacity: imageLinks.count - 1, processCapacity: processLinks.count - 1,
        pageWordCount: port.pageWordCount, pageTablePageCount: pageTablePageCount,
        revocationPageCount: revocationPageCount, trustRootCapacity: trustRootCapacity),
      port.wordCount >= layout.wordCount, port.cpuCount > 0, writers.count == port.cpuCount,
      protectedControlStateDisjoint(state, imageLinks),
      protectedControlStateDisjoint(state, processLinks),
      protectedControlStateDisjoint(state, writers),
      protectedControlBuffersDisjoint(imageLinks, processLinks),
      protectedControlBuffersDisjoint(imageLinks, writers),
      protectedControlBuffersDisjoint(processLinks, writers),
      ProtectedResourceDirectory(layout: directoryLayout, pageWordCount: layout.pageWordCount)
        != nil
    else { return false }
    return true
  }

  /// Protected data whose backing link storage has `imageLinks.count` and
  /// `processLinks.count` entries; usable capacity is one less in each table
  /// because backing slot zero is reserved for speculation-safe indexing.
  public init?(
    port: Port, resources directoryLayout: ResourceRightsDirectoryLayout,
    state: UnsafeMutablePointer<ProtectedDataState>,
    imageLinks: UnsafeMutableBufferPointer<UInt32>,
    processLinks: UnsafeMutableBufferPointer<UInt32>,
    writers: UnsafeMutableBufferPointer<GatedWriter>
  ) {
    self.init(
      port: port, resources: directoryLayout, state: state, imageLinks: imageLinks,
      processLinks: processLinks, writers: writers, pageTablePageCount: 0,
      revocationPageCount: 0)
  }

  /// Protected data whose backing link storage has `imageLinks.count` and
  /// `processLinks.count` entries (usable capacity is one less), the
  /// resource directory `resources`, `trustRootCapacity` image trust roots
  /// and `pageTablePageCount` pages of translation tables, over the port's run,
  /// which must hold zeroes. `state` (uninitialized), the links and `writers`
  /// (uninitialized, one per CPU of the port) are kernel memory the caller
  /// keeps pinned for the life of the kernel; every copy of the value shares
  /// them. These control regions must be pairwise disjoint: the state, free
  /// chains and per-CPU writer objects are independently mutable security
  /// evidence, so aliasing them would let initialization or one indexed write
  /// corrupt another proof. Nil, with the memory still the caller's, when a
  /// capacity is zero, the directory does not fit in one page, the run is
  /// shorter than `ProtectedDataLayout.wordCount`, `writers` is not one per
  /// CPU or any two control regions overlap. `pageTableFormat` is immutable
  /// machine translation-format evidence used by every later protected
  /// translation-table write through this value; nil admits only the
  /// architecture's unconditional base profile. Validation completes before
  /// the first initialization write.
  public init?(
    port: Port, resources directoryLayout: ResourceRightsDirectoryLayout,
    state: UnsafeMutablePointer<ProtectedDataState>,
    imageLinks: UnsafeMutableBufferPointer<UInt32>,
    processLinks: UnsafeMutableBufferPointer<UInt32>,
    writers: UnsafeMutableBufferPointer<GatedWriter>, pageTablePageCount: Int,
    revocationPageCount: Int = 0, trustRootCapacity: Int = 0,
    pageTableFormat: ProtectedPageTableFormat? = nil
  ) {
    guard
      Self.storageShapeValid(
        port: port, resources: directoryLayout, state: state, imageLinks: imageLinks,
        processLinks: processLinks, writers: writers,
        pageTablePageCount: pageTablePageCount, revocationPageCount: revocationPageCount,
        trustRootCapacity: trustRootCapacity),
      let layout = ProtectedDataLayout(
        imageCapacity: imageLinks.count - 1, processCapacity: processLinks.count - 1,
        pageWordCount: port.pageWordCount, pageTablePageCount: pageTablePageCount,
        revocationPageCount: revocationPageCount, trustRootCapacity: trustRootCapacity),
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
    self.imageLinks = imageLinks
    self.processLinks = processLinks
    resources = directory
    self.pageTableFormat = pageTableFormat
    codeSigningPages = KernelProtectedRecordPages(
      port: port, state: state, firstWord: 0, wordCount: imageWords)
    entitlementPages = KernelProtectedRecordPages(
      port: port, state: state, firstWord: layout.entitlementFirstWord, wordCount: processWords)
    handleRootPages = KernelProtectedRecordPages(
      port: port, state: state, firstWord: layout.handleRootFirstWord,
      wordCount: layout.handleRootWordCount)
    resourcePages = KernelProtectedRecordPages(
      port: port, state: state, firstWord: layout.resourceFirstWord,
      wordCount: directory.wordCount)
    trustRootPages = KernelProtectedRecordPages(
      port: port, state: state, firstWord: layout.trustFirstWord,
      wordCount: layout.trustWordCount)
    revocationPages = KernelProtectedRecordPages(
      port: port, state: state, firstWord: layout.revocationFirstWord,
      wordCount: layout.revocationWordCount)
    pageTablePages = KernelProtectedRecordPages(
      port: port, state: state, firstWord: layout.pageTableFirstWord,
      wordCount: layout.pageTableWordCount)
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
  func store<R: GateRefusable>(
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
    // `GatedWriter` receives only a boolean open operation, so an unsettled
    // failed open reaches it as `aliasOpenFailed`. Once the settling close
    // has failed, the operation's exact outcome is the fatal close failure:
    // ordinary execution must never treat it as a retryable open refusal.
    let exactResult = aliasLeftOpen ? result.replacingOpenFailureWithCloseFailure() : result
    leave()
    // After a failed close the writer left this CPU masked; it stays so.
    if !aliasLeftOpen { port.restoreInterrupts(entry.state) }
    return exactResult
  }

  /// Whether input bytes overlap the protected-data lock state or per-CPU
  /// writer objects. Those bytes are written by entering a store before the
  /// input can be validated or copied, so overlapping input cannot be the
  /// same evidence the caller presented.
  func inputOverlapsProtectedControlMemory(_ input: UnsafeRawBufferPointer) -> Bool {
    let writerBytes = UnsafeMutableRawBufferPointer(writers)
    return !memoryRegionsDisjoint(
      UnsafeRawPointer(state), MemoryLayout<ProtectedDataState>.stride,
      input.baseAddress, input.count)
      || !memoryRegionsDisjoint(
        UnsafeRawPointer(writerBytes.baseAddress), writerBytes.count,
        input.baseAddress, input.count)
  }

  /// Whether the byte interval `[base, base + count)` — already proved not
  /// to wrap the address space — intersects the protected-data control
  /// memory: the lock state, the per-CPU writer objects and the free-chain
  /// backing of both record tables. Unlike input validation, which cares
  /// only about the bytes entering a store writes, long-lived named storage
  /// must stay clear of the chain arrays as well: they are pinned mutable
  /// security evidence ordinary writes must never reach. The comparison is
  /// pure address arithmetic because the interval may name memory no
  /// pointer may be formed to.
  func storageOverlapsProtectedControlMemory(base: UInt64, count: UInt64) -> Bool {
    let end = base + count
    func overlaps(_ memoryBase: UInt64, _ memoryBytes: UInt64) -> Bool {
      if memoryBytes == 0 { return false }
      guard memoryBase <= UInt64.max - memoryBytes else { return true }
      return end > memoryBase && memoryBase + memoryBytes > base
    }
    func overlapsMemory(_ pointer: UnsafeRawPointer?, _ bytes: Int) -> Bool {
      guard let pointer, bytes > 0 else { return false }
      return overlaps(UInt64(UInt(bitPattern: pointer)), UInt64(bytes))
    }
    let writerBytes = UnsafeMutableRawBufferPointer(writers)
    let imageBytes = UnsafeMutableRawBufferPointer(imageLinks)
    let processBytes = UnsafeMutableRawBufferPointer(processLinks)
    return overlapsMemory(UnsafeRawPointer(state), MemoryLayout<ProtectedDataState>.stride)
      || overlapsMemory(UnsafeRawPointer(writerBytes.baseAddress), writerBytes.count)
      || overlapsMemory(UnsafeRawPointer(imageBytes.baseAddress), imageBytes.count)
      || overlapsMemory(UnsafeRawPointer(processBytes.baseAddress), processBytes.count)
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

  // MARK: Translation tables

  /// Read one translation-table word through the read-only mapping. `word`
  /// counts 64-bit words from the first page of the protected page-table
  /// region. Zero outside the region.
  public func readPageTableEntry(_ word: Int) -> UInt64 {
    guard word >= 0, word < layout.pageTableWordCount else { return 0 }
    return pageTablePages.load(speculationSafeIndex(word, bound: layout.pageTableWordCount))
  }

  /// Store one hardware translation-table entry in the protected page-table
  /// region. The region offset — not a port-wide word number — keeps the
  /// memory manager from ever naming a code-signing, entitlement or resource
  /// word through this entry point. The hardware word itself is decoded and
  /// judged by `writePageTableEntry`; a malformed encoding, an invariant
  /// violation or an unknown target role writes nothing.
  ///
  /// The machine-format form used by the memory-management gate protocol. It
  /// is kept as a distinct exact-signature entry point because protocol
  /// witnesses cannot rely on a defaulted extra parameter. It uses the
  /// translation-format evidence installed at construction; when no such
  /// evidence was installed it admits only the base profile.
  public func writeProtectedPageTableEntry(
    _ word: Int, value: UInt64, architecture: CpuArchitecture, depthFromLeaf: UInt8,
    space: PageTableSpace,
    targetRole: (_ physicalAddress: UInt64, _ byteCount: UInt64) -> PageRole?
  ) -> GatedWriteOutcome {
    writeProtectedPageTableEntry(
      word, value: value, architecture: architecture, depthFromLeaf: depthFromLeaf,
      space: space, targetRole: targetRole, format: pageTableFormat)
  }

  /// `targetRole` is the memory manager's exact physical-role lookup. It is
  /// called with interrupts masked and the writable alias open, so it must be
  /// allocation-free, nonblocking and independent of this protected-data lock.
  /// `format` is explicit machine translation-format evidence under which the
  /// hardware word is decoded. Passing nil uses the evidence installed at
  /// construction, and when neither exists admits only the architecture's
  /// unconditional base profile. The protected-region offset also supplies
  /// the entry's exact slot inside its table page to validation; on x64 that
  /// position distinguishes a lower-half user root branch from an imported
  /// upper-half kernel branch, and on aarch64 it confines root branches to
  /// the exact sparse positions of the active input width and address range
  /// and binds a contiguous hint to its frame position inside the 128-entry
  /// group. The speculation-masked alias index is never used as that
  /// architectural evidence. The write
  /// itself takes no table-allocation lock: independent entries on different
  /// CPUs may change at once, as memory management requires at scale. The
  /// per-CPU writer still makes a nested protected write on the same CPU
  /// `busy`, and the memory manager remains responsible for serializing
  /// ownership of each translation table and for withdrawing translations
  /// before it changes a target page's role.
  public func writeProtectedPageTableEntry(
    _ word: Int, value: UInt64, architecture: CpuArchitecture, depthFromLeaf: UInt8,
    space: PageTableSpace,
    targetRole: (_ physicalAddress: UInt64, _ byteCount: UInt64) -> PageRole?,
    format: ProtectedPageTableFormat?
  ) -> GatedWriteOutcome {
    guard word >= 0, word < layout.pageTableWordCount else { return .invalid }
    // The region offset also names the entry's slot inside its table page.
    // Root validation uses that exact position to distinguish a lower-half
    // user branch from an imported upper-half kernel branch on x64 and to
    // confine aarch64 root branches to the sparse positions constructors use;
    // contiguous-hint validation uses it to agree with the frame's position
    // in its group. The speculative masked index must not be used as this
    // architectural evidence.
    let tableEntryCount = Int(pageTableByteCount(architecture) / 8)
    // Positional evidence is exact only when one protected-storage page is
    // one architectural table page. Tarwin's port pages already have that
    // size on every supported machine — 4 KiB on x64/rv64 and 16 KiB on
    // aarch64 — so a mismatched composition is malformed machine evidence,
    // not a smaller or larger table format to infer a slot within. Like the
    // region bounds this is static malformed-write evidence, so it is
    // refused before masking interrupts or opening the writer's gate state.
    guard tableEntryCount == port.pageWordCount else { return .invalid }
    let entryIndex = UInt16(word % tableEntryCount)
    let safeWord = speculationSafeIndex(word, bound: layout.pageTableWordCount)
    let interrupts = port.maskInterrupts()
    guard let cpu = port.currentCPU(), cpu >= 0, cpu < writers.count else {
      port.restoreInterrupts(interrupts)
      return .aliasOpenFailed
    }
    guard !aliasLeftOpen else {
      port.restoreInterrupts(interrupts)
      return .aliasCloseFailed
    }
    let activeFormat = format ?? pageTableFormat
    let outcome = writers[cpu].writePageTableEntry(
      value, architecture: architecture, depthFromLeaf: depthFromLeaf, space: space,
      targetRole: targetRole,
      format: activeFormat,
      entryIndex: entryIndex,
      maskInterrupts: { pageTablePages.maskInterrupts() },
      openAlias: { pageTablePages.openAlias(forWord: safeWord) },
      store: { pageTablePages.store(safeWord, $0) },
      closeAlias: { pageTablePages.closeAlias() },
      unmaskInterrupts: { pageTablePages.unmaskInterrupts($0) })
    // After a failed close the writer left this CPU masked; it stays so.
    if !aliasLeftOpen { port.restoreInterrupts(interrupts) }
    return aliasLeftOpen ? outcome.replacingOpenFailureWithCloseFailure() : outcome
  }

  /// Clear one protected translation-table page. `page` counts pages from
  /// the first page of the protected page-table region. The whole page is
  /// zeroed through one open of its per-CPU writable alias; doing the same
  /// initialization as hundreds of independent entry writes would serialize
  /// table creation on the gate without adding validation, since zero is a
  /// non-present entry on every Tarwin architecture.
  ///
  /// The memory manager calls this only before it publishes a table page to
  /// hardware. Clearing a linked table is not atomic at entry granularity;
  /// ownership and publication ordering belong to memory management, while
  /// this gate guarantees that every store reaches only the named protected
  /// page. Invalid page indexes and gate failures write nothing or report
  /// the gate's failure; a store failure can leave part of a not-yet-linked
  /// page cleared, which its owner then must not publish.
  public func clearProtectedPageTablePage(_ page: Int) -> GatedWriteOutcome {
    guard port.pageWordCount > 0, layout.pageTableWordCount % port.pageWordCount == 0
    else { return .invalid }
    let pageCount = layout.pageTableWordCount / port.pageWordCount
    guard page >= 0, page < pageCount else { return .invalid }
    let safePage = speculationSafeIndex(page, bound: pageCount)
    let firstWord = safePage * port.pageWordCount
    let interrupts = port.maskInterrupts()
    guard let cpu = port.currentCPU(), cpu >= 0, cpu < writers.count else {
      port.restoreInterrupts(interrupts)
      return .aliasOpenFailed
    }
    guard !aliasLeftOpen else {
      port.restoreInterrupts(interrupts)
      return .aliasCloseFailed
    }
    let outcome = writers[cpu].write(
      validate: { true },
      maskInterrupts: { pageTablePages.maskInterrupts() },
      openAlias: { pageTablePages.openAlias(forWord: firstWord) },
      writeBytes: {
        for word in firstWord..<(firstWord + port.pageWordCount) {
          if !pageTablePages.store(word, 0) { return false }
        }
        return true
      },
      closeAlias: { pageTablePages.closeAlias() },
      unmaskInterrupts: { pageTablePages.unmaskInterrupts($0) })
    if !aliasLeftOpen { port.restoreInterrupts(interrupts) }
    return aliasLeftOpen ? outcome.replacingOpenFailureWithCloseFailure() : outcome
  }

  // MARK: Rights of resources

  public var resourcesSealed: Bool { resources.isSealed(pages: resourcePages) }

  public func createResource(kind: UInt32, object: UInt64, rights: UInt64) -> GatedWriteOutcome {
    store { writer, _ in
      resources.create(
        kind: kind, object: object, rights: rights, writer: &writer, pages: resourcePages)
    }
  }

  /// `createResource`, distinguishing boot-policy refusals from a gate that
  /// could not store. The detailed decision is made under the same store
  /// lock whose ordering the validating write relies on.
  public func createResourceDetailed(
    kind: UInt32, object: UInt64, rights: UInt64
  ) -> ProtectedResourceCreation {
    store { writer, _ in
      resources.createDetailed(
        kind: kind, object: object, rights: rights, writer: &writer, pages: resourcePages)
    }
  }

  /// Record the machine's boot resources and seal their directory as one
  /// protected-data store decision.
  ///
  /// Input shape is proved before the first create inside the same store
  /// lock that then performs every write: each kind is defined by the train,
  /// each object identifier is nonzero, each rights word is within the
  /// directory maximum, the input has no duplicate kind or object and cannot
  /// exceed the number of kinds, and the input bytes are disjoint from the
  /// protected run because the creation loop rereads them after writes have
  /// begun. Because validation, creation and sealing all run under the one
  /// protected-data store lock, no other CPU can create or seal between the
  /// policy proof and the final write. A policy failure before creation
  /// writes nothing. A creation or gate failure after writes is fatal boot
  /// evidence and is reported with its exact index; it is not rolled back
  /// into a seemingly clean machine. `.admitted` exists only after the seal
  /// itself lands.
  public func admitBootResources(
    _ bootResources: UnsafeBufferPointer<ProtectedBootResource>
  ) -> ProtectedBootResourceAdmission {
    guard bootResources.count <= Int(resources.layout.kindCount) else {
      return .tooManyResources
    }
    // The input is read again inside the creation loop after writes have
    // begun, so it must be memory the gate cannot mutate: input overlapping
    // the protected run would be overwritten by the records already created,
    // and input overlapping protected-data control memory is overwritten by
    // entering the store before validation can read it. These are
    // write-nothing refusals exactly like the policy failures below. The
    // count proof above bounds the multiplication before it runs.
    let inputByteCount = bootResources.count * MemoryLayout<ProtectedBootResource>.stride
    let input = UnsafeRawBufferPointer(
      start: UnsafeRawPointer(bootResources.baseAddress), count: inputByteCount)
    guard let protectedRun = port.protectedRunBytes else {
      return .protectedRunUnprovable
    }
    guard memoryRegionsDisjoint(
      protectedRun.baseAddress, protectedRun.count, input.baseAddress, input.count)
    else { return .inputOverlapsProtectedRun }
    guard !inputOverlapsProtectedControlMemory(input) else {
      return .inputOverlapsControlMemory
    }

    return store { writer, _ in
      if let refusal = protectedBootResourceContentRefusal(
        bootResources, layout: resources.layout
      ) { return refusal }

      var index = 0
      while index < bootResources.count {
        let resource = bootResources[index]
        let creation = resources.createDetailed(
          kind: resource.kind, object: resource.object, rights: resource.rights,
          writer: &writer, pages: resourcePages)
        guard creation == .created else {
          return .creationFailed(index: index, creation)
        }
        index += 1
      }
      switch resources.seal(writer: &writer, pages: resourcePages) {
      case .written:
        return .admitted(count: bootResources.count)
      case let outcome:
        return .sealFailed(outcome)
      }
    }
  }

  /// The object recorded as the resource of `kind`, or zero when there is
  /// none. A corrupt record also reads as zero, so it grants no authority.
  public func resourceObject(kind: UInt32) -> UInt64 {
    resources.object(kind: kind, pages: resourcePages)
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
