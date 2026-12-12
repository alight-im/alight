/// Where the bytes of one unique device allocation are charged for adapter
/// memory-pressure accounting (Tarwin.md section 22.7 rule 1). Protectedness
/// is orthogonal: protected system memory is still system memory, and the
/// protected byte total is reported separately rather than being hidden in a
/// shared pool.
public enum KMetalMemoryBacking: UInt8, Equatable {
  case system = 1
  case deviceLocal = 2
  case firmwareResident = 3
}

/// Adapter-imposed memory capacities, exact for one device epoch. A nil
/// capacity means the adapter imposes no separate ceiling for that backing;
/// process footprint admission still happens in the kernel before this
/// driver ledger is allowed to publish the allocation. A zero capacity is a
/// real capacity and admits no bytes of that backing.
public struct KMetalMemoryCapacities: Equatable {
  public let system: UInt64?
  public let deviceLocal: UInt64?
  public let firmwareResident: UInt64?

  public init(
    system: UInt64? = nil, deviceLocal: UInt64? = nil,
    firmwareResident: UInt64? = nil
  ) {
    self.system = system
    self.deviceLocal = deviceLocal
    self.firmwareResident = firmwareResident
  }

  internal func capacity(for backing: KMetalMemoryBacking) -> UInt64? {
    switch backing {
    case .system: return system
    case .deviceLocal: return deviceLocal
    case .firmwareResident: return firmwareResident
    }
  }
}

/// Trusted proof that the kernel process-footprint charge for one unique
/// allocation succeeded before any byte was published (Tarwin.md section
/// 22.7 rules 1 and 2). The driver composition constructs this from kernel
/// evidence; a client never supplies it. `allocation` names the unique
/// payload, `charge` the nonzero kernel reservation evidence, and `process`
/// the charged process. Aliases of the same allocation carry the same
/// allocation identity and add no second byte charge.
public struct KMetalMemoryChargeProof: Equatable {
  public let allocation: UInt64
  public let process: UInt64
  public let adapter: UInt64
  public let epoch: UInt64
  public let charge: UInt64
  public let bytes: UInt64
  public let backing: KMetalMemoryBacking
  public let protected: Bool

  public init?(
    allocation: UInt64, process: UInt64, adapter: UInt64, epoch: UInt64,
    charge: UInt64, bytes: UInt64, backing: KMetalMemoryBacking,
    protected: Bool = false
  ) {
    guard allocation != 0, process != 0, adapter != 0, epoch != 0,
      charge != 0, bytes != 0
    else { return nil }
    self.allocation = allocation
    self.process = process
    self.adapter = adapter
    self.epoch = epoch
    self.charge = charge
    self.bytes = bytes
    self.backing = backing
    self.protected = protected
  }
}

/// One kind of external reference that must drain before a process charge
/// may retire (Tarwin.md section 22.7 rule 2). These are lifetime classes,
/// not usage rights and not evidence by themselves.
public enum KMetalMemoryUseKind: UInt8, Equatable {
  case cpuMapping = 1
  case gpuTranslation = 2
  case dmaTranslation = 3
  case scanout = 4
  case execution = 5
  case firmware = 6
  case compositor = 7
  case capture = 8
  case debugging = 9
  case compression = 10
  case swap = 11
}

/// A generation ticket for one admitted allocation of this accountant.
public struct KMetalMemoryAllocationTicket: Equatable {
  internal let raw: UInt64
}

/// A generation ticket for one object alias admitted over an allocation.
public struct KMetalMemoryAliasTicket: Equatable {
  internal let raw: UInt64
}

/// A generation ticket for one exact external use of an allocation.
public struct KMetalMemoryUseTicket: Equatable {
  internal let raw: UInt64
}

/// Caller-owned storage of one allocation record.
public struct KMetalMemoryAllocationSlot {
  internal var generation: UInt64 = 0
  internal var nextFree: Int32 = 0
  internal var live = false
  internal var retiring = false
  internal var allocation: UInt64 = 0
  internal var process: UInt64 = 0
  internal var charge: UInt64 = 0
  internal var bytes: UInt64 = 0
  internal var backing: UInt8 = 0
  internal var protected = false
  internal var aliasCount: UInt32 = 0
  internal var useCount: UInt32 = 0
  internal var hashPrevious: Int32 = -1
  internal var hashNext: Int32 = -1

  public init() {}
}

/// Caller-owned storage of one alias record.
public struct KMetalMemoryAliasSlot {
  internal var generation: UInt64 = 0
  internal var nextFree: Int32 = 0
  internal var live = false
  internal var allocationRaw: UInt64 = 0

  public init() {}
}

/// Caller-owned storage of one external-use record.
public struct KMetalMemoryUseSlot {
  internal var generation: UInt64 = 0
  internal var nextFree: Int32 = 0
  internal var live = false
  internal var allocationRaw: UInt64 = 0
  internal var kind: UInt8 = 0
  internal var protectedPath = false
  internal var cpuReadable = false

  public init() {}
}

/// The description an admitted allocation resolves to. Alias and use counts
/// are lifetime evidence only; neither changes the unique byte charge.
public struct KMetalMemoryAllocationDescription: Equatable {
  public let allocation: UInt64
  public let process: UInt64
  public let bytes: UInt64
  public let backing: KMetalMemoryBacking
  public let protected: Bool
  public let retiring: Bool
  public let aliasCount: UInt32
  public let useCount: UInt32
}

/// The exact composition fact of one live object-alias generation. Returning
/// the allocation ticket rather than a restated allocation number lets a
/// cross-table lease prove that the alias it is about to consume belongs to
/// the same allocation as its translation references before anything mutates.
public struct KMetalMemoryAliasDescription: Equatable {
  public let allocation: KMetalMemoryAllocationTicket
}

/// The exact composition facts of one live external-use generation.
/// Returning the allocation ticket rather than a restated allocation number
/// lets a composition prove that a firmware, translation or mapping use is
/// paired with the allocation it was created for before either side mutates.
public struct KMetalMemoryUseDescription: Equatable {
  public let allocation: KMetalMemoryAllocationTicket
  public let kind: KMetalMemoryUseKind
  public let protectedPath: Bool
  public let cpuReadable: Bool
}

/// What an attempt to retire an allocation came to.
public enum KMetalMemoryAllocationRelease: Equatable {
  /// Every alias and use drained, the kernel charge release succeeded, and
  /// the bytes left the pressure report in the same serialized operation.
  case released
  /// Retirement has begun and no new alias or use can be added, but exact
  /// references or the kernel charge release are still outstanding. The
  /// bytes remain visible in every pressure snapshot meanwhile.
  case draining
  /// Not a live allocation generation of this accountant.
  case refused
}

/// A constant-time adapter memory-pressure snapshot. Every total is exact
/// and incremental; producing the report never scans allocations, aliases,
/// uses or retired history.
///
/// `totalBytes` counts every unique allocation exactly once. `sharedBytes`
/// is the subset whose allocation has at least one alias, still counted once.
/// `referencedBytes` is the subset with at least one outstanding external
/// use. `retiringBytes` is the subset closed to new references whose charge
/// cannot yet retire. `protectedBytes` is a subset of the backing totals,
/// never additional memory.
public struct KMetalMemoryPressure: Equatable {
  public let systemBytes: UInt64
  public let deviceLocalBytes: UInt64
  public let firmwareResidentBytes: UInt64
  public let totalBytes: UInt64
  public let protectedBytes: UInt64
  public let sharedBytes: UInt64
  public let referencedBytes: UInt64
  public let retiringBytes: UInt64
  public let allocationCount: Int
  public let sharedAllocationCount: Int
  public let aliasCount: Int
  public let useCount: Int
}

/// Adapter memory-pressure accounting for one KMetal driver epoch
/// (Tarwin.md section 22.7 rule 1).
///
/// The accountant is the driver's honest memory ledger, not the process
/// footprint itself. Admission requires proof that the kernel charge has
/// already succeeded, validates the exact adapter epoch and rejects a second
/// publication of the same unique allocation. Aliases then add object
/// lifetime without adding bytes. External mappings, translations, scanout,
/// execution and firmware references are generation tickets so retirement
/// cannot confuse two uses or drop one twice.
///
/// Pressure reporting is the point of the type: it is maintained
/// incrementally and `snapshot()` is constant-time, so reporting cost does
/// not grow with allocation count, retired history, the number of processes
/// or the size of an adapter memory pool. Capacity checks use the trusted
/// immutable adapter facts supplied at construction; no allocation can be
/// hidden in an uncounted internal or shared pool because every admission
/// names exactly one backing and exactly one charged process.
///
/// The owner serializes the accountant. It allocates nothing and takes no
/// lock: all storage is caller-owned and fixed for the driver epoch.
public struct KMetalMemoryAccountant: ~Copyable {
  private static let indexBits: UInt64 = 20
  private static let indexMask: UInt64 = (1 << 20) - 1
  private static let maximumGeneration: UInt64 = (1 << 44) - 1

  public let adapter: UInt64
  public let epoch: UInt64
  public let capacities: KMetalMemoryCapacities

  private let allocations: UnsafeMutableBufferPointer<KMetalMemoryAllocationSlot>
  private let aliases: UnsafeMutableBufferPointer<KMetalMemoryAliasSlot>
  private let uses: UnsafeMutableBufferPointer<KMetalMemoryUseSlot>
  private let buckets: UnsafeMutableBufferPointer<Int32>

  private var allocationFreeHead: Int32 = -1
  private var aliasFreeHead: Int32 = -1
  private var useFreeHead: Int32 = -1

  private var systemBytes: UInt64 = 0
  private var deviceLocalBytes: UInt64 = 0
  private var firmwareResidentBytes: UInt64 = 0
  private var totalBytes: UInt64 = 0
  private var protectedBytes: UInt64 = 0
  private var sharedBytes: UInt64 = 0
  private var referencedBytes: UInt64 = 0
  private var retiringBytes: UInt64 = 0
  public private(set) var allocationCount = 0
  public private(set) var sharedAllocationCount = 0
  public private(set) var aliasCount = 0
  public private(set) var useCount = 0

  /// Construct the ledger over pinned caller storage. `buckets` is a
  /// power-of-two hash index initialized to -1 and at least as wide as the
  /// allocation table, which keeps duplicate lookup proportional to the
  /// fixed load rather than to retired history. All three tables must be
  /// unused zeroed generation storage.
  public init?(
    allocations: UnsafeMutableBufferPointer<KMetalMemoryAllocationSlot>,
    aliases: UnsafeMutableBufferPointer<KMetalMemoryAliasSlot>,
    uses: UnsafeMutableBufferPointer<KMetalMemoryUseSlot>,
    buckets: UnsafeMutableBufferPointer<Int32>,
    adapter: UInt64, epoch: UInt64, capacities: KMetalMemoryCapacities
  ) {
    guard adapter != 0, epoch != 0,
      !allocations.isEmpty, allocations.count <= 1 << 20,
      !aliases.isEmpty, aliases.count <= 1 << 20,
      !uses.isEmpty, uses.count <= 1 << 20,
      buckets.count >= allocations.count, buckets.count.nonzeroBitCount == 1
    else { return nil }
    for bucket in buckets where bucket != -1 { return nil }
    for slot in allocations
    where slot.live || slot.generation != 0 || slot.allocation != 0 || slot.bytes != 0 {
      return nil
    }
    for slot in aliases where slot.live || slot.generation != 0 { return nil }
    for slot in uses where slot.live || slot.generation != 0 { return nil }
    for index in allocations.indices {
      allocations[index].generation = 1
      allocations[index].nextFree =
        index + 1 == allocations.count ? -1 : Int32(index + 1)
    }
    for index in aliases.indices {
      aliases[index].generation = 1
      aliases[index].nextFree = index + 1 == aliases.count ? -1 : Int32(index + 1)
    }
    for index in uses.indices {
      uses[index].generation = 1
      uses[index].nextFree = index + 1 == uses.count ? -1 : Int32(index + 1)
    }
    self.allocations = allocations
    self.aliases = aliases
    self.uses = uses
    self.buckets = buckets
    self.adapter = adapter
    self.epoch = epoch
    self.capacities = capacities
    allocationFreeHead = 0
    aliasFreeHead = 0
    useFreeHead = 0
  }

  private static func ticket(generation: UInt64, index: Int) -> UInt64 {
    generation << indexBits | UInt64(index)
  }

  private static func unpack(_ raw: UInt64, count: Int) -> (generation: UInt64, index: Int)? {
    let index = Int(raw & indexMask)
    guard index < count else { return nil }
    return (raw >> indexBits, index)
  }

  private static func hash(_ allocation: UInt64) -> UInt64 {
    var word = allocation
    word ^= word >> 30
    word &*= 0xbf58_476d_1ce4_e5b9
    word ^= word >> 27
    word &*= 0x94d0_49bb_1331_11eb
    word ^= word >> 31
    return word
  }

  private func bucketIndex(for allocation: UInt64) -> Int {
    Int(Self.hash(allocation) & UInt64(buckets.count - 1))
  }

  private func findAllocation(_ allocation: UInt64) -> Int? {
    var cursor = buckets[bucketIndex(for: allocation)]
    while cursor >= 0 {
      let index = Int(cursor)
      if allocations[index].live, allocations[index].allocation == allocation {
        return index
      }
      cursor = allocations[index].hashNext
    }
    return nil
  }

  private func insertHash(index: Int, allocation: UInt64) {
    let bucket = bucketIndex(for: allocation)
    let old = buckets[bucket]
    allocations[index].hashPrevious = -1
    allocations[index].hashNext = old
    if old >= 0 { allocations[Int(old)].hashPrevious = Int32(index) }
    buckets[bucket] = Int32(index)
  }

  private func removeHash(index: Int) {
    let previous = allocations[index].hashPrevious
    let next = allocations[index].hashNext
    if previous >= 0 {
      allocations[Int(previous)].hashNext = next
    } else {
      let bucket = bucketIndex(for: allocations[index].allocation)
      if bucket < buckets.count, buckets[bucket] == Int32(index) {
        buckets[bucket] = next
      }
    }
    if next >= 0 { allocations[Int(next)].hashPrevious = previous }
    allocations[index].hashPrevious = -1
    allocations[index].hashNext = -1
  }

  private func allocationIndex(_ ticket: KMetalMemoryAllocationTicket) -> Int? {
    guard let unpacked = Self.unpack(ticket.raw, count: allocations.count),
      allocations[unpacked.index].live,
      allocations[unpacked.index].generation == unpacked.generation
    else { return nil }
    return unpacked.index
  }

  private func backing(of index: Int) -> KMetalMemoryBacking? {
    KMetalMemoryBacking(rawValue: allocations[index].backing)
  }

  private func bytes(using backing: KMetalMemoryBacking) -> UInt64 {
    switch backing {
    case .system: return systemBytes
    case .deviceLocal: return deviceLocalBytes
    case .firmwareResident: return firmwareResidentBytes
    }
  }

  private mutating func add(_ bytes: UInt64, to backing: KMetalMemoryBacking) {
    switch backing {
    case .system: systemBytes += bytes
    case .deviceLocal: deviceLocalBytes += bytes
    case .firmwareResident: firmwareResidentBytes += bytes
    }
  }

  private mutating func subtract(_ bytes: UInt64, from backing: KMetalMemoryBacking) {
    switch backing {
    case .system: systemBytes -= bytes
    case .deviceLocal: deviceLocalBytes -= bytes
    case .firmwareResident: firmwareResidentBytes -= bytes
    }
  }

  /// Admit one uniquely charged allocation before publication. Duplicate
  /// allocation identities are refused even when they carry a second charge
  /// proof: the byte total of one payload must never depend on how many
  /// object names or aliases exist. Capacity refusal writes nothing.
  public mutating func admit(_ proof: KMetalMemoryChargeProof) -> KMetalMemoryAllocationTicket? {
    guard proof.adapter == adapter, proof.epoch == epoch,
      allocationFreeHead >= 0, findAllocation(proof.allocation) == nil
    else { return nil }
    let backingBytes = bytes(using: proof.backing)
    guard proof.bytes <= UInt64.max - backingBytes,
      proof.bytes <= UInt64.max - totalBytes
    else { return nil }
    if let capacity = capacities.capacity(for: proof.backing) {
      guard backingBytes <= capacity, proof.bytes <= capacity - backingBytes
      else { return nil }
    }
    let index = Int(allocationFreeHead)
    guard allocations[index].generation < Self.maximumGeneration else { return nil }
    allocationFreeHead = allocations[index].nextFree
    allocations[index].live = true
    allocations[index].retiring = false
    allocations[index].allocation = proof.allocation
    allocations[index].process = proof.process
    allocations[index].charge = proof.charge
    allocations[index].bytes = proof.bytes
    allocations[index].backing = proof.backing.rawValue
    allocations[index].protected = proof.protected
    allocations[index].aliasCount = 0
    allocations[index].useCount = 0
    insertHash(index: index, allocation: proof.allocation)
    add(proof.bytes, to: proof.backing)
    totalBytes += proof.bytes
    if proof.protected { protectedBytes += proof.bytes }
    allocationCount += 1
    return KMetalMemoryAllocationTicket(
      raw: Self.ticket(generation: allocations[index].generation, index: index))
  }

  /// Discard an admission that was never published and has no alias or use.
  /// This is the rollback half of a cross-table composition operation: the
  /// bytes leave the pressure ledger without asking for kernel charge-release
  /// evidence because the kernel charge still belongs to the unpublished
  /// allocation owner. It is not a retirement operation and is refused for a
  /// retiring, referenced or stale allocation.
  public mutating func discardAdmission(_ ticket: KMetalMemoryAllocationTicket) -> Bool {
    guard let index = allocationIndex(ticket), let backing = backing(of: index),
      !allocations[index].retiring,
      allocations[index].aliasCount == 0, allocations[index].useCount == 0
    else { return false }
    let bytes = allocations[index].bytes
    subtract(bytes, from: backing)
    totalBytes -= bytes
    if allocations[index].protected { protectedBytes -= bytes }
    releaseAllocationSlot(index: index)
    return true
  }

  /// Resolve one exact live allocation generation. Retiring allocations
  /// still resolve: their bytes and drain state are honest pressure evidence
  /// even though they admit no new references.
  public func resolve(
    _ ticket: KMetalMemoryAllocationTicket
  ) -> KMetalMemoryAllocationDescription? {
    guard let index = allocationIndex(ticket), let backing = backing(of: index)
    else { return nil }
    return KMetalMemoryAllocationDescription(
      allocation: allocations[index].allocation,
      process: allocations[index].process,
      bytes: allocations[index].bytes,
      backing: backing,
      protected: allocations[index].protected,
      retiring: allocations[index].retiring,
      aliasCount: allocations[index].aliasCount,
      useCount: allocations[index].useCount)
  }

  /// Whether an exact allocation generation is currently admitted. The byte
  /// identity can be read through `resolve`; this predicate is for object
  /// tables that need only lifetime composition.
  public func contains(_ ticket: KMetalMemoryAllocationTicket) -> Bool {
    allocationIndex(ticket) != nil
  }

  private mutating func takeAlias(
    allocation ticket: KMetalMemoryAllocationTicket, allocationIndex index: Int
  ) -> KMetalMemoryAliasTicket? {
    guard aliasFreeHead >= 0 else { return nil }
    let aliasIndex = Int(aliasFreeHead)
    guard aliases[aliasIndex].generation < Self.maximumGeneration else { return nil }
    aliasFreeHead = aliases[aliasIndex].nextFree
    aliases[aliasIndex].live = true
    aliases[aliasIndex].allocationRaw = ticket.raw
    if allocations[index].aliasCount == 0 {
      sharedAllocationCount += 1
      sharedBytes += allocations[index].bytes
    }
    allocations[index].aliasCount += 1
    aliasCount += 1
    return KMetalMemoryAliasTicket(
      raw: Self.ticket(generation: aliases[aliasIndex].generation, index: aliasIndex))
  }

  /// Begin one object alias over an admitted allocation. The alias is exact
  /// lifetime evidence: import/export object tables pair one object admission
  /// with one ticket. It never charges the allocation's bytes again.
  public mutating func beginAlias(
    _ ticket: KMetalMemoryAllocationTicket
  ) -> KMetalMemoryAliasTicket? {
    guard let index = allocationIndex(ticket), !allocations[index].retiring,
      allocations[index].aliasCount != .max
    else { return nil }
    return takeAlias(allocation: ticket, allocationIndex: index)
  }

  private mutating func releaseAliasSlot(index: Int) {
    let generation = aliases[index].generation
    aliases[index] = KMetalMemoryAliasSlot()
    aliases[index].generation = generation
    if generation < Self.maximumGeneration {
      aliases[index].generation = generation + 1
      aliases[index].nextFree = aliasFreeHead
      aliasFreeHead = Int32(index)
    } else {
      aliases[index].nextFree = -1
    }
    aliasCount -= 1
  }

  /// Whether an exact alias generation is live. Composition that must retire
  /// independent registries atomically validates both sides before mutating
  /// either; this predicate is lifetime evidence inside the same serialized
  /// owner, never a client-visible capability.
  public func contains(_ ticket: KMetalMemoryAliasTicket) -> Bool {
    guard let unpacked = Self.unpack(ticket.raw, count: aliases.count)
    else { return false }
    return aliases[unpacked.index].live
      && aliases[unpacked.index].generation == unpacked.generation
  }

  /// Resolve one exact live object-alias generation. Compositions use this
  /// before paired mutations so one object's drain cannot consume another
  /// allocation's alias; reading never mutates the ticket.
  public func resolveAlias(_ ticket: KMetalMemoryAliasTicket) -> KMetalMemoryAliasDescription? {
    guard let unpacked = Self.unpack(ticket.raw, count: aliases.count),
      aliases[unpacked.index].live,
      aliases[unpacked.index].generation == unpacked.generation,
      allocationIndex(KMetalMemoryAllocationTicket(raw: aliases[unpacked.index].allocationRaw)) != nil
    else { return nil }
    return KMetalMemoryAliasDescription(
      allocation: KMetalMemoryAllocationTicket(raw: aliases[unpacked.index].allocationRaw))
  }

  /// End exactly one alias generation. Ending a stale or already ended
  /// ticket is a refusal, never a negative alias count.
  public mutating func endAlias(_ ticket: KMetalMemoryAliasTicket) -> Bool {
    guard let unpacked = Self.unpack(ticket.raw, count: aliases.count),
      aliases[unpacked.index].live,
      aliases[unpacked.index].generation == unpacked.generation,
      let allocationIndex = allocationIndex(
        KMetalMemoryAllocationTicket(raw: aliases[unpacked.index].allocationRaw)),
      allocations[allocationIndex].aliasCount != 0
    else { return false }
    allocations[allocationIndex].aliasCount -= 1
    if allocations[allocationIndex].aliasCount == 0 {
      sharedAllocationCount -= 1
      sharedBytes -= allocations[allocationIndex].bytes
    }
    releaseAliasSlot(index: unpacked.index)
    return true
  }

  private static func usePermitted(
    protected: Bool, kind: KMetalMemoryUseKind,
    protectedPath: Bool, cpuReadable: Bool
  ) -> Bool {
    if protected {
      switch kind {
      case .capture, .debugging, .compression, .swap:
        return false
      case .cpuMapping:
        return !cpuReadable || protectedPath
      case .scanout, .compositor:
        return protectedPath
      case .gpuTranslation, .dmaTranslation, .execution, .firmware:
        return true
      }
    }
    return !protectedPath
  }

  /// Begin one exact external use. Protected memory is never admitted to a
  /// capture, debugging, compression or swap path (Tarwin.md section 22.10
  /// rule 5). A CPU-readable mapping of protected memory
  /// requires positive protected-path evidence (`cpuReadable` defaults to the
  /// conservative readable case; a family may pass false only for positive
  /// write-only CPU-mapping evidence), and scanout or compositor sampling of
  /// protected memory requires the protected display path. For unprotected
  /// memory `protectedPath` must be false so a caller cannot launder weaker
  /// memory through a protection claim.
  public mutating func beginUse(
    _ ticket: KMetalMemoryAllocationTicket, kind: KMetalMemoryUseKind,
    protectedPath: Bool = false, cpuReadable: Bool = true
  ) -> KMetalMemoryUseTicket? {
    guard let index = allocationIndex(ticket), !allocations[index].retiring,
      allocations[index].useCount != .max, useFreeHead >= 0,
      Self.usePermitted(
        protected: allocations[index].protected, kind: kind,
        protectedPath: protectedPath, cpuReadable: cpuReadable)
    else { return nil }
    let useIndex = Int(useFreeHead)
    guard uses[useIndex].generation < Self.maximumGeneration else { return nil }
    useFreeHead = uses[useIndex].nextFree
    uses[useIndex].live = true
    uses[useIndex].allocationRaw = ticket.raw
    uses[useIndex].kind = kind.rawValue
    uses[useIndex].protectedPath = protectedPath
    uses[useIndex].cpuReadable = cpuReadable
    if allocations[index].useCount == 0 { referencedBytes += allocations[index].bytes }
    allocations[index].useCount += 1
    useCount += 1
    return KMetalMemoryUseTicket(
      raw: Self.ticket(generation: uses[useIndex].generation, index: useIndex))
  }

  /// Transfer one exact live use to another lifetime kind as one atomic
  /// ownership handoff. The old generation becomes stale in place and the
  /// replacement generation is issued in the same slot: use counts and
  /// referenced bytes never observe an unowned gap, no extra fixed use slot
  /// is needed, and the same ticket storage cannot be consumed through the
  /// old kind afterward. This is not a way to add a new reference after
  /// retirement begins; it only reclassifies memory already referenced, so a
  /// scanout that was live when charge retirement started can still become
  /// the compositor ownership its completion proved. Protection and CPU
  /// readability evidence are validated against the destination kind exactly
  /// as they are for a fresh use.
  public mutating func transferUse(
    _ ticket: KMetalMemoryUseTicket,
    from source: KMetalMemoryUseKind, to destination: KMetalMemoryUseKind,
    protectedPath: Bool, cpuReadable: Bool = true
  ) -> KMetalMemoryUseTicket? {
    guard source != destination,
      let unpacked = Self.unpack(ticket.raw, count: uses.count),
      uses[unpacked.index].live,
      uses[unpacked.index].generation == unpacked.generation,
      uses[unpacked.index].kind == source.rawValue,
      uses[unpacked.index].generation < Self.maximumGeneration,
      let allocationIndex = allocationIndex(
        KMetalMemoryAllocationTicket(raw: uses[unpacked.index].allocationRaw)),
      allocations[allocationIndex].useCount != 0,
      Self.usePermitted(
        protected: allocations[allocationIndex].protected, kind: destination,
        protectedPath: protectedPath, cpuReadable: cpuReadable)
    else { return nil }
    uses[unpacked.index].generation += 1
    uses[unpacked.index].kind = destination.rawValue
    uses[unpacked.index].protectedPath = protectedPath
    uses[unpacked.index].cpuReadable = cpuReadable
    return KMetalMemoryUseTicket(
      raw: Self.ticket(
        generation: uses[unpacked.index].generation, index: unpacked.index))
  }

  private mutating func releaseUseSlot(index: Int) {
    let generation = uses[index].generation
    uses[index] = KMetalMemoryUseSlot()
    uses[index].generation = generation
    if generation < Self.maximumGeneration {
      uses[index].generation = generation + 1
      uses[index].nextFree = useFreeHead
      useFreeHead = Int32(index)
    } else {
      uses[index].nextFree = -1
    }
    useCount -= 1
  }

  /// Whether an exact external-use generation is live. Like the allocation
  /// and alias predicates this is local composition evidence, not authority
  /// a client can mint.
  public func contains(_ ticket: KMetalMemoryUseTicket) -> Bool {
    guard let unpacked = Self.unpack(ticket.raw, count: uses.count)
    else { return false }
    return uses[unpacked.index].live
      && uses[unpacked.index].generation == unpacked.generation
  }

  /// Resolve one exact live external-use generation. Compositions use this
  /// before paired mutations so one object's drain cannot consume another
  /// allocation's reference; reading never mutates the ticket.
  public func resolveUse(_ ticket: KMetalMemoryUseTicket) -> KMetalMemoryUseDescription? {
    guard let unpacked = Self.unpack(ticket.raw, count: uses.count),
      uses[unpacked.index].live,
      uses[unpacked.index].generation == unpacked.generation,
      let kind = KMetalMemoryUseKind(rawValue: uses[unpacked.index].kind)
    else { return nil }
    return KMetalMemoryUseDescription(
      allocation: KMetalMemoryAllocationTicket(raw: uses[unpacked.index].allocationRaw),
      kind: kind, protectedPath: uses[unpacked.index].protectedPath,
      cpuReadable: uses[unpacked.index].cpuReadable)
  }

  /// End exactly one external-use generation. The ticket carries the
  /// allocation it was created from, so an execution drain of one object can
  /// never retire the CPU mapping reference of another.
  public mutating func endUse(_ ticket: KMetalMemoryUseTicket) -> Bool {
    guard let unpacked = Self.unpack(ticket.raw, count: uses.count),
      uses[unpacked.index].live,
      uses[unpacked.index].generation == unpacked.generation,
      let allocationIndex = allocationIndex(
        KMetalMemoryAllocationTicket(raw: uses[unpacked.index].allocationRaw)),
      allocations[allocationIndex].useCount != 0
    else { return false }
    allocations[allocationIndex].useCount -= 1
    if allocations[allocationIndex].useCount == 0 {
      referencedBytes -= allocations[allocationIndex].bytes
    }
    releaseUseSlot(index: unpacked.index)
    return true
  }

  private mutating func releaseAllocationSlot(index: Int) {
    let generation = allocations[index].generation
    removeHash(index: index)
    allocations[index] = KMetalMemoryAllocationSlot()
    allocations[index].generation = generation
    if generation < Self.maximumGeneration {
      allocations[index].generation = generation + 1
      allocations[index].nextFree = allocationFreeHead
      allocationFreeHead = Int32(index)
    } else {
      allocations[index].nextFree = -1
    }
    allocationCount -= 1
  }

  /// Begin retirement of one allocation. From the first valid call no new
  /// alias or use can be added. Bytes leave the pressure report only after
  /// every alias and external use has drained and `chargeReleased` reports
  /// that the kernel process-footprint charge was released. A false drain
  /// answer is not failure or loss: the allocation remains counted and the
  /// driver asks again when the exact drain evidence exists.
  public mutating func retire(
    _ ticket: KMetalMemoryAllocationTicket, chargeReleased: () -> Bool
  ) -> KMetalMemoryAllocationRelease {
    guard let index = allocationIndex(ticket), let backing = backing(of: index)
    else { return .refused }
    if !allocations[index].retiring {
      allocations[index].retiring = true
      retiringBytes += allocations[index].bytes
    }
    guard allocations[index].aliasCount == 0, allocations[index].useCount == 0,
      chargeReleased()
    else { return .draining }
    let bytes = allocations[index].bytes
    subtract(bytes, from: backing)
    totalBytes -= bytes
    if allocations[index].protected { protectedBytes -= bytes }
    retiringBytes -= bytes
    releaseAllocationSlot(index: index)
    return .released
  }

  /// Exact constant-time pressure state. Backing totals count unique
  /// allocations once; subset totals never add memory a second time.
  public func snapshot() -> KMetalMemoryPressure {
    KMetalMemoryPressure(
      systemBytes: systemBytes,
      deviceLocalBytes: deviceLocalBytes,
      firmwareResidentBytes: firmwareResidentBytes,
      totalBytes: totalBytes,
      protectedBytes: protectedBytes,
      sharedBytes: sharedBytes,
      referencedBytes: referencedBytes,
      retiringBytes: retiringBytes,
      allocationCount: allocationCount,
      sharedAllocationCount: sharedAllocationCount,
      aliasCount: aliasCount,
      useCount: useCount)
  }
}
