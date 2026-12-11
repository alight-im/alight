/// The entropy answer of the host source. Byte ownership moves from source
/// to device only in `.bytes`; `.wait` is definite pre-generation
/// backpressure, meaning no entropy was consumed or produced and the device
/// keeps the descriptor head inside the device. virtio requires at least one
/// byte for a completed request, so an empty byte answer is a backend
/// contract violation rather than completion.
public enum VirtioEntropyAnswer: Equatable, Sendable {
  case bytes([UInt8])
  case wait
}

/// An entropy source behind the virtio entropy device. The device model asks
/// for at most the writable bytes in one request; a source may answer fewer
/// bytes when that is what the host can provide without waiting. When none is
/// presently available it answers `.wait`, never an empty completion.
public protocol VirtioEntropySource: Sendable {
  func randomBytes(maximum count: Int) -> VirtioEntropyAnswer
}

public enum VirtioEntropyError: Error, Equatable, Sendable {
  case requestContainsReadableBuffer
  case requestHasNoWritableCapacity
  case entropySourceReturnedNoBytes
  case entropySourceReturnedTooManyBytes
  case lengthDoesNotFitHost
  /// The transport serviced a queue format feature negotiation did not
  /// select. This is composition misuse rather than guest input.
  case ringModeNotNegotiated
  /// The transport reset a queue although VIRTIO_F_RING_RESET was not
  /// negotiated. This is composition misuse rather than guest input: the
  /// transport must not expose its queue-reset register without the feature.
  case ringResetNotNegotiated
}

/// What one request-queue service call did. `.waiting` means the chain head
/// is retained inside the device behind definite entropy-source backpressure
/// and nothing was published; the next call retries it before consuming
/// younger work on the queue.
public enum VirtioEntropyQueueResult: Equatable, Sendable {
  case idle
  case waiting
  case completed(interrupt: Bool)
}

/// virtio entropy device, device ID 4 (virtio 1.3 section 5.4). It has one
/// request queue, no device-specific feature bits and no configuration
/// space. The type owns the exact chain-direction, backpressure and
/// used-length behavior; PCI/MSI-X or MMIO presentation belongs to the
/// transport layer.
public struct VirtioEntropyDevice: Equatable, Sendable {
  public static let deviceID: UInt16 = 4

  public private(set) var state: VirtioDeviceState
  public private(set) var requestQueue: SplitVirtqueue
  public private(set) var packedRequestQueue: PackedVirtqueue
  private var retainedRequest: RetainedRequest?

  /// One chain whose entropy source answered `.wait`. The ring format is
  /// part of the value so a split and a packed retry can never be confused.
  private enum RetainedRequest: Equatable, Sendable {
    case split(VirtioDescriptorChain)
    case packed(PackedVirtqueueChain)
  }

  public init(commonFeatures: UInt64 = VirtioFeature.ringIndirectDescriptor
    | VirtioFeature.ringEventIndex)
  {
    state = VirtioDeviceState(offeredFeatures: commonFeatures)
    requestQueue = SplitVirtqueue()
    packedRequestQueue = PackedVirtqueue()
    retainedRequest = nil
  }

  public mutating func reset() {
    state.reset()
    requestQueue.reset()
    packedRequestQueue.reset()
    // Reset is the cancellation point of a retained request. `.wait` means
    // the entropy source produced nothing, so dropping the chain cannot lose
    // committed output.
    retainedRequest = nil
  }

  /// Reset the one request queue without touching the rest of the device,
  /// the virtio 1.3 section 2.6.1 operation a transport exposes through its
  /// queue-reset register when VIRTIO_F_RING_RESET is negotiated. The queue's
  /// available and used state returns to its default, including the broken
  /// state a protocol violation latched: no further requests are executed
  /// from it and nothing more is published or notified for it. A chain
  /// retained behind entropy-source backpressure is dropped without
  /// completion exactly as device reset cancels it — `.wait` means the
  /// source produced nothing, so no committed output is lost — while the
  /// feature negotiation, the device status and every other device-visible
  /// fact are untouched. Re-enabling the queue is the transport's ordinary
  /// queue initialization, whose configuration this model observes on the
  /// next service call. Servicing a queue whose reset was never negotiated
  /// is composition misuse rather than guest input.
  public mutating func resetQueue() throws {
    guard state.acceptedFeatures & VirtioFeature.ringReset != 0 else {
      throw VirtioEntropyError.ringResetNotNegotiated
    }
    requestQueue.reset()
    packedRequestQueue.reset()
    retainedRequest = nil
  }

  /// Transport write of the device status byte.
  public mutating func writeStatus(_ value: UInt8) throws {
    if value == 0 { reset() } else { try state.writeStatus(value) }
  }

  /// Transport write of the complete feature selection.
  public mutating func selectFeatures(_ selection: UInt64) throws {
    try state.selectFeatures(selection)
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

  private static func writableCapacity(
    readableBytes: UInt64, writableBytes: UInt64
  ) throws -> Int {
    guard readableBytes == 0 else {
      throw VirtioEntropyError.requestContainsReadableBuffer
    }
    guard writableBytes != 0 else {
      throw VirtioEntropyError.requestHasNoWritableCapacity
    }
    guard writableBytes <= UInt64(Int.max) else {
      throw VirtioEntropyError.lengthDoesNotFitHost
    }
    return Int(writableBytes)
  }

  /// Service one requestq entry.
  ///
  /// Every descriptor in an entropy request is device-writable. The device
  /// writes one or more random bytes, publishes exactly that number as the
  /// used length, and may use less than the supplied capacity. Host `.wait`
  /// retains the chain head inside the device: no byte is written, no used
  /// element is published and no younger chain may pass it. Device reset is
  /// the cancellation point.
  @discardableResult
  public mutating func processOne(
    layout: SplitVirtqueueLayout, memory: any VirtioMemory,
    entropy: any VirtioEntropySource
  ) throws -> VirtioEntropyQueueResult {
    guard state.acceptedFeatures & VirtioFeature.ringPacked == 0 else {
      throw VirtioEntropyError.ringModeNotNegotiated
    }
    do {
      let chain: VirtioDescriptorChain
      if case .split(let retained)? = retainedRequest {
        chain = retained
      } else if retainedRequest != nil {
        throw VirtioEntropyError.ringModeNotNegotiated
      } else {
        guard let popped = try requestQueue.pop(
          layout: layout, memory: memory, features: state.acceptedFeatures)
        else { return .idle }
        _ = try Self.writableCapacity(
          readableBytes: popped.readableBytes, writableBytes: popped.writableBytes)
        chain = popped
      }

      let capacity = Int(chain.writableBytes)
      switch entropy.randomBytes(maximum: capacity) {
      case .wait:
        retainedRequest = .split(chain)
        return .waiting
      case .bytes(let random):
        guard !random.isEmpty else { throw VirtioEntropyError.entropySourceReturnedNoBytes }
        guard random.count <= capacity else {
          throw VirtioEntropyError.entropySourceReturnedTooManyBytes
        }
        // Completion failure after the entropy answer cannot retake the
        // bytes as a different request: they changed ownership exactly once.
        retainedRequest = nil
        try scatterWritableBytes(random, into: chain, memory: memory)
        let interrupt = try requestQueue.complete(
          chain, bytesWritten: UInt64(random.count), layout: layout,
          memory: memory, features: state.acceptedFeatures)
        return .completed(interrupt: interrupt)
      }
    } catch {
      retainedRequest = nil
      if !requestQueue.broken { requestQueue = Self.brokenQueue(requestQueue) }
      throw error
    }
  }

  /// Service one requestq entry of a packed ring selected by feature
  /// negotiation. The device-visible data behavior is exactly the split-ring
  /// behavior above; only availability detection, list metadata and the one
  /// used descriptor's placement are packed-ring operations.
  @discardableResult
  public mutating func processOnePacked(
    layout: PackedVirtqueueLayout, memory: any VirtioMemory,
    entropy: any VirtioEntropySource
  ) throws -> VirtioEntropyQueueResult {
    guard state.acceptedFeatures & VirtioFeature.ringPacked != 0 else {
      throw VirtioEntropyError.ringModeNotNegotiated
    }
    do {
      let chain: PackedVirtqueueChain
      if case .packed(let retained)? = retainedRequest {
        chain = retained
      } else if retainedRequest != nil {
        throw VirtioEntropyError.ringModeNotNegotiated
      } else {
        guard let popped = try packedRequestQueue.pop(
          layout: layout, memory: memory, features: state.acceptedFeatures)
        else { return .idle }
        _ = try Self.writableCapacity(
          readableBytes: popped.readableBytes, writableBytes: popped.writableBytes)
        chain = popped
      }

      let capacity = Int(chain.writableBytes)
      switch entropy.randomBytes(maximum: capacity) {
      case .wait:
        retainedRequest = .packed(chain)
        return .waiting
      case .bytes(let random):
        guard !random.isEmpty else { throw VirtioEntropyError.entropySourceReturnedNoBytes }
        guard random.count <= capacity else {
          throw VirtioEntropyError.entropySourceReturnedTooManyBytes
        }
        // As in the split ring, the entropy answer cannot be taken back once
        // the host produced it; publication failure is device corruption,
        // not a retry of the same bytes as a younger request.
        retainedRequest = nil
        try scatterWritableBytes(random, into: chain, memory: memory)
        let interrupt = try packedRequestQueue.complete(
          chain, bytesWritten: UInt64(random.count), layout: layout,
          memory: memory, features: state.acceptedFeatures)
        return .completed(interrupt: interrupt)
      }
    } catch {
      retainedRequest = nil
      if !packedRequestQueue.broken { packedRequestQueue = Self.brokenQueue(packedRequestQueue) }
      throw error
    }
  }
}
