/// virtio-blk feature bits (virtio 1.3 section 5.2.3). The values are bit
/// numbers in the virtio feature space, shifted here into a UInt64 mask.
public enum VirtioBlockFeature {
  public static let sizeMaximum: UInt64 = 1 << 1
  public static let segmentMaximum: UInt64 = 1 << 2
  public static let geometry: UInt64 = 1 << 4
  public static let readOnly: UInt64 = 1 << 5
  public static let blockSize: UInt64 = 1 << 6
  public static let flush: UInt64 = 1 << 9
  public static let topology: UInt64 = 1 << 10
  public static let configurationWriteback: UInt64 = 1 << 11
  public static let multiQueue: UInt64 = 1 << 12
  public static let discard: UInt64 = 1 << 13
  public static let writeZeroes: UInt64 = 1 << 14
  public static let lifetime: UInt64 = 1 << 15
  public static let secureErase: UInt64 = 1 << 16
}

public enum VirtioBlockRequestType: UInt32, Equatable, Sendable {
  case input = 0
  case output = 1
  case flush = 4
  case getID = 8
  case getLifetime = 10
  case discard = 11
  case writeZeroes = 13
  case secureErase = 14
}

public enum VirtioBlockStatus: UInt8, Error, Equatable, Sendable {
  case ok = 0
  case ioError = 1
  case unsupported = 2
}

public enum VirtioBlockBackendError: Error, Equatable, Sendable {
  case io
  case unsupported
  case invalidRange
}

/// One discard, write-zeroes or secure-erase segment. `unmap` is meaningful
/// only for write-zeroes; the device model validates that rule before the
/// backend sees the range.
public struct VirtioBlockRange: Equatable, Sendable {
  public let sector: UInt64
  public let sectorCount: UInt32
  public let unmap: Bool

  public init(sector: UInt64, sectorCount: UInt32, unmap: Bool = false) {
    self.sector = sector
    self.sectorCount = sectorCount
    self.unmap = unmap
  }

  public var byteOffset: UInt64 { sector &* 512 }
  public var byteLength: UInt64 { UInt64(sectorCount) &* 512 }
}

/// The lifetime information returned by VIRTIO_BLK_T_GET_LIFETIME.
public struct VirtioBlockLifetime: Equatable, Sendable {
  public let preEOLInfo: UInt16
  public let deviceLifetimeEstimateTypeA: UInt16
  public let deviceLifetimeEstimateTypeB: UInt16

  public init(preEOLInfo: UInt16, deviceLifetimeEstimateTypeA: UInt16, deviceLifetimeEstimateTypeB: UInt16) {
    self.preEOLInfo = preEOLInfo
    self.deviceLifetimeEstimateTypeA = deviceLifetimeEstimateTypeA
    self.deviceLifetimeEstimateTypeB = deviceLifetimeEstimateTypeB
  }
}

/// Synchronous storage behind a virtio block device. Methods throw `.io`
/// when the backing store itself fails and `.unsupported` when the operation
/// is not meaningful for it. All offsets and lengths are bytes, while the
/// ranges visible to the guest remain in the protocol's 512-byte units.
public protocol VirtioBlockBackend: Sendable {
  func readBlocks(at byteOffset: UInt64, count: Int) throws -> [UInt8]
  func writeBlocks(at byteOffset: UInt64, bytes: [UInt8]) throws
  func flushBlocks() throws
  func discardBlocks(_ ranges: [VirtioBlockRange]) throws
  func writeZeroesBlocks(_ ranges: [VirtioBlockRange]) throws
  func secureEraseBlocks(_ ranges: [VirtioBlockRange]) throws
  func blockDeviceID() -> [UInt8]?
  func blockLifetime() -> VirtioBlockLifetime?
}

extension VirtioBlockBackend {
  public func flushBlocks() throws { throw VirtioBlockBackendError.unsupported }
  public func discardBlocks(_ ranges: [VirtioBlockRange]) throws { throw VirtioBlockBackendError.unsupported }
  public func writeZeroesBlocks(_ ranges: [VirtioBlockRange]) throws { throw VirtioBlockBackendError.unsupported }
  public func secureEraseBlocks(_ ranges: [VirtioBlockRange]) throws { throw VirtioBlockBackendError.unsupported }
  public func blockDeviceID() -> [UInt8]? { nil }
  public func blockLifetime() -> VirtioBlockLifetime? { nil }
}

/// Device-independent virtio-blk configuration fields. The encoded form is
/// exactly the virtio 1.3 `virtio_blk_config` layout; fields whose feature
/// bits were not offered remain zero as the specification requires.
public struct VirtioBlockConfiguration: Equatable, Sendable {
  public var capacitySectors: UInt64
  public var sizeMaximum: UInt32
  public var segmentMaximum: UInt32
  public var cylinders: UInt16
  public var heads: UInt8
  public var sectors: UInt8
  public var blockSize: UInt32
  public var physicalBlockExponent: UInt8
  public var alignmentOffset: UInt8
  public var minimumIOSize: UInt16
  public var optimalIOSize: UInt32
  public var initialWriteback: UInt8
  public var queueCount: UInt16
  public var maximumDiscardSectors: UInt32
  public var maximumDiscardSegments: UInt32
  public var discardSectorAlignment: UInt32
  public var maximumWriteZeroesSectors: UInt32
  public var maximumWriteZeroesSegments: UInt32
  public var writeZeroesMayUnmap: Bool
  public var maximumSecureEraseSectors: UInt32
  public var maximumSecureEraseSegments: UInt32
  public var secureEraseSectorAlignment: UInt32

  public init(
    capacitySectors: UInt64,
    sizeMaximum: UInt32 = 0,
    segmentMaximum: UInt32 = 0,
    cylinders: UInt16 = 0,
    heads: UInt8 = 0,
    sectors: UInt8 = 0,
    blockSize: UInt32 = 512,
    physicalBlockExponent: UInt8 = 0,
    alignmentOffset: UInt8 = 0,
    minimumIOSize: UInt16 = 0,
    optimalIOSize: UInt32 = 0,
    initialWriteback: UInt8 = 0,
    queueCount: UInt16 = 1,
    maximumDiscardSectors: UInt32 = 0,
    maximumDiscardSegments: UInt32 = 0,
    discardSectorAlignment: UInt32 = 0,
    maximumWriteZeroesSectors: UInt32 = 0,
    maximumWriteZeroesSegments: UInt32 = 0,
    writeZeroesMayUnmap: Bool = false,
    maximumSecureEraseSectors: UInt32 = 0,
    maximumSecureEraseSegments: UInt32 = 0,
    secureEraseSectorAlignment: UInt32 = 0
  ) {
    precondition(queueCount >= 1)
    precondition(initialWriteback <= 1)
    self.capacitySectors = capacitySectors
    self.sizeMaximum = sizeMaximum
    self.segmentMaximum = segmentMaximum
    self.cylinders = cylinders
    self.heads = heads
    self.sectors = sectors
    self.blockSize = blockSize
    self.physicalBlockExponent = physicalBlockExponent
    self.alignmentOffset = alignmentOffset
    self.minimumIOSize = minimumIOSize
    self.optimalIOSize = optimalIOSize
    self.initialWriteback = initialWriteback
    self.queueCount = queueCount
    self.maximumDiscardSectors = maximumDiscardSectors
    self.maximumDiscardSegments = maximumDiscardSegments
    self.discardSectorAlignment = discardSectorAlignment
    self.maximumWriteZeroesSectors = maximumWriteZeroesSectors
    self.maximumWriteZeroesSegments = maximumWriteZeroesSegments
    self.writeZeroesMayUnmap = writeZeroesMayUnmap
    self.maximumSecureEraseSectors = maximumSecureEraseSectors
    self.maximumSecureEraseSegments = maximumSecureEraseSegments
    self.secureEraseSectorAlignment = secureEraseSectorAlignment
  }
}

public enum VirtioBlockDeviceError: Error, Equatable, Sendable {
  case requestHeaderTooShort
  case requestMissingStatusByte
  case requestHasWritableDataAfterReadableData
  case invalidQueueIndex
  case lengthDoesNotFitHost
}

/// A backend-independent virtio block device (device ID 2). It implements
/// modern request framing, read/write/flush/get-ID/lifetime, multi-queue
/// operation, discard, write-zeroes and secure erase. Zoned operation is not
/// offered by a reference disk unless a zoned backend is added; unsupported
/// zoned request types therefore complete as VIRTIO_BLK_S_UNSUPP, exactly as
/// required when the feature was not negotiated.
public struct VirtioBlockDevice: Equatable, Sendable {
  public static let deviceID: UInt16 = 2

  public private(set) var state: VirtioDeviceState
  public private(set) var queues: [SplitVirtqueue]
  public private(set) var configuration: VirtioBlockConfiguration
  public private(set) var writeback: UInt8
  private let readOnly: Bool
  private let supportsSecureErase: Bool
  private let supportsLifetime: Bool

  public init(
    configuration: VirtioBlockConfiguration,
    readOnly: Bool = false,
    supportsSecureErase: Bool = false,
    supportsLifetime: Bool = false,
    geometry: Bool = false,
    supportsConfigurationWriteback: Bool = true,
    commonFeatures: UInt64 = VirtioFeature.ringIndirectDescriptor | VirtioFeature.ringEventIndex
  ) {
    var features = commonFeatures
      | VirtioBlockFeature.sizeMaximum
      | VirtioBlockFeature.segmentMaximum
      | VirtioBlockFeature.blockSize
      | VirtioBlockFeature.flush
      | VirtioBlockFeature.topology
      | VirtioBlockFeature.discard
      | VirtioBlockFeature.writeZeroes
    if geometry { features |= VirtioBlockFeature.geometry }
    if readOnly { features |= VirtioBlockFeature.readOnly }
    if configuration.queueCount > 1 { features |= VirtioBlockFeature.multiQueue }
    if supportsSecureErase { features |= VirtioBlockFeature.secureErase }
    if supportsLifetime { features |= VirtioBlockFeature.lifetime }
    if supportsConfigurationWriteback { features |= VirtioBlockFeature.configurationWriteback }
    self.state = VirtioDeviceState(offeredFeatures: features)
    self.queues = [SplitVirtqueue](repeating: SplitVirtqueue(), count: Int(configuration.queueCount))
    self.configuration = configuration
    self.writeback = configuration.initialWriteback
    self.readOnly = readOnly
    self.supportsSecureErase = supportsSecureErase
    self.supportsLifetime = supportsLifetime
  }

  public var queueCount: Int {
    if state.acceptedFeatures & VirtioBlockFeature.multiQueue != 0 {
      return queues.count
    }
    return 1
  }

  public mutating func reset() {
    state.reset()
    for index in queues.indices { queues[index].reset() }
    writeback = configuration.initialWriteback
  }

  public mutating func writeStatus(_ value: UInt8) throws {
    if value == 0 {
      reset()
      return
    }
    let wasFeaturesOK = state.status.contains(.featuresOK)
    try state.writeStatus(value)
    if !wasFeaturesOK, state.status.contains(.featuresOK),
      state.acceptedFeatures & VirtioBlockFeature.configurationWriteback != 0,
      state.acceptedFeatures & VirtioBlockFeature.flush == 0
    {
      writeback = 0
    }
  }

  public mutating func selectFeatures(_ selection: UInt64) throws {
    try state.selectFeatures(selection)
  }

  /// A capacity change is a device-initiated configuration change and is
  /// visible through the transport's configuration generation interrupt.
  public mutating func setCapacitySectors(_ capacity: UInt64) {
    if configuration.capacitySectors != capacity {
      configuration.capacitySectors = capacity
      state.configurationChanged()
    }
  }

  /// Encode the complete virtio 1.3 configuration structure. The final twelve
  /// zoned bytes are zero because this model does not offer VIRTIO_BLK_F_ZONED.
  public func configurationBytes() -> [UInt8] {
    var bytes: [UInt8] = []
    bytes.reserveCapacity(96)
    bytes += bytesLE64(configuration.capacitySectors)
    bytes += bytesLE32(configuration.sizeMaximum)
    bytes += bytesLE32(configuration.segmentMaximum)
    bytes += bytesLE16(configuration.cylinders)
    bytes.append(configuration.heads)
    bytes.append(configuration.sectors)
    bytes += bytesLE32(configuration.blockSize)
    bytes.append(configuration.physicalBlockExponent)
    bytes.append(configuration.alignmentOffset)
    bytes += bytesLE16(configuration.minimumIOSize)
    bytes += bytesLE32(configuration.optimalIOSize)
    bytes.append(writeback)
    bytes.append(0)
    bytes += bytesLE16(configuration.queueCount)
    bytes += bytesLE32(configuration.maximumDiscardSectors)
    bytes += bytesLE32(configuration.maximumDiscardSegments)
    bytes += bytesLE32(configuration.discardSectorAlignment)
    bytes += bytesLE32(configuration.maximumWriteZeroesSectors)
    bytes += bytesLE32(configuration.maximumWriteZeroesSegments)
    bytes.append(configuration.writeZeroesMayUnmap ? 1 : 0)
    bytes += [0, 0, 0]
    bytes += bytesLE32(configuration.maximumSecureEraseSectors)
    bytes += bytesLE32(configuration.maximumSecureEraseSegments)
    bytes += bytesLE32(configuration.secureEraseSectorAlignment)
    bytes += [UInt8](repeating: 0, count: 24)
    return bytes
  }

  /// Device configuration writes. virtio configuration fields are read-only
  /// except `writeback`; writes to all other bytes have no effect. A partial
  /// write covering that byte behaves exactly like a byte write.
  public mutating func writeConfiguration(at offset: Int, bytes: [UInt8]) {
    guard state.acceptedFeatures & VirtioBlockFeature.configurationWriteback != 0 else { return }
    guard offset >= 0, offset <= 32, offset + bytes.count > 32, bytes.count > 0 else { return }
    let value = bytes[32 - offset]
    guard value <= 1 else { return }
    writeback = value
  }

  private func rangeFits(sector: UInt64, byteLength: UInt64) -> Bool {
    byteLength % 512 == 0
      && sector <= configuration.capacitySectors
      && byteLength / 512 <= configuration.capacitySectors - sector
      && sector <= UInt64.max / 512
      && byteLength <= UInt64.max - sector * 512
  }

  private func parseRanges(
    _ payload: [UInt8], maximumSegments: UInt32, maximumSectors: UInt32,
    allowUnmap: Bool
  ) -> Result<[VirtioBlockRange], VirtioBlockStatus> {
    guard payload.count >= 16, payload.count % 16 == 0,
      payload.count / 16 <= Int(maximumSegments)
    else { return .failure(.ioError) }
    var ranges: [VirtioBlockRange] = []
    ranges.reserveCapacity(payload.count / 16)
    for index in 0..<(payload.count / 16) {
      let base = index * 16
      let sector = le64(payload[base..<(base + 8)])
      let count = le32(payload[(base + 8)..<(base + 12)])
      let flags = le32(payload[(base + 12)..<(base + 16)])
      let unmap = flags & 1 != 0
      if flags & ~UInt32(1) != 0 || (!allowUnmap && unmap) {
        return .failure(.unsupported)
      }
      guard count <= maximumSectors,
        rangeFits(sector: sector, byteLength: UInt64(count) * 512)
      else { return .failure(.ioError) }
      ranges.append(VirtioBlockRange(sector: sector, sectorCount: count, unmap: unmap))
    }
    return .success(ranges)
  }

  private static func backendStatus(_ operation: () throws -> Void) -> VirtioBlockStatus {
    do {
      try operation()
      return .ok
    } catch VirtioBlockBackendError.unsupported {
      return .unsupported
    } catch {
      return .ioError
    }
  }

  /// Write bytes into the logical writable stream of a chain at a stream
  /// offset. This is the inverse of concatenating writable descriptors.
  private func writeWritableStream(
    _ bytes: [UInt8], at streamOffset: UInt64, chain: VirtioDescriptorChain,
    memory: any VirtioMemory
  ) throws {
    var remainingOffset = streamOffset
    var inputOffset = 0
    for segment in chain.segments where segment.writable {
      if remainingOffset >= segment.length {
        remainingOffset -= segment.length
        continue
      }
      let available = segment.length - remainingOffset
      guard available <= UInt64(Int.max), segment.length <= UInt64(Int.max) else {
        throw VirtioBlockDeviceError.lengthDoesNotFitHost
      }
      let count = min(Int(available), bytes.count - inputOffset)
      if count != 0 {
        try memory.writeBytes(
          at: segment.address + remainingOffset,
          bytes: Array(bytes[inputOffset..<(inputOffset + count)]))
        inputOffset += count
        if inputOffset == bytes.count { return }
      }
      remainingOffset = 0
    }
  }

  /// Service one request on a request queue. The completion status is written
  /// to the final byte of the writable descriptor stream even when request
  /// validation fails; the device then publishes the number of writable bytes
  /// it actually wrote, as virtio requires for used lengths.
  @discardableResult
  public mutating func processOne(
    queue queueIndex: Int, layout: SplitVirtqueueLayout, memory: any VirtioMemory,
    backend: any VirtioBlockBackend
  ) throws -> Bool? {
    guard queueIndex >= 0 && queueIndex < queueCount else {
      throw VirtioBlockDeviceError.invalidQueueIndex
    }
    guard let chain = try queues[queueIndex].pop(
      layout: layout, memory: memory, features: state.acceptedFeatures)
    else { return nil }

    guard chain.writableBytes >= 1 else {
      throw VirtioBlockDeviceError.requestMissingStatusByte
    }
    let dataWritableBytes = chain.writableBytes - 1
    let readable = try gatherReadableBytes(chain, memory: memory)
    guard readable.count >= 16 else {
      throw VirtioBlockDeviceError.requestHeaderTooShort
    }

    let type = le32(readable[0..<4])
    let sector = le64(readable[8..<16])
    let data = Array(readable.dropFirst(16))
    var status: VirtioBlockStatus = .unsupported
    var bytesWritten: UInt64 = 0

    func finishData(_ bytes: [UInt8]) throws {
      try writeWritableStream(bytes, at: 0, chain: chain, memory: memory)
      bytesWritten += UInt64(bytes.count)
    }

    switch type {
    case VirtioBlockRequestType.input.rawValue:
      let length = dataWritableBytes
      guard data.isEmpty, length % 512 == 0,
        length <= UInt64(Int.max), rangeFits(sector: sector, byteLength: length)
      else {
        status = .ioError
        break
      }
      do {
        let bytes = try backend.readBlocks(
          at: sector * 512, count: Int(length))
        guard bytes.count == Int(length) else {
          status = .ioError
          break
        }
        try finishData(bytes)
        status = .ok
      } catch VirtioBlockBackendError.unsupported {
        status = .unsupported
      } catch {
        status = .ioError
      }

    case VirtioBlockRequestType.output.rawValue:
      guard dataWritableBytes == 0, UInt64(data.count) % 512 == 0,
        rangeFits(sector: sector, byteLength: UInt64(data.count))
      else {
        status = .ioError
        break
      }
      if state.offeredFeatures & VirtioBlockFeature.readOnly != 0 {
        status = .ioError
        break
      }
      status = Self.backendStatus {
        try backend.writeBlocks(at: sector * 512, bytes: data)
      }

    case VirtioBlockRequestType.flush.rawValue:
      guard sector == 0, data.isEmpty, dataWritableBytes == 0 else {
        status = .ioError
        break
      }
      guard state.acceptedFeatures & VirtioBlockFeature.flush != 0 else {
        status = .unsupported
        break
      }
      status = Self.backendStatus { try backend.flushBlocks() }

    case VirtioBlockRequestType.getID.rawValue:
      guard data.isEmpty, dataWritableBytes == 20 else {
        status = .ioError
        break
      }
      var id = [UInt8](repeating: 0, count: 20)
      if let source = backend.blockDeviceID() {
        for index in 0..<min(20, source.count) { id[index] = source[index] }
      }
      try finishData(id)
      status = .ok

    case VirtioBlockRequestType.getLifetime.rawValue:
      guard supportsLifetime, state.acceptedFeatures & VirtioBlockFeature.lifetime != 0 else {
        status = .unsupported
        break
      }
      guard data.isEmpty, dataWritableBytes == 6 else {
        status = .ioError
        break
      }
      guard let lifetime = backend.blockLifetime() else {
        status = .ioError
        break
      }
      try finishData(
        bytesLE16(lifetime.preEOLInfo)
          + bytesLE16(lifetime.deviceLifetimeEstimateTypeA)
          + bytesLE16(lifetime.deviceLifetimeEstimateTypeB))
      status = .ok

    case VirtioBlockRequestType.discard.rawValue,
      VirtioBlockRequestType.writeZeroes.rawValue,
      VirtioBlockRequestType.secureErase.rawValue:

      let feature: UInt64
      let supported: Bool
      let maximumSegments: UInt32
      let maximumSectors: UInt32
      let isDiscard = type == VirtioBlockRequestType.discard.rawValue
      let isWriteZeroes = type == VirtioBlockRequestType.writeZeroes.rawValue
      if isDiscard {
        feature = VirtioBlockFeature.discard
        supported = true
        maximumSegments = configuration.maximumDiscardSegments
        maximumSectors = configuration.maximumDiscardSectors
      } else if isWriteZeroes {
        feature = VirtioBlockFeature.writeZeroes
        supported = true
        maximumSegments = configuration.maximumWriteZeroesSegments
        maximumSectors = configuration.maximumWriteZeroesSectors
      } else {
        feature = VirtioBlockFeature.secureErase
        supported = supportsSecureErase
        maximumSegments = configuration.maximumSecureEraseSegments
        maximumSectors = configuration.maximumSecureEraseSectors
      }

      guard supported, state.acceptedFeatures & feature != 0 else {
        status = .unsupported
        break
      }
      guard dataWritableBytes == 0, !data.isEmpty else {
        status = .ioError
        break
      }
      if state.offeredFeatures & VirtioBlockFeature.readOnly != 0 {
        status = .ioError
        break
      }
      switch parseRanges(
        data, maximumSegments: maximumSegments, maximumSectors: maximumSectors,
        allowUnmap: isWriteZeroes)
      {
      case .failure(let failure):
        status = failure
      case .success(let ranges):
        if isDiscard {
          status = Self.backendStatus { try backend.discardBlocks(ranges) }
        } else if isWriteZeroes {
          status = Self.backendStatus { try backend.writeZeroesBlocks(ranges) }
        } else {
          status = Self.backendStatus { try backend.secureEraseBlocks(ranges) }
        }
      }

    default:
      // This includes every zoned request type while VIRTIO_BLK_F_ZONED is
      // not negotiated, as well as request numbers outside virtio 1.3.
      status = .unsupported
    }

    // The status byte is the final byte of the device-writable stream. It is
    // written even for malformed requests that had the correct outer framing.
    try writeWritableStream(
      [status.rawValue], at: dataWritableBytes, chain: chain, memory: memory)
    bytesWritten += 1
    return try queues[queueIndex].complete(
      chain, bytesWritten: bytesWritten, layout: layout,
      memory: memory, features: state.acceptedFeatures)
  }
}

/// A small in-memory block backend used by simulations and by tests of the
/// device model. Discard is implemented as zero-fill, which is one of the
/// behaviors the virtio specification permits a guest to observe.
public final class InMemoryBlockBackend: VirtioBlockBackend, @unchecked Sendable {
  public private(set) var storage: [UInt8]
  public private(set) var discardLog: [VirtioBlockRange]
  public private(set) var writeZeroesLog: [VirtioBlockRange]
  public private(set) var secureEraseLog: [VirtioBlockRange]
  public private(set) var flushCount: Int
  public let identifier: [UInt8]?
  public let lifetime: VirtioBlockLifetime?

  public init(capacitySectors: UInt64, identifier: [UInt8]? = nil, lifetime: VirtioBlockLifetime? = nil) {
    precondition(capacitySectors <= UInt64(Int.max / 512))
    storage = [UInt8](repeating: 0, count: Int(capacitySectors) * 512)
    discardLog = []
    writeZeroesLog = []
    secureEraseLog = []
    flushCount = 0
    self.identifier = identifier
    self.lifetime = lifetime
  }

  private func checkedRange(at byteOffset: UInt64, count: Int) throws -> Range<Int> {
    guard byteOffset <= UInt64(storage.count), count >= 0,
      UInt64(count) <= UInt64(storage.count) - byteOffset,
      byteOffset <= UInt64(Int.max)
    else { throw VirtioBlockBackendError.invalidRange }
    let start = Int(byteOffset)
    return start..<(start + count)
  }

  public func readBlocks(at byteOffset: UInt64, count: Int) throws -> [UInt8] {
    Array(storage[try checkedRange(at: byteOffset, count: count)])
  }

  public func writeBlocks(at byteOffset: UInt64, bytes: [UInt8]) throws {
    let range = try checkedRange(at: byteOffset, count: bytes.count)
    storage.replaceSubrange(range, with: bytes)
  }

  public func flushBlocks() throws {
    flushCount += 1
  }

  public func discardBlocks(_ ranges: [VirtioBlockRange]) throws {
    discardLog += ranges
    for range in ranges { try zero(range) }
  }

  public func writeZeroesBlocks(_ ranges: [VirtioBlockRange]) throws {
    writeZeroesLog += ranges
    for range in ranges { try zero(range) }
  }

  public func secureEraseBlocks(_ ranges: [VirtioBlockRange]) throws {
    secureEraseLog += ranges
    for range in ranges { try zero(range) }
  }

  private func zero(_ range: VirtioBlockRange) throws {
    let byteRange = try checkedRange(at: range.byteOffset, count: Int(range.byteLength))
    storage.replaceSubrange(byteRange, with: [UInt8](repeating: 0, count: byteRange.count))
  }

  public func blockDeviceID() -> [UInt8]? { identifier }
  public func blockLifetime() -> VirtioBlockLifetime? { lifetime }
}
