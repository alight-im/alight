/// virtio-pmem feature bits (virtio 1.3 section 5.19.3).
public enum VirtioPmemFeature {
  /// The persistent range is described as shared memory region ID 0 rather
  /// than by the start/size fields in device configuration.
  public static let sharedMemoryRegion: UInt64 = 1 << 0
}

public enum VirtioPmemRequestType: UInt32, Equatable, Sendable {
  case flush = 0
}

public enum VirtioPmemDeviceError: Error, Equatable, Sendable {
  case requestHeaderInvalid
  case requestMissingResponse
  case requestContainsExtraData
}

/// Persistence backend behind virtio-pmem. The memory range itself is mapped
/// by the machine outside the device model; the device-visible operation is
/// the persistence barrier represented by flush.
public protocol VirtioPmemBackend: Sendable {
  func flushPersistentMemory() throws
}

/// virtio-pmem device ID 27. A flush request is a four-byte little-endian
/// command in the readable stream and a four-byte return code in the writable
/// stream. Zero means success; UInt32.max is the wire encoding of -1.
public struct VirtioPmemDevice: Equatable, Sendable {
  public static let deviceID: UInt16 = 27

  public private(set) var state: VirtioDeviceState
  public private(set) var requestQueue: SplitVirtqueue
  public let regionStart: UInt64
  public let regionSize: UInt64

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

  public mutating func reset() {
    state.reset()
    requestQueue.reset()
  }

  public mutating func writeStatus(_ value: UInt8) throws {
    if value == 0 { reset() } else { try state.writeStatus(value) }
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

  @discardableResult
  public mutating func processOne(
    layout: SplitVirtqueueLayout, memory: any VirtioMemory,
    backend: any VirtioPmemBackend
  ) throws -> Bool? {
    guard let chain = try requestQueue.pop(
      layout: layout, memory: memory, features: state.acceptedFeatures)
    else { return nil }
    guard chain.readableBytes == 4 else {
      throw VirtioPmemDeviceError.requestHeaderInvalid
    }
    guard chain.writableBytes >= 4 else {
      throw VirtioPmemDeviceError.requestMissingResponse
    }
    guard chain.writableBytes == 4 else {
      throw VirtioPmemDeviceError.requestContainsExtraData
    }
    let readable = try gatherReadableBytes(chain, memory: memory)
    let type = le32(readable[0..<4])
    let result: UInt32
    if type == VirtioPmemRequestType.flush.rawValue {
      do {
        try backend.flushPersistentMemory()
        result = 0
      } catch {
        result = UInt32.max
      }
    } else {
      result = UInt32.max
    }
    try scatterWritableBytes(bytesLE32(result), into: chain, memory: memory)
    return try requestQueue.complete(
      chain, bytesWritten: 4, layout: layout, memory: memory,
      features: state.acceptedFeatures)
  }
}
