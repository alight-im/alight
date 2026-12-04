/// Caller-owned linear BGRA8 pixels. The memory is exact backing, not a copy;
/// its owner retains it for the whole device or compositor generation.
public struct TvGpuSoftwareImage {
  public let bytes: UnsafeMutableRawBufferPointer
  public let width: UInt32
  public let height: UInt32

  public static func byteCount(width: UInt32, height: UInt32) -> Int? {
    guard width != 0, height != 0, width <= 16_384, height <= 16_384 else { return nil }
    return Int(width) * Int(height) * 4
  }

  public init?(bytes: UnsafeMutableRawBufferPointer, width: UInt32, height: UInt32) {
    guard let count = Self.byteCount(width: width, height: height), bytes.count == count,
      bytes.baseAddress != nil
    else { return nil }
    self.bytes = bytes
    self.width = width
    self.height = height
  }

  public var readOnly: UnsafeRawBufferPointer { UnsafeRawBufferPointer(bytes) }

  static func overlaps(_ first: UnsafeRawBufferPointer, _ second: UnsafeRawBufferPointer) -> Bool {
    guard let a = first.baseAddress, let b = second.baseAddress else { return true }
    let ab = UInt(bitPattern: a)
    let bb = UInt(bitPattern: b)
    if ab <= bb { return bb - ab < UInt(first.count) }
    return ab - bb < UInt(second.count)
  }
}

/// Trusted retained-source proof resolved in one authenticated context. The
/// driver registry returns this value only while the backing remains retained
/// and readable for the duration of device execution. The portable executor
/// still proves that the proof names the exact wire-local image and belongs to
/// the same client, authenticated context and live epoch as the destination
/// grant; the numerical image ID alone is never authority.
public struct TvGpuSoftwareSourceGrant {
  public let image: UInt64
  public let client: UInt64
  public let context: UInt64
  public let epoch: UInt64
  public let pixels: TvGpuSoftwareImage

  public init?(
    image: UInt64, client: UInt64, context: UInt64, epoch: UInt64,
    pixels: TvGpuSoftwareImage
  ) {
    guard image != 0, client != 0, context != 0, epoch != 0 else { return nil }
    self.image = image
    self.client = client
    self.context = context
    self.epoch = epoch
    self.pixels = pixels
  }

  func binds(image: UInt64, grant: MosaicGrant) -> Bool {
    self.image == image && client == grant.client && context == grant.context
      && epoch == grant.epoch
  }
}

/// A portable software execution backend for the MosaicDisplay surface
/// profile. Execution is synchronous inside the device model, but completion
/// is still reported only through `poll`; queueing never signals the exported
/// timeline. This type performs no allocation or shader execution and is the
/// reference implementation against which accelerated backends are compared.
public struct TvGpuSoftwareSurface: ~Copyable {
  /// Trusted registration to which this execution lane is currently bound.
  /// It is exposed so the transport owner can compose exactly the same grant;
  /// the wire-local surface integer alone is never authority. A clean surface
  /// replacement rebinds this value, but only through `rebind` after all old
  /// registration evidence has drained.
  public private(set) var grant: MosaicGrant
  private var target: TvGpuSoftwareImage
  private var issued: UInt64 = 0
  private var submitted: MetalSurfaceCommand?
  private var delivered = false
  private var retired = false
  private var composing = false

  public init?(grant: MosaicGrant, target: TvGpuSoftwareImage) {
    guard target.width == grant.width, target.height == grant.height else { return nil }
    self.grant = grant
    self.target = target
  }

  /// Bind the lane's execution target to a fresh surface registration of the
  /// same client, context, compositor and lane epoch. Rebinding is valid only while no
  /// frame, copy or completion of the old registration remains in the lane:
  /// the wire receipt format carries no registration generation, so an older
  /// outstanding receipt must never become ambiguous with a new registration.
  /// The lane-wide monotonic serial state deliberately survives the rebind.
  @discardableResult
  public mutating func rebind(grant newGrant: MosaicGrant, target newTarget: TvGpuSoftwareImage)
    -> Bool
  {
    guard !retired, submitted == nil, !delivered, !composing,
      newGrant.client == grant.client, newGrant.context == grant.context,
      newGrant.compositor == grant.compositor, newGrant.epoch == grant.epoch,
      newTarget.width == newGrant.width, newTarget.height == newGrant.height
    else { return false }
    grant = newGrant
    target = newTarget
    return true
  }

  private static func exactSource(
    _ source: TvGpuSoftwareSourceGrant, image: UInt64,
    grant: MosaicGrant, target: TvGpuSoftwareImage
  ) -> Bool {
    source.binds(image: image, grant: grant)
      && source.pixels.width == grant.width && source.pixels.height == grant.height
      && !TvGpuSoftwareImage.overlaps(source.pixels.readOnly, target.readOnly)
  }

  /// Consume one private copy of a command. `resolveRead` is the driver
  /// registry's retained-object lookup for this authenticated context; the ID
  /// itself is not authority. The returned proof must bind the same image,
  /// client, context and live epoch before its exact disjoint BGRA8 backing is
  /// read. `now` is the device service's trusted monotonic clock in the same
  /// domain as the work-interval deadline; at or after that deadline the frame
  /// cannot be presented safely, so it is explicit failure evidence rather
  /// than executable work. Rejection before this call's device work starts is definite
  /// non-submission. Software execution cannot produce a partial clear or
  /// copy: bytes are written only after the complete command and all backing
  /// ranges validate.
  public mutating func submit(
    buffer commandBytes: UnsafeRawBufferPointer,
    by client: UInt64, now: UInt64,
    resolveRead: (UInt64) -> TvGpuSoftwareSourceGrant?
  ) -> MosaicSubmission {
    guard !retired, submitted == nil, client == grant.client,
      let command = MetalSurfaceCommand(buffer: commandBytes, grant: grant),
      command.serial > issued, now < command.deadline
    else { return .notSubmitted }
    switch command.operation {
    case .clear(let color):
      guard let base = target.bytes.baseAddress else { return .notSubmitted }
      issued = command.serial
      submitted = command
      delivered = false
      for index in 0..<target.bytes.count {
        base.advanced(by: index).storeBytes(of: UInt8(truncatingIfNeeded: color >> (8 * (index & 3))), as: UInt8.self)
      }
    case .blit(let image):
      guard let source = resolveRead(image),
        Self.exactSource(source, image: image, grant: grant, target: target),
        let sourceBase = source.pixels.bytes.baseAddress,
        let targetBase = target.bytes.baseAddress
      else { return .notSubmitted }
      issued = command.serial
      submitted = command
      delivered = false
      targetBase.copyMemory(from: sourceBase, byteCount: target.bytes.count)
    }
    return .accepted
  }

  /// The device completion loop's first completion for exact finished work.
  /// Rendering is already complete because this backend is synchronous; the
  /// separate receipt still preserves the wire ownership transition.
  public mutating func poll() -> MosaicReceipt? {
    guard !retired, !delivered, let command = submitted else { return nil }
    delivered = true
    return MosaicReceipt(.rendered, command: command)
  }

  /// Sample a completed surface for the bound compositor. The caller must
  /// pair this with `holdForCopy` before composing and `endCopy` afterwards.
  public func sample(
    by compositor: UInt64, command: MetalSurfaceCommand
  ) -> (grant: MosaicGrant, image: TvGpuSoftwareImage)? {
    guard !retired, !composing, delivered, compositor == grant.compositor,
      submitted == command
    else { return nil }
    return (grant, target)
  }

  public mutating func holdForCopy() { composing = true }
  public mutating func endCopy() { composing = false }

  /// The compositor's completed copy releases the producer resources. This is
  /// deliberately separate from the GPU-rendered receipt.
  public mutating func release(by compositor: UInt64, epoch: UInt64, serial: UInt64) -> MosaicReceipt? {
    guard !retired, !composing, delivered, compositor == grant.compositor,
      let command = submitted, epoch == command.epoch, serial == command.serial
    else { return nil }
    submitted = nil
    delivered = false
    return MosaicReceipt(.released, command: command)
  }

  /// Exact accepted frame whose backing and scanout references must drain
  /// after failure, revocation or an indeterminate transport outcome.
  public var outstanding: MetalSurfaceCommand? { submitted }

  public mutating func revoke() { retired = true }
  public var isRetired: Bool { retired }
}

/// Exact topmost hit in a latched portable composition. Epoch is part of the
/// destination because surface IDs may be reused only across non-overlapping
/// slot epochs; input routing must never collapse them.
public struct TvGpuSoftwareHit: Equatable, Sendable {
  public let client: UInt64
  public let context: UInt64
  public let surface: UInt64
  public let epoch: UInt64
  public let x: UInt32
  public let y: UInt32

  init(
    client: UInt64, context: UInt64, surface: UInt64, epoch: UInt64, x: UInt32, y: UInt32
  ) {
    self.client = client
    self.context = context
    self.surface = surface
    self.epoch = epoch
    self.x = x
    self.y = y
  }
}

/// One validated layer in a compositor transaction. The layer storage and
/// images are caller-owned and immutable until the frame generation retires.
public struct TvGpuSoftwareLayer {
  public let grant: MosaicGrant
  public let image: UnsafeRawBufferPointer
  public let x: Int32
  public let y: Int32

  public init(grant: MosaicGrant, image: UnsafeRawBufferPointer, x: Int32, y: Int32) {
    self.grant = grant
    self.image = image
    self.x = x
    self.y = y
  }
}

/// Opaque baseline compositor for the portable backend. Admission validates
/// the complete transaction before touching the target, clears it to opaque
/// black and copies layers back-to-front with signed-coordinate clipping. A
/// composition is synchronous but still has distinct copy completion, latch
/// and retirement states so release cannot be confused with scanout.
public struct TvGpuSoftwareComposition {
  public enum Admission: Equatable {
    case admitted
    case invalidOutput
    case invalidLayer
    case duplicateSurface
    case tooManyLayers
  }

  private let compositor: UInt64
  private let layers: UnsafeBufferPointer<TvGpuSoftwareLayer>
  private let width: UInt32
  private let height: UInt32
  private var collected = false
  private var latched = false
  private var removed = false

  /// Begin composition into a backbuffer acquired through `TvGpuOutput`.
  /// The proof is compositor-local ownership evidence rather than a client
  /// capability; the managed composition still validates that it names this
  /// compositor and that the exact output image matches the acquired mode's
  /// dimensions before any byte is touched. The output manager remains the
  /// serialization point that proves the acquisition is current.
  public static func beginManaged(
    by owner: UInt64,
    output: TvGpuSoftwareImage,
    acquisition: TvGpuOutputBackbufferProof,
    layers: UnsafeBufferPointer<TvGpuSoftwareLayer>
  ) -> (Admission, TvGpuSoftwareComposition?) {
    guard acquisition.compositor == owner,
      output.width == acquisition.mode.width,
      output.height == acquisition.mode.height
    else { return (.invalidOutput, nil) }
    return begin(by: owner, output: output, layers: layers)
  }

  private static func layerValid(
    _ layer: TvGpuSoftwareLayer, owner: UInt64, output: TvGpuSoftwareImage
  ) -> Bool {
    guard layer.grant.compositor == owner, let count = TvGpuSoftwareImage.byteCount(width: layer.grant.width, height: layer.grant.height),
      layer.image.count == count, layer.image.baseAddress != nil
    else { return false }
    return !TvGpuSoftwareImage.overlaps(layer.image, output.readOnly)
  }

  /// Validate the whole frame before changing output bytes. At most 256
  /// layers keeps duplicate detection bounded by the compositor's fixed
  /// transaction shape rather than by unrelated scene history.
  public static func begin(
    by owner: UInt64,
    output: TvGpuSoftwareImage,
    layers: UnsafeBufferPointer<TvGpuSoftwareLayer>
  ) -> (Admission, TvGpuSoftwareComposition?) {
    guard owner != 0, output.bytes.baseAddress != nil else { return (.invalidOutput, nil) }
    guard layers.count <= 256 else { return (.tooManyLayers, nil) }
    for index in layers.indices {
      guard layerValid(layers[index], owner: owner, output: output) else { return (.invalidLayer, nil) }
      var prior = 0
      while prior < index {
        if layers[prior].grant.context == layers[index].grant.context,
          layers[prior].grant.surface == layers[index].grant.surface
        { return (.duplicateSurface, nil) }
        prior += 1
      }
    }
    guard let base = output.bytes.baseAddress else { return (.invalidOutput, nil) }
    for pixel in 0..<(output.bytes.count / 4) {
      let at = pixel * 4
      base.advanced(by: at).storeBytes(of: UInt8(0), as: UInt8.self)
      base.advanced(by: at + 1).storeBytes(of: UInt8(0), as: UInt8.self)
      base.advanced(by: at + 2).storeBytes(of: UInt8(0), as: UInt8.self)
      base.advanced(by: at + 3).storeBytes(of: UInt8(255), as: UInt8.self)
    }
    for layer in layers {
      let x0 = Int64(layer.x)
      let y0 = Int64(layer.y)
      let left = max(Int64(0), x0)
      let top = max(Int64(0), y0)
      let right = min(Int64(output.width), x0 + Int64(layer.grant.width))
      let bottom = min(Int64(output.height), y0 + Int64(layer.grant.height))
      if right <= left || bottom <= top { continue }
      guard let sourceBase = layer.image.baseAddress, let targetBase = output.bytes.baseAddress
      else { continue }
      var row = top
      while row < bottom {
        let sourceY = row - y0
        let sourceX = left - x0
        let sourceOffset = Int(sourceY * Int64(layer.grant.width) + sourceX) * 4
        let targetOffset = Int(row * Int64(output.width) + left) * 4
        let bytes = Int(right - left) * 4
        targetBase.advanced(by: targetOffset).copyMemory(
          from: sourceBase.advanced(by: sourceOffset), byteCount: bytes)
        row += 1
      }
    }
    return (.admitted, TvGpuSoftwareComposition(
      compositor: owner, layers: layers, width: output.width, height: output.height))
  }

  private init(
    compositor: UInt64, layers: UnsafeBufferPointer<TvGpuSoftwareLayer>, width: UInt32, height: UInt32
  ) {
    self.compositor = compositor
    self.layers = layers
    self.width = width
    self.height = height
  }

  /// The synchronous copy is already finished when begin returns; collect is
  /// still a one-shot ownership transition matching an accelerated backend's
  /// completed copy notification.
  public mutating func collect() -> Bool {
    guard !collected, !removed else { return false }
    collected = true
    return true
  }

  public mutating func latch(by owner: UInt64) -> Bool {
    guard owner == compositor, collected, !removed, !latched else { return false }
    latched = true
    return true
  }

  public mutating func retire() {
    removed = true
    latched = false
  }

  /// Hit test the latched layout in reverse z-order. The seat router must
  /// still check the live input grant before delivering the event.
  public func hit(x: UInt32, y: UInt32) -> TvGpuSoftwareHit? {
    guard latched, !removed, x < width, y < height else { return nil }
    var index = layers.count
    while index != 0 {
      index -= 1
      let layer = layers[index]
      let dx = Int64(x) - Int64(layer.x)
      let dy = Int64(y) - Int64(layer.y)
      if dx >= 0 && dy >= 0 && dx < layer.grant.width && dy < layer.grant.height {
        return TvGpuSoftwareHit(
          client: layer.grant.client, context: layer.grant.context,
          surface: layer.grant.surface, epoch: layer.grant.epoch,
          x: UInt32(dx), y: UInt32(dy))
      }
    }
    return nil
  }
}
