/// A synchronous entropy source behind the virtio entropy device. The
/// device model asks for at most the writable bytes in one request; a source
/// may return fewer bytes when that is what the host can provide without
/// waiting, but virtio requires at least one byte for a completed request.
public protocol VirtioEntropySource: Sendable {
  func randomBytes(maximum count: Int) -> [UInt8]
}

public enum VirtioEntropyError: Error, Equatable, Sendable {
  case requestContainsReadableBuffer
  case requestHasNoWritableCapacity
  case entropySourceReturnedNoBytes
  case entropySourceReturnedTooManyBytes
  case lengthDoesNotFitHost
}

/// virtio entropy device, device ID 4 (virtio 1.3 section 5.4). It has one
/// request queue, no device-specific feature bits and no configuration
/// space. The type owns the exact chain-direction and used-length behavior;
/// PCI/MSI-X or MMIO presentation belongs to the transport layer.
public struct VirtioEntropyDevice: Equatable, Sendable {
  public static let deviceID: UInt16 = 4

  public private(set) var state: VirtioDeviceState
  public private(set) var requestQueue: SplitVirtqueue

  public init(commonFeatures: UInt64 = VirtioFeature.ringIndirectDescriptor
    | VirtioFeature.ringEventIndex)
  {
    state = VirtioDeviceState(offeredFeatures: commonFeatures)
    requestQueue = SplitVirtqueue()
  }

  public mutating func reset() {
    state.reset()
    requestQueue.reset()
  }

  /// Transport write of the device status byte.
  public mutating func writeStatus(_ value: UInt8) throws {
    if value == 0 { reset() } else { try state.writeStatus(value) }
  }

  /// Transport write of the complete feature selection.
  public mutating func selectFeatures(_ selection: UInt64) throws {
    try state.selectFeatures(selection)
  }

  /// Service one requestq entry. The result is nil when none is available,
  /// otherwise whether completing it requires a used-buffer interrupt under
  /// the negotiated ring features.
  ///
  /// Every descriptor in an entropy request is device-writable. The device
  /// writes one or more random bytes, publishes exactly that number as the
  /// used length, and may use less than the supplied capacity.
  @discardableResult
  public mutating func processOne(
    layout: SplitVirtqueueLayout, memory: any VirtioMemory,
    entropy: any VirtioEntropySource
  ) throws -> Bool? {
    guard let chain = try requestQueue.pop(
      layout: layout, memory: memory, features: state.acceptedFeatures)
    else { return nil }

    guard chain.readableBytes == 0 else {
      throw VirtioEntropyError.requestContainsReadableBuffer
    }
    guard chain.writableBytes != 0 else {
      throw VirtioEntropyError.requestHasNoWritableCapacity
    }
    guard chain.writableBytes <= UInt64(Int.max) else {
      throw VirtioEntropyError.lengthDoesNotFitHost
    }

    let capacity = Int(chain.writableBytes)
    let random = entropy.randomBytes(maximum: capacity)
    guard !random.isEmpty else { throw VirtioEntropyError.entropySourceReturnedNoBytes }
    guard random.count <= capacity else {
      throw VirtioEntropyError.entropySourceReturnedTooManyBytes
    }
    try scatterWritableBytes(random, into: chain, memory: memory)
    return try requestQueue.complete(
      chain, bytesWritten: UInt64(random.count), layout: layout,
      memory: memory, features: state.acceptedFeatures)
  }
}
