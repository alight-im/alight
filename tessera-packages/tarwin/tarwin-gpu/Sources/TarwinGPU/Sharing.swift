import TarwinObject

/// One caller-owned export slot. Export tickets are direct index plus
/// generation and are kernel registry references, not device-local object IDs
/// or client memory. The slot contents are meaningful only while live.
public struct GpuResourceExportSlot {
  internal var generation: UInt64 = 0
  internal var nextFree: Int32 = 0
  internal var live = false
  internal var process: ProcessKey?
  internal var device: UInt64 = 0
  internal var slotEpoch: UInt64 = 0
  internal var allocation: UInt64 = 0
  internal var memoryObject: UInt64 = 0
  internal var usage: UInt64 = 0
  internal var operations: UInt64 = 0
  internal var texture = false
  internal var offset: UInt64 = 0
  internal var bytes: UInt64 = 0
  internal var width: UInt32 = 0
  internal var height: UInt32 = 0
  internal var depth: UInt32 = 0
  internal var layers: UInt32 = 0
  internal var mipLevels: UInt32 = 0
  internal var sampleCount: UInt32 = 0
  internal var format: UInt32 = 0
  internal var layout: UInt32 = 0
  internal var compression: UInt32 = 0

  public init() {}
}

/// One caller-owned imported-alias slot. An import copies the exported shape:
/// closing the export capability prevents new imports but cannot invalidate
/// aliases already admitted to recipient contexts. Memory retirement still
/// waits for every alias's command, translation, mapping and scanout drain.
public struct GpuResourceImportSlot {
  internal var generation: UInt64 = 0
  internal var nextFree: Int32 = 0
  internal var live = false
  internal var process: ProcessKey?
  internal var context: UInt64 = 0
  internal var device: UInt64 = 0
  internal var slotEpoch: UInt64 = 0
  internal var allocation: UInt64 = 0
  internal var memoryObject: UInt64 = 0
  internal var usage: UInt64 = 0
  internal var operations: UInt64 = 0
  internal var texture = false
  internal var offset: UInt64 = 0
  internal var bytes: UInt64 = 0
  internal var width: UInt32 = 0
  internal var height: UInt32 = 0
  internal var depth: UInt32 = 0
  internal var layers: UInt32 = 0
  internal var mipLevels: UInt32 = 0
  internal var sampleCount: UInt32 = 0
  internal var format: UInt32 = 0
  internal var layout: UInt32 = 0
  internal var compression: UInt32 = 0

  public init() {}
}

/// Allocation-free explicit-rights sharing registry for KMetal resources.
/// Exporting copies the exact object shape and the exporting resource's
/// operation ceiling after proving `sharing` usage. Importing into another
/// context can only narrow those usage and operation rights; the recipient's
/// live executable/job entitlement intersection is queried again. Imported
/// aliases name the same unique allocation and therefore share its one process
/// charge: neither export nor import mutates a footprint ledger.
///
/// Creation, resolution and exact removal are direct-index plus generation
/// operations with intrusive free lists. No operation scans unrelated exports,
/// aliases, processes, devices or retired history.
public struct GpuShareRegistry: ~Copyable {
  private static let indexMask: UInt64 = 0xfff
  private static let maximumGeneration: UInt64 = (1 << 48) - 1
  private static let exportTag: UInt64 = 0xe000_0000_0000_0000
  private static let importTag: UInt64 = 0xb000_0000_0000_0000

  private let exportSlots: UnsafeMutableBufferPointer<GpuResourceExportSlot>
  private let importSlots: UnsafeMutableBufferPointer<GpuResourceImportSlot>
  private var exportFreeHead: Int32 = -1
  private var importFreeHead: Int32 = -1
  public private(set) var exportCount: Int = 0
  public private(set) var importCount: Int = 0

  public init?(
    exportSlots: UnsafeMutableBufferPointer<GpuResourceExportSlot>,
    importSlots: UnsafeMutableBufferPointer<GpuResourceImportSlot>
  ) {
    guard !exportSlots.isEmpty, exportSlots.count <= 4096,
      !importSlots.isEmpty, importSlots.count <= 4096
    else { return nil }
    for index in exportSlots.indices {
      let slot = exportSlots[index]
      guard !slot.live, slot.generation == 0, slot.process == nil,
        slot.device == 0, slot.slotEpoch == 0, slot.allocation == 0,
        slot.memoryObject == 0, slot.usage == 0, slot.operations == 0,
        !slot.texture, slot.offset == 0, slot.bytes == 0,
        slot.width == 0, slot.height == 0, slot.depth == 0,
        slot.layers == 0, slot.mipLevels == 0, slot.sampleCount == 0,
        slot.format == 0, slot.layout == 0, slot.compression == 0
      else { return nil }
    }
    for index in importSlots.indices {
      let slot = importSlots[index]
      guard !slot.live, slot.generation == 0, slot.process == nil,
        slot.context == 0, slot.device == 0, slot.slotEpoch == 0, slot.allocation == 0,
        slot.memoryObject == 0, slot.usage == 0, slot.operations == 0,
        !slot.texture, slot.offset == 0, slot.bytes == 0,
        slot.width == 0, slot.height == 0, slot.depth == 0,
        slot.layers == 0, slot.mipLevels == 0, slot.sampleCount == 0,
        slot.format == 0, slot.layout == 0, slot.compression == 0
      else { return nil }
    }
    for index in exportSlots.indices {
      exportSlots[index].generation = 1
      exportSlots[index].nextFree = index + 1 == exportSlots.count ? -1 : Int32(index + 1)
    }
    for index in importSlots.indices {
      importSlots[index].generation = 1
      importSlots[index].nextFree = index + 1 == importSlots.count ? -1 : Int32(index + 1)
    }
    self.exportSlots = exportSlots
    self.importSlots = importSlots
    exportFreeHead = 0
    importFreeHead = 0
  }

  private static func ticket(tag: UInt64, generation: UInt64, index: Int) -> UInt64 {
    tag | generation << 12 | UInt64(index)
  }

  private func unpack(_ ticket: UInt64, tag: UInt64) -> (index: Int, generation: UInt64)? {
    guard ticket != 0, ticket & 0xf000_0000_0000_0000 == tag else { return nil }
    let index = Int(ticket & Self.indexMask)
    let limit = tag == Self.exportTag ? exportSlots.count : importSlots.count
    guard index < limit else { return nil }
    return (index, (ticket >> 12) & Self.maximumGeneration)
  }

  private static func backingMatches(
    _ allocation: borrowing GpuAllocation,
    process: ProcessKey,
    allocationID: UInt64,
    memoryObject: UInt64,
    device: UInt64,
    offset: UInt64,
    bytes: UInt64
  ) -> Bool {
    guard allocation.id == allocationID, allocation.chargedProcess == process,
      offset < allocation.bytes, bytes <= allocation.bytes - offset
    else { return false }
    switch allocation.backing {
    case .system:
      return memoryObject == 0
    case .deviceLocal:
      return allocation.deviceMemoryBase != nil
        && allocation.deviceMemoryObject == memoryObject
        && allocation.deviceMemoryDevice == device
    case .firmwareResident:
      return false
    }
  }

  /// Export an admitted resource with an explicit usage-rights subset. The
  /// source object itself must have `sharing` usage. The live allocation is
  /// composed here so the export records the kernel charge owner rather than
  /// the importing context's process when the object is re-exported through
  /// an alias. The operation ceiling is copied from the source resource, so
  /// a later import cannot acquire an operation class the original object
  /// never had even if the recipient is entitled to that class.
  public mutating func export(
    _ proof: GpuResourceProof, allocation: borrowing GpuAllocation, usage requestedUsage: UInt64
  ) -> UInt64? {
    guard proof.permitsUsage(GpuResourceUsage.sharing),
      requestedUsage != 0, requestedUsage & ~GpuResourceUsage.validMask == 0,
      proof.usage & requestedUsage == requestedUsage,
      GpuResourceUsage.validClassAuthority(requestedUsage, operations: proof.operations),
      let charged = allocation.chargedProcess,
      Self.backingMatches(
        allocation, process: charged, allocationID: proof.allocation,
        memoryObject: proof.memoryObject, device: proof.device,
        offset: proof.offset, bytes: proof.bytes),
      exportFreeHead >= 0
    else { return nil }
    let index = Int(exportFreeHead)
    guard exportSlots[index].generation < Self.maximumGeneration else { return nil }
    exportFreeHead = exportSlots[index].nextFree
    exportSlots[index].live = true
    exportSlots[index].process = charged
    exportSlots[index].device = proof.device
    exportSlots[index].slotEpoch = proof.slotEpoch
    exportSlots[index].allocation = proof.allocation
    exportSlots[index].memoryObject = proof.memoryObject
    exportSlots[index].usage = requestedUsage
    exportSlots[index].operations = proof.operations
    exportSlots[index].texture = proof.texture
    exportSlots[index].offset = proof.offset
    exportSlots[index].bytes = proof.bytes
    exportSlots[index].width = proof.width
    exportSlots[index].height = proof.height
    exportSlots[index].depth = proof.depth
    exportSlots[index].layers = proof.layers
    exportSlots[index].mipLevels = proof.mipLevels
    exportSlots[index].sampleCount = proof.sampleCount
    exportSlots[index].format = proof.format
    exportSlots[index].layout = proof.layout
    exportSlots[index].compression = proof.compression
    exportCount += 1
    return Self.ticket(
      tag: Self.exportTag, generation: exportSlots[index].generation, index: index)
  }

  /// Import one exported object into a recipient context. The allocation is
  /// not charged again: the export record proves that its unique allocation
  /// remains charged to the kernel accounting owner, while this alias is admitted
  /// only after the recipient context, device epoch, current entitlement
  /// intersection and requested right narrowing all validate. System and
  /// device-local backing composition is rechecked against the exact live
  /// allocation object; same-size or same-ID substitution is not evidence.
  public mutating func importShared(
    _ ticket: UInt64,
    context: GpuContextProof,
    allocation: borrowing GpuAllocation,
    usage requestedUsage: UInt64,
    operations requestedOperations: UInt64,
    client: borrowing ProcessExecution,
    tree: borrowing JobTree
  ) -> GpuResourceProof? {
    guard requestedUsage != 0, requestedUsage & ~GpuResourceUsage.validMask == 0,
      requestedOperations != 0, requestedOperations & ~GpuOperationClass.validMask == 0,
      context.permits(requestedOperations), context.process == client.member,
      GpuOperationClass.liveAndPermitted(requestedOperations, client: client, tree: tree),
      let unpacked = unpack(ticket, tag: Self.exportTag),
      importFreeHead >= 0
    else { return nil }
    let exported = exportSlots[unpacked.index]
    guard exported.live, exported.generation == unpacked.generation,
      exported.device == context.device, exported.slotEpoch == context.slotEpoch,
      exported.usage & requestedUsage == requestedUsage,
      exported.operations & requestedOperations == requestedOperations,
      GpuResourceUsage.validClassAuthority(requestedUsage, operations: requestedOperations),
      let owner = exported.process,
      Self.backingMatches(
        allocation, process: owner, allocationID: exported.allocation,
        memoryObject: exported.memoryObject, device: exported.device,
        offset: exported.offset, bytes: exported.bytes)
    else { return nil }
    let index = Int(importFreeHead)
    guard importSlots[index].generation < Self.maximumGeneration else { return nil }
    importFreeHead = importSlots[index].nextFree
    importSlots[index].live = true
    importSlots[index].process = context.process
    importSlots[index].context = context.context
    importSlots[index].device = context.device
    importSlots[index].slotEpoch = context.slotEpoch
    importSlots[index].allocation = exported.allocation
    importSlots[index].memoryObject = exported.memoryObject
    importSlots[index].usage = requestedUsage
    importSlots[index].operations = requestedOperations
    importSlots[index].texture = exported.texture
    importSlots[index].offset = exported.offset
    importSlots[index].bytes = exported.bytes
    importSlots[index].width = exported.width
    importSlots[index].height = exported.height
    importSlots[index].depth = exported.depth
    importSlots[index].layers = exported.layers
    importSlots[index].mipLevels = exported.mipLevels
    importSlots[index].sampleCount = exported.sampleCount
    importSlots[index].format = exported.format
    importSlots[index].layout = exported.layout
    importSlots[index].compression = exported.compression
    importCount += 1
    return proofAtImport(index, generation: importSlots[index].generation)
  }

  private func proofAtImport(_ index: Int, generation: UInt64) -> GpuResourceProof {
    let slot = importSlots[index]
    return GpuResourceProof(
      process: slot.process!, context: slot.context,
      resource: Self.ticket(tag: Self.importTag, generation: generation, index: index),
      device: slot.device, slotEpoch: slot.slotEpoch,
      allocation: slot.allocation, memoryObject: slot.memoryObject,
      usage: slot.usage, operations: slot.operations, texture: slot.texture,
      offset: slot.offset, bytes: slot.bytes,
      width: slot.width, height: slot.height, depth: slot.depth,
      layers: slot.layers, mipLevels: slot.mipLevels, sampleCount: slot.sampleCount,
      format: slot.format, layout: slot.layout, compression: slot.compression)
  }

  /// Resolve one imported alias for command validation. As with a native
  /// resource proof, resolution is repeated for every use because a job
  /// ceiling can tighten after import. The export ticket itself is never
  /// accepted here: transport of an export capability and use of an admitted
  /// alias are separate operations.
  public func proof(
    forImport ticket: UInt64,
    context: GpuContextProof,
    usage requiredUsage: UInt64,
    operations requiredOperations: UInt64,
    client: borrowing ProcessExecution,
    tree: borrowing JobTree
  ) -> GpuResourceProof? {
    guard requiredUsage != 0, requiredUsage & ~GpuResourceUsage.validMask == 0,
      requiredOperations != 0, requiredOperations & ~GpuOperationClass.validMask == 0,
      GpuResourceUsage.validClassAuthority(requiredUsage, operations: requiredOperations),
      context.process == client.member,
      GpuOperationClass.liveAndPermitted(requiredOperations, client: client, tree: tree),
      let unpacked = unpack(ticket, tag: Self.importTag)
    else { return nil }
    let slot = importSlots[unpacked.index]
    guard slot.live, slot.generation == unpacked.generation,
      slot.process == context.process, slot.context == context.context,
      slot.device == context.device, slot.slotEpoch == context.slotEpoch,
      slot.usage & requiredUsage == requiredUsage,
      slot.operations & requiredOperations == requiredOperations
    else { return nil }
    return proofAtImport(unpacked.index, generation: unpacked.generation)
  }

  /// Whether an exact export generation is live. Cross-registry composition
  /// uses this immediately before serialized retirement so two independent
  /// lifetime records are either both exact or neither is mutated. It is not
  /// import authority.
  public func containsExport(_ ticket: UInt64) -> Bool {
    guard let unpacked = unpack(ticket, tag: Self.exportTag) else { return false }
    return exportSlots[unpacked.index].live
      && exportSlots[unpacked.index].generation == unpacked.generation
  }

  /// Whether an exact imported-alias generation is live. As with
  /// `containsExport`, this is local composition evidence for atomic
  /// retirement, never a substitute for per-use entitlement validation.
  public func containsImport(_ ticket: UInt64) -> Bool {
    guard let unpacked = unpack(ticket, tag: Self.importTag) else { return false }
    return importSlots[unpacked.index].live
      && importSlots[unpacked.index].generation == unpacked.generation
  }

  /// Close an export capability so it cannot produce new imports. Aliases
  /// already imported keep their copied exact shape and remain bound to their
  /// own drain rules; closing the export is the loss of one reference to the
  /// allocation, never a hidden revocation of another process's live alias.
  public mutating func removeExport(_ ticket: UInt64) -> Bool {
    guard let unpacked = unpack(ticket, tag: Self.exportTag) else { return false }
    let index = unpacked.index
    guard exportSlots[index].live, exportSlots[index].generation == unpacked.generation
    else { return false }
    exportSlots[index].live = false
    exportSlots[index].process = nil
    exportSlots[index].device = 0
    exportSlots[index].slotEpoch = 0
    exportSlots[index].allocation = 0
    exportSlots[index].memoryObject = 0
    exportSlots[index].usage = 0
    exportSlots[index].operations = 0
    exportSlots[index].texture = false
    exportSlots[index].offset = 0
    exportSlots[index].bytes = 0
    exportSlots[index].width = 0
    exportSlots[index].height = 0
    exportSlots[index].depth = 0
    exportSlots[index].layers = 0
    exportSlots[index].mipLevels = 0
    exportSlots[index].sampleCount = 0
    exportSlots[index].format = 0
    exportSlots[index].layout = 0
    exportSlots[index].compression = 0
    exportCount -= 1
    if exportSlots[index].generation < Self.maximumGeneration {
      exportSlots[index].generation += 1
      exportSlots[index].nextFree = exportFreeHead
      exportFreeHead = Int32(index)
    } else {
      exportSlots[index].nextFree = -1
    }
    return true
  }

  /// Exact alias removal requires positive evidence that command references,
  /// CPU/GPU translations, mappings, scanout uses and video sessions drain.
  /// The unique allocation's charge is not touched here; memory retirement is
  /// the allocation owner's separate terminal operation after every alias.
  /// Drain evidence is polled only for the exact live import generation;
  /// malformed, export-tag or stale tickets cannot consume drain state.
  public mutating func removeImport(_ ticket: UInt64, referencesDrained: () -> Bool) -> Bool {
    guard let unpacked = unpack(ticket, tag: Self.importTag) else { return false }
    let index = unpacked.index
    guard importSlots[index].live, importSlots[index].generation == unpacked.generation,
      referencesDrained()
    else { return false }
    importSlots[index].live = false
    importSlots[index].process = nil
    importSlots[index].context = 0
    importSlots[index].device = 0
    importSlots[index].slotEpoch = 0
    importSlots[index].allocation = 0
    importSlots[index].memoryObject = 0
    importSlots[index].usage = 0
    importSlots[index].operations = 0
    importSlots[index].texture = false
    importSlots[index].offset = 0
    importSlots[index].bytes = 0
    importSlots[index].width = 0
    importSlots[index].height = 0
    importSlots[index].depth = 0
    importSlots[index].layers = 0
    importSlots[index].mipLevels = 0
    importSlots[index].sampleCount = 0
    importSlots[index].format = 0
    importSlots[index].layout = 0
    importSlots[index].compression = 0
    importCount -= 1
    if importSlots[index].generation < Self.maximumGeneration {
      importSlots[index].generation += 1
      importSlots[index].nextFree = importFreeHead
      importFreeHead = Int32(index)
    } else {
      importSlots[index].nextFree = -1
    }
    return true
  }
}
