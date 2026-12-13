// Virtio 1.3 §5.15 memory device (virtio-mem): the device-managed memory
// region is a host composition input outside the model; the model itself owns
// the exact plug state of every memory block, the configuration generation
// the driver reads, transport initialization state and the one guest-request
// virtqueue in both split and packed ring forms. Requests are
// synchronous state transitions: the answer published in the response is the
// exact outcome of the transition, never a deferred or partial one. A plug
// that would carry plugged_size past requested_size is the architected NACK:
// the request is well formed, but the device has no use for that memory.

/// virtio-mem feature bits (virtio 1.3 section 5.15.3).
public enum VirtioMemoryDeviceFeature {
  /// The `node_id` configuration field is valid and corresponds to an
  /// ACPI PXM.
  public static let acpiPxm: UInt64 = 1 << 0
  /// The driver is not allowed to access unplugged memory.
  public static let unpluggedInaccessible: UInt64 = 1 << 1
}

public enum VirtioMemoryDeviceRequestType: UInt16, Equatable, Sendable {
  case plug = 0
  case unplug = 1
  case unplugAll = 2
  case state = 3
}

public enum VirtioMemoryDeviceResponseType: UInt16, Equatable, Sendable {
  case acknowledge = 0
  case negativeAcknowledge = 1
  case busy = 2
  case error = 3
}

public enum VirtioMemoryDeviceBlockState: UInt16, Equatable, Sendable {
  case plugged = 0
  case unplugged = 1
  case mixed = 2
}

/// What one guest-request queue service call did. Requests are synchronous:
/// every accepted chain either answers in its own completion or is transport
/// protocol damage that breaks the queue, so this device has no retained
/// backpressure state.
public enum VirtioMemoryDeviceQueueResult: Equatable, Sendable {
  case idle
  case completed(interrupt: Bool)
}

public enum VirtioMemoryDeviceError: Error, Equatable, Sendable {
  /// A request chain is not exactly one complete 24-byte device-readable
  /// command followed by at least ten bytes of device-writable response
  /// capacity. virtio-mem has no smaller or larger request encoding.
  case malformedRequestShape
  /// The transport serviced a queue format feature negotiation did not
  /// select. This is composition misuse rather than guest input.
  case ringModeNotNegotiated
  /// The transport reset a queue although VIRTIO_F_RING_RESET was not
  /// negotiated. This is composition misuse rather than guest input.
  case ringResetNotNegotiated
}

/// The memory-effect backend behind virtio-mem. The device model decides
/// whether a transition is architecturally valid before the backend is
/// consulted; the backend then either applies the host-side memory effect
/// atomically or refuses the whole transition, which the driver sees as
/// VIRTIO_MEM_RESP_BUSY. A backend must never consume part of a range:
/// true means every covered block's effect exists exactly once, false means
/// no block changed ownership or content because of this call.
///
/// Calls are serialized on the device owner's lane. Plug effects establish
/// the memory the guest may then use; unplug effects may discard or reuse
/// it, since the device may modify unplugged memory at any time.
public protocol VirtioMemoryDeviceBackend: Sendable {
  /// Apply the plug effect for `count` consecutive blocks starting at
  /// `address`. False is definite pre-transition refusal: no block changed.
  func plugMemoryBlocks(at address: UInt64, count: UInt64) -> Bool
  /// Apply the unplug effect for `count` consecutive blocks starting at
  /// `address`. False is definite pre-transition refusal: no block changed.
  func unplugMemoryBlocks(at address: UInt64, count: UInt64) -> Bool
  /// Apply the unplug effect of one UNPLUG ALL request atomically over its
  /// contiguous plugged `runs`, in ascending address order. True means every
  /// run's effect exists exactly once; false is definite pre-transition
  /// refusal and means no block in any run changed. There is no partial
  /// answer: the specification acknowledges UNPLUG ALL only when all memory
  /// blocks were successfully unplugged, so a backend that cannot hold the
  /// whole transition must refuse before changing any of it. An UNPLUG ALL
  /// request with no plugged memory is already in its requested end state and
  /// does not reach this method at all.
  func unplugAllMemoryBlocks(runs: [(address: UInt64, count: UInt64)]) -> Bool
}

/// The immutable geometry of one virtio-mem device. Every field is a
/// creation-time composition input the specification forbids the device from
/// changing outside a system reset: `blockSize` is a power of two, `address`
/// is aligned to it and `regionSize` is a nonzero multiple of it that does
/// not wrap the guest address space.
public struct VirtioMemoryDeviceGeometry: Equatable, Sendable {
  public let blockSize: UInt64
  public let address: UInt64
  public let regionSize: UInt64
  /// The ACPI PXM published as `node_id` when the ACPI_PXM feature is
  /// offered; nil offers no such feature and publishes zero.
  public let nodeId: UInt16?

  /// The number of memory blocks in the whole device-managed region.
  public var blockCount: UInt64 { regionSize / blockSize }

  public init?(blockSize: UInt64, address: UInt64, regionSize: UInt64, nodeId: UInt16? = nil) {
    guard blockSize != 0, blockSize & (blockSize - 1) == 0,
      aligned(address, blockSize),
      regionSize != 0, regionSize % blockSize == 0,
      regionSize - 1 <= UInt64.max - address,
      // The block map is indexed memory: a geometry whose block count does
      // not fit it is not a composition this device can be exact about.
      regionSize / blockSize <= UInt64(Int.max)
    else { return nil }
    self.blockSize = blockSize
    self.address = address
    self.regionSize = regionSize
    self.nodeId = nodeId
  }
}

/// One validated and executed virtio-mem request. The published plugged
/// size is maintained incrementally at exactly the mutations of the block
/// map, so it is constant-cost at any region scale and no refusal path can
/// leave it inconsistent with the blocks that are actually plugged.
public struct VirtioMemoryDevice: Sendable {
  public let geometry: VirtioMemoryDeviceGeometry
  /// The transport-independent initialization, negotiation and configuration
  /// generation state every virtio device exposes.
  public private(set) var state: VirtioDeviceState
  public private(set) var requestQueue: SplitVirtqueue
  public private(set) var packedRequestQueue: PackedVirtqueue

  /// Plug state of every block in the device-managed region, block `i`
  /// covering `[address + i * blockSize, + blockSize)`. Blocks outside the
  /// usable region are never plugged: the usable region is a prefix of the
  /// device-managed region, and requests covering anything outside it are
  /// architectural errors rather than state.
  private var plugged: [Bool]
  /// The usable device-managed memory region size published in the
  /// configuration. It never shrinks in this model: the specification
  /// permits shrink only on UNPLUG ALL or system reset, both of which are
  /// defined here to keep the size, and it grows exactly when a resize
  /// request names more than it currently covers.
  public private(set) var usableRegionSize: UInt64
  /// The requested plugged size the host last asked for, in bytes.
  public private(set) var requestedSize: UInt64
  /// The number of plugged blocks, moved by exactly the mutations below.
  private var pluggedBlockCount: UInt64 = 0

  /// A fresh device: nothing is plugged, nothing is requested and the whole
  /// device-managed region is usable. `plugged_size` and `requested_size`
  /// both start at zero as the specification's initialization rules expect.
  public init(
    geometry: VirtioMemoryDeviceGeometry,
    commonFeatures: UInt64 = VirtioFeature.ringIndirectDescriptor
      | VirtioFeature.ringEventIndex
  ) {
    self.geometry = geometry
    plugged = [Bool](repeating: false, count: Int(geometry.blockCount))
    usableRegionSize = geometry.regionSize
    requestedSize = 0
    state = VirtioDeviceState(
      offeredFeatures: commonFeatures
        | (geometry.nodeId != nil ? VirtioMemoryDeviceFeature.acpiPxm : 0))
    requestQueue = SplitVirtqueue()
    packedRequestQueue = PackedVirtqueue()
  }

  /// The plugged size in bytes published in the configuration.
  public var pluggedSize: UInt64 { pluggedBlockCount * geometry.blockSize }

  /// The device-specific feature bits this device offers, from its geometry
  /// alone. The complete offered feature word, including transport features,
  /// is `state.offeredFeatures`.
  public var deviceFeatures: UInt64 {
    geometry.nodeId != nil ? VirtioMemoryDeviceFeature.acpiPxm : 0
  }

  /// The serialized device configuration exactly as virtio 1.3 section
  /// 5.15.4 lays it out: 56 bytes, all read-only to the driver, every size
  /// field a multiple of `blockSize` as the device requirements demand.
  public var configuration: [UInt8] {
    var bytes: [UInt8] = []
    bytes += bytesLE64(geometry.blockSize)
    bytes += bytesLE16(geometry.nodeId ?? 0)
    bytes += [UInt8](repeating: 0, count: 6)
    bytes += bytesLE64(geometry.address)
    bytes += bytesLE64(geometry.regionSize)
    bytes += bytesLE64(usableRegionSize)
    bytes += bytesLE64(pluggedSize)
    bytes += bytesLE64(requestedSize)
    return bytes
  }

  /// Transport write of the device status byte. A virtio device reset is not
  /// a system reset of the memory backing: virtio-mem explicitly forbids it
  /// from changing memory-block state, so reset reopens feature negotiation
  /// and queue state while plugged, usable and requested sizes remain exact.
  public mutating func writeStatus(_ value: UInt8) throws {
    if value == 0 { reset() } else { try state.writeStatus(value) }
  }

  /// Transport write of the complete feature selection.
  public mutating func selectFeatures(_ selection: UInt64) throws {
    try state.selectFeatures(selection)
  }

  /// Reset the device initialization and virtqueue state. Memory-block state
  /// is deliberately outside this reset, as virtio 1.3 section 5.15.5.2
  /// requires; UNPLUG ALL is the guest operation that changes it.
  public mutating func reset() {
    state.reset()
    requestQueue.reset()
    packedRequestQueue.reset()
  }

  /// Reset the one guest-request queue without touching feature negotiation,
  /// device status or memory state, the virtio 1.3 queue-reset operation a
  /// transport exposes only after VIRTIO_F_RING_RESET negotiation.
  public mutating func resetQueue() throws {
    guard state.acceptedFeatures & VirtioFeature.ringReset != 0 else {
      throw VirtioMemoryDeviceError.ringResetNotNegotiated
    }
    requestQueue.reset()
    packedRequestQueue.reset()
  }

  /// The contiguous plugged runs of the usable region in ascending address
  /// order, for the backend composition of UNPLUG ALL.
  private func pluggedRuns() -> [(address: UInt64, count: UInt64)] {
    var runs: [(address: UInt64, count: UInt64)] = []
    var index = 0
    let usableBlocks = Int(usableRegionSize / geometry.blockSize)
    while index < usableBlocks {
      guard plugged[index] else { index += 1; continue }
      var count = 0
      while index < usableBlocks, plugged[index] { index += 1; count += 1 }
      runs.append((
        address: geometry.address + (UInt64(index - count) * geometry.blockSize),
        count: UInt64(count)
      ))
    }
    return runs
  }

  /// Whether one host resize request changed the configuration the driver
  /// reads. The requested size must be a multiple of the block size no
  /// larger than the whole region: anything else is a composition error and
  /// refused by a nil answer rather than silently clamped, because the
  /// device requirements make the device itself responsible for publishing
  /// only multiples of `blockSize`. A growth of the request beyond the
  /// usable region grows the usable region to cover it exactly; the usable
  /// region never shrinks here, as the specification permits shrink only
  /// for UNPLUG ALL and system reset, neither of which this model performs.
  /// The caller raises the configuration-change notification when this
  /// answers true.
  @discardableResult public mutating func requestSize(_ size: UInt64) -> Bool? {
    guard size % geometry.blockSize == 0, size <= geometry.regionSize else { return nil }
    // Reasserting the size the device already publishes is not a
    // configuration change.
    guard size != requestedSize else { return false }
    requestedSize = size
    if size > usableRegionSize { usableRegionSize = size }
    state.configurationChanged()
    return true
  }

  /// Validate the block span one plug, unplug or state request covers.
  /// Nil is the architectural error answer: an unaligned address, a zero block
  /// count, a span that wraps the address space or any block outside the
  /// usable device-managed memory region. The block index and count are
  /// otherwise exact.
  private func span(address: UInt64, blocks: UInt64) -> (first: Int, count: Int)? {
    guard aligned(address, geometry.blockSize), blocks != 0,
      address >= geometry.address,
      blocks - 1 <= UInt64.max / geometry.blockSize
    else { return nil }
    let endBytes = (blocks - 1) * geometry.blockSize
    guard endBytes <= UInt64.max - address else { return nil }
    // Both ends of the subtraction are aligned to the block size, so the
    // offset is exactly a number of whole blocks.
    let first = (address - geometry.address) / geometry.blockSize
    guard first < usableRegionSize / geometry.blockSize,
      blocks <= usableRegionSize / geometry.blockSize - first
    else { return nil }
    return (Int(first), Int(blocks))
  }

  /// Decode and execute one 24-byte request, answering the exact 10-byte
  /// response the specification defines. Unknown request types answer
  /// VIRTIO_MEM_RESP_ERROR: no response type is defined for them and the
  /// device requirements leave no other exact answer. Padding bytes are
  /// ignored everywhere as the device requirements demand, and the request
  /// length itself is a transport-validated shape: anything but exactly one
  /// complete request is refused before decoding by the caller, never by
  /// inventing bytes here.
  public mutating func execute(
    request: [UInt8], backend: any VirtioMemoryDeviceBackend
  ) -> [UInt8] {
    precondition(request.count == 24)
    let type = le16(request[0...])
    func respond(_ response: VirtioMemoryDeviceResponseType, state: UInt16 = 0) -> [UInt8] {
      var bytes = bytesLE16(response.rawValue)
      bytes += [UInt8](repeating: 0, count: 6)
      bytes += bytesLE16(state)
      return bytes
    }
    // Request-specific data sits at byte 8: the address, then the block
    // count at byte 16, exactly as the three range request formats lay out.
    let address = le64(request[8...])
    let blocks = UInt64(le16(request[16...]))
    switch VirtioMemoryDeviceRequestType(rawValue: type) {
    case .plug:
      guard let range = span(address: address, blocks: blocks) else {
        return respond(.error)
      }
      // The requested size is the device's own admission limit: a plug that
      // would make plugged_size exceed it is valid but not useful, which is
      // the architected NACK rather than a backend BUSY or a span ERROR.
      let plugBytes = blocks * geometry.blockSize
      // Compare by subtraction: near the top of the guest address space the
      // plugged total and a wide valid span can be representable individually
      // while their sum is not.
      if plugBytes > requestedSize || pluggedSize > requestedSize - plugBytes {
        return respond(.negativeAcknowledge)
      }
      for index in range.first..<(range.first + range.count) where plugged[index] {
        return respond(.error)
      }
      guard backend.plugMemoryBlocks(at: address, count: blocks) else {
        return respond(.busy)
      }
      for index in range.first..<(range.first + range.count) { plugged[index] = true }
      pluggedBlockCount += blocks
      return respond(.acknowledge)

    case .unplug:
      guard let range = span(address: address, blocks: blocks) else {
        return respond(.error)
      }
      for index in range.first..<(range.first + range.count) where !plugged[index] {
        return respond(.error)
      }
      guard backend.unplugMemoryBlocks(at: address, count: blocks) else {
        return respond(.busy)
      }
      for index in range.first..<(range.first + range.count) { plugged[index] = false }
      pluggedBlockCount -= blocks
      return respond(.acknowledge)

    case .unplugAll:
      let runs = pluggedRuns()
      // With nothing plugged the requested end state already exists exactly;
      // no backend effect is needed and a backend refusal cannot make the
      // vacuous transition busy.
      if !runs.isEmpty {
        guard backend.unplugAllMemoryBlocks(runs: runs) else {
          return respond(.busy)
        }
      }
      let usableBlocks = Int(usableRegionSize / geometry.blockSize)
      for index in 0..<usableBlocks { plugged[index] = false }
      pluggedBlockCount = 0
      return respond(.acknowledge)

    case .state:
      guard let range = span(address: address, blocks: blocks) else {
        return respond(.error)
      }
      var pluggedCount = 0
      for index in range.first..<(range.first + range.count) where plugged[index] {
        pluggedCount += 1
      }
      let state: VirtioMemoryDeviceBlockState =
        pluggedCount == range.count
        ? .plugged : pluggedCount == 0 ? .unplugged : .mixed
      return respond(.acknowledge, state: state.rawValue)

    case nil:
      return respond(.error)
    }
  }

  private static func brokenQueue(_ queue: SplitVirtqueue) -> SplitVirtqueue {
    SplitVirtqueue(
      nextAvailableIndex: queue.nextAvailableIndex,
      nextUsedIndex: queue.nextUsedIndex, broken: true)
  }

  private static func brokenQueue(_ queue: PackedVirtqueue) -> PackedVirtqueue {
    PackedVirtqueue(
      nextAvailableIndex: queue.nextAvailableIndex,
      availableWrapCounter: queue.availableWrapCounter, broken: true)
  }

  /// Service one split-ring guest-request chain. The chain shape is exact:
  /// 24 device-readable command bytes and at least the 10 device-writable
  /// response bytes. A malformed chain is virtio protocol damage and breaks
  /// the queue; a well-formed chain always reaches its synchronous answer in
  /// this call.
  @discardableResult
  public mutating func processOne(
    layout: SplitVirtqueueLayout, memory: any VirtioMemory,
    backend: any VirtioMemoryDeviceBackend
  ) throws -> VirtioMemoryDeviceQueueResult {
    guard state.acceptedFeatures & VirtioFeature.ringPacked == 0 else {
      throw VirtioMemoryDeviceError.ringModeNotNegotiated
    }
    do {
      guard let chain = try requestQueue.pop(
        layout: layout, memory: memory, features: state.acceptedFeatures)
      else { return .idle }
      let request = try gatherReadableBytes(chain, memory: memory)
      guard request.count == 24, chain.writableBytes >= 10 else {
        throw VirtioMemoryDeviceError.malformedRequestShape
      }
      let response = execute(request: request, backend: backend)
      try scatterWritableBytes(response, into: chain, memory: memory)
      let interrupt = try requestQueue.complete(
        chain, bytesWritten: UInt64(response.count), layout: layout,
        memory: memory, features: state.acceptedFeatures)
      return .completed(interrupt: interrupt)
    } catch {
      if !requestQueue.broken { requestQueue = Self.brokenQueue(requestQueue) }
      throw error
    }
  }

  /// Service one packed-ring guest-request chain selected by feature
  /// negotiation. The device-visible request validation, memory transition
  /// and response bytes are exactly the split-ring behavior above; only ring
  /// availability and completion publication are packed-ring operations.
  @discardableResult
  public mutating func processOnePacked(
    layout: PackedVirtqueueLayout, memory: any VirtioMemory,
    backend: any VirtioMemoryDeviceBackend
  ) throws -> VirtioMemoryDeviceQueueResult {
    guard state.acceptedFeatures & VirtioFeature.ringPacked != 0 else {
      throw VirtioMemoryDeviceError.ringModeNotNegotiated
    }
    do {
      guard let chain = try packedRequestQueue.pop(
        layout: layout, memory: memory, features: state.acceptedFeatures)
      else { return .idle }
      let request = try gatherReadableBytes(chain, memory: memory)
      guard request.count == 24, chain.writableBytes >= 10 else {
        throw VirtioMemoryDeviceError.malformedRequestShape
      }
      let response = execute(request: request, backend: backend)
      try scatterWritableBytes(response, into: chain, memory: memory)
      let interrupt = try packedRequestQueue.complete(
        chain, bytesWritten: UInt64(response.count), layout: layout,
        memory: memory, features: state.acceptedFeatures)
      return .completed(interrupt: interrupt)
    } catch {
      if !packedRequestQueue.broken { packedRequestQueue = Self.brokenQueue(packedRequestQueue) }
      throw error
    }
  }
}
