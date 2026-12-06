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
  /// The imported alias ticket and the buffer's local object binding.
  public let alias: UInt64

  internal init(object: KMetalBuffer, alias: UInt64) {
    self.object = object
    self.alias = alias
  }
}

/// A texture object admitted in a recipient context from an explicit-rights
/// export. Its local object binding is `alias`, so command evidence continues
/// to name the kernel sharing lifetime rather than a client numerical ID.
public struct KMetalImportedTexture: Equatable {
  public let object: KMetalTexture
  /// The imported alias ticket and the texture's local object binding.
  public let alias: UInt64

  internal init(object: KMetalTexture, alias: UInt64) {
    self.object = object
    self.alias = alias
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

  /// Export a native buffer with an explicit usage-rights subset. The proof
  /// must describe the same trusted object shape as the open KMetal buffer:
  /// one buffer, in the same live context and epoch, with the same linear
  /// byte count. The KMetal table contributes its open-object proof; the
  /// sharing registry contributes charge owner, backing composition and the
  /// source operation ceiling. Neither half is trusted by itself.
  public static func exportBuffer(
    _ buffer: KMetalBuffer,
    proof: GpuResourceProof,
    allocation: borrowing GpuAllocation,
    kernelContext: GpuContextProof,
    context: borrowing KMetalContext,
    buffers: borrowing KMetalBufferTable,
    shares: inout GpuShareRegistry,
    usage requestedUsage: UInt64
  ) -> UInt64? {
    guard contextsMatch(kernel: kernelContext, contract: context),
      proofMatches(proof, context: kernelContext), !proof.texture,
      let description = buffers.resolve(buffer, context: context),
      description.binding == proof.resource, description.bytes == proof.bytes
    else { return nil }
    return shares.export(proof, allocation: allocation, usage: requestedUsage)
  }

  /// Export a native texture with an explicit usage-rights subset. Every
  /// metadata fact the recipient will rely on is compared before the export
  /// capability is produced; a same-size texture with different format,
  /// layout, compression, sample or mip shape is not the exported object.
  public static func exportTexture(
    _ texture: KMetalTexture,
    proof: GpuResourceProof,
    allocation: borrowing GpuAllocation,
    kernelContext: GpuContextProof,
    context: borrowing KMetalContext,
    textures: borrowing KMetalTextureTable,
    shares: inout GpuShareRegistry,
    usage requestedUsage: UInt64
  ) -> UInt64? {
    guard contextsMatch(kernel: kernelContext, contract: context),
      proofMatches(proof, context: kernelContext), proof.texture,
      let description = textures.resolve(texture, context: context),
      description.binding == proof.resource,
      description.width == proof.width, description.height == proof.height,
      description.depth == proof.depth, description.layers == proof.layers,
      description.mipLevels == proof.mipLevels,
      description.sampleCount == proof.sampleCount,
      description.format == proof.format, description.layout == proof.layout,
      description.compression == proof.compression,
      description.usage == proof.usage
    else { return nil }
    return shares.export(proof, allocation: allocation, usage: requestedUsage)
  }

  /// Import a buffer into a recipient context and publish it only with its
  /// device translation already installed. `access` is the recipient
  /// translation's exact device access; `installTranslation` is the family
  /// validation/install operation for the whole GPU-address composition. It
  /// receives the sharing proof as well as the translation so it can reject a
  /// backing, direction or epoch mismatch rather than trusting the numeric
  /// binding. A refusal rolls back both the unallocated address (inside the
  /// table) and the never-visible sharing alias (here).
  public static func importBuffer(
    _ exportTicket: UInt64,
    kernelContext: GpuContextProof,
    context: borrowing KMetalContext,
    allocation: borrowing GpuAllocation,
    usage requestedUsage: UInt64,
    operations requestedOperations: UInt64,
    access: UInt64,
    client: borrowing ProcessExecution,
    tree: borrowing JobTree,
    shares: inout GpuShareRegistry,
    buffers: inout KMetalBufferTable,
    space: inout KMetalAddressAllocator,
    installTranslation: (KMetalBufferTranslation, GpuResourceProof) -> Bool
  ) -> KMetalImportedBuffer? {
    guard contextsMatch(kernel: kernelContext, contract: context),
      let proof = shares.importShared(
        exportTicket, context: kernelContext, allocation: allocation,
        usage: requestedUsage, operations: requestedOperations,
        client: client, tree: tree)
    else { return nil }
    guard !proof.texture else {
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
      _ = shares.removeImport(proof.resource, referencesDrained: { true })
      return nil
    }
    return KMetalImportedBuffer(object: object, alias: proof.resource)
  }

  /// Import a texture into a recipient context and publish it only with the
  /// exact exported shape admitted by the family. Shape is copied from the
  /// sharing proof rather than restated by the recipient or caller, so an
  /// import cannot widen dimensions, alter compression or weaken usage
  /// metadata while keeping the same allocation alias.
  public static func importTexture(
    _ exportTicket: UInt64,
    kernelContext: GpuContextProof,
    context: borrowing KMetalContext,
    allocation: borrowing GpuAllocation,
    usage requestedUsage: UInt64,
    operations requestedOperations: UInt64,
    client: borrowing ProcessExecution,
    tree: borrowing JobTree,
    shares: inout GpuShareRegistry,
    textures: inout KMetalTextureTable,
    installTexture: (KMetalTextureAdmission, GpuResourceProof) -> Bool
  ) -> KMetalImportedTexture? {
    guard contextsMatch(kernel: kernelContext, contract: context),
      let proof = shares.importShared(
        exportTicket, context: kernelContext, allocation: allocation,
        usage: requestedUsage, operations: requestedOperations,
        client: client, tree: tree)
    else { return nil }
    guard proof.texture else {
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
      _ = shares.removeImport(proof.resource, referencesDrained: { true })
      return nil
    }
    return KMetalImportedTexture(object: object, alias: proof.resource)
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

  /// Retire an imported buffer alias after the KMetal table has released the
  /// object memory. The alias deliberately outlives a closed client reference
  /// until that release: command, CPU-mapping, DMA, translation and scanout
  /// drains are exactly the references that make the release asynchronous.
  /// `referencesDrained` is the family's positive evidence for any sharing
  /// references outside the object table. No process charge is refunded here;
  /// the unique allocation keeps one charge under its owner's lifetime.
  public static func retireImportedBuffer(
    _ imported: KMetalImportedBuffer,
    buffers: borrowing KMetalBufferTable,
    shares: inout GpuShareRegistry,
    referencesDrained: () -> Bool
  ) -> Bool {
    guard !buffers.holds(imported.object) else { return false }
    return shares.removeImport(imported.alias, referencesDrained: referencesDrained)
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
    referencesDrained: () -> Bool
  ) -> Bool {
    guard !textures.holds(imported.object) else { return false }
    return shares.removeImport(imported.alias, referencesDrained: referencesDrained)
  }
}
