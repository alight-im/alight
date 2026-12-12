/// virtio-gpu device model (virtio 1.3 section 5.7), device ID 16. This is
/// the exact 2D control/cursor queue profile with optional per-scanout EDID
/// display data: no virgl, context, blob, UUID or shared-memory feature is
/// offered, so capsets are absent. Display-service backpressure is exact: a
/// `.wait` answer commits nothing, and the chain head is retained inside the
/// device with its immutable command snapshot until the identical retry
/// commits, so no command ever half-commits and no younger chain on the
/// queue passes it. Cursor commands use ordinary controller-owned 64×64
/// image resources and the same response/fence rules as control commands.
public enum VirtioGpuFeature {
  /// VIRTIO_GPU_F_EDID: the device answers VIRTIO_GPU_CMD_GET_EDID with the
  /// EDID blob of the scanout the request names.
  public static let edid: UInt64 = 1 << 1
}

/// The wire commands and responses of the 2D control profile whose numeric
/// values the model emits or recognizes. Only the commands this model
/// implements are named; anything else is an unsupported operation.
public enum VirtioGpuWire {
  public static let commandGetEdid: UInt32 = 0x010a
  public static let responseEdid: UInt32 = 0x1104
  /// The fixed byte count of struct virtio_gpu_resp_edid: the 24-byte
  /// response header, the size and padding words and the 1024-byte EDID
  /// field. virtio defines the response as this whole structure, so the
  /// device always publishes exactly this many bytes for an EDID answer.
  public static let edidResponseBytes: UInt64 = 24 + 8 + 1024
}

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
  /// The VESA EDID blob this scanout's display reports, empty when the
  /// display carries no EDID data. virtio's response field holds at most
  /// 1024 bytes. The scanout configuration of this model is fixed at
  /// construction, so the blob is fixed with it; a composition whose host
  /// display changes rebuilds the device generation exactly as it must for
  /// a changed resolution.
  public var edid: [UInt8]

  public init(width: UInt32, height: UInt32, surface: UInt64, edid: [UInt8] = []) {
    self.width = width
    self.height = height
    self.surface = surface
    self.edid = edid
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
  /// Definite pre-pin backpressure: no span changed ownership and the pin
  /// generation of the display service is untouched.
  case wait
  /// An entry is not a complete guest-memory span. This is a malformed
  /// command, not resource exhaustion.
  case invalid
  /// The memory is valid but the scoped display service cannot pin it now.
  case exhausted
}

/// The commit answer of one host display-service operation. `.wait` is
/// definite pre-commit backpressure: nothing in the display service changed,
/// so the device retains the command and retries the identical operation.
/// `.failed` is a definite outcome, never backpressure.
public enum VirtioGpuCommitAnswer: Equatable, Sendable {
  case committed, wait, failed
}

/// The allocation answer of the host display service. `.unavailable` is the
/// definite exhaustion or rejection outcome; `.wait` commits nothing.
public enum VirtioGpuAllocateAnswer: Equatable, Sendable {
  case allocated(UInt64)
  case wait
  case unavailable
}

/// The VM-scoped display service behind one GPU. Every operation is
/// serialized and atomic: a commit or failure answer means the operation
/// ended exactly as answered and `.wait` means nothing committed. Host
/// image handles, backing tokens and surface handles never appear on the
/// virtio wire. `gpuResetDisplay` is total by contract because virtio reset
/// has no failure channel: it drops every image, backing pin, scanout and
/// cursor state belonging to this device generation before returning.
public protocol VirtioGpuBackend: Sendable {
  func gpuAllocateImage(format: UInt32, width: UInt32, height: UInt32) -> VirtioGpuAllocateAnswer
  func gpuDestroyImage(_ image: UInt64) -> VirtioGpuCommitAnswer
  func gpuPinImageBacking(_ spans: [VirtioGpuBackingSpan]) -> VirtioGpuBackingPinAnswer
  func gpuUnpinImageBacking(_ token: UInt64)
  func gpuTransferToImage(
    _ image: UInt64, backing: UInt64, offset: UInt64, rect: VirtioGpuRect
  ) -> VirtioGpuCommitAnswer
  func gpuFlushImage(_ image: UInt64, rect: VirtioGpuRect) -> VirtioGpuCommitAnswer
  func gpuSetScanout(_ surface: UInt64, image: UInt64, rect: VirtioGpuRect) -> VirtioGpuCommitAnswer
  func gpuUpdateCursor(
    _ surface: UInt64, image: UInt64, x: UInt32, y: UInt32, hotX: UInt32, hotY: UInt32
  ) -> VirtioGpuCommitAnswer
  func gpuMoveCursor(_ surface: UInt64, x: UInt32, y: UInt32) -> VirtioGpuCommitAnswer
  func gpuResetDisplay()
}

public enum VirtioGpuError: Error, Equatable, Sendable {
  case controlShapeInvalid
  case cursorShapeInvalid
  case responseTooLarge
  /// The transport serviced a ring format feature negotiation did not
  /// select. This is composition misuse rather than guest input.
  case ringModeNotNegotiated
  /// The transport reset a queue although VIRTIO_F_RING_RESET was not
  /// negotiated. This is composition misuse rather than guest input: the
  /// transport must not expose its queue-reset register without the feature.
  case ringResetNotNegotiated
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

/// What executing one validated command did. `.wait` means the host display
/// service answered definite pre-commit backpressure: no image, backing pin,
/// scanout, cursor or accounting state changed, so the device retains the
/// chain with its immutable command snapshot and retries the identical
/// command before any younger one on that queue.
public enum VirtioGpuControlOutcome: Equatable, Sendable {
  case reply([UInt8])
  case wait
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
  /// a fence is echoed only when its flag is exactly present. GET_EDID is a
  /// supported operation only when VIRTIO_GPU_F_EDID was negotiated; without
  /// the feature it is an unrecognized command like any other.
  public mutating func control(
    _ command: [UInt8], writableCapacity: UInt64, backend: any VirtioGpuBackend,
    edidNegotiated: Bool = false
  ) -> VirtioGpuControlOutcome? {
    if command.count < 24 || writableCapacity < 24 { return nil }
    if gpuWord32(command, 4) > 1 || gpuWord32(command, 16) != 0 {
      return .reply(gpuReply(0x1205, command))
    }
    let operation = gpuWord32(command, 0)
    if operation == 0x100 {
      if command.count != 24 || writableCapacity < 408 || scanouts.count > 16 {
        return .reply(gpuReply(0x1205, command))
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
      return .reply(output)
    }
    if operation == VirtioGpuWire.commandGetEdid {
      // GET_EDID is an architecturally assigned command number. A device
      // that did not negotiate the feature does not implement it, so the
      // answer is the same unrecognized-command error as any other
      // unsupported operation rather than a resource error an accidental
      // scanout-as-resource-id collision would invent.
      if !edidNegotiated { return .reply(gpuReply(0x1200, command)) }
      // struct virtio_gpu_get_edid is the header, a scanout number and a
      // zero reserved word; struct virtio_gpu_resp_edid is fixed-width, so
      // a chain whose writable side cannot hold the whole structure is a
      // malformed request exactly as a short display-info answer is.
      if command.count != 32 || gpuWord32(command, 28) != 0
        || writableCapacity < VirtioGpuWire.edidResponseBytes
      {
        return .reply(gpuReply(0x1205, command))
      }
      let scanout = gpuWord32(command, 24)
      if scanout >= UInt32(scanouts.count) { return .reply(gpuReply(0x1202, command)) }
      // The device initializer refuses an oversized blob; a controller
      // composed by hand cannot produce a wire-invalid response through one
      // either, so the answer carries at most the structure's 1024 bytes.
      let edid = Array(scanouts[Int(scanout)].edid.prefix(1024))
      var output = gpuReply(VirtioGpuWire.responseEdid, command)
      output += bytesLE32(UInt32(edid.count))
      output += bytesLE32(0)
      output += edid
      output += [UInt8](repeating: 0, count: 1024 - edid.count)
      return .reply(output)
    }
    if command.count < 32 { return .reply(gpuReply(0x1205, command)) }

    var resourceID = gpuWord32(command, 24)
    if operation == 0x103 || operation == 0x104 || operation == 0x105 {
      if command.count != (operation == 0x105 ? 56 : 48) {
        return .reply(gpuReply(0x1205, command))
      }
      resourceID = gpuWord32(command, operation == 0x105 ? 48 : (operation == 0x103 ? 44 : 40))
    }
    if let indexed = imageIndex[resourceID] {
      // Private index corruption cannot be a guest protocol outcome. Fail
      // closed rather than operating on the wrong image.
      guard indexed < images.count && images[indexed].id == resourceID else {
        return .reply(gpuReply(0x1200, command))
      }
    }
    let found = imageIndex[resourceID] ?? images.count

    if operation == 0x101 {
      if command.count != 40 || found < images.count || resourceID == 0 {
        return .reply(gpuReply(0x1205, command))
      }
      let format = gpuWord32(command, 28)
      let width = gpuWord32(command, 32)
      let height = gpuWord32(command, 36)
      if format < 1 || (format > 4 && format != 67 && format != 68 && format != 121 && format != 134)
        || width == 0 || height == 0
      {
        return .reply(gpuReply(0x1205, command))
      }
      let width64 = UInt64(width)
      let height64 = UInt64(height)
      if images.count >= maxImages
        || width64 > (memoryLimit - chargedBytes) / 4 / height64
      {
        return .reply(gpuReply(0x1201, command))
      }
      let image: UInt64
      switch backend.gpuAllocateImage(format: format, width: width, height: height) {
      case .wait:
        return .wait
      case .unavailable:
        return .reply(gpuReply(0x1201, command))
      case .allocated(let allocated):
        if allocated == 0 { return .reply(gpuReply(0x1201, command)) }
        image = allocated
      }
      imageIndex[resourceID] = images.count
      images.append(
        VirtioGpuImageResource(id: resourceID, image: image, width: width, height: height))
      chargedBytes += width64 * height64 * 4
      return .reply(gpuReply(0x1100, command))
    }

    if operation == 0x103 {
      let scanout = gpuWord32(command, 40)
      if scanout >= UInt32(scanouts.count) { return .reply(gpuReply(0x1202, command)) }
      let rect = gpuRect(command)
      if resourceID != 0 && (found == images.count || !gpuCovered(rect, images[found])) {
        return .reply(gpuReply(0x1205, command))
      }
      let image = resourceID == 0 ? 0 : images[found].image
      switch backend.gpuSetScanout(scanouts[Int(scanout)].surface, image: image, rect: rect) {
      case .wait:
        return .wait
      case .failed:
        return .reply(gpuReply(0x1200, command))
      case .committed:
        break
      }
      if resourceID != 0 { hostDisplayStateCommitted = true }
      return .reply(gpuReply(0x1100, command))
    }

    if found == images.count { return .reply(gpuReply(0x1203, command)) }
    let image = images[found]

    switch operation {
    case 0x102:
      if command.count != 32 { return .reply(gpuReply(0x1200, command)) }
      switch backend.gpuDestroyImage(image.image) {
      case .wait:
        return .wait
      case .failed:
        return .reply(gpuReply(0x1200, command))
      case .committed:
        break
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
        return .reply(gpuReply(0x1205, command))
      }
      var spans: [VirtioGpuBackingSpan] = []
      var bytes: UInt64 = 0
      for index in 0..<Int(count) {
        let base = gpuWord64(command, 32 + index * 16)
        let length = UInt64(gpuWord32(command, 40 + index * 16))
        guard length != 0, validSpan(base, length), length <= UInt64.max - bytes else {
          return .reply(gpuReply(0x1205, command))
        }
        bytes += length
        spans.append(VirtioGpuBackingSpan(address: base, length: length))
      }
      switch backend.gpuPinImageBacking(spans) {
      case .wait:
        return .wait
      case .invalid:
        return .reply(gpuReply(0x1205, command))
      case .exhausted:
        return .reply(gpuReply(0x1201, command))
      case .pinned(let token):
        if token == 0 { return .reply(gpuReply(0x1201, command)) }
        images[found].backingToken = token
        images[found].backingBytes = bytes
      }

    case 0x107:
      if command.count != 32 || image.backingToken == 0 {
        return .reply(gpuReply(0x1205, command))
      }
      backend.gpuUnpinImageBacking(image.backingToken)
      images[found].backingToken = 0
      images[found].backingBytes = 0

    case 0x104, 0x105:
      let rect = gpuRect(command)
      guard gpuCovered(rect, image) else { return .reply(gpuReply(0x1205, command)) }
      if operation == 0x105 {
        let offset = gpuWord64(command, 40)
        let bytes = ((UInt64(rect.height) - 1) * UInt64(image.width) + UInt64(rect.width)) * 4
        if image.backingToken == 0 || offset > image.backingBytes
          || bytes > image.backingBytes - offset
        {
          return .reply(gpuReply(0x1205, command))
        }
        switch backend.gpuTransferToImage(
          image.image, backing: image.backingToken, offset: offset, rect: rect)
        {
        case .wait:
          return .wait
        case .failed:
          return .reply(gpuReply(0x1205, command))
        case .committed:
          break
        }
      } else {
        switch backend.gpuFlushImage(image.image, rect: rect) {
        case .wait:
          return .wait
        case .failed:
          return .reply(gpuReply(0x1200, command))
        case .committed:
          break
        }
      }

    default:
      return .reply(gpuReply(0x1200, command))
    }
    return .reply(gpuReply(0x1100, command))
  }

  /// Execute one cursorq command. MOVE ignores the update-only fields exactly
  /// as virtio requires; UPDATE admits only a 64×64 image resource owned by
  /// this controller. Host cursor operations answer definite backpressure
  /// before committing; `.wait` leaves every cursor fact unchanged.
  public mutating func cursor(
    _ command: [UInt8], backend: any VirtioGpuBackend
  ) -> VirtioGpuControlOutcome? {
    guard command.count >= 24 else { return nil }
    guard command.count == 56,
      gpuWord32(command, 4) <= 1, gpuWord32(command, 16) == 0,
      gpuWord32(command, 20) == 0, gpuWord32(command, 36) == 0
    else { return .reply(gpuReply(0x1205, command)) }
    let operation = gpuWord32(command, 0)
    guard operation == 0x300 || operation == 0x301 else {
      return .reply(gpuReply(0x1205, command))
    }
    let scanout = gpuWord32(command, 24)
    guard scanout < UInt32(scanouts.count) else { return .reply(gpuReply(0x1202, command)) }
    let surface = scanouts[Int(scanout)].surface
    let x = gpuWord32(command, 28)
    let y = gpuWord32(command, 32)
    if operation == 0x301 {
      switch backend.gpuMoveCursor(surface, x: x, y: y) {
      case .wait:
        return .wait
      case .committed:
        hostDisplayStateCommitted = true
        return .reply(gpuReply(0x1100, command))
      case .failed:
        return .reply(gpuReply(0x1200, command))
      }
    }
    guard gpuWord32(command, 52) == 0 else { return .reply(gpuReply(0x1205, command)) }
    let resource = gpuWord32(command, 40)
    guard resource != 0, let image = image(resource), image.width == 64, image.height == 64
    else { return .reply(gpuReply(0x1203, command)) }
    switch backend.gpuUpdateCursor(
      surface, image: image.image, x: x, y: y,
      hotX: gpuWord32(command, 44), hotY: gpuWord32(command, 48))
    {
    case .wait:
      return .wait
    case .committed:
      hostDisplayStateCommitted = true
      return .reply(gpuReply(0x1100, command))
    case .failed:
      return .reply(gpuReply(0x1200, command))
    }
  }
}

/// What one queue service call did. `.waiting` means a validated command
/// and its descriptor chain are retained inside the device behind definite
/// host display-service backpressure: nothing committed, nothing published,
/// and the next call retries it before any younger chain on that queue.
public enum VirtioGpuQueueResult: Equatable, Sendable {
  case idle
  case waiting
  case completed(interrupt: Bool)
}

/// The immutable operation of one retained command chain. The command bytes
/// are copied before the first commit attempt, so a retry behind display
/// backpressure cannot observe later guest writes to the chain's memory.
/// The ring format is part of the value so split and packed retries can
/// never be confused.
private enum RetainedGpuCommand: Equatable, Sendable {
  case split(chain: VirtioDescriptorChain, command: [UInt8])
  case packed(chain: PackedVirtqueueChain, command: [UInt8])

  var command: [UInt8] {
    switch self {
    case .split(_, let command), .packed(_, let command): return command
    }
  }

  var writableBytes: UInt64 {
    switch self {
    case .split(let chain, _): return chain.writableBytes
    case .packed(let chain, _): return chain.writableBytes
    }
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
  public private(set) var packedControlQueue: PackedVirtqueue
  public private(set) var packedCursorQueue: PackedVirtqueue
  public private(set) var controller: VirtioGpuController
  public private(set) var events: UInt32
  /// The control and cursor heads retained behind display-service
  /// backpressure. Device reset is their cancellation point: `.wait` means
  /// ownership never moved to the display service, so forgetting a retained
  /// command cannot drop committed work.
  private var retainedControl: RetainedGpuCommand?
  private var retainedCursor: RetainedGpuCommand?

  /// `edid: true` offers VIRTIO_GPU_F_EDID: the device answers GET_EDID
  /// with each scanout's fixed blob. A scanout whose display carries no EDID
  /// data answers an empty blob rather than an error, because virtio defines
  /// no error for a display without EDID information.
  public init?(
    memoryLimit: UInt64, maxImages: Int, scanouts: [VirtioGpuScanout], edid: Bool = false,
    commonFeatures: UInt64 = VirtioFeature.ringIndirectDescriptor | VirtioFeature.ringEventIndex
  ) {
    guard (1...16).contains(scanouts.count), (1...8192).contains(maxImages), memoryLimit != 0
    else { return nil }
    var surfaces = Set<UInt64>()
    for scanout in scanouts {
      guard scanout.surface != 0, scanout.width != 0, scanout.height != 0,
        scanout.width <= 16_384, scanout.height <= 16_384, scanout.edid.count <= 1024,
        surfaces.insert(scanout.surface).inserted
      else { return nil }
    }
    state = VirtioDeviceState(
      offeredFeatures: commonFeatures | (edid ? VirtioGpuFeature.edid : 0))
    controlQueue = SplitVirtqueue()
    cursorQueue = SplitVirtqueue()
    packedControlQueue = PackedVirtqueue()
    packedCursorQueue = PackedVirtqueue()
    controller = VirtioGpuController(
      memoryLimit: memoryLimit, maxImages: maxImages, scanouts: scanouts)
    events = 0
  }

  public mutating func reset(backend: any VirtioGpuBackend) {
    state.reset()
    controlQueue.reset()
    cursorQueue.reset()
    packedControlQueue.reset()
    packedCursorQueue.reset()
    controller.reset(backend: backend)
    events = 0
    retainedControl = nil
    retainedCursor = nil
  }

  /// Reset the control queue without touching the rest of the device, the
  /// virtio 1.3 section 2.6.1 operation a transport exposes through its
  /// queue-reset register when VIRTIO_F_RING_RESET is negotiated. The
  /// queue's available and used state returns to its default, including the
  /// broken state a protocol violation latched. A command retained behind
  /// display-service backpressure is dropped without completion exactly as
  /// device reset cancels it — `.wait` means no image, backing pin,
  /// scanout, cursor or accounting state changed — while the cursor queue,
  /// controller state and display events are untouched.
  public mutating func resetControlQueue() throws {
    guard state.acceptedFeatures & VirtioFeature.ringReset != 0 else {
      throw VirtioGpuError.ringResetNotNegotiated
    }
    controlQueue.reset()
    packedControlQueue.reset()
    retainedControl = nil
  }

  /// Reset the cursor queue under the same section 2.6.1 rules. A retained
  /// cursor command is cancelled without completion only because its
  /// pre-commit `.wait` answer proves the display service consumed nothing;
  /// the control queue and every committed resource, scanout and event fact
  /// are untouched.
  public mutating func resetCursorQueue() throws {
    guard state.acceptedFeatures & VirtioFeature.ringReset != 0 else {
      throw VirtioGpuError.ringResetNotNegotiated
    }
    cursorQueue.reset()
    packedCursorQueue.reset()
    retainedCursor = nil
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
  /// entry is published. Host `.wait` retains the chain head with its
  /// immutable command snapshot inside the device: no image, pin, scanout or
  /// accounting state committed, no used element is published, and no younger
  /// control chain may pass it. Device reset is the cancellation point.
  @discardableResult
  public mutating func processControl(
    layout: SplitVirtqueueLayout, memory: any VirtioMemory,
    backend: any VirtioGpuBackend
  ) throws -> VirtioGpuQueueResult {
    guard state.acceptedFeatures & VirtioFeature.ringPacked == 0 else {
      throw VirtioGpuError.ringModeNotNegotiated
    }
    let operation: RetainedGpuCommand
    if let retainedControl {
      guard case .split = retainedControl else { throw VirtioGpuError.ringModeNotNegotiated }
      operation = retainedControl
    } else {
      guard let chain = try controlQueue.pop(
        layout: layout, memory: memory, features: state.acceptedFeatures)
      else { return .idle }
      guard chain.readableBytes <= UInt64(Int.max), chain.writableBytes <= UInt64(Int.max)
      else { throw VirtioGpuError.controlShapeInvalid }
      operation = .split(
        chain: chain, command: try gatherReadableBytes(chain, memory: memory))
    }
    guard let outcome = controller.control(
      operation.command, writableCapacity: operation.writableBytes, backend: backend,
      edidNegotiated: state.acceptedFeatures & VirtioGpuFeature.edid != 0)
    else { throw VirtioGpuError.controlShapeInvalid }
    switch outcome {
    case .wait:
      retainedControl = operation
      return .waiting
    case .reply(let reply):
      guard UInt64(reply.count) <= operation.writableBytes else {
        throw VirtioGpuError.responseTooLarge
      }
      retainedControl = nil
      guard case .split(let chain, _) = operation else {
        throw VirtioGpuError.ringModeNotNegotiated
      }
      try writeWritableBytes(reply, at: 0, into: chain, memory: memory)
      let interrupt = try controlQueue.complete(
        chain, bytesWritten: UInt64(reply.count), layout: layout,
        memory: memory, features: state.acceptedFeatures)
      return .completed(interrupt: interrupt)
    }
  }

  /// Service one cursorq chain under the same publication and retention
  /// rules as the control queue.
  @discardableResult
  public mutating func processCursor(
    layout: SplitVirtqueueLayout, memory: any VirtioMemory,
    backend: any VirtioGpuBackend
  ) throws -> VirtioGpuQueueResult {
    guard state.acceptedFeatures & VirtioFeature.ringPacked == 0 else {
      throw VirtioGpuError.ringModeNotNegotiated
    }
    let operation: RetainedGpuCommand
    if let retainedCursor {
      guard case .split = retainedCursor else { throw VirtioGpuError.ringModeNotNegotiated }
      operation = retainedCursor
    } else {
      guard let chain = try cursorQueue.pop(
        layout: layout, memory: memory, features: state.acceptedFeatures)
      else { return .idle }
      guard chain.readableBytes <= UInt64(Int.max), chain.writableBytes <= UInt64(Int.max)
      else { throw VirtioGpuError.cursorShapeInvalid }
      operation = .split(
        chain: chain, command: try gatherReadableBytes(chain, memory: memory))
    }
    guard let outcome = controller.cursor(operation.command, backend: backend) else {
      throw VirtioGpuError.cursorShapeInvalid
    }
    switch outcome {
    case .wait:
      retainedCursor = operation
      return .waiting
    case .reply(let reply):
      guard UInt64(reply.count) <= operation.writableBytes else {
        throw VirtioGpuError.responseTooLarge
      }
      retainedCursor = nil
      guard case .split(let chain, _) = operation else {
        throw VirtioGpuError.ringModeNotNegotiated
      }
      try writeWritableBytes(reply, at: 0, into: chain, memory: memory)
      let interrupt = try cursorQueue.complete(
        chain, bytesWritten: UInt64(reply.count), layout: layout,
        memory: memory, features: state.acceptedFeatures)
      return .completed(interrupt: interrupt)
    }
  }

  /// Service one controlq buffer list of a packed ring selected by feature
  /// negotiation. The command interpretation, exact reply bytes, retention
  /// and reset cancellation are the split-ring behavior above; only packed
  /// availability detection and the one used descriptor differ.
  @discardableResult
  public mutating func processControlPacked(
    layout: PackedVirtqueueLayout, memory: any VirtioMemory,
    backend: any VirtioGpuBackend
  ) throws -> VirtioGpuQueueResult {
    guard state.acceptedFeatures & VirtioFeature.ringPacked != 0 else {
      throw VirtioGpuError.ringModeNotNegotiated
    }
    let operation: RetainedGpuCommand
    if let retainedControl {
      guard case .packed = retainedControl else { throw VirtioGpuError.ringModeNotNegotiated }
      operation = retainedControl
    } else {
      guard let chain = try packedControlQueue.pop(
        layout: layout, memory: memory, features: state.acceptedFeatures)
      else { return .idle }
      guard chain.readableBytes <= UInt64(Int.max), chain.writableBytes <= UInt64(Int.max)
      else { throw VirtioGpuError.controlShapeInvalid }
      operation = .packed(
        chain: chain, command: try gatherReadableBytes(chain, memory: memory))
    }
    guard let outcome = controller.control(
      operation.command, writableCapacity: operation.writableBytes, backend: backend,
      edidNegotiated: state.acceptedFeatures & VirtioGpuFeature.edid != 0)
    else { throw VirtioGpuError.controlShapeInvalid }
    switch outcome {
    case .wait:
      retainedControl = operation
      return .waiting
    case .reply(let reply):
      guard UInt64(reply.count) <= operation.writableBytes else {
        throw VirtioGpuError.responseTooLarge
      }
      retainedControl = nil
      guard case .packed(let chain, _) = operation else {
        throw VirtioGpuError.ringModeNotNegotiated
      }
      try writeWritableBytes(reply, at: 0, into: chain, memory: memory)
      let interrupt = try packedControlQueue.complete(
        chain, bytesWritten: UInt64(reply.count), layout: layout,
        memory: memory, features: state.acceptedFeatures)
      return .completed(interrupt: interrupt)
    }
  }

  /// Service one cursorq buffer list of a packed ring under the same
  /// device-visible rules as `processCursor`.
  @discardableResult
  public mutating func processCursorPacked(
    layout: PackedVirtqueueLayout, memory: any VirtioMemory,
    backend: any VirtioGpuBackend
  ) throws -> VirtioGpuQueueResult {
    guard state.acceptedFeatures & VirtioFeature.ringPacked != 0 else {
      throw VirtioGpuError.ringModeNotNegotiated
    }
    let operation: RetainedGpuCommand
    if let retainedCursor {
      guard case .packed = retainedCursor else { throw VirtioGpuError.ringModeNotNegotiated }
      operation = retainedCursor
    } else {
      guard let chain = try packedCursorQueue.pop(
        layout: layout, memory: memory, features: state.acceptedFeatures)
      else { return .idle }
      guard chain.readableBytes <= UInt64(Int.max), chain.writableBytes <= UInt64(Int.max)
      else { throw VirtioGpuError.cursorShapeInvalid }
      operation = .packed(
        chain: chain, command: try gatherReadableBytes(chain, memory: memory))
    }
    guard let outcome = controller.cursor(operation.command, backend: backend) else {
      throw VirtioGpuError.cursorShapeInvalid
    }
    switch outcome {
    case .wait:
      retainedCursor = operation
      return .waiting
    case .reply(let reply):
      guard UInt64(reply.count) <= operation.writableBytes else {
        throw VirtioGpuError.responseTooLarge
      }
      retainedCursor = nil
      guard case .packed(let chain, _) = operation else {
        throw VirtioGpuError.ringModeNotNegotiated
      }
      try writeWritableBytes(reply, at: 0, into: chain, memory: memory)
      let interrupt = try packedCursorQueue.complete(
        chain, bytesWritten: UInt64(reply.count), layout: layout,
        memory: memory, features: state.acceptedFeatures)
      return .completed(interrupt: interrupt)
    }
  }
}
