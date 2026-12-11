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

private enum VirtioBlockBackendError: Error, Equatable, Sendable {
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

/// The answer of a backend operation with no data payload. `.wait` is
/// definite pre-operation backpressure: the backend has neither consumed the
/// request nor changed storage, so the device can retain and retry the exact
/// same operation. Completion and failure answers are final operation
/// outcomes; there is no partial-credit answer in this protocol surface. The
/// virtio wire contract already makes segment results indeterminate after an
/// I/O error, so a backend need not expose which internal steps it performed.
public enum VirtioBlockOperationAnswer: Equatable, Sendable {
  case completed
  case wait
  case ioError
  case unsupported
}

/// The answer of a backend read. Data ownership moves from backend to device
/// only in `.data`; `.wait` means the read never started.
public enum VirtioBlockReadAnswer: Equatable, Sendable {
  case data([UInt8])
  case wait
  case ioError
  case unsupported
}

/// Storage behind a virtio block device. All offsets and lengths are bytes,
/// while the ranges visible to the guest remain in the protocol's 512-byte
/// units. Read, write, flush, discard, write-zeroes and secure-erase methods
/// are atomic transfer attempts: `.wait` leaves every byte and all backing
/// state untouched, while a non-wait answer is the operation's final answer.
public protocol VirtioBlockBackend: Sendable {
  func readBlocks(at byteOffset: UInt64, count: Int) -> VirtioBlockReadAnswer
  func writeBlocks(at byteOffset: UInt64, bytes: [UInt8]) -> VirtioBlockOperationAnswer
  func flushBlocks() -> VirtioBlockOperationAnswer
  func discardBlocks(_ ranges: [VirtioBlockRange]) -> VirtioBlockOperationAnswer
  func writeZeroesBlocks(_ ranges: [VirtioBlockRange]) -> VirtioBlockOperationAnswer
  func secureEraseBlocks(_ ranges: [VirtioBlockRange]) -> VirtioBlockOperationAnswer
  func blockDeviceID() -> [UInt8]?
  func blockLifetime() -> VirtioBlockLifetime?
}

extension VirtioBlockBackend {
  public func flushBlocks() -> VirtioBlockOperationAnswer { .unsupported }
  public func discardBlocks(_ ranges: [VirtioBlockRange]) -> VirtioBlockOperationAnswer { .unsupported }
  public func writeZeroesBlocks(_ ranges: [VirtioBlockRange]) -> VirtioBlockOperationAnswer { .unsupported }
  public func secureEraseBlocks(_ ranges: [VirtioBlockRange]) -> VirtioBlockOperationAnswer { .unsupported }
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
  case invalidQueueIndex
  case ringModeNotNegotiated
  /// The transport reset a queue although VIRTIO_F_RING_RESET was not
  /// negotiated. This is composition misuse rather than guest input: the
  /// transport must not expose its queue-reset register without the feature.
  case ringResetNotNegotiated
}

/// What one request-queue service call did. `.waiting` means a validated
/// chain head and its backend operation are retained inside the device behind
/// definite pre-operation backpressure; no status or used element was
/// published and the next call retries that request before consuming younger
/// work on the same queue.
public enum VirtioBlockQueueResult: Equatable, Sendable {
  case idle
  case waiting
  case completed(interrupt: Bool)
}

/// The backend operation snapshot of one validated request. Snapshotting is
/// ownership exactness: once the chain head has been accepted by the device,
/// a retry cannot be changed by later guest memory writes or by a capacity
/// change. Cancellation happens only at device reset, before the backend has
/// started the operation.
private enum VirtioBlockBackendOperation: Equatable, Sendable {
  case read(byteOffset: UInt64, count: Int)
  case write(byteOffset: UInt64, bytes: [UInt8])
  case flush
  case discard([VirtioBlockRange])
  case writeZeroes([VirtioBlockRange])
  case secureErase([VirtioBlockRange])
}

/// One validated request whose backend answered `.wait`. The ring format
/// is part of the value so a split and a packed retry can never be
/// confused, and the operation snapshot makes the retry immune to later
/// guest memory writes.
private enum RetainedBlockRequest: Equatable, Sendable {
  case split(chain: VirtioDescriptorChain, operation: VirtioBlockBackendOperation)
  case packed(chain: PackedVirtqueueChain, operation: VirtioBlockBackendOperation)

  var operation: VirtioBlockBackendOperation {
    switch self {
    case .split(_, let operation), .packed(_, let operation): return operation
    }
  }
}

private enum VirtioBlockExecutionAnswer: Equatable, Sendable {
  case wait
  case complete(status: VirtioBlockStatus, data: [UInt8])
}

private enum VirtioBlockRequestDecision: Equatable, Sendable {
  case operation(VirtioBlockBackendOperation)
  case complete(status: VirtioBlockStatus, data: [UInt8])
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
  public private(set) var packedQueues: [PackedVirtqueue]
  public private(set) var configuration: VirtioBlockConfiguration
  public private(set) var writeback: UInt8
  private let readOnly: Bool
  private let supportsSecureErase: Bool
  private let supportsLifetime: Bool
  private var retainedRequests: [RetainedBlockRequest?]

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
    packedQueues = [PackedVirtqueue](repeating: PackedVirtqueue(), count: Int(configuration.queueCount))
    self.configuration = configuration
    self.writeback = configuration.initialWriteback
    self.readOnly = readOnly
    self.supportsSecureErase = supportsSecureErase
    self.supportsLifetime = supportsLifetime
    retainedRequests = [RetainedBlockRequest?](repeating: nil, count: Int(configuration.queueCount))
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
    for index in packedQueues.indices { packedQueues[index].reset() }
    writeback = configuration.initialWriteback
    // Reset is the cancellation point of every retained request. `.wait`
    // means the backend never started it, so forgetting the chain and its
    // snapshotted operation cannot drop committed storage work.
    for index in retainedRequests.indices { retainedRequests[index] = nil }
  }

  /// Reset one request queue without touching the rest of the device, the
  /// virtio 1.3 section 2.6.1 operation a transport exposes through its
  /// queue-reset register when VIRTIO_F_RING_RESET is negotiated. The
  /// queue's available and used state returns to its default, including the
  /// broken state a protocol violation latched: no further requests are
  /// executed from it and nothing more is published or notified for it. A
  /// request retained behind definite pre-operation backpressure is dropped
  /// without completion exactly as device reset cancels it — `.wait` means
  /// the backend never started the operation, so no committed storage work
  /// is lost — while every other queue, the writeback state and the device
  /// configuration are untouched. The index is the virtio queue index, so a
  /// queue beyond the negotiated count is as invalid here as in service.
  public mutating func resetQueue(queue index: Int) throws {
    guard state.acceptedFeatures & VirtioFeature.ringReset != 0 else {
      throw VirtioBlockDeviceError.ringResetNotNegotiated
    }
    guard index >= 0, index < queueCount else {
      throw VirtioBlockDeviceError.invalidQueueIndex
    }
    queues[index].reset()
    packedQueues[index].reset()
    retainedRequests[index] = nil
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

  private static func operationExecution(
    _ answer: VirtioBlockOperationAnswer
  ) -> VirtioBlockExecutionAnswer {
    switch answer {
    case .completed: return .complete(status: .ok, data: [])
    case .wait: return .wait
    case .ioError: return .complete(status: .ioError, data: [])
    case .unsupported: return .complete(status: .unsupported, data: [])
    }
  }

  private func executeBackend(
    _ operation: VirtioBlockBackendOperation, backend: any VirtioBlockBackend
  ) -> VirtioBlockExecutionAnswer {
    switch operation {
    case .read(let byteOffset, let count):
      switch backend.readBlocks(at: byteOffset, count: count) {
      case .data(let bytes):
        guard bytes.count == count else { return .complete(status: .ioError, data: []) }
        return .complete(status: .ok, data: bytes)
      case .wait:
        return .wait
      case .ioError:
        return .complete(status: .ioError, data: [])
      case .unsupported:
        return .complete(status: .unsupported, data: [])
      }
    case .write(let byteOffset, let bytes):
      return Self.operationExecution(backend.writeBlocks(at: byteOffset, bytes: bytes))
    case .flush:
      return Self.operationExecution(backend.flushBlocks())
    case .discard(let ranges):
      return Self.operationExecution(backend.discardBlocks(ranges))
    case .writeZeroes(let ranges):
      return Self.operationExecution(backend.writeZeroesBlocks(ranges))
    case .secureErase(let ranges):
      return Self.operationExecution(backend.secureEraseBlocks(ranges))
    }
  }

  /// Validate one newly popped chain and snapshot the backend operation it
  /// names. Outer framing failures are driver contract violations. Inner
  /// request errors are ordinary block completions because the wire format
  /// carries their status byte.
  private func planRequest(
    writableBytes: UInt64, readable: [UInt8],
    backend: any VirtioBlockBackend
  ) throws -> VirtioBlockRequestDecision {
    guard writableBytes >= 1 else {
      throw VirtioBlockDeviceError.requestMissingStatusByte
    }
    let dataWritableBytes = writableBytes - 1
    guard readable.count >= 16 else {
      throw VirtioBlockDeviceError.requestHeaderTooShort
    }

    let type = le32(readable[0..<4])
    let sector = le64(readable[8..<16])
    let data = Array(readable.dropFirst(16))

    switch type {
    case VirtioBlockRequestType.input.rawValue:
      let length = dataWritableBytes
      guard data.isEmpty, length % 512 == 0,
        length <= UInt64(Int.max), rangeFits(sector: sector, byteLength: length)
      else { return .complete(status: .ioError, data: []) }
      return .operation(.read(byteOffset: sector * 512, count: Int(length)))

    case VirtioBlockRequestType.output.rawValue:
      guard dataWritableBytes == 0, UInt64(data.count) % 512 == 0,
        rangeFits(sector: sector, byteLength: UInt64(data.count))
      else { return .complete(status: .ioError, data: []) }
      guard state.offeredFeatures & VirtioBlockFeature.readOnly == 0 else {
        return .complete(status: .ioError, data: [])
      }
      return .operation(.write(byteOffset: sector * 512, bytes: data))

    case VirtioBlockRequestType.flush.rawValue:
      guard sector == 0, data.isEmpty, dataWritableBytes == 0 else {
        return .complete(status: .ioError, data: [])
      }
      guard state.acceptedFeatures & VirtioBlockFeature.flush != 0 else {
        return .complete(status: .unsupported, data: [])
      }
      return .operation(.flush)

    case VirtioBlockRequestType.getID.rawValue:
      guard data.isEmpty, dataWritableBytes == 20 else {
        return .complete(status: .ioError, data: [])
      }
      var id = [UInt8](repeating: 0, count: 20)
      if let source = backend.blockDeviceID() {
        for index in 0..<min(20, source.count) { id[index] = source[index] }
      }
      return .complete(status: .ok, data: id)

    case VirtioBlockRequestType.getLifetime.rawValue:
      guard supportsLifetime, state.acceptedFeatures & VirtioBlockFeature.lifetime != 0 else {
        return .complete(status: .unsupported, data: [])
      }
      guard data.isEmpty, dataWritableBytes == 6 else {
        return .complete(status: .ioError, data: [])
      }
      guard let lifetime = backend.blockLifetime() else {
        return .complete(status: .ioError, data: [])
      }
      return .complete(
        status: .ok,
        data: bytesLE16(lifetime.preEOLInfo)
          + bytesLE16(lifetime.deviceLifetimeEstimateTypeA)
          + bytesLE16(lifetime.deviceLifetimeEstimateTypeB))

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
        return .complete(status: .unsupported, data: [])
      }
      guard dataWritableBytes == 0, !data.isEmpty else {
        return .complete(status: .ioError, data: [])
      }
      guard state.offeredFeatures & VirtioBlockFeature.readOnly == 0 else {
        return .complete(status: .ioError, data: [])
      }
      switch parseRanges(
        data, maximumSegments: maximumSegments, maximumSectors: maximumSectors,
        allowUnmap: isWriteZeroes)
      {
      case .failure(let failure):
        return .complete(status: failure, data: [])
      case .success(let ranges):
        if isDiscard { return .operation(.discard(ranges)) }
        if isWriteZeroes { return .operation(.writeZeroes(ranges)) }
        return .operation(.secureErase(ranges))
      }

    default:
      // This includes every zoned request type while VIRTIO_BLK_F_ZONED is
      // not negotiated, as well as request numbers outside virtio 1.3.
      return .complete(status: .unsupported, data: [])
    }
  }

  /// Publish one completed request. Data occupies the front of the writable
  /// stream and the status byte is its final byte; the used length is exactly
  /// the bytes this device wrote.
  private mutating func completeRequest(
    _ chain: VirtioDescriptorChain, status: VirtioBlockStatus, data: [UInt8],
    queue queueIndex: Int, layout: SplitVirtqueueLayout, memory: any VirtioMemory
  ) throws -> VirtioBlockQueueResult {
    var bytesWritten: UInt64 = 0
    if !data.isEmpty {
      try writeWritableBytes(data, at: 0, into: chain, memory: memory)
      bytesWritten += UInt64(data.count)
    }
    let dataWritableBytes = chain.writableBytes - 1
    try writeWritableBytes(
      [status.rawValue], at: dataWritableBytes, into: chain, memory: memory)
    bytesWritten += 1
    let interrupt = try queues[queueIndex].complete(
      chain, bytesWritten: bytesWritten, layout: layout,
      memory: memory, features: state.acceptedFeatures)
    return .completed(interrupt: interrupt)
  }

  private mutating func completeRequestPacked(
    _ chain: PackedVirtqueueChain, status: VirtioBlockStatus, data: [UInt8],
    queue queueIndex: Int, layout: PackedVirtqueueLayout, memory: any VirtioMemory
  ) throws -> VirtioBlockQueueResult {
    var bytesWritten: UInt64 = 0
    if !data.isEmpty {
      try writeWritableBytes(data, at: 0, into: chain, memory: memory)
      bytesWritten += UInt64(data.count)
    }
    let dataWritableBytes = chain.writableBytes - 1
    try writeWritableBytes(
      [status.rawValue], at: dataWritableBytes, into: chain, memory: memory)
    bytesWritten += 1
    let interrupt = try packedQueues[queueIndex].complete(
      chain, bytesWritten: bytesWritten, layout: layout,
      memory: memory, features: state.acceptedFeatures)
    return .completed(interrupt: interrupt)
  }

  private func brokenQueue(_ queue: SplitVirtqueue) -> SplitVirtqueue {
    SplitVirtqueue(
      nextAvailableIndex: queue.nextAvailableIndex,
      nextUsedIndex: queue.nextUsedIndex, broken: true)
  }

  private func brokenPackedQueue(_ queue: PackedVirtqueue) -> PackedVirtqueue {
    PackedVirtqueue(
      nextAvailableIndex: queue.nextAvailableIndex,
      availableWrapCounter: queue.availableWrapCounter, broken: true)
  }

  /// Service one request on a request queue. Backend `.wait` is definite
  /// pre-operation backpressure: the validated chain and its operation
  /// snapshot remain device-owned, nothing is written to guest memory, no
  /// used element is published and the same queue cannot reorder a younger
  /// request ahead of it. Device reset is the cancellation point.
  ///
  /// A malformed outer chain or memory/protocol failure breaks that queue
  /// until reset rather than letting the bytes be reinterpreted as later
  /// input. Well-formed requests whose contents are invalid still complete
  /// normally with VIRTIO_BLK_S_IOERR or VIRTIO_BLK_S_UNSUPP.
  @discardableResult
  public mutating func processOne(
    queue queueIndex: Int, layout: SplitVirtqueueLayout, memory: any VirtioMemory,
    backend: any VirtioBlockBackend
  ) throws -> VirtioBlockQueueResult {
    guard state.acceptedFeatures & VirtioFeature.ringPacked == 0 else {
      throw VirtioBlockDeviceError.ringModeNotNegotiated
    }
    guard queueIndex >= 0 && queueIndex < queueCount else {
      throw VirtioBlockDeviceError.invalidQueueIndex
    }
    do {
      let request: RetainedBlockRequest
      if let retained = retainedRequests[queueIndex] {
        guard case .split = retained else {
          throw VirtioBlockDeviceError.ringModeNotNegotiated
        }
        request = retained
      } else {
        guard let chain = try queues[queueIndex].pop(
          layout: layout, memory: memory, features: state.acceptedFeatures)
        else { return .idle }
        let readable = try gatherReadableBytes(chain, memory: memory)
        switch try planRequest(
          writableBytes: chain.writableBytes, readable: readable, backend: backend)
        {
        case .complete(let status, let data):
          return try completeRequest(
            chain, status: status, data: data, queue: queueIndex,
            layout: layout, memory: memory)
        case .operation(let operation):
          request = .split(chain: chain, operation: operation)
        }
      }

      switch executeBackend(request.operation, backend: backend) {
      case .wait:
        retainedRequests[queueIndex] = request
        return .waiting
      case .complete(let status, let data):
        retainedRequests[queueIndex] = nil
        guard case .split(let chain, _) = request else {
          throw VirtioBlockDeviceError.ringModeNotNegotiated
        }
        return try completeRequest(
          chain, status: status, data: data, queue: queueIndex,
          layout: layout, memory: memory)
      }
    } catch {
      retainedRequests[queueIndex] = nil
      let queue = queues[queueIndex]
      if !queue.broken { queues[queueIndex] = brokenQueue(queue) }
      throw error
    }
  }

  /// Service one request on a request queue of a packed ring selected by
  /// feature negotiation. The device-visible data behavior is exactly the
  /// split-ring behavior above; only availability detection, list metadata
  /// and the one used descriptor's placement are packed-ring operations.
  @discardableResult
  public mutating func processOnePacked(
    queue queueIndex: Int, layout: PackedVirtqueueLayout, memory: any VirtioMemory,
    backend: any VirtioBlockBackend
  ) throws -> VirtioBlockQueueResult {
    guard state.acceptedFeatures & VirtioFeature.ringPacked != 0 else {
      throw VirtioBlockDeviceError.ringModeNotNegotiated
    }
    guard queueIndex >= 0 && queueIndex < queueCount else {
      throw VirtioBlockDeviceError.invalidQueueIndex
    }
    do {
      let request: RetainedBlockRequest
      if let retained = retainedRequests[queueIndex] {
        guard case .packed = retained else {
          throw VirtioBlockDeviceError.ringModeNotNegotiated
        }
        request = retained
      } else {
        guard let chain = try packedQueues[queueIndex].pop(
          layout: layout, memory: memory, features: state.acceptedFeatures)
        else { return .idle }
        let readable = try gatherReadableBytes(chain, memory: memory)
        switch try planRequest(
          writableBytes: chain.writableBytes, readable: readable, backend: backend)
        {
        case .complete(let status, let data):
          return try completeRequestPacked(
            chain, status: status, data: data, queue: queueIndex,
            layout: layout, memory: memory)
        case .operation(let operation):
          request = .packed(chain: chain, operation: operation)
        }
      }

      switch executeBackend(request.operation, backend: backend) {
      case .wait:
        retainedRequests[queueIndex] = request
        return .waiting
      case .complete(let status, let data):
        retainedRequests[queueIndex] = nil
        guard case .packed(let chain, _) = request else {
          throw VirtioBlockDeviceError.ringModeNotNegotiated
        }
        return try completeRequestPacked(
          chain, status: status, data: data, queue: queueIndex,
          layout: layout, memory: memory)
      }
    } catch {
      retainedRequests[queueIndex] = nil
      let queue = packedQueues[queueIndex]
      if !queue.broken { packedQueues[queueIndex] = brokenPackedQueue(queue) }
      throw error
    }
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

  public func readBlocks(at byteOffset: UInt64, count: Int) -> VirtioBlockReadAnswer {
    do { return .data(Array(storage[try checkedRange(at: byteOffset, count: count)])) }
    catch { return .ioError }
  }

  public func writeBlocks(at byteOffset: UInt64, bytes: [UInt8]) -> VirtioBlockOperationAnswer {
    do {
      let range = try checkedRange(at: byteOffset, count: bytes.count)
      storage.replaceSubrange(range, with: bytes)
      return .completed
    } catch { return .ioError }
  }

  public func flushBlocks() -> VirtioBlockOperationAnswer {
    flushCount += 1
    return .completed
  }

  public func discardBlocks(_ ranges: [VirtioBlockRange]) -> VirtioBlockOperationAnswer {
    do {
      for range in ranges { try zero(range) }
      discardLog += ranges
      return .completed
    } catch { return .ioError }
  }

  public func writeZeroesBlocks(_ ranges: [VirtioBlockRange]) -> VirtioBlockOperationAnswer {
    do {
      for range in ranges { try zero(range) }
      writeZeroesLog += ranges
      return .completed
    } catch { return .ioError }
  }

  public func secureEraseBlocks(_ ranges: [VirtioBlockRange]) -> VirtioBlockOperationAnswer {
    do {
      for range in ranges { try zero(range) }
      secureEraseLog += ranges
      return .completed
    } catch { return .ioError }
  }

  private func zero(_ range: VirtioBlockRange) throws {
    let byteRange = try checkedRange(at: range.byteOffset, count: Int(range.byteLength))
    storage.replaceSubrange(byteRange, with: [UInt8](repeating: 0, count: byteRange.count))
  }

  public func blockDeviceID() -> [UInt8]? { identifier }
  public func blockLifetime() -> VirtioBlockLifetime? { lifetime }
}
