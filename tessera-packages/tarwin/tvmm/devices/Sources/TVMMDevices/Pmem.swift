/// virtio-pmem feature bits (virtio 1.3 section 5.19.3).
public enum VirtioPmemFeature {
  /// The persistent range is described as shared memory region ID 0 rather
  /// than by the start/size fields in device configuration.
  public static let sharedMemoryRegion: UInt64 = 1 << 0
}

public enum VirtioPmemRequestType: UInt32, Equatable, Sendable {
  case flush = 0
}

public enum VirtioPmemFlushCompletion: Equatable, Sendable {
  case success
  case failure
}

public enum VirtioPmemDeviceError: Error, Equatable, Sendable {
  case requestHeaderInvalid
  case requestMissingResponse
  case resetRefused
  /// The transport serviced a queue format feature negotiation did not
  /// select. This is composition misuse rather than guest input.
  case ringModeNotNegotiated
  /// The transport reset a queue although VIRTIO_F_RING_RESET was not
  /// negotiated. This is composition misuse rather than guest input: the
  /// transport must not expose its queue-reset register without the feature.
  case ringResetNotNegotiated
}

/// Persistence backend behind virtio-pmem. The memory range itself is mapped
/// by the machine outside the device model; the device-visible operation is
/// the persistence barrier represented by flush.
///
/// Calls are serialized on the device owner's lane and are nonblocking.
/// `beginPersistentMemoryFlush` starts at most one operation; false is
/// definite pre-start backpressure and means no operation exists.
/// `finishPersistentMemoryFlush` returns nil while that operation is in
/// progress, then consumes and returns its exact completion once. A success
/// completion means every write to the backing completed before the matching
/// flush request persists across reset and power failure.
/// `resetPersistentMemoryFlush` must quiesce or consume any outstanding
/// operation before returning true; false leaves the pre-reset ownership
/// state intact. There is no partial or invented cancellation of a flush.
public protocol VirtioPmemBackend: Sendable {
  func beginPersistentMemoryFlush() -> Bool
  func finishPersistentMemoryFlush() -> VirtioPmemFlushCompletion?
  func resetPersistentMemoryFlush() -> Bool
}

/// What one request-queue service call did. `.waiting` means the chain head
/// is retained inside the device behind either pre-start backpressure or an
/// in-flight backing flush. Nothing was published and the next call retries
/// exactly that request before consuming younger work.
public enum VirtioPmemQueueResult: Equatable, Sendable {
  case idle
  case waiting
  case completed(interrupt: Bool)
}

/// One popped flush chain in the ring format feature negotiation selected.
private enum PmemChain: Equatable, Sendable {
  case split(VirtioDescriptorChain)
  case packed(PackedVirtqueueChain)

  var readableBytes: UInt64 {
    switch self {
    case .split(let chain): return chain.readableBytes
    case .packed(let chain): return chain.readableBytes
    }
  }

  var writableBytes: UInt64 {
    switch self {
    case .split(let chain): return chain.writableBytes
    case .packed(let chain): return chain.writableBytes
    }
  }

  func gather(memory: any VirtioMemory) throws -> [UInt8] {
    switch self {
    case .split(let chain): return try gatherReadableBytes(chain, memory: memory)
    case .packed(let chain): return try gatherReadableBytes(chain, memory: memory)
    }
  }
}

private struct RetainedPmemRequest: Equatable, Sendable {
  var chain: PmemChain
  var type: UInt32
}

/// virtio-pmem device ID 27. A flush request is a four-byte little-endian
/// command in the readable stream and a four-byte return code in the writable
/// stream. Zero means success; UInt32.max is the wire encoding of -1.
///
/// Once a flush chain has been accepted its type is device-owned state, so a
/// retry cannot be changed by later guest memory writes. Device reset is the
/// cancellation point, but only after the backend has quiesced or consumed an
/// operation of the current generation. A reset refusal changes neither the
/// device nor the ownership of the in-flight flush.
public struct VirtioPmemDevice: Equatable, Sendable {
  public static let deviceID: UInt16 = 27

  public private(set) var state: VirtioDeviceState
  public private(set) var requestQueue: SplitVirtqueue
  public private(set) var packedRequestQueue: PackedVirtqueue
  public let regionStart: UInt64
  public let regionSize: UInt64

  private var retainedRequest: RetainedPmemRequest?
  private var flushActive = false

  /// Whether a backing flush has started and its completion has not been
  /// consumed. This is host-operation state, not merely queue position.
  public var flushInProgress: Bool { flushActive }
  /// Whether one chain head is device-owned behind backpressure or an
  /// in-flight flush.
  public var requestIsRetained: Bool { retainedRequest != nil }

  public init(
    regionStart: UInt64, regionSize: UInt64, sharedMemoryRegion: Bool,
    commonFeatures: UInt64 = VirtioFeature.ringIndirectDescriptor | VirtioFeature.ringEventIndex
  ) {
    var features = commonFeatures
    if sharedMemoryRegion { features |= VirtioPmemFeature.sharedMemoryRegion }
    state = VirtioDeviceState(offeredFeatures: features)
    requestQueue = SplitVirtqueue()
    packedRequestQueue = PackedVirtqueue()
    self.regionStart = regionStart
    self.regionSize = regionSize
  }

  /// Reset the device after the backing service has quiesced or consumed any
  /// flush of the pre-reset generation. False means the backing refused and
  /// every device-visible and ownership fact remains exactly as it was.
  @discardableResult
  public mutating func reset(backend: any VirtioPmemBackend) -> Bool {
    guard backend.resetPersistentMemoryFlush() else { return false }
    state.reset()
    requestQueue.reset()
    packedRequestQueue.reset()
    retainedRequest = nil
    flushActive = false
    return true
  }

  /// Reset the one request queue without touching the rest of the device,
  /// the virtio 1.3 section 2.6.1 operation a transport exposes through its
  /// queue-reset register when VIRTIO_F_RING_RESET is negotiated. The queue's
  /// available and used state returns to its default, including the broken
  /// state a protocol violation latched: no further requests are executed
  /// from it and nothing more is published or notified for it. Cancellation
  /// of a retained chain and of the in-flight backing flush behind it is the
  /// same ownership question device reset settles, so the backing service is
  /// consulted exactly as there: false means the backing refused and the
  /// queue, the retained chain, the flush generation and every other
  /// device-visible fact remain exactly as they were. Feature negotiation,
  /// device status and the region configuration are untouched either way.
  @discardableResult
  public mutating func resetQueue(backend: any VirtioPmemBackend) throws -> Bool {
    guard state.acceptedFeatures & VirtioFeature.ringReset != 0 else {
      throw VirtioPmemDeviceError.ringResetNotNegotiated
    }
    guard backend.resetPersistentMemoryFlush() else { return false }
    requestQueue.reset()
    packedRequestQueue.reset()
    retainedRequest = nil
    flushActive = false
    return true
  }

  /// Transport write of the device status byte. A zero write is the device
  /// reset and therefore needs the backing service whose flush generation it
  /// cancels; refusal is reported rather than silently dropping a flush.
  public mutating func writeStatus(_ value: UInt8, backend: any VirtioPmemBackend) throws {
    if value == 0 {
      guard reset(backend: backend) else { throw VirtioPmemDeviceError.resetRefused }
    } else {
      try state.writeStatus(value)
    }
  }

  public mutating func selectFeatures(_ selection: UInt64) throws {
    try state.selectFeatures(selection)
  }

  /// The configuration fields are zero when the shared-memory-region form is
  /// negotiated; otherwise they are the absolute guest physical range.
  public func configurationBytes() -> [UInt8] {
    if state.acceptedFeatures & VirtioPmemFeature.sharedMemoryRegion != 0 {
      return bytesLE64(0) + bytesLE64(0)
    }
    return bytesLE64(regionStart) + bytesLE64(regionSize)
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

  private static func validateAndDecode(
    _ chain: PmemChain, memory: any VirtioMemory
  ) throws -> UInt32 {
    guard chain.readableBytes == 4 else {
      throw VirtioPmemDeviceError.requestHeaderInvalid
    }
    guard chain.writableBytes >= 4 else {
      throw VirtioPmemDeviceError.requestMissingResponse
    }
    let readable = try chain.gather(memory: memory)
    return le32(readable[0..<4])
  }

  private mutating func complete(
    _ chain: VirtioDescriptorChain, success: Bool,
    layout: SplitVirtqueueLayout, memory: any VirtioMemory
  ) throws -> VirtioPmemQueueResult {
    // Completion ownership has already been settled by the caller. Clear the
    // retained chain before memory publication: a publication fault cannot
    // reinterpret the same host flush as a new operation later.
    retainedRequest = nil
    let response = bytesLE32(success ? 0 : UInt32.max)
    try scatterWritableBytes(response, into: chain, memory: memory)
    let interrupt = try requestQueue.complete(
      chain, bytesWritten: 4, layout: layout, memory: memory,
      features: state.acceptedFeatures)
    return .completed(interrupt: interrupt)
  }

  private mutating func complete(
    _ chain: PackedVirtqueueChain, success: Bool,
    layout: PackedVirtqueueLayout, memory: any VirtioMemory
  ) throws -> VirtioPmemQueueResult {
    retainedRequest = nil
    let response = bytesLE32(success ? 0 : UInt32.max)
    try scatterWritableBytes(response, into: chain, memory: memory)
    let interrupt = try packedRequestQueue.complete(
      chain, bytesWritten: 4, layout: layout, memory: memory,
      features: state.acceptedFeatures)
    return .completed(interrupt: interrupt)
  }

  /// Drive the backend ownership machine for one validated type. Nil means
  /// definite pre-start or in-progress backpressure; a Boolean means the
  /// device now owns the exact response value it may publish once.
  private mutating func flushResult(
    type: UInt32, backend: any VirtioPmemBackend
  ) -> Bool? {
    // An unknown request type is completed by the device itself. It neither
    // starts nor consumes a backing flush.
    guard type == VirtioPmemRequestType.flush.rawValue else { return false }
    if !flushActive {
      guard backend.beginPersistentMemoryFlush() else { return nil }
      flushActive = true
    }
    guard let completion = backend.finishPersistentMemoryFlush() else { return nil }
    flushActive = false
    return completion == .success
  }

  /// Service one requestq chain. A new flush starts the backing operation at
  /// most once. While it is in progress the same validated chain stays inside
  /// the device; completion readiness, not another guest kick, retries it.
  @discardableResult
  public mutating func processOne(
    layout: SplitVirtqueueLayout, memory: any VirtioMemory,
    backend: any VirtioPmemBackend
  ) throws -> VirtioPmemQueueResult {
    guard state.acceptedFeatures & VirtioFeature.ringPacked == 0 else {
      throw VirtioPmemDeviceError.ringModeNotNegotiated
    }
    do {
      let request: RetainedPmemRequest
      if let retainedRequest {
        guard case .split = retainedRequest.chain else {
          throw VirtioPmemDeviceError.ringModeNotNegotiated
        }
        request = retainedRequest
      } else {
        guard let chain = try requestQueue.pop(
          layout: layout, memory: memory, features: state.acceptedFeatures)
        else { return .idle }
        let wrapped = PmemChain.split(chain)
        let type = try Self.validateAndDecode(wrapped, memory: memory)
        request = RetainedPmemRequest(chain: wrapped, type: type)
      }

      guard let success = flushResult(type: request.type, backend: backend) else {
        retainedRequest = request
        return .waiting
      }
      guard case .split(let chain) = request.chain else {
        throw VirtioPmemDeviceError.ringModeNotNegotiated
      }
      return try complete(chain, success: success, layout: layout, memory: memory)
    } catch {
      retainedRequest = nil
      flushActive = false
      if !requestQueue.broken { requestQueue = Self.brokenQueue(requestQueue) }
      throw error
    }
  }

  /// Service one packed-ring requestq chain. The flush command, asynchronous
  /// backing ownership and four-byte response are exactly those of the split
  /// ring; only packed parsing and used-descriptor publication differ.
  @discardableResult
  public mutating func processOnePacked(
    layout: PackedVirtqueueLayout, memory: any VirtioMemory,
    backend: any VirtioPmemBackend
  ) throws -> VirtioPmemQueueResult {
    guard state.acceptedFeatures & VirtioFeature.ringPacked != 0 else {
      throw VirtioPmemDeviceError.ringModeNotNegotiated
    }
    do {
      let request: RetainedPmemRequest
      if let retainedRequest {
        guard case .packed = retainedRequest.chain else {
          throw VirtioPmemDeviceError.ringModeNotNegotiated
        }
        request = retainedRequest
      } else {
        guard let chain = try packedRequestQueue.pop(
          layout: layout, memory: memory, features: state.acceptedFeatures)
        else { return .idle }
        let wrapped = PmemChain.packed(chain)
        let type = try Self.validateAndDecode(wrapped, memory: memory)
        request = RetainedPmemRequest(chain: wrapped, type: type)
      }

      guard let success = flushResult(type: request.type, backend: backend) else {
        retainedRequest = request
        return .waiting
      }
      guard case .packed(let chain) = request.chain else {
        throw VirtioPmemDeviceError.ringModeNotNegotiated
      }
      return try complete(chain, success: success, layout: layout, memory: memory)
    } catch {
      retainedRequest = nil
      flushActive = false
      if !packedRequestQueue.broken { packedRequestQueue = Self.brokenQueue(packedRequestQueue) }
      throw error
    }
  }
}
