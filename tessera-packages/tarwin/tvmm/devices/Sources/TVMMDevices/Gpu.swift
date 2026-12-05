/// virtio-gpu device model (virtio 1.3 section 5.7), device ID 16. This is
/// the exact 2D control/cursor queue profile: no virgl, context, blob,
/// UUID, EDID or shared-memory feature is offered, so capsets are absent and
/// every command is synchronous. Cursor commands use ordinary controller-
/// owned 64×64 image resources and the same response/fence rules as control
/// commands.
public struct VirtioGpuRect: Equatable, Sendable {
  public var x: UInt32
  public var y: UInt32
  public var width: UInt32
  public var height: UInt32

  public init(x: UInt32, y: UInt32, width: UInt32, height: UInt32) {
    self.x = x
    self.y = y
    self.width = width
    self.height = height
  }
}

public struct VirtioGpuScanout: Equatable, Sendable {
  public var width: UInt32
  public var height: UInt32
  /// The host display-service surface. It is never exposed on the virtio wire.
  public var surface: UInt64

  public init(width: UInt32, height: UInt32, surface: UInt64) {
    self.width = width
    self.height = height
    self.surface = surface
  }
}

public struct VirtioGpuImageResource: Equatable, Sendable {
  public let id: UInt32
  /// The host display-service image handle. It is never exposed on the wire.
  public let image: UInt64
  public let width: UInt32
  public let height: UInt32
  public internal(set) var backingToken: UInt64
  public internal(set) var backingBytes: UInt64

  public init(
    id: UInt32, image: UInt64, width: UInt32, height: UInt32,
    backingToken: UInt64 = 0, backingBytes: UInt64 = 0
  ) {
    self.id = id
    self.image = image
    self.width = width
    self.height = height
    self.backingToken = backingToken
    self.backingBytes = backingBytes
  }
}

/// One memory entry of RESOURCE_ATTACH_BACKING. Unlike a descriptor segment
/// this is not queue memory: ownership remains with the guest, while the
/// display service holds a pin until DETACH, resource destruction or reset.
public struct VirtioGpuBackingSpan: Equatable, Sendable {
  public var address: UInt64
  public var length: UInt64

  public init(address: UInt64, length: UInt64) {
    self.address = address
    self.length = length
  }
}

public enum VirtioGpuBackingPinAnswer: Equatable, Sendable {
  case pinned(UInt64)
  /// An entry is not a complete guest-memory span. This is a malformed
  /// command, not resource exhaustion.
  case invalid
  /// The memory is valid but the scoped display service cannot pin it now.
  case exhausted
}

/// The VM-scoped display service behind one GPU. Every operation is
/// serialized, synchronous and atomic: false means nothing committed. Host
/// image handles, backing tokens and surface handles never appear on the
/// virtio wire. `gpuResetDisplay` is total by contract because virtio reset
/// has no failure channel: it drops every image, backing pin, scanout and
/// cursor state belonging to this device generation before returning.
public protocol VirtioGpuBackend: Sendable {
  func gpuAllocateImage(format: UInt32, width: UInt32, height: UInt32) -> UInt64
  func gpuDestroyImage(_ image: UInt64) -> Bool
  func gpuPinImageBacking(_ spans: [VirtioGpuBackingSpan]) -> VirtioGpuBackingPinAnswer
  func gpuUnpinImageBacking(_ token: UInt64)
  func gpuTransferToImage(
    _ image: UInt64, backing: UInt64, offset: UInt64, rect: VirtioGpuRect
  ) -> Bool
  func gpuFlushImage(_ image: UInt64, rect: VirtioGpuRect) -> Bool
  func gpuSetScanout(_ surface: UInt64, image: UInt64, rect: VirtioGpuRect) -> Bool
  func gpuUpdateCursor(
    _ surface: UInt64, image: UInt64, x: UInt32, y: UInt32, hotX: UInt32, hotY: UInt32
  ) -> Bool
  func gpuMoveCursor(_ surface: UInt64, x: UInt32, y: UInt32) -> Bool
  func gpuResetDisplay()
}

public enum VirtioGpuError: Error, Equatable, Sendable {
  case controlShapeInvalid
  case cursorShapeInvalid
  case responseTooLarge
}

@inline(__always) private func gpuWord32(_ bytes: [UInt8], _ at: Int) -> UInt32 {
  le32(bytes[at..<(at + 4)])
}

@inline(__always) private func gpuWord64(_ bytes: [UInt8], _ at: Int) -> UInt64 {
  le64(bytes[at..<(at + 8)])
}

private func gpuReply(_ status: UInt32, _ command: [UInt8]) -> [UInt8] {
  var output = bytesLE32(status)
  let fence = gpuWord32(command, 4) & 1
  output += bytesLE32(fence)
  output += bytesLE64(fence == 0 ? 0 : gpuWord64(command, 8))
  output += bytesLE64(0)
  return output
}

private func gpuRect(_ command: [UInt8]) -> VirtioGpuRect {
  VirtioGpuRect(
    x: gpuWord32(command, 24), y: gpuWord32(command, 28),
    width: gpuWord32(command, 32), height: gpuWord32(command, 36))
}

private func gpuCovered(_ rect: VirtioGpuRect, _ image: VirtioGpuImageResource) -> Bool {
  rect.width != 0 && rect.height != 0 && rect.x < image.width
    && rect.width <= image.width - rect.x && rect.y < image.height
    && rect.height <= image.height - rect.y
}

/// The 2D resource and scanout state machine of virtio-gpu. Host image
/// pixels are deliberately outside the wire model: TRANSFER_TO_HOST copies
/// guest backing memory into host image ownership, so later guest writes to
/// the backing memory do not mutate the image. Resource destruction drains
/// scanout users inside the host display service.
public struct VirtioGpuController: Equatable, Sendable {
  public let memoryLimit: UInt64
  public let maxImages: Int
  public let scanouts: [VirtioGpuScanout]
  public internal(set) var chargedBytes: UInt64 = 0
  public internal(set) var images: [VirtioGpuImageResource] = []
  /// Whether a scanout or cursor command has committed state in the host
  /// display service. Successful scanout to an existing image and successful
  /// cursor operations set it; disabling a scanout is the initial state.
  public internal(set) var hostDisplayStateCommitted = false
  private var imageIndex: [UInt32: Int] = [:]

  public init(memoryLimit: UInt64, maxImages: Int, scanouts: [VirtioGpuScanout]) {
    self.memoryLimit = memoryLimit
    self.maxImages = maxImages
    self.scanouts = scanouts
  }

  /// Constant-work resource lookup. Resource history is never scanned in
  /// proportion to the number of images a guest has created.
  public func image(_ id: UInt32) -> VirtioGpuImageResource? {
    guard let index = imageIndex[id], index < images.count, images[index].id == id else {
      return nil
    }
    return images[index]
  }

  /// Reset the controller after the scoped backend has torn its display
  /// generation down. Virtio reset gives the backend no failure channel;
  /// partial teardown would be a host-state leak rather than a valid reset.
  public mutating func reset(backend: any VirtioGpuBackend) {
    backend.gpuResetDisplay()
    chargedBytes = 0
    images = []
    imageIndex = [:]
    hostDisplayStateCommitted = false
  }

  /// Execute one controlq command. Nil means the descriptor chain cannot
  /// even carry the fixed request/response headers and is a queue-shape
  /// violation. Otherwise malformed commands receive VIRTIO_GPU_RESP_ERR_*;
  /// a fence is echoed only when its flag is exactly present.
  public mutating func control(
    _ command: [UInt8], writableCapacity: UInt64, backend: any VirtioGpuBackend
  ) -> [UInt8]? {
    if command.count < 24 || writableCapacity < 24 { return nil }
    if gpuWord32(command, 4) > 1 || gpuWord32(command, 16) != 0 {
      return gpuReply(0x1205, command)
    }
    let operation = gpuWord32(command, 0)
    if operation == 0x100 {
      if command.count != 24 || writableCapacity < 408 || scanouts.count > 16 {
        return gpuReply(0x1205, command)
      }
      var output = gpuReply(0x1101, command)
      for index in 0..<16 {
        output += bytesLE64(0)
        if index < scanouts.count && scanouts[index].surface != 0 {
          output += bytesLE32(scanouts[index].width)
          output += bytesLE32(scanouts[index].height)
          output += bytesLE32(1)
          output += bytesLE32(0)
        } else {
          output += bytesLE64(0)
          output += bytesLE64(0)
        }
      }
      return output
    }
    if command.count < 32 { return gpuReply(0x1205, command) }

    var resourceID = gpuWord32(command, 24)
    if operation == 0x103 || operation == 0x104 || operation == 0x105 {
      if command.count != (operation == 0x105 ? 56 : 48) {
        return gpuReply(0x1205, command)
      }
      resourceID = gpuWord32(command, operation == 0x105 ? 48 : (operation == 0x103 ? 44 : 40))
    }
    if let indexed = imageIndex[resourceID] {
      // Private index corruption cannot be a guest protocol outcome. Fail
      // closed rather than operating on the wrong image.
      guard indexed < images.count && images[indexed].id == resourceID else {
        return gpuReply(0x1200, command)
      }
    }
    let found = imageIndex[resourceID] ?? images.count

    if operation == 0x101 {
      if command.count != 40 || found < images.count || resourceID == 0 {
        return gpuReply(0x1205, command)
      }
      let format = gpuWord32(command, 28)
      let width = gpuWord32(command, 32)
      let height = gpuWord32(command, 36)
      if format < 1 || (format > 4 && format != 67 && format != 68 && format != 121 && format != 134)
        || width == 0 || height == 0
      {
        return gpuReply(0x1205, command)
      }
      let width64 = UInt64(width)
      let height64 = UInt64(height)
      if images.count >= maxImages
        || width64 > (memoryLimit - chargedBytes) / 4 / height64
      {
        return gpuReply(0x1201, command)
      }
      let image = backend.gpuAllocateImage(format: format, width: width, height: height)
      if image == 0 { return gpuReply(0x1201, command) }
      imageIndex[resourceID] = images.count
      images.append(
        VirtioGpuImageResource(id: resourceID, image: image, width: width, height: height))
      chargedBytes += width64 * height64 * 4
      return gpuReply(0x1100, command)
    }

    if operation == 0x103 {
      let scanout = gpuWord32(command, 40)
      if scanout >= UInt32(scanouts.count) { return gpuReply(0x1202, command) }
      let rect = gpuRect(command)
      if resourceID != 0 && (found == images.count || !gpuCovered(rect, images[found])) {
        return gpuReply(0x1205, command)
      }
      let image = resourceID == 0 ? 0 : images[found].image
      guard backend.gpuSetScanout(
        scanouts[Int(scanout)].surface, image: image, rect: rect)
      else { return gpuReply(0x1200, command) }
      if resourceID != 0 { hostDisplayStateCommitted = true }
      return gpuReply(0x1100, command)
    }

    if found == images.count { return gpuReply(0x1203, command) }
    let image = images[found]

    switch operation {
    case 0x102:
      if command.count != 32 || !backend.gpuDestroyImage(image.image) {
        return gpuReply(0x1200, command)
      }
      if image.backingToken != 0 { backend.gpuUnpinImageBacking(image.backingToken) }
      let last = images.count - 1
      if found != last {
        images[found] = images[last]
        imageIndex[images[found].id] = found
      }
      images.removeLast()
      imageIndex.removeValue(forKey: resourceID)
      chargedBytes -= UInt64(image.width) * UInt64(image.height) * 4

    case 0x106:
      let count = gpuWord32(command, 28)
      if image.backingToken != 0 || count == 0 || count > 16_384
        || UInt64(command.count) != 32 + UInt64(count) * 16
      {
        return gpuReply(0x1205, command)
      }
      var spans: [VirtioGpuBackingSpan] = []
      var bytes: UInt64 = 0
      for index in 0..<Int(count) {
        let base = gpuWord64(command, 32 + index * 16)
        let length = UInt64(gpuWord32(command, 40 + index * 16))
        guard length != 0, validSpan(base, length), length <= UInt64.max - bytes else {
          return gpuReply(0x1205, command)
        }
        bytes += length
        spans.append(VirtioGpuBackingSpan(address: base, length: length))
      }
      switch backend.gpuPinImageBacking(spans) {
      case .invalid:
        return gpuReply(0x1205, command)
      case .exhausted:
        return gpuReply(0x1201, command)
      case .pinned(let token):
        if token == 0 { return gpuReply(0x1201, command) }
        images[found].backingToken = token
        images[found].backingBytes = bytes
      }

    case 0x107:
      if command.count != 32 || image.backingToken == 0 {
        return gpuReply(0x1205, command)
      }
      backend.gpuUnpinImageBacking(image.backingToken)
      images[found].backingToken = 0
      images[found].backingBytes = 0

    case 0x104, 0x105:
      let rect = gpuRect(command)
      guard gpuCovered(rect, image) else { return gpuReply(0x1205, command) }
      if operation == 0x105 {
        let offset = gpuWord64(command, 40)
        let bytes = ((UInt64(rect.height) - 1) * UInt64(image.width) + UInt64(rect.width)) * 4
        if image.backingToken == 0 || offset > image.backingBytes
          || bytes > image.backingBytes - offset
          || !backend.gpuTransferToImage(
            image.image, backing: image.backingToken, offset: offset, rect: rect)
        {
          return gpuReply(0x1205, command)
        }
      } else if !backend.gpuFlushImage(image.image, rect: rect) {
        return gpuReply(0x1200, command)
      }

    default:
      return gpuReply(0x1200, command)
    }
    return gpuReply(0x1100, command)
  }

  /// Execute one cursorq command. MOVE ignores the update-only fields exactly
  /// as virtio requires; UPDATE admits only a 64×64 image resource owned by
  /// this controller. Host cursor operations are synchronous.
  public mutating func cursor(
    _ command: [UInt8], backend: any VirtioGpuBackend
  ) -> [UInt8]? {
    guard command.count >= 24 else { return nil }
    guard command.count == 56,
      gpuWord32(command, 4) <= 1, gpuWord32(command, 16) == 0,
      gpuWord32(command, 20) == 0, gpuWord32(command, 36) == 0
    else { return gpuReply(0x1205, command) }
    let operation = gpuWord32(command, 0)
    guard operation == 0x300 || operation == 0x301 else {
      return gpuReply(0x1205, command)
    }
    let scanout = gpuWord32(command, 24)
    guard scanout < UInt32(scanouts.count) else { return gpuReply(0x1202, command) }
    let surface = scanouts[Int(scanout)].surface
    let x = gpuWord32(command, 28)
    let y = gpuWord32(command, 32)
    if operation == 0x301 {
      let moved = backend.gpuMoveCursor(surface, x: x, y: y)
      if moved { hostDisplayStateCommitted = true }
      return gpuReply(moved ? 0x1100 : 0x1200, command)
    }
    guard gpuWord32(command, 52) == 0 else { return gpuReply(0x1205, command) }
    let resource = gpuWord32(command, 40)
    guard resource != 0, let image = image(resource), image.width == 64, image.height == 64
    else { return gpuReply(0x1203, command) }
    let updated = backend.gpuUpdateCursor(
      surface, image: image.image, x: x, y: y,
      hotX: gpuWord32(command, 44), hotY: gpuWord32(command, 48))
    if updated { hostDisplayStateCommitted = true }
    return gpuReply(updated ? 0x1100 : 0x1200, command)
  }
}

/// virtio-gpu device state. Two virtqueues in the specification's order:
/// control and cursor. The transport-independent model owns wire validation,
/// exact response bytes, image/backing lifetime and display-event state;
/// PCI/MSI-X or MMIO presentation belongs to the transport.
public struct VirtioGpuDevice: Equatable, Sendable {
  public static let deviceID: UInt16 = 16

  public private(set) var state: VirtioDeviceState
  public private(set) var controlQueue: SplitVirtqueue
  public private(set) var cursorQueue: SplitVirtqueue
  public private(set) var controller: VirtioGpuController
  public private(set) var events: UInt32

  public init?(
    memoryLimit: UInt64, maxImages: Int, scanouts: [VirtioGpuScanout],
    commonFeatures: UInt64 = VirtioFeature.ringIndirectDescriptor | VirtioFeature.ringEventIndex
  ) {
    guard (1...16).contains(scanouts.count), (1...8192).contains(maxImages), memoryLimit != 0
    else { return nil }
    var surfaces = Set<UInt64>()
    for scanout in scanouts {
      guard scanout.surface != 0, scanout.width != 0, scanout.height != 0,
        scanout.width <= 16_384, scanout.height <= 16_384,
        surfaces.insert(scanout.surface).inserted
      else { return nil }
    }
    state = VirtioDeviceState(offeredFeatures: commonFeatures)
    controlQueue = SplitVirtqueue()
    cursorQueue = SplitVirtqueue()
    controller = VirtioGpuController(
      memoryLimit: memoryLimit, maxImages: maxImages, scanouts: scanouts)
    events = 0
  }

  public mutating func reset(backend: any VirtioGpuBackend) {
    state.reset()
    controlQueue.reset()
    cursorQueue.reset()
    controller.reset(backend: backend)
    events = 0
  }

  public mutating func writeStatus(_ value: UInt8, backend: any VirtioGpuBackend) throws {
    if value == 0 { reset(backend: backend) } else { try state.writeStatus(value) }
  }

  public mutating func selectFeatures(_ selection: UInt64) throws {
    try state.selectFeatures(selection)
  }

  /// The 16-byte virtio_gpu_config snapshot: events, events_clear (always
  /// zero on read), num_scanouts and reserved bytes.
  public func configurationBytes() -> [UInt8] {
    var bytes = [UInt8](repeating: 0, count: 16)
    let eventBytes = bytesLE32(events)
    let countBytes = bytesLE32(UInt32(controller.scanouts.count))
    for index in 0..<4 {
      bytes[index] = eventBytes[index]
      bytes[8 + index] = countBytes[index]
    }
    return bytes
  }

  /// events_clear is one atomic 32-bit write at the transport. Fragmentary
  /// writes cannot represent a committed clear and are rejected there.
  public mutating func clearEvents(_ mask: UInt32) {
    events &= ~mask
  }

  /// Publish the display-info-change event. It remains set until the driver
  /// clears it, so an interrupt delivery failure cannot erase the fact.
  public mutating func displayInfoChanged() {
    events |= 1
    state.configurationChanged()
  }

  /// Service one controlq chain. The reply is written before the used ring
  /// entry is published; nil means no available chain. The boolean answer is
  /// whether the used publication requires an interrupt.
  @discardableResult
  public mutating func processControl(
    layout: SplitVirtqueueLayout, memory: any VirtioMemory,
    backend: any VirtioGpuBackend
  ) throws -> Bool? {
    guard let chain = try controlQueue.pop(
      layout: layout, memory: memory, features: state.acceptedFeatures)
    else { return nil }
    guard chain.readableBytes <= UInt64(Int.max), chain.writableBytes <= UInt64(Int.max)
    else { throw VirtioGpuError.controlShapeInvalid }
    let command = try gatherReadableBytes(chain, memory: memory)
    guard let reply = controller.control(
      command, writableCapacity: chain.writableBytes, backend: backend)
    else { throw VirtioGpuError.controlShapeInvalid }
    guard UInt64(reply.count) <= chain.writableBytes else {
      throw VirtioGpuError.responseTooLarge
    }
    try writeWritableBytes(reply, at: 0, into: chain, memory: memory)
    return try controlQueue.complete(
      chain, bytesWritten: UInt64(reply.count), layout: layout,
      memory: memory, features: state.acceptedFeatures)
  }

  /// Service one cursorq chain under the same publication rules as the
  /// control queue.
  @discardableResult
  public mutating func processCursor(
    layout: SplitVirtqueueLayout, memory: any VirtioMemory,
    backend: any VirtioGpuBackend
  ) throws -> Bool? {
    guard let chain = try cursorQueue.pop(
      layout: layout, memory: memory, features: state.acceptedFeatures)
    else { return nil }
    guard chain.readableBytes <= UInt64(Int.max), chain.writableBytes <= UInt64(Int.max)
    else { throw VirtioGpuError.cursorShapeInvalid }
    let command = try gatherReadableBytes(chain, memory: memory)
    guard let reply = controller.cursor(command, backend: backend) else {
      throw VirtioGpuError.cursorShapeInvalid
    }
    guard UInt64(reply.count) <= chain.writableBytes else {
      throw VirtioGpuError.responseTooLarge
    }
    try writeWritableBytes(reply, at: 0, into: chain, memory: memory)
    return try cursorQueue.complete(
      chain, bytesWritten: UInt64(reply.count), layout: layout,
      memory: memory, features: state.acceptedFeatures)
  }
}
