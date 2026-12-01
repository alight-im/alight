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

private struct RetainedPmemRequest: Equatable, Sendable {
  var chain: VirtioDescriptorChain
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

  private static func validateAndDecode(
    _ chain: VirtioDescriptorChain, memory: any VirtioMemory
  ) throws -> UInt32 {
    guard chain.readableBytes == 4 else {
      throw VirtioPmemDeviceError.requestHeaderInvalid
    }
    guard chain.writableBytes >= 4 else {
      throw VirtioPmemDeviceError.requestMissingResponse
    }
    let readable = try gatherReadableBytes(chain, memory: memory)
    return le32(readable[0..<4])
  }

  private mutating func complete(
    _ request: RetainedPmemRequest, success: Bool,
    layout: SplitVirtqueueLayout, memory: any VirtioMemory
  ) throws -> VirtioPmemQueueResult {
    // Completion ownership has already been settled by the caller. Clear the
    // retained chain before memory publication: a publication fault cannot
    // reinterpret the same host flush as a new operation later.
    retainedRequest = nil
    let response = bytesLE32(success ? 0 : UInt32.max)
    try scatterWritableBytes(response, into: request.chain, memory: memory)
    let interrupt = try requestQueue.complete(
      request.chain, bytesWritten: 4, layout: layout, memory: memory,
      features: state.acceptedFeatures)
    return .completed(interrupt: interrupt)
  }

  /// Service one requestq chain. A new flush starts the backing operation at
  /// most once. While it is in progress the same validated chain stays inside
  /// the device; completion readiness, not another guest kick, retries it.
  @discardableResult
  public mutating func processOne(
    layout: SplitVirtqueueLayout, memory: any VirtioMemory,
    backend: any VirtioPmemBackend
  ) throws -> VirtioPmemQueueResult {
    do {
      let request: RetainedPmemRequest
      if let retainedRequest {
        request = retainedRequest
      } else {
        guard let chain = try requestQueue.pop(
          layout: layout, memory: memory, features: state.acceptedFeatures)
        else { return .idle }
        let type = try Self.validateAndDecode(chain, memory: memory)
        request = RetainedPmemRequest(chain: chain, type: type)
      }

      if request.type != VirtioPmemRequestType.flush.rawValue {
        // An unknown request type is completed by the device itself. It neither
        // starts nor consumes a backing flush.
        return try complete(request, success: false, layout: layout, memory: memory)
      }

      if !flushActive {
        guard backend.beginPersistentMemoryFlush() else {
          retainedRequest = request
          return .waiting
        }
        flushActive = true
      }
      guard let completion = backend.finishPersistentMemoryFlush() else {
        retainedRequest = request
        return .waiting
      }
      flushActive = false
      return try complete(
        request, success: completion == .success, layout: layout, memory: memory)
    } catch {
      retainedRequest = nil
      flushActive = false
      if !requestQueue.broken { requestQueue = Self.brokenQueue(requestQueue) }
      throw error
    }
  }
}
