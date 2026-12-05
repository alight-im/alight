#if canImport(Metal)
  import Darwin
  import Metal
  import TvGpuGuest

  /// One registered linear-BGRA8 image whose canonical backing is memory owned
  /// by the hosting machine. The image exposes that backing as a Metal texture
  /// for execution and composition while preserving the memory semantics of the
  /// registration: CPU writes are uploaded before the image is used as a blit
  /// source, and completed GPU output is visible in the backing before the
  /// frame's rendered receipt may be published.
  ///
  /// When the backing satisfies Metal's page and linear-texture alignment
  /// rules the texture shares the memory directly. Otherwise a private shared
  /// texture is synchronized explicitly at the same contract boundaries. The
  /// choice is an implementation detail: registered bytes outside the tightly
  /// packed pixel extent are never touched by either form. All use belongs to
  /// the lane's serialized device-service owner; machine memory lifetime and
  /// cache policy remain the hosting machine's responsibility.
  public final class MosaicMetalMemoryImage {
    public let image: UInt64
    public let client: UInt64
    public let context: UInt64
    public let epoch: UInt64
    public let backing: UnsafeMutableRawBufferPointer
    public let width: UInt32
    public let height: UInt32
    public let pixelBytes: Int
    public let texture: any MTLTexture
    /// Whether Metal directly shares the registered bytes. This is visible
    /// only for diagnostics and tests of the synchronization policy; behavior
    /// of the registered memory is identical in either form.
    public let usesDirectBacking: Bool
    private let backingBuffer: (any MTLBuffer)?

    public init?(
      device: any MTLDevice,
      image: UInt64,
      client: UInt64,
      context: UInt64,
      epoch: UInt64,
      backing: UnsafeMutableRawBufferPointer,
      width: UInt32,
      height: UInt32
    ) {
      guard image != 0, client != 0, context != 0, epoch != 0,
        width >= 1, width <= 16_384, height >= 1, height <= 16_384,
        let pixelBytes = TvGpuSoftwareImage.byteCount(width: width, height: height),
        backing.count >= pixelBytes,
        let base = backing.baseAddress
      else { return nil }

      let rowBytes = Int(width) * 4
      let descriptor = MTLTextureDescriptor.texture2DDescriptor(
        pixelFormat: .bgra8Unorm, width: Int(width), height: Int(height), mipmapped: false)
      descriptor.usage = [.renderTarget, .shaderRead]
      descriptor.storageMode = .shared

      var texture: (any MTLTexture)?
      var backingBuffer: (any MTLBuffer)?
      let pageBytes = Int(getpagesize())
      let alignment = device.minimumLinearTextureAlignment(for: .bgra8Unorm)
      let address = UInt(UInt(bitPattern: base))
      if pageBytes > 0, alignment > 0,
        backing.count % pageBytes == 0,
        address % UInt(pageBytes) == 0,
        rowBytes % alignment == 0,
        let wrapped = device.makeBuffer(
          bytesNoCopy: base, length: backing.count, options: .storageModeShared,
          deallocator: { _, _ in })
      {
        texture = wrapped.makeTexture(descriptor: descriptor, offset: 0, bytesPerRow: rowBytes)
        if texture != nil { backingBuffer = wrapped }
      }
      let direct = texture != nil
      if texture == nil {
        texture = device.makeTexture(descriptor: descriptor)
      }
      guard let resolvedTexture = texture else { return nil }

      self.image = image
      self.client = client
      self.context = context
      self.epoch = epoch
      self.backing = backing
      self.width = width
      self.height = height
      self.pixelBytes = pixelBytes
      self.texture = resolvedTexture
      usesDirectBacking = direct
      self.backingBuffer = backingBuffer
    }

    private var backingBase: UnsafeMutableRawPointer { backing.baseAddress! }
    private var rowBytes: Int { Int(width) * 4 }
    private var region: MTLRegion { MTLRegionMake2D(0, 0, Int(width), Int(height)) }

    private static func backingOverlaps(
      _ first: UnsafeRawBufferPointer, _ second: UnsafeRawBufferPointer
    ) -> Bool {
      guard let a = first.baseAddress, let b = second.baseAddress else { return true }
      let ab = UInt(bitPattern: a)
      let bb = UInt(bitPattern: b)
      if ab <= bb { return bb - ab < UInt(first.count) }
      return ab - bb < UInt(second.count)
    }

    /// Whether the whole registered backing spans overlap. Registration
    /// padding is included because it remains machine-owned transport memory;
    /// the blit contract's source/destination disjointness is not merely a
    /// pixel-extent test.
    public func overlapsBacking(_ other: MosaicMetalMemoryImage) -> Bool {
      Self.backingOverlaps(UnsafeRawBufferPointer(backing), UnsafeRawBufferPointer(other.backing))
    }

    /// Publish the backing's current tightly packed pixels to the Metal
    /// texture for one blit-source use. Direct backing needs no copy: shared
    /// memory is already coherent at the command-buffer boundary. The caller
    /// remains responsible for proving backing disjointness from the blit
    /// destination before using the returned proof.
    public func sourceGrant() -> MosaicMetalSourceGrant? {
      if !usesDirectBacking {
        texture.replace(
          region: region, mipmapLevel: 0, withBytes: backingBase, bytesPerRow: rowBytes)
      }
      return MosaicMetalSourceGrant(
        image: image, client: client, context: context, epoch: epoch, texture: texture)
    }

    /// Source proof for a blit into `destination`, refused when the two whole
    /// registered backing spans overlap. The image/context/epoch binding inside
    /// the proof is still checked again by `MetalSurfaceDevice` at admission.
    public func sourceGrant(destination: MosaicMetalMemoryImage) -> MosaicMetalSourceGrant? {
      guard !overlapsBacking(destination) else { return nil }
      return sourceGrant()
    }

    /// Make the completed target frame visible in the registered backing.
    /// This belongs inside the device lane's completion path, after Metal
    /// reports the command buffer complete and before the rendered receipt is
    /// release-published. Only the tightly packed pixel extent is written;
    /// registration padding is transport memory but not image pixels.
    public func synchronizeCompletedTarget() {
      guard !usesDirectBacking else { return }
      texture.getBytes(
        backingBase, bytesPerRow: rowBytes, from: region, mipmapLevel: 0)
    }
  }
#endif
