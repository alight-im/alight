#if canImport(Metal)
  import Metal
  import TvGpuGuest

  /// Trusted retained-source proof resolved in one authenticated Mosaic
  /// context. The resolver owns liveness and read retention for the duration
  /// of the copy; this proof lets the device reject a texture returned for
  /// the wrong local image, client, context or device epoch even when its
  /// Metal properties otherwise match.
  public struct MosaicMetalSourceGrant {
    public let image: UInt64
    public let client: UInt64
    public let context: UInt64
    public let epoch: UInt64
    public let texture: any MTLTexture

    public init?(
      image: UInt64, client: UInt64, context: UInt64, epoch: UInt64,
      texture: any MTLTexture
    ) {
      guard image != 0, client != 0, context != 0, epoch != 0 else { return nil }
      self.image = image
      self.client = client
      self.context = context
      self.epoch = epoch
      self.texture = texture
    }

    func binds(image: UInt64, grant: MosaicGrant) -> Bool {
      self.image == image && client == grant.client && context == grant.context
        && epoch == grant.epoch
    }
  }

  /// Device-side implementation for a user-mode Metal provider. One instance
  /// per preauthorized surface; call on its serialized driver queue. The
  /// compositor retains exclusive scanout ownership until it returns release.
  public final class MetalSurfaceDevice {
    /// The trusted registration this device was constructed for. Internal so
    /// the ring-attached device lane can prove endpoint negotiation binding;
    /// it is registration metadata, never parsed wire bytes.
    var grant: MosaicGrant
    private let queue: any MTLCommandQueue
    private var target: any MTLTexture
    /// Registered memory backing of the target, when the target is a
    /// `MosaicMetalMemoryImage`. Completion is written back before the lane
    /// may publish the rendered receipt.
    private var memoryImage: MosaicMetalMemoryImage?
    private var issued: UInt64 = 0, submitted: MetalSurfaceCommand?, buffer: (any MTLCommandBuffer)?
    private var delivered = false, retired = false, composing = false
    /// Terminal execution state of this registration. Internal to the module
    /// so the ring lane treats revocation or GPU failure as quarantine rather
    /// than admitting later ring bytes into a dead device.
    var isRetired: Bool { retired }
    public init?(
      grant: MosaicGrant, queue: any MTLCommandQueue, target: any MTLTexture,
      memoryImage: MosaicMetalMemoryImage? = nil
    ) {
      if let memoryImage, memoryImage.texture !== target { return nil }
      guard Self.compatible(target, grant, queue.device), target.usage.contains(.renderTarget),
        !target.isFramebufferOnly
      else { return nil }
      self.grant = grant
      self.queue = queue
      self.target = target
      self.memoryImage = memoryImage
    }
    /// Bind execution to a fresh surface registration of this lane's client,
    /// context, compositor and device epoch. The old registration must have
    /// no submitted, rendered-but-unreleased or compositor-copy state left:
    /// wire receipts carry no registration generation, so rebinding earlier
    /// could make old and new surface evidence indistinguishable. The
    /// monotonic `issued` serial state deliberately survives the rebind.
    @discardableResult
    public func rebind(
      grant newGrant: MosaicGrant, target newTarget: any MTLTexture,
      memoryImage newMemoryImage: MosaicMetalMemoryImage? = nil
    ) -> Bool {
      if let newMemoryImage, newMemoryImage.texture !== newTarget { return false }
      guard !retired, submitted == nil, !delivered, !composing,
        newGrant.client == grant.client, newGrant.context == grant.context,
        newGrant.compositor == grant.compositor, newGrant.epoch == grant.epoch,
        Self.compatible(newTarget, newGrant, queue.device),
        newTarget.usage.contains(.renderTarget), !newTarget.isFramebufferOnly
      else { return false }
      grant = newGrant
      target = newTarget
      memoryImage = newMemoryImage
      return true
    }

    private static func compatible(_ t: any MTLTexture, _ g: MosaicGrant, _ device: any MTLDevice)
      -> Bool
    {
      t.device.registryID == device.registryID && t.textureType == .type2D
        && t.pixelFormat == .bgra8Unorm && t.sampleCount == 1 && t.width == Int(g.width)
        && t.height == Int(g.height) && t.storageMode != .memoryless
    }

    /// A blit source is GPU-read in this limited profile, never rendered
    /// into. Requiring its texture to carry render-target usage would reject
    /// a valid read-only image even though the destination must remain
    /// renderable for clear.
    private static func compatibleSource(
      _ t: any MTLTexture, _ g: MosaicGrant, _ device: any MTLDevice
    ) -> Bool {
      compatible(t, g, device) && !t.isFramebufferOnly
    }

    /// `executionClock` is the trusted execution clock in the frame deadline's
    /// domain. It is sampled before command-buffer creation, before encoder
    /// creation and again immediately before commit: at or after the deadline
    /// no Metal execution is admitted and no lane state changes. `resolveRead` is the
    /// registry's retained-source lookup for this exact
    /// authenticated context. The proof must bind the same wire-local image,
    /// client, context and live epoch; the texture itself is then checked for
    /// readability, exact profile geometry and object non-identity. The
    /// resolver remains responsible for proving distinct underlying backing
    /// when separate texture objects or views can share storage. No shader,
    /// user pointer, or unverified pipeline
    /// crosses this interface. The buffer is read only for the duration of
    /// this call; accepting it by reference keeps the ring-attached lane's
    /// consumption path free of a per-command heap copy. Metal objects created
    /// by admission itself remain the execution cost the deadline checks bound.
    public func submit(
      buffer bytes: UnsafeRawBufferPointer, by client: UInt64, executionClock: () -> UInt64,
      resolveRead: (UInt64) -> MosaicMetalSourceGrant?
    ) -> MosaicSubmission {
      guard !retired, submitted == nil, client == grant.client,
        let c = MetalSurfaceCommand(buffer: bytes, grant: grant), c.serial > issued,
        executionClock() < c.deadline,
        let b = queue.makeCommandBuffer()
      else { return .notSubmitted }
      switch c.operation {
      case .clear(let value):
        func channel(_ shift: Int) -> Double { Double((value >> shift) & 255) / 255 }
        let pass = MTLRenderPassDescriptor()
        let color = pass.colorAttachments[0]!
        color.texture = target
        color.loadAction = .clear
        color.storeAction = .store
        color.clearColor = MTLClearColorMake(channel(16), channel(8), channel(0), channel(24))
        guard executionClock() < c.deadline,
          let e = b.makeRenderCommandEncoder(descriptor: pass)
        else { return .notSubmitted }
        e.endEncoding()
      case .blit(let id):
        guard let source = resolveRead(id), source.binds(image: id, grant: grant),
          Self.compatibleSource(source.texture, grant, queue.device),
          source.texture !== target,
          executionClock() < c.deadline,
          let e = b.makeBlitCommandEncoder()
        else { return .notSubmitted }
        e.copy(
          from: source.texture, sourceSlice: 0, sourceLevel: 0, sourceOrigin: .init(x: 0, y: 0, z: 0),
          sourceSize: .init(width: target.width, height: target.height, depth: 1),
          to: target, destinationSlice: 0, destinationLevel: 0,
          destinationOrigin: .init(x: 0, y: 0, z: 0))
        e.endEncoding()
      }
      guard executionClock() < c.deadline else { return .notSubmitted }
      b.commit()
      issued = c.serial
      submitted = c
      buffer = b
      delivered = false
      return .accepted
    }

    /// Array convenience over `submit(buffer:by:executionClock:resolveRead:)`
    /// for hosted callers whose command already exists as a Swift value.
    public func submit(
      bytes: [UInt8], by client: UInt64, executionClock: () -> UInt64,
      resolveRead: (UInt64) -> MosaicMetalSourceGrant?
    ) -> MosaicSubmission {
      bytes.withUnsafeBytes {
        submit(
          buffer: $0, by: client, executionClock: executionClock, resolveRead: resolveRead)
      }
    }

    /// Called from the driver completion loop. A scheduled buffer is not a
    /// completion and must not signal the exported timeline.
    public func poll() -> MosaicReceipt? {
      guard !retired, !delivered, let command = submitted, let b = buffer else { return nil }
      switch b.status {
      case .completed:
        // Registered memory is part of the frame's observable completion.
        // A staged target becomes CPU-visible before its receipt exists;
        // direct backing has nothing to copy and synchronizes at the same
        // command-buffer boundary.
        memoryImage?.synchronizeCompletedTarget()
        delivered = true
        return MosaicReceipt(.rendered, command: command)
      case .error:
        retired = true
        return MosaicReceipt(.failed, command: command)
      default: return nil
      }
    }
    public func release(by compositor: UInt64, epoch: UInt64, serial: UInt64) -> MosaicReceipt? {
      guard !retired, !composing, delivered, compositor == grant.compositor, let c = submitted,
        epoch == c.epoch, serial == c.serial
      else { return nil }
      buffer = nil
      submitted = nil
      delivered = false
      return MosaicReceipt(.released, command: c)
    }
    public func revoke() { retired = true }

    func sample(by compositor: UInt64, command: MetalSurfaceCommand) -> (
      MosaicGrant, any MTLTexture
    )? {
      guard !composing, !retired, delivered, compositor == grant.compositor, submitted == command
      else { return nil }
      return (grant, target)
    }
    func holdForCopy() { composing = true }
    func endCopy() { composing = false }
  }
#endif
