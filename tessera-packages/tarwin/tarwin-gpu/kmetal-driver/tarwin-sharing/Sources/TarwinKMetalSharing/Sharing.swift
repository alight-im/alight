import TarwinGPU
import TarwinKMetal
import TarwinObject

/// A buffer object admitted in a recipient context from an explicit-rights
/// export. `object` is the recipient's local KMetal reference; `alias` is the
/// kernel sharing-registry generation whose exact shape backs that reference.
/// The pair is driver composition state: client-supplied numbers are never
/// enough to construct it.
public struct KMetalImportedBuffer: Equatable {
  public let object: KMetalBuffer
  /// The imported sharing-registry alias ticket and the buffer's local object
  /// binding.
  public let alias: UInt64
  /// Exact memory-accountant alias lifetime for the same import. It is
  /// lifetime evidence only: the unique allocation is never charged again.
  public let memoryAlias: KMetalMemoryAliasTicket

  internal init(
    object: KMetalBuffer, alias: UInt64, memoryAlias: KMetalMemoryAliasTicket
  ) {
    self.object = object
    self.alias = alias
    self.memoryAlias = memoryAlias
  }
}

/// A texture object admitted in a recipient context from an explicit-rights
/// export. Its local object binding is `alias`, so command evidence continues
/// to name the kernel sharing lifetime rather than a client numerical ID.
public struct KMetalImportedTexture: Equatable {
  public let object: KMetalTexture
  /// The imported sharing-registry alias ticket and the texture's local object
  /// binding.
  public let alias: UInt64
  /// Exact memory-accountant alias lifetime for the same import. It shares the
  /// unique allocation charge rather than adding one.
  public let memoryAlias: KMetalMemoryAliasTicket

  internal init(
    object: KMetalTexture, alias: UInt64, memoryAlias: KMetalMemoryAliasTicket
  ) {
    self.object = object
    self.alias = alias
    self.memoryAlias = memoryAlias
  }
}

/// An export capability for one buffer plus its exact memory-pressure alias.
/// The two records are published in one serialized composition and must be
/// retired through `KMetalObjectSharing.retireExportedBuffer` so neither the
/// sharing registry nor the adapter memory ledger can outlive the other.
public struct KMetalExportedBuffer: Equatable {
  public let ticket: UInt64
  public let memoryAlias: KMetalMemoryAliasTicket

  internal init(ticket: UInt64, memoryAlias: KMetalMemoryAliasTicket) {
    self.ticket = ticket
    self.memoryAlias = memoryAlias
  }
}

/// An export capability for one texture plus its exact memory-pressure alias.
public struct KMetalExportedTexture: Equatable {
  public let ticket: UInt64
  public let memoryAlias: KMetalMemoryAliasTicket

  internal init(ticket: UInt64, memoryAlias: KMetalMemoryAliasTicket) {
    self.ticket = ticket
    self.memoryAlias = memoryAlias
  }
}

/// Composition between Tarwin's explicit-rights GPU sharing registry and the
/// KMetal object tables (Tarwin.md sections 22.6 and 22.7).
///
/// Export copies an already admitted kernel resource proof with rights no
/// wider than the object's. Import validates the export again against the
/// recipient context, the exact live allocation, current executable/job
/// entitlement authority and the requested narrowing. Only after that proof
/// exists does the bridge create the recipient-visible KMetal object. Buffers
/// install their exact device translation atomically before publication;
/// textures install exact family texture state before publication. If either
/// publication step refuses, the just-created sharing alias is withdrawn
/// before the call returns because it has never been visible outside this
/// serialized composition.
///
/// Every imported object uses its sharing-alias ticket as its KMetal binding.
/// That keeps validation pointed at the registry lifetime rather than a raw
/// allocation, host pointer, GPU address or context-local guess. Resolution
/// helpers below revalidate both the KMetal table object and the sharing
/// alias for every use; importing once is not continuing entitlement
/// authority after a job ceiling tightens.
///
/// Sharing is also memory-pressure lifetime. Export and import each begin a
/// generation-ticketed alias in `KMetalMemoryAccountant` for the exact unique
/// allocation, after validating charged process, backing, byte count,
/// adapter epoch and protectedness against the kernel allocation. Those
/// aliases never charge the bytes again, but they keep the allocation visible
/// in honest pressure reports and stop its charge retiring while an export
/// capability or imported object exists. Rollback is atomic within this
/// serialized composition: a refused translation or family texture admission
/// withdraws the never-visible sharing alias and memory alias together.
public enum KMetalObjectSharing {
  /// Whether the kernel-facing context proof and the KMetal client's context
  /// describe the same logical admission. The KMetal context carries the
  /// numeric process identity while the kernel proof carries the exact job-tree
  /// process key; `slotEpoch` is the device epoch the KMetal context exposes.
  public static func contextsMatch(
    kernel kernelContext: GpuContextProof, contract context: borrowing KMetalContext
  ) -> Bool {
    kernelContext.process.id == context.process
      && kernelContext.context == context.id
      && kernelContext.adapter == context.adapter
      && kernelContext.slotEpoch == context.epoch
      && kernelContext.operations == context.operations
  }

  private static func proofMatches(
    _ proof: GpuResourceProof, context kernelContext: GpuContextProof
  ) -> Bool {
    proof.process == kernelContext.process && proof.context == kernelContext.context
      && proof.device == kernelContext.device && proof.slotEpoch == kernelContext.slotEpoch
  }

  private static func backingMatches(
    _ memoryBacking: KMetalMemoryBacking, allocation backing: GpuBacking
  ) -> Bool {
    switch backing {
    case .system: return memoryBacking == .system
    case .deviceLocal: return memoryBacking == .deviceLocal
    }
  }

  /// Validate that a memory-accountant ticket is the exact unique allocation
  /// the kernel sharing registry is aliasing. The accountant's adapter/epoch
  /// facts, charged process, backing class, byte count and protectedness all
  /// come from trusted state; equality of the allocation number alone is not
  /// enough because object identifiers are evidence only inside one epoch.
  private static func memoryMatches(
    _ ticket: KMetalMemoryAllocationTicket,
    memory: borrowing KMetalMemoryAccountant,
    allocation: borrowing GpuAllocation,
    proof: GpuResourceProof,
    kernelContext: GpuContextProof
  ) -> Bool {
    guard memory.adapter == kernelContext.adapter,
      memory.epoch == kernelContext.slotEpoch,
      let charged = allocation.chargedProcess,
      let description = memory.resolve(ticket)
    else { return false }
    return proof.allocation == allocation.id
      && description.allocation == allocation.id
      && description.process == charged.id
      && description.bytes == allocation.bytes
      && backingMatches(description.backing, allocation: allocation.backing)
      && description.protected == ((proof.usage & GpuResourceUsage.protected) != 0)
  }

  /// Export a native buffer with an explicit usage-rights subset. The proof
  /// must describe the same trusted object shape as the open KMetal buffer:
  /// one buffer, in the same live context and epoch, with the same linear
  /// byte count. The KMetal table contributes its open-object proof; the
  /// sharing registry contributes charge owner, backing composition and the
  /// source operation ceiling. `memoryAllocation` must be the accountant's
  /// exact ticket for the same charged allocation; the export begins an
  /// alias there, never a second charge, and the returned pair must be
  /// retired through `retireExportedBuffer`. Protectedness is an attribute
  /// of the memory, not a right that can be narrowed or added in transit, so
  /// the requested export mask must preserve that bit exactly. Neither half
  /// is trusted by itself.
  public static func exportBuffer(
    _ buffer: KMetalBuffer,
    proof: GpuResourceProof,
    allocation: borrowing GpuAllocation,
    kernelContext: GpuContextProof,
    context: borrowing KMetalContext,
    buffers: borrowing KMetalBufferTable,
    shares: inout GpuShareRegistry,
    memoryAllocation: KMetalMemoryAllocationTicket,
    memory: inout KMetalMemoryAccountant,
    usage requestedUsage: UInt64
  ) -> KMetalExportedBuffer? {
    guard contextsMatch(kernel: kernelContext, contract: context),
      proofMatches(proof, context: kernelContext), !proof.texture,
      memoryMatches(
        memoryAllocation, memory: memory, allocation: allocation,
        proof: proof, kernelContext: kernelContext),
      (requestedUsage & GpuResourceUsage.protected) == (proof.usage & GpuResourceUsage.protected),
      let description = buffers.resolve(buffer, context: context),
      description.binding == proof.resource, description.bytes == proof.bytes,
      let memoryAlias = memory.beginAlias(memoryAllocation)
    else { return nil }
    guard let export = shares.export(proof, allocation: allocation, usage: requestedUsage)
    else {
      _ = memory.endAlias(memoryAlias)
      return nil
    }
    return KMetalExportedBuffer(ticket: export, memoryAlias: memoryAlias)
  }

  /// Export a native texture with an explicit usage-rights subset. Every
  /// metadata fact the recipient will rely on is compared before the export
  /// capability is produced; a same-size texture with different format,
  /// layout, compression, sample or mip shape is not the exported object. As
  /// with a buffer export, `memoryAllocation` is revalidated as the exact
  /// charged allocation and the returned pair carries the memory-pressure
  /// alias that must retire with the export capability. The requested mask
  /// must preserve protectedness exactly rather than stripping or adding it.
  public static func exportTexture(
    _ texture: KMetalTexture,
    proof: GpuResourceProof,
    allocation: borrowing GpuAllocation,
    kernelContext: GpuContextProof,
    context: borrowing KMetalContext,
    textures: borrowing KMetalTextureTable,
    shares: inout GpuShareRegistry,
    memoryAllocation: KMetalMemoryAllocationTicket,
    memory: inout KMetalMemoryAccountant,
    usage requestedUsage: UInt64
  ) -> KMetalExportedTexture? {
    guard contextsMatch(kernel: kernelContext, contract: context),
      proofMatches(proof, context: kernelContext), proof.texture,
      memoryMatches(
        memoryAllocation, memory: memory, allocation: allocation,
        proof: proof, kernelContext: kernelContext),
      (requestedUsage & GpuResourceUsage.protected) == (proof.usage & GpuResourceUsage.protected),
      let description = textures.resolve(texture, context: context),
      description.binding == proof.resource,
      description.width == proof.width, description.height == proof.height,
      description.depth == proof.depth, description.layers == proof.layers,
      description.mipLevels == proof.mipLevels,
      description.sampleCount == proof.sampleCount,
      description.format == proof.format, description.layout == proof.layout,
      description.compression == proof.compression,
      description.usage == proof.usage,
      let memoryAlias = memory.beginAlias(memoryAllocation)
    else { return nil }
    guard let export = shares.export(proof, allocation: allocation, usage: requestedUsage)
    else {
      _ = memory.endAlias(memoryAlias)
      return nil
    }
    return KMetalExportedTexture(ticket: export, memoryAlias: memoryAlias)
  }

  /// Import a buffer into a recipient context and publish it only with its
  /// device translation already installed. `access` is the recipient
  /// translation's exact device access; `installTranslation` is the family
  /// validation/install operation for the whole GPU-address composition. It
  /// receives the sharing proof as well as the translation so it can reject a
  /// backing, direction or epoch mismatch rather than trusting the numeric
  /// binding. `memoryAllocation` is revalidated as the same unique charged
  /// allocation before the import begins its no-extra-charge memory alias. A
  /// refusal rolls back the unallocated address (inside the table), the
  /// never-visible sharing alias and that memory alias together.
  public static func importBuffer(
    _ export: KMetalExportedBuffer,
    kernelContext: GpuContextProof,
    context: borrowing KMetalContext,
    allocation: borrowing GpuAllocation,
    usage requestedUsage: UInt64,
    operations requestedOperations: UInt64,
    access: UInt64,
    client: borrowing ProcessExecution,
    tree: borrowing JobTree,
    shares: inout GpuShareRegistry,
    memoryAllocation: KMetalMemoryAllocationTicket,
    memory: inout KMetalMemoryAccountant,
    buffers: inout KMetalBufferTable,
    space: inout KMetalAddressAllocator,
    installTranslation: (KMetalBufferTranslation, GpuResourceProof) -> Bool
  ) -> KMetalImportedBuffer? {
    guard contextsMatch(kernel: kernelContext, contract: context),
      let proof = shares.importShared(
        export.ticket, context: kernelContext, allocation: allocation,
        usage: requestedUsage, operations: requestedOperations,
        client: client, tree: tree)
    else { return nil }
    guard !proof.texture,
      memoryMatches(
        memoryAllocation, memory: memory, allocation: allocation,
        proof: proof, kernelContext: kernelContext)
    else {
      _ = shares.removeImport(proof.resource, referencesDrained: { true })
      return nil
    }
    guard let memoryAlias = memory.beginAlias(memoryAllocation) else {
      _ = shares.removeImport(proof.resource, referencesDrained: { true })
      return nil
    }

    guard let object = buffers.create(
      context: context, space: &space, binding: proof.resource,
      bytes: proof.bytes, access: access,
      installTranslation: { translation in
        translation.binding == proof.resource && installTranslation(translation, proof)
      })
    else {
      _ = memory.endAlias(memoryAlias)
      _ = shares.removeImport(proof.resource, referencesDrained: { true })
      return nil
    }
    return KMetalImportedBuffer(
      object: object, alias: proof.resource, memoryAlias: memoryAlias)
  }

  /// Import a texture into a recipient context and publish it only with the
  /// exact exported shape admitted by the family. Shape is copied from the
  /// sharing proof rather than restated by the recipient or caller, so an
  /// import cannot widen dimensions, alter compression or weaken usage
  /// metadata while keeping the same allocation alias.
  public static func importTexture(
    _ export: KMetalExportedTexture,
    kernelContext: GpuContextProof,
    context: borrowing KMetalContext,
    allocation: borrowing GpuAllocation,
    usage requestedUsage: UInt64,
    operations requestedOperations: UInt64,
    client: borrowing ProcessExecution,
    tree: borrowing JobTree,
    shares: inout GpuShareRegistry,
    memoryAllocation: KMetalMemoryAllocationTicket,
    memory: inout KMetalMemoryAccountant,
    textures: inout KMetalTextureTable,
    installTexture: (KMetalTextureAdmission, GpuResourceProof) -> Bool
  ) -> KMetalImportedTexture? {
    guard contextsMatch(kernel: kernelContext, contract: context),
      let proof = shares.importShared(
        export.ticket, context: kernelContext, allocation: allocation,
        usage: requestedUsage, operations: requestedOperations,
        client: client, tree: tree)
    else { return nil }
    guard proof.texture,
      memoryMatches(
        memoryAllocation, memory: memory, allocation: allocation,
        proof: proof, kernelContext: kernelContext)
    else {
      _ = shares.removeImport(proof.resource, referencesDrained: { true })
      return nil
    }
    guard let memoryAlias = memory.beginAlias(memoryAllocation) else {
      _ = shares.removeImport(proof.resource, referencesDrained: { true })
      return nil
    }

    guard let object = textures.create(
      context: context, binding: proof.resource,
      width: proof.width, height: proof.height, depth: proof.depth,
      layers: proof.layers, mipLevels: proof.mipLevels,
      sampleCount: proof.sampleCount, format: proof.format,
      layout: proof.layout, compression: proof.compression,
      usage: requestedUsage,
      admit: { admission in
        admission.binding == proof.resource && admission.usage == proof.usage
          && installTexture(admission, proof)
      })
    else {
      _ = memory.endAlias(memoryAlias)
      _ = shares.removeImport(proof.resource, referencesDrained: { true })
      return nil
    }
    return KMetalImportedTexture(
      object: object, alias: proof.resource, memoryAlias: memoryAlias)
  }

  /// Resolve an imported buffer for one validation use with current kernel
  /// entitlement authority. The KMetal table proves that the object is open
  /// in this exact context; the sharing registry then proves that the binding
  /// is still the same live alias, that the usage and operation rights are
  /// present, and that the recipient's executable/job intersection still
  /// grants those operation classes. The two proofs must agree on shape.
  public static func proof(
    forBuffer buffer: KMetalBuffer,
    context: borrowing KMetalContext,
    kernelContext: GpuContextProof,
    usage requiredUsage: UInt64,
    operations requiredOperations: UInt64,
    client: borrowing ProcessExecution,
    tree: borrowing JobTree,
    buffers: borrowing KMetalBufferTable,
    shares: borrowing GpuShareRegistry
  ) -> GpuResourceProof? {
    guard contextsMatch(kernel: kernelContext, contract: context),
      let description = buffers.resolve(buffer, context: context),
      let proof = shares.proof(
        forImport: description.binding, context: kernelContext,
        usage: requiredUsage, operations: requiredOperations,
        client: client, tree: tree),
      !proof.texture, proof.bytes == description.bytes
    else { return nil }
    return proof
  }

  /// Resolve an imported texture for one validation use. Texture metadata is
  /// compared again because format, compression, dimensions and usage are
  /// semantic authority rather than interchangeable bytes of one allocation.
  public static func proof(
    forTexture texture: KMetalTexture,
    context: borrowing KMetalContext,
    kernelContext: GpuContextProof,
    usage requiredUsage: UInt64,
    operations requiredOperations: UInt64,
    client: borrowing ProcessExecution,
    tree: borrowing JobTree,
    textures: borrowing KMetalTextureTable,
    shares: borrowing GpuShareRegistry
  ) -> GpuResourceProof? {
    guard contextsMatch(kernel: kernelContext, contract: context),
      let description = textures.resolve(texture, context: context),
      let proof = shares.proof(
        forImport: description.binding, context: kernelContext,
        usage: requiredUsage, operations: requiredOperations,
        client: client, tree: tree),
      proof.texture,
      description.width == proof.width, description.height == proof.height,
      description.depth == proof.depth, description.layers == proof.layers,
      description.mipLevels == proof.mipLevels,
      description.sampleCount == proof.sampleCount,
      description.format == proof.format, description.layout == proof.layout,
      description.compression == proof.compression
    else { return nil }
    return proof
  }

  /// Retire a buffer export capability and its memory-pressure alias as one
  /// serialized composition step. Both exact generations are validated before
  /// either registry mutates; a stale or double-retired pair changes nothing.
  /// Closing the export does not revoke imports already made from it.
  public static func retireExportedBuffer(
    _ exported: KMetalExportedBuffer,
    shares: inout GpuShareRegistry,
    memory: inout KMetalMemoryAccountant
  ) -> Bool {
    guard shares.containsExport(exported.ticket), memory.contains(exported.memoryAlias),
      shares.removeExport(exported.ticket)
    else { return false }
    return memory.endAlias(exported.memoryAlias)
  }

  /// Retire a texture export capability and its memory-pressure alias as one
  /// serialized composition step.
  public static func retireExportedTexture(
    _ exported: KMetalExportedTexture,
    shares: inout GpuShareRegistry,
    memory: inout KMetalMemoryAccountant
  ) -> Bool {
    guard shares.containsExport(exported.ticket), memory.contains(exported.memoryAlias),
      shares.removeExport(exported.ticket)
    else { return false }
    return memory.endAlias(exported.memoryAlias)
  }

  /// Retire an imported buffer alias after the KMetal table has released the
  /// object memory. The alias deliberately outlives a closed client reference
  /// until that release: command, CPU-mapping, DMA, translation and scanout
  /// drains are exactly the references that make the release asynchronous.
  /// `referencesDrained` is the family's positive evidence for any sharing
  /// references outside the object table. No process charge is refunded here;
  /// the unique allocation keeps one charge under its owner's lifetime. The
  /// sharing alias and memory-pressure alias are exact generations of the
  /// same import and are validated before either one is removed.
  public static func retireImportedBuffer(
    _ imported: KMetalImportedBuffer,
    buffers: borrowing KMetalBufferTable,
    shares: inout GpuShareRegistry,
    memory: inout KMetalMemoryAccountant,
    referencesDrained: () -> Bool
  ) -> Bool {
    guard !buffers.holds(imported.object), shares.containsImport(imported.alias),
      memory.contains(imported.memoryAlias)
    else { return false }
    guard shares.removeImport(imported.alias, referencesDrained: referencesDrained)
    else { return false }
    return memory.endAlias(imported.memoryAlias)
  }

  /// Retire an imported texture alias after texture-object destruction has
  /// fully drained. As with buffers, the sharing alias is never the mechanism
  /// that revokes in-flight memory; it leaves only after the object table no
  /// longer holds the texture and the caller proves independent references
  /// are gone.
  public static func retireImportedTexture(
    _ imported: KMetalImportedTexture,
    textures: borrowing KMetalTextureTable,
    shares: inout GpuShareRegistry,
    memory: inout KMetalMemoryAccountant,
    referencesDrained: () -> Bool
  ) -> Bool {
    guard !textures.holds(imported.object), shares.containsImport(imported.alias),
      memory.contains(imported.memoryAlias)
    else { return false }
    guard shares.removeImport(imported.alias, referencesDrained: referencesDrained)
    else { return false }
    return memory.endAlias(imported.memoryAlias)
  }
}
