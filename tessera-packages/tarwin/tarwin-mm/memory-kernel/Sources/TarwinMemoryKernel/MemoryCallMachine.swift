import KCore
import TarwinCallKernel
import TarwinMM
import TarwinMMVirt
import TarwinObject

/// What the Memory calls need of the machine beyond what every call needs:
/// the pieces of the kernel that are not tarwin-mm's (Tarwin section 36.1).
public protocol MemoryCallMachine: CallMachine {
  /// The scheduler's sleep boundary for the memory lock.
  associatedtype MemoryLock: KernelSleepLockBackend

  /// The effective entitlement bits of `process` (Tarwin section 10.2):
  /// what its executable declares, narrowed by every job above it.
  @_semantics("tarwin.context.any")
  func entitlements(of process: UnsafeMutablePointer<ProcessCallState>) -> UInt64

  /// 64 bits from the kernel's entropy pool for placing a mapping (Tarwin
  /// section 13.7), or nil while the pool is not seeded; a mapping without
  /// a fixed address is refused then rather than placed predictably.
  @_semantics("tarwin.context.any")
  func placementEntropy() -> UInt64?

  /// Logical processor the calling thread is executing on, or nil when the
  /// machine cannot answer without waiting. Memory uses it only as first-
  /// touch placement evidence through firmware topology; nil keeps the
  /// deterministic unhinted fallback. The answer is a point-in-
  /// time fact: migration after backing allocation is ordinary NUMA motion,
  /// not a correctness condition.
  @_semantics("tarwin.context.any")
  func currentCPU() -> Int?

  /// The stable backing of the pinned File object `header`, retained until
  /// `releaseFileBacking` (the file system's `acquireFileMemory`); nil when
  /// the file is unmounted or has no stable pager snapshot.
  @_semantics("tarwin.context.sleepable")
  func acquireFileBacking(_ header: UnsafePointer<ObjectHeader>) -> MemoryFileBacking?
  /// Release one acquisition.
  @_semantics("tarwin.context.sleepable")
  func releaseFileBacking(_ backing: MemoryFileBacking)

  /// Whether user memory of `process` carries architecturally meaningful
  /// allocation tags whose logical state the memory owner must validate
  /// before a kernel copy (Tarwin section 13.11). The machine answers true
  /// only when the process's tag-check mode is active on memory-tagging
  /// hardware; x64, rv64 and aarch64 without MTE answer false. The memory
  /// composition then checks every touched granule against the backing
  /// object's preserved tag state before any byte of that copy is moved.
  /// This logical prevalidation is in addition to, never a substitute for,
  /// the architecture's own tag-checking controls.
  @_semantics("tarwin.context.any")
  func userMemoryTaggingActive(for process: UnsafeMutablePointer<ProcessCallState>) -> Bool

  /// The published translations of this kernel's address spaces
  /// (`KernelTranslationSpace` over the ISA's table format, or
  /// `NoAddressTranslations` where no processor walks a table).
  associatedtype Translations: KernelAddressTranslations
  @_semantics("tarwin.context.any")
  var translations: Translations { get }

  /// The pinned section 13.5 fault director when this kernel publishes
  /// translations through it, or nil in a legacy undirected composition.
  /// The pointer names machine-owned fixed storage for the duration of the
  /// memory call. The same raw translation owner must be the one handed to
  /// directed publication, not a `VirtTranslationReverseIndex` decorator:
  /// the director already reserves and commits directed publication
  /// relations, while this property is what lets out-of-fault revocation
  /// maintain them. Supply it only when `translations`' scoped revocation
  /// operations preserve access they do not withdraw exactly as their
  /// contract states: the directed reverse index uses that evidence to keep
  /// a read consumer indexed after write or execute authority is removed.
  /// A compatibility translation owner whose scoped operation removes the
  /// whole translation must remain undirected rather than approximating
  /// that removal as in-place authority withdrawal.
  @_semantics("tarwin.context.any")
  var virtFaultDirector: UnsafePointer<VirtFaultDirector>? { get }

  /// The address space that was in `slot` has been taken down; its storage
  /// is the machine's again, and so is the table memory it attached for
  /// that slot (`KernelTranslationSpace.detach`). Called with the memory
  /// lock held: it returns storage to a pool and does not wait.
  @_semantics("tarwin.context.any")
  func addressSpaceReleased(_ storage: AddressSpaceStorage, slot: Int)

  /// The memory footprint of the address space `addressSpace` names, in
  /// `slot`, is now `bytes`: its resident private memory and its compressed
  /// memory at compressed size (Tarwin section 13.13). The machine adds
  /// the terms that are not tarwin-mm's (GPU memory, the kernel memory
  /// charged to the process) and states the sum where jetsam and the job
  /// ledger read it. Called with the memory lock held, after a Memory call
  /// and wherever the kernel calls `takeFootprintChanges` (after a page
  /// fault, a reclamation step): it stores a number and does not wait.
  @_semantics("tarwin.context.any")
  func memoryFootprintChanged(slot: Int, addressSpace: UInt64, bytes: UInt64)

  /// Invalidate every translation the device `device`'s context for
  /// `pasid` cached of `[base, base + size)` (Tarwin section 13.12): the
  /// device layer's ATS invalidation, complete at return, so that a device
  /// access after it raises a new page request exactly as a processor's
  /// access after a shootdown raises a new fault. Memory revocations ask
  /// for it beside the processors' own, under the memory lock: it never
  /// sleeps and never waits on the device driver's own locks in a way the
  /// memory lock could invert. False is a refusal like a table refusal:
  /// the revocation fails and the page keeps its backing and its owner.
  /// In a kernel whose devices never share process addressing the hook is
  /// never called, because no binding exists; such a machine answers
  /// false. Where the invalidation itself cannot be completed at all, the
  /// machine treats it as the integrity failure it is rather than letting
  /// a device keep a translation memory has reused.
  @_semantics("tarwin.context.any")
  func invalidateDeviceTranslations(device: UInt64, pasid: UInt32, base: UInt64, size: UInt64) -> Bool
}

extension MemoryCallMachine {
  /// Machines that do not expose processor-local execution keep topology-
  /// independent memory placement rather than guessing a node.
  @_semantics("tarwin.context.any")
  public func currentCPU() -> Int? { nil }

  /// Legacy undirected memory compositions carry no fault director. Directed
  /// integrations override this with their pinned coordinator.
  @_semantics("tarwin.context.any")
  public var virtFaultDirector: UnsafePointer<VirtFaultDirector>? { nil }

  /// Machines without active memory tagging keep the historical untagged
  /// copy behavior. Compositions with MTE override this hook; no tag state is
  /// guessed from the architecture enumeration alone because MTE is optional
  /// hardware and process-class policy.
  @_semantics("tarwin.context.any")
  public func userMemoryTaggingActive(for process: UnsafeMutablePointer<ProcessCallState>) -> Bool {
    false
  }

  /// A machine with no footprint ledger keeps none; the memory space still
  /// answers `footprintBytes(ofAddressSpace:)`.
  @_semantics("tarwin.context.any")
  public func memoryFootprintChanged(slot: Int, addressSpace: UInt64, bytes: UInt64) {}
}
