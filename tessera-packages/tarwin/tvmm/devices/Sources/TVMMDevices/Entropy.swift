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
  private var retainedRequest: VirtioDescriptorChain?

  public init(commonFeatures: UInt64 = VirtioFeature.ringIndirectDescriptor
    | VirtioFeature.ringEventIndex)
  {
    state = VirtioDeviceState(offeredFeatures: commonFeatures)
    requestQueue = SplitVirtqueue()
    retainedRequest = nil
  }

  public mutating func reset() {
    state.reset()
    requestQueue.reset()
    // Reset is the cancellation point of a retained request. `.wait` means
    // the entropy source produced nothing, so dropping the chain cannot lose
    // committed output.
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
    do {
      let chain: VirtioDescriptorChain
      if let retainedRequest {
        chain = retainedRequest
      } else {
        guard let popped = try requestQueue.pop(
          layout: layout, memory: memory, features: state.acceptedFeatures)
        else { return .idle }

        guard popped.readableBytes == 0 else {
          throw VirtioEntropyError.requestContainsReadableBuffer
        }
        guard popped.writableBytes != 0 else {
          throw VirtioEntropyError.requestHasNoWritableCapacity
        }
        guard popped.writableBytes <= UInt64(Int.max) else {
          throw VirtioEntropyError.lengthDoesNotFitHost
        }
        chain = popped
      }

      let capacity = Int(chain.writableBytes)
      switch entropy.randomBytes(maximum: capacity) {
      case .wait:
        retainedRequest = chain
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
}
