/// virtio file-system device model (virtio 1.3 section 5.11), device ID 26.
/// The device is the daemon endpoint of a FUSE 7.34 session. Queue zero is
/// the high-priority queue and queues one through `requestQueueCount` are
/// equivalent request queues. Operation payloads remain opaque to the device:
/// the folder service alone interprets them beneath its VM-scoped grant.
///
/// Backpressure is exact. A `.wait` answer consumes no guest memory or file
/// system effect; the chain head and its immutable wire-message snapshot are
/// retained inside the device and the next service call retries them before
/// any younger chain. A retained request belongs to the session generation
/// that validated it, never to a later INIT generation. A device reset drops
/// the session, every DAX translation and every retained chain together with
/// the transport state.

/// Byte order of one negotiated FUSE session. INIT is self-describing in
/// either order; all later messages of a session use the negotiated order.
public enum VirtioFuseByteOrder: Equatable, Sendable {
  case little, big

  public func load16(_ bytes: [UInt8], _ offset: Int) -> UInt16 {
    if self == .little {
      return UInt16(bytes[offset]) | UInt16(bytes[offset + 1]) << 8
    }
    return UInt16(bytes[offset]) << 8 | UInt16(bytes[offset + 1])
  }

  public func load32(_ bytes: [UInt8], _ offset: Int) -> UInt32 {
    if self == .little {
      return UInt32(bytes[offset]) | UInt32(bytes[offset + 1]) << 8
        | UInt32(bytes[offset + 2]) << 16 | UInt32(bytes[offset + 3]) << 24
    }
    return UInt32(bytes[offset]) << 24 | UInt32(bytes[offset + 1]) << 16
      | UInt32(bytes[offset + 2]) << 8 | UInt32(bytes[offset + 3])
  }

  public func load64(_ bytes: [UInt8], _ offset: Int) -> UInt64 {
    if self == .little {
      return UInt64(load32(bytes, offset)) | UInt64(load32(bytes, offset + 4)) << 32
    }
    return UInt64(load32(bytes, offset)) << 32 | UInt64(load32(bytes, offset + 4))
  }

  public func append16(_ value: UInt16, to bytes: inout [UInt8]) {
    if self == .little {
      bytes.append(UInt8(truncatingIfNeeded: value))
      bytes.append(UInt8(truncatingIfNeeded: value >> 8))
    } else {
      bytes.append(UInt8(truncatingIfNeeded: value >> 8))
      bytes.append(UInt8(truncatingIfNeeded: value))
    }
  }

  public func append32(_ value: UInt32, to bytes: inout [UInt8]) {
    if self == .little {
      for shift in stride(from: 0, through: 24, by: 8) {
        bytes.append(UInt8(truncatingIfNeeded: value >> shift))
      }
    } else {
      for shift in stride(from: 24, through: 0, by: -8) {
        bytes.append(UInt8(truncatingIfNeeded: value >> shift))
      }
    }
  }

  public func append64(_ value: UInt64, to bytes: inout [UInt8]) {
    if self == .little {
      append32(UInt32(truncatingIfNeeded: value), to: &bytes)
      append32(UInt32(truncatingIfNeeded: value >> 32), to: &bytes)
    } else {
      append32(UInt32(truncatingIfNeeded: value >> 32), to: &bytes)
      append32(UInt32(truncatingIfNeeded: value), to: &bytes)
    }
  }
}

/// One validated FUSE transport message. The payload is operation-specific
/// and remains in the session byte order; the device never treats a guest
/// string as a host path.
public struct VirtioFuseRequest: Equatable, Sendable {
  public let opcode: UInt32
  public let unique: UInt64
  public let nodeid: UInt64
  public let uid: UInt32
  public let gid: UInt32
  public let pid: UInt32
  public let payload: [UInt8]
  public let byteOrder: VirtioFuseByteOrder
  public let highPriority: Bool

  public init(
    opcode: UInt32, unique: UInt64, nodeid: UInt64, uid: UInt32, gid: UInt32,
    pid: UInt32, payload: [UInt8], byteOrder: VirtioFuseByteOrder, highPriority: Bool
  ) {
    self.opcode = opcode
    self.unique = unique
    self.nodeid = nodeid
    self.uid = uid
    self.gid = gid
    self.pid = pid
    self.payload = payload
    self.byteOrder = byteOrder
    self.highPriority = highPriority
  }
}

public enum VirtioFuseHostAnswer: Equatable, Sendable {
  /// Operation-specific payload, already in the session byte order. The
  /// transport supplies the common FUSE output header itself.
  case reply([UInt8])
  /// A positive Linux errno value. The wire field is its negative int32.
  case error(UInt32)
  /// Definite pre-operation backpressure; neither guest memory nor file-system
  /// state changed. The descriptor head remains owned by the device.
  case wait
}

public enum VirtioFuseSessionResetAnswer: Equatable, Sendable {
  case completed, wait, failed
}

/// The folder service's validated authority for one already-open file handle.
/// `file` is a service-local nonzero file identity, never a host path or file
/// descriptor. `size` is how far the file may be mapped beneath the active
/// grant and `writable` is authoritative beneath that grant.
public struct VirtioFuseDaxFile: Equatable, Sendable {
  public let file: UInt64
  public let size: UInt64
  public let writable: Bool

  public init(file: UInt64, size: UInt64, writable: Bool) {
    self.file = file
    self.size = size
    self.writable = writable
  }
}

public enum VirtioFuseDaxResolution: Equatable, Sendable {
  case file(VirtioFuseDaxFile)
  case error(UInt32)
  /// Definite pre-resolution backpressure; the descriptor head is retained.
  case wait
}

/// One translation of the device-local shared-memory window. The file identity
/// is meaningful only inside the folder service generation that granted it.
public struct VirtioFuseDaxExtent: Equatable, Sendable {
  public let start: UInt64
  public let end: UInt64
  public let file: UInt64
  public let offset: UInt64
  public let writable: Bool

  public init(start: UInt64, end: UInt64, file: UInt64, offset: UInt64, writable: Bool) {
    self.start = start
    self.end = end
    self.file = file
    self.offset = offset
    self.writable = writable
  }
}

/// The sorted, disjoint extent set of one DAX window. Replacement and batch
/// removal are all-or-nothing: the backend receives the complete proposed
/// translation set, and `live` changes only after that installation succeeds.
public struct VirtioFuseDaxWindow: Equatable, Sendable {
  public let size: UInt64
  public let align: UInt64
  public let extentLimit: Int
  public let epoch: UInt64
  public internal(set) var live: [VirtioFuseDaxExtent] = []

  public init(size: UInt64, align: UInt64, extentLimit: Int, epoch: UInt64) {
    self.size = size
    self.align = align
    self.extentLimit = extentLimit
    self.epoch = epoch
  }

  public mutating func replace(
    _ generation: UInt64, _ start: UInt64, _ length: UInt64, _ file: UInt64,
    _ offset: UInt64, _ fileSize: UInt64, _ writable: Bool, _ grantWrite: Bool,
    _ install: ([VirtioFuseDaxExtent]) -> Bool
  ) -> Bool {
    if generation != epoch || align == 0 || (align & (align - 1)) != 0
      || start % align != 0 || length == 0 || length % align != 0 || start > size
      || length > size - start
    {
      return false
    }
    if file != 0
      && (offset % align != 0 || offset > fileSize || length > fileSize - offset
        || (writable && !grantWrite))
    {
      return false
    }
    let end = start + length
    var result: [VirtioFuseDaxExtent] = []
    result.reserveCapacity(live.count + 1)
    let insertion = file == 0
      ? nil
      : VirtioFuseDaxExtent(start: start, end: end, file: file, offset: offset, writable: writable)
    var inserted = insertion == nil
    for old in live {
      if old.end <= start {
        result.append(old)
        continue
      }
      if old.start >= end {
        if !inserted {
          result.append(insertion!)
          inserted = true
        }
        result.append(old)
        continue
      }
      if old.start < start {
        result.append(
          VirtioFuseDaxExtent(
            start: old.start, end: start, file: old.file, offset: old.offset,
            writable: old.writable))
      }
      if old.end > end {
        if !inserted {
          result.append(insertion!)
          inserted = true
        }
        result.append(
          VirtioFuseDaxExtent(
            start: end, end: old.end, file: old.file,
            offset: old.offset + (end - old.start), writable: old.writable))
      }
    }
    if !inserted { result.append(insertion!) }
    if result.count > extentLimit || !install(result) { return false }
    live = result
    return true
  }

  public mutating func removeBatch(
    _ generation: UInt64, _ ranges: [(start: UInt64, length: UInt64)],
    _ install: ([VirtioFuseDaxExtent]) -> Bool
  ) -> Bool {
    guard generation == epoch, align != 0, (align & (align - 1)) == 0,
      !ranges.isEmpty, ranges.count <= 256
    else { return false }
    let ordered = ranges.sorted { $0.start < $1.start }
    var previousEnd: UInt64? = nil
    for range in ordered {
      guard range.length != 0, range.start % align == 0, range.length % align == 0,
        range.start <= size, range.length <= size - range.start
      else { return false }
      if let end = previousEnd {
        guard range.start >= end else { return false }
      }
      previousEnd = range.start + range.length
    }

    var result = live
    for range in ordered {
      result = Self.removing(range.start, range.start + range.length, from: result)
    }
    if result.count > extentLimit || !install(result) { return false }
    live = result
    return true
  }

  private static func removing(
    _ start: UInt64, _ end: UInt64, from input: [VirtioFuseDaxExtent]
  ) -> [VirtioFuseDaxExtent] {
    var result: [VirtioFuseDaxExtent] = []
    for old in input {
      if old.end <= start || old.start >= end {
        result.append(old)
        continue
      }
      if old.start < start {
        result.append(
          VirtioFuseDaxExtent(
            start: old.start, end: start, file: old.file, offset: old.offset,
            writable: old.writable))
      }
      if old.end > end {
        result.append(
          VirtioFuseDaxExtent(
            start: end, end: old.end, file: old.file,
            offset: old.offset + (end - old.start), writable: old.writable))
      }
    }
    result.sort { $0.start < $1.start }
    return result
  }

  /// Find the extent containing one window offset in logarithmic time. The
  /// extent array is sorted and disjoint by construction.
  public func extent(at offset: UInt64) -> VirtioFuseDaxExtent? {
    var low = 0
    var high = live.count
    while low < high {
      let middle = low + (high - low) / 2
      let candidate = live[middle]
      if offset < candidate.start {
        high = middle
      } else if offset >= candidate.end {
        low = middle + 1
      } else {
        return candidate
      }
    }
    return nil
  }
}

/// The VM-scoped folder service behind one file-system device. All calls are
/// serialized, nonblocking and atomic. A false or error answer means no
/// partial state committed. `fileSystemDeviceReset` is total because virtio
/// reset has no failure channel: it releases session nodes, handles and every
/// file pin belonging to this device generation before returning.
public protocol VirtioFileSystemBackend: Sendable {
  /// Capability bits the folder service can honor in FUSE_INIT.
  var fuseInitFlags: UInt32 { get }
  /// Log2 of the folder service's DAX mapping alignment, or nil when it has
  /// no authenticated file objects it can pin into a window.
  var daxMapAlignment: UInt16? { get }

  /// Resolve an already-open FUSE handle beneath the active grant. The service
  /// must reject an open mode that does not admit the requested write access
  /// and must never resolve through a symlink or alias substituted later.
  func resolveDaxFile(nodeid: UInt64, handle: UInt64, write: Bool) -> VirtioFuseDaxResolution
  /// Atomically replace every pinned DAX translation with `extents`. False
  /// means the previous complete set remains installed.
  func installDaxExtents(_ extents: [VirtioFuseDaxExtent]) -> Bool
  /// Direct accessors for pinned file bytes. They are infallible in a correct
  /// composition; unmapped window bytes read as zero and writes to them are
  /// dropped by the device.
  func readDaxByte(file: UInt64, offset: UInt64) -> UInt8
  func writeDaxByte(file: UInt64, offset: UInt64, value: UInt8)
  /// Destroy all per-session node and handle state before a reinitialization,
  /// including every file pin backing the session's DAX extents. `.wait` is
  /// definite pre-destruction backpressure and `.failed` a definite failure.
  func resetFuseSession() -> VirtioFuseSessionResetAnswer
  /// Execute one ordinary or one-way FUSE operation. `writableCapacity` is the
  /// capacity remaining after the common output header.
  func fuseRequest(_ request: VirtioFuseRequest, writableCapacity: UInt64) -> VirtioFuseHostAnswer
  /// Release every resource of this device generation during virtio reset.
  func fileSystemDeviceReset()
}

public extension VirtioFileSystemBackend {
  var daxMapAlignment: UInt16? { nil }
}

public enum VirtioFileSystemError: Error, Equatable, Sendable {
  case invalidQueue
  case emptyChain
  case tooManySegments
  case spanOverflow
  case directionOverflow
  case requestLengthInvalid
  case responseCapacityMissing
  case responseTooLarge
  case oneWayShapeInvalid
  case hostRejectedOneWayMessage
  case oneWayReplyNotEmpty
  case sharedMemoryWidthInvalid
  case sharedMemoryRangeInvalid
  /// The transport serviced a ring format feature negotiation did not
  /// select. This is composition misuse rather than guest input.
  case ringModeNotNegotiated
  /// The transport reset a queue although VIRTIO_F_RING_RESET was not
  /// negotiated. This is composition misuse rather than guest input: the
  /// transport must not expose its queue-reset register without the feature.
  case ringResetNotNegotiated
}

public enum VirtioFileSystemQueueResult: Equatable, Sendable {
  case idle
  case waiting
  case completed(interrupt: Bool)
}

/// virtio file-system device. The transport-independent state machine owns
/// session negotiation, exact wire validation, queue-order backpressure and
/// DAX ownership; PCI shared-memory BAR presentation, MSI-X/MSI or MMIO
/// presentation belongs to the transport layer.
public struct VirtioFileSystemDevice: Equatable, Sendable {
  public static let deviceID: UInt16 = 26
  public static let queueLimit = 64
  public static let fuseMinorMaximum: UInt32 = 34
  /// The most pages one request carries, and so the most bytes one WRITE or
  /// READ holds. Chains are bounded to 128 descriptors and 1 MiB in this
  /// profile, so 120 pages is the largest well-formed data request once the
  /// headers and descriptor overhead are accounted for.
  public static let maximumPages: UInt64 = 120
  public static let maximumWrite = maximumPages * 4096
  public static let ioByteLimit: UInt64 = 1 << 20

  public private(set) var state: VirtioDeviceState
  public private(set) var highPriorityQueue: SplitVirtqueue
  public private(set) var requestQueues: [SplitVirtqueue]
  public private(set) var packedHighPriorityQueue: PackedVirtqueue
  public private(set) var packedRequestQueues: [PackedVirtqueue]
  public let tag: [UInt8]
  public let requestQueueCount: Int
  public private(set) var daxWindow: VirtioFuseDaxWindow?
  public let daxAlignmentBits: UInt16?

  private let initialDaxWindow: VirtioFuseDaxWindow?
  private var retainedChains: [Int: RetainedFileSystemRequest] = [:]
  private var byteOrder: VirtioFuseByteOrder?
  private var initialized = false
  private var negotiatedDaxAlignment: UInt16?
  /// Session generation at the last committed INIT or DESTROY. A request
  /// retained behind pre-operation backpressure belongs to the generation
  /// that validated it; it may never become work of a later session.
  private var sessionGeneration: UInt64 = 0

  public init?(
    requestQueues: Int, tag: [UInt8], daxWindowSize: UInt64 = 0,
    daxExtentLimit: Int = 256, daxAlignmentBits: UInt16? = nil, daxEpoch: UInt64 = 1,
    commonFeatures: UInt64 = VirtioFeature.ringIndirectDescriptor | VirtioFeature.ringEventIndex
  ) {
    guard (1...Self.queueLimit).contains(requestQueues), !tag.isEmpty, tag.count <= 36,
      Self.validUTF8Tag(tag), daxExtentLimit > 0, daxExtentLimit <= 4096
    else { return nil }
    var window: VirtioFuseDaxWindow? = nil
    if daxWindowSize != 0 {
      guard let bits = daxAlignmentBits, bits < 63 else { return nil }
      let alignment = UInt64(1) << UInt64(bits)
      guard alignment != 0, daxWindowSize % alignment == 0, daxWindowSize >= alignment
      else { return nil }
      window = VirtioFuseDaxWindow(
        size: daxWindowSize, align: alignment, extentLimit: daxExtentLimit, epoch: daxEpoch)
    }
    state = VirtioDeviceState(offeredFeatures: commonFeatures)
    highPriorityQueue = SplitVirtqueue()
    self.requestQueues = [SplitVirtqueue](repeating: SplitVirtqueue(), count: requestQueues)
    packedHighPriorityQueue = PackedVirtqueue()
    packedRequestQueues = [PackedVirtqueue](repeating: PackedVirtqueue(), count: requestQueues)
    self.tag = tag
    requestQueueCount = requestQueues
    daxWindow = window
    initialDaxWindow = window
    self.daxAlignmentBits = daxWindowSize == 0 ? nil : daxAlignmentBits
  }

  /// The immutable 40-byte configuration: a NUL-padded UTF-8 tag followed by
  /// the little-endian number of normal request queues (not counting hiprio).
  public func configurationBytes() -> [UInt8] {
    var bytes = [UInt8](repeating: 0, count: 40)
    bytes.replaceSubrange(0..<tag.count, with: tag)
    let count = UInt32(requestQueueCount)
    bytes[36] = UInt8(truncatingIfNeeded: count)
    bytes[37] = UInt8(truncatingIfNeeded: count >> 8)
    bytes[38] = UInt8(truncatingIfNeeded: count >> 16)
    bytes[39] = UInt8(truncatingIfNeeded: count >> 24)
    return bytes
  }

  public mutating func reset(backend: any VirtioFileSystemBackend) {
    backend.fileSystemDeviceReset()
    state.reset()
    highPriorityQueue.reset()
    for index in requestQueues.indices { requestQueues[index].reset() }
    packedHighPriorityQueue.reset()
    for index in packedRequestQueues.indices { packedRequestQueues[index].reset() }
    retainedChains = [:]
    daxWindow = initialDaxWindow
    byteOrder = nil
    initialized = false
    negotiatedDaxAlignment = nil
    sessionGeneration = 0
  }

  /// Reset one virtqueue without touching the rest of the device, the
  /// virtio 1.3 section 2.6.1 operation a transport exposes through its
  /// queue-reset register when VIRTIO_F_RING_RESET is negotiated. Queue zero
  /// is hiprio and one through `requestQueueCount` are normal request
  /// queues, exactly as in service. The queue's available and used state
  /// returns to its default, including the broken state a protocol
  /// violation latched. A request retained behind folder-service
  /// backpressure is dropped without completion exactly as device reset
  /// cancels it — `.wait` means the service never started the operation,
  /// so neither file-system state nor DAX authority can be lost — while
  /// every other queue, the session generation, the negotiated byte order,
  /// DAX window and initialization state are untouched.
  public mutating func resetQueue(_ queueIndex: Int) throws {
    guard state.acceptedFeatures & VirtioFeature.ringReset != 0 else {
      throw VirtioFileSystemError.ringResetNotNegotiated
    }
    guard queueIndex >= 0 && queueIndex <= requestQueueCount else {
      throw VirtioFileSystemError.invalidQueue
    }
    if queueIndex == 0 {
      highPriorityQueue.reset()
      packedHighPriorityQueue.reset()
    } else {
      requestQueues[queueIndex - 1].reset()
      packedRequestQueues[queueIndex - 1].reset()
    }
    retainedChains[queueIndex] = nil
  }

  public mutating func writeStatus(_ value: UInt8, backend: any VirtioFileSystemBackend) throws {
    if value == 0 { reset(backend: backend) } else { try state.writeStatus(value) }
  }

  public mutating func selectFeatures(_ selection: UInt64) throws {
    try state.selectFeatures(selection)
  }

  public var sessionInitialized: Bool { initialized }
  public var sessionByteOrder: VirtioFuseByteOrder? { byteOrder }
  public var sessionDaxMapAlignment: UInt16? { negotiatedDaxAlignment }

  private static func validUTF8Tag(_ bytes: [UInt8]) -> Bool {
    var index = 0
    while index < bytes.count {
      let first = bytes[index]
      if first == 0 { return false }
      if first < 0x80 {
        index += 1
        continue
      }
      let count: Int
      let minimum: UInt32
      var value: UInt32
      if first & 0xe0 == 0xc0 {
        count = 2
        minimum = 0x80
        value = UInt32(first & 0x1f)
      } else if first & 0xf0 == 0xe0 {
        count = 3
        minimum = 0x800
        value = UInt32(first & 0x0f)
      } else if first & 0xf8 == 0xf0 {
        count = 4
        minimum = 0x10000
        value = UInt32(first & 0x07)
      } else {
        return false
      }
      guard index + count <= bytes.count else { return false }
      for continuation in 1..<count {
        let byte = bytes[index + continuation]
        guard byte & 0xc0 == 0x80 else { return false }
        value = value << 6 | UInt32(byte & 0x3f)
      }
      guard value >= minimum, value <= 0x10ffff, !(0xd800...0xdfff).contains(value) else {
        return false
      }
      index += count
    }
    return true
  }

  private static func opcodeBytes(_ bytes: [UInt8]) -> (little: UInt32, big: UInt32)? {
    guard bytes.count >= 8 else { return nil }
    let little = UInt32(bytes[4]) | UInt32(bytes[5]) << 8 | UInt32(bytes[6]) << 16
      | UInt32(bytes[7]) << 24
    let big = UInt32(bytes[4]) << 24 | UInt32(bytes[5]) << 16 | UInt32(bytes[6]) << 8
      | UInt32(bytes[7])
    return (little, big)
  }

  private static func wireError(_ error: UInt32) -> UInt32 {
    UInt32(0) &- error
  }

  private static func response(
    unique: UInt64, error: UInt32, payload: [UInt8], byteOrder: VirtioFuseByteOrder
  ) -> [UInt8] {
    var bytes: [UInt8] = []
    byteOrder.append32(UInt32(16 + payload.count), to: &bytes)
    byteOrder.append32(wireError(error), to: &bytes)
    byteOrder.append64(unique, to: &bytes)
    bytes.append(contentsOf: payload)
    return bytes
  }

  private static func encodeInitReply(
    input: [UInt8], byteOrder: VirtioFuseByteOrder, hostFlags: UInt32,
    daxAlignment: UInt16?
  ) -> (payload: [UInt8], daxAlignment: UInt16?) {
    let requestedFlags = byteOrder.load32(input, 12)
    let mapBit = UInt32(1) << 26
    let daxNegotiated = daxAlignment != nil && requestedFlags & mapBit != 0
      && hostFlags & mapBit != 0
    var flags = requestedFlags & hostFlags
    if !daxNegotiated { flags &= ~mapBit }
    var payload: [UInt8] = []
    byteOrder.append32(7, to: &payload)
    byteOrder.append32(min(byteOrder.load32(input, 4), fuseMinorMaximum), to: &payload)
    byteOrder.append32(byteOrder.load32(input, 8), to: &payload)
    byteOrder.append32(flags, to: &payload)
    byteOrder.append16(64, to: &payload)
    byteOrder.append16(48, to: &payload)
    byteOrder.append32(UInt32(maximumWrite), to: &payload)
    byteOrder.append32(1, to: &payload)
    byteOrder.append16(UInt16(maximumPages), to: &payload)
    byteOrder.append16(daxNegotiated ? daxAlignment! : 0, to: &payload)
    for _ in 0..<8 { byteOrder.append32(0, to: &payload) }
    return (payload, daxNegotiated ? daxAlignment : nil)
  }

  private enum SessionCommit {
    case none
    case initialize(VirtioFuseByteOrder, UInt16?)
    case destroy
  }

  private struct TransferCompletion {
    var response: [UInt8]?
    var commit: SessionCommit
  }

  private enum TransferAnswer {
    case complete(TransferCompletion)
    case wait
  }

  /// The immutable shape facts of one popped chain. Descriptor bytes are
  /// already chain values; these totals are the validation result of them.
  private struct ChainShape: Equatable, Sendable {
    var readableTotal: UInt64
    var writableTotal: UInt64
  }

  /// The immutable wire message of one popped chain. Every byte the backend
  /// operation depends on was copied before the first operation attempt, so
  /// a retry behind definite backpressure cannot be rewritten by the guest.
  private struct FuseWireMessage: Equatable, Sendable {
    var order: VirtioFuseByteOrder
    var opcode: UInt32
    var unique: UInt64
    var nodeid: UInt64
    var uid: UInt32
    var gid: UInt32
    var pid: UInt32
    var payload: [UInt8]
  }

  /// One retained descriptor list in the ring format it was popped from.
  /// The payload segments have the same representation in either format;
  /// completion is the only operation that needs the format distinction.
  private enum FileSystemChain: Equatable, Sendable {
    case split(VirtioDescriptorChain)
    case packed(PackedVirtqueueChain)

    var segments: [VirtioDescriptorSegment] {
      switch self {
      case .split(let chain): return chain.segments
      case .packed(let chain): return chain.segments
      }
    }
  }

  private struct RetainedFileSystemRequest: Equatable, Sendable {
    var chain: FileSystemChain
    var shape: ChainShape
    var message: FuseWireMessage
    var sessionGeneration: UInt64
  }

  private static func validateChainShape(_ segments: [VirtioDescriptorSegment]) throws -> ChainShape {
    guard !segments.isEmpty else { throw VirtioFileSystemError.emptyChain }
    guard segments.count <= 128 else { throw VirtioFileSystemError.tooManySegments }
    var readableTotal: UInt64 = 0
    var writableTotal: UInt64 = 0
    var sawWritable = false
    for span in segments {
      guard validSpan(span.address, span.length) else { throw VirtioFileSystemError.spanOverflow }
      if span.writable {
        sawWritable = true
        guard span.length <= Self.ioByteLimit - writableTotal else {
          throw VirtioFileSystemError.directionOverflow
        }
        writableTotal += span.length
      } else {
        guard !sawWritable, span.length <= Self.ioByteLimit - readableTotal else {
          throw VirtioFileSystemError.directionOverflow
        }
        readableTotal += span.length
      }
    }
    guard readableTotal >= 40, readableTotal <= Self.ioByteLimit,
      writableTotal <= Self.ioByteLimit
    else { throw VirtioFileSystemError.requestLengthInvalid }
    return ChainShape(readableTotal: readableTotal, writableTotal: writableTotal)
  }

  private func parseWireMessage(_ input: [UInt8], shape: ChainShape) throws -> FuseWireMessage {
    guard input.count == Int(shape.readableTotal), let opcodes = Self.opcodeBytes(input) else {
      throw VirtioFileSystemError.requestLengthInvalid
    }

    let initLittle = opcodes.little == 26
    let initBig = opcodes.big == 26
    let order: VirtioFuseByteOrder
    if initLittle || initBig {
      order = initLittle ? .little : .big
    } else {
      guard let active = byteOrder else { throw VirtioFileSystemError.requestLengthInvalid }
      order = active
    }

    let length = order.load32(input, 0)
    guard length == shape.readableTotal, length >= 40 else {
      throw VirtioFileSystemError.requestLengthInvalid
    }
    return FuseWireMessage(
      order: order, opcode: order.load32(input, 4), unique: order.load64(input, 8),
      nodeid: order.load64(input, 16), uid: order.load32(input, 24),
      gid: order.load32(input, 28), pid: order.load32(input, 32),
      payload: Array(input[40...]))
  }

  /// Execute one immutable wire message. A nil byte array is a zero-length
  /// used completion for a one-way high-priority message; otherwise the bytes
  /// are the complete response to scatter into writable descriptors.
  private mutating func execute(
    _ message: FuseWireMessage, shape: ChainShape, generation: UInt64,
    highPriority: Bool, backend: any VirtioFileSystemBackend
  ) throws -> TransferAnswer {
    let order = message.order
    let opcode = message.opcode
    let unique = message.unique
    let payload = message.payload
    let writableTotal = shape.writableTotal

    func responseBytes(_ error: UInt32, _ body: [UInt8] = []) throws -> [UInt8] {
      guard UInt64(body.count) + 16 <= writableTotal,
        UInt64(body.count) <= Self.ioByteLimit - 16
      else { throw VirtioFileSystemError.responseTooLarge }
      return Self.response(unique: unique, error: error, payload: body, byteOrder: order)
    }

    func completion(_ response: [UInt8]) -> TransferAnswer {
      .complete(TransferCompletion(response: response, commit: .none))
    }

    let highPriorityOpcode = opcode == 2 || opcode == 36 || opcode == 42
    guard highPriority == highPriorityOpcode else {
      throw VirtioFileSystemError.requestLengthInvalid
    }

    // A retained request whose session ended before the operation started
    // can never become work of a later session. Normal requests receive the
    // original session's EIO answer; one-way messages have no reply surface
    // and complete as never-started work.
    if generation != sessionGeneration {
      if highPriority { return .complete(TransferCompletion(response: nil, commit: .none)) }
      return completion(try responseBytes(5))
    }

    if highPriority {
      guard initialized, order == byteOrder, writableTotal == 0 else {
        throw VirtioFileSystemError.oneWayShapeInvalid
      }
      let shape: Bool
      switch opcode {
      case 2, 36:
        shape = payload.count == 8
      case 42:
        shape = payload.count >= 8 && (payload.count - 8) % 16 == 0
          && order.load32(payload, 0) == UInt32((payload.count - 8) / 16)
      default:
        shape = false
      }
      guard shape else { throw VirtioFileSystemError.oneWayShapeInvalid }
      let request = VirtioFuseRequest(
        opcode: opcode, unique: unique, nodeid: message.nodeid,
        uid: message.uid, gid: message.gid,
        pid: message.pid, payload: payload, byteOrder: order,
        highPriority: true)
      switch backend.fuseRequest(request, writableCapacity: 0) {
      case .wait: return .wait
      case .error: throw VirtioFileSystemError.hostRejectedOneWayMessage
      case .reply(let body):
        guard body.isEmpty else { throw VirtioFileSystemError.oneWayReplyNotEmpty }
        return .complete(TransferCompletion(response: nil, commit: .none))
      }
    }

    guard writableTotal >= 16 else { throw VirtioFileSystemError.responseCapacityMissing }
    if opcode == 26 {
      guard payload.count >= 16 else { throw VirtioFileSystemError.requestLengthInvalid }
      let major = order.load32(payload, 0)
      let minor = order.load32(payload, 4)
      guard major == 7 && minor >= Self.fuseMinorMaximum else {
        return completion(try responseBytes(71))  // EPROTO
      }
      guard writableTotal >= 80 else { throw VirtioFileSystemError.responseCapacityMissing }
      if initialized {
        switch backend.resetFuseSession() {
        case .wait: return .wait
        case .failed: return completion(try responseBytes(5))  // EIO
        case .completed:
          daxWindow?.live = []
        }
      }
      let serviceAlignment = backend.daxMapAlignment
      let offeredAlignment = daxAlignmentBits != nil && serviceAlignment == daxAlignmentBits
        ? daxAlignmentBits : nil
      let initReply = Self.encodeInitReply(
        input: payload, byteOrder: order, hostFlags: backend.fuseInitFlags,
        daxAlignment: offeredAlignment)
      let reply = try responseBytes(0, initReply.payload)
      return .complete(
        TransferCompletion(
          response: reply, commit: .initialize(order, initReply.daxAlignment)))
    }

    guard initialized, order == byteOrder else { return completion(try responseBytes(5)) }  // EIO

    if opcode == 48 || opcode == 49 {
      guard var window = daxWindow, let alignmentBits = negotiatedDaxAlignment else {
        return completion(try responseBytes(38))  // ENOSYS
      }
      let alignment = UInt64(1) << UInt64(alignmentBits)
      func aligned(_ value: UInt64) -> Bool { value % alignment == 0 }
      func invalidMapping() throws -> TransferAnswer {
        completion(try responseBytes(22))  // EINVAL
      }
      func positiveError(_ error: UInt32) throws -> TransferAnswer {
        if error != 0 && error <= UInt32(Int32.max) {
          completion(try responseBytes(error))
        } else {
          completion(try responseBytes(5))
        }
      }

      if opcode == 48 {
        guard payload.count == 40 else { return try invalidMapping() }
        let handle = order.load64(payload, 0)
        let fileOffset = order.load64(payload, 8)
        let length = order.load64(payload, 16)
        let flags = order.load64(payload, 24)
        let windowOffset = order.load64(payload, 32)
        guard length != 0, flags != 0, flags & ~UInt64(3) == 0,
          aligned(fileOffset), aligned(length), aligned(windowOffset),
          windowOffset <= window.size, length <= window.size - windowOffset
        else { return try invalidMapping() }
        let wantsWrite = flags & 1 != 0
        switch backend.resolveDaxFile(
          nodeid: message.nodeid, handle: handle, write: wantsWrite)
        {
        case .wait:
          return .wait
        case .error(let error):
          return try positiveError(error)
        case .file(let file):
          guard file.file != 0, fileOffset <= file.size, length <= file.size - fileOffset
          else { return try invalidMapping() }
          if wantsWrite && !file.writable { return completion(try responseBytes(13)) }  // EACCES
          let installed = window.replace(
            window.epoch, windowOffset, length, file.file, fileOffset, file.size,
            wantsWrite, file.writable
          ) { backend.installDaxExtents($0) }
          if installed {
            daxWindow = window
            return completion(try responseBytes(0))
          }
          return completion(try responseBytes(12))  // ENOMEM
        }
      }

      guard payload.count >= 4 else { return try invalidMapping() }
      let count = order.load32(payload, 0)
      guard count != 0, count <= 256 else { return try invalidMapping() }
      let entryCount = Int(count)
      guard payload.count == 4 + entryCount * 16 else { return try invalidMapping() }
      var ranges: [(start: UInt64, length: UInt64)] = []
      ranges.reserveCapacity(entryCount)
      for index in 0..<entryCount {
        let at = 4 + index * 16
        let start = order.load64(payload, at)
        let length = order.load64(payload, at + 8)
        guard length != 0, aligned(start), aligned(length),
          start <= window.size, length <= window.size - start
        else { return try invalidMapping() }
        ranges.append((start, length))
      }
      let removed = window.removeBatch(window.epoch, ranges) {
        backend.installDaxExtents($0)
      }
      if removed {
        daxWindow = window
        return completion(try responseBytes(0))
      }
      return completion(try responseBytes(12))  // ENOMEM
    }

    let request = VirtioFuseRequest(
      opcode: opcode, unique: unique, nodeid: message.nodeid,
      uid: message.uid, gid: message.gid,
      pid: message.pid, payload: payload, byteOrder: order,
      highPriority: false)
    switch backend.fuseRequest(request, writableCapacity: writableTotal - 16) {
    case .wait:
      return .wait
    case .error(let error):
      guard error != 0 && error <= UInt32(Int32.max) else {
        return completion(try responseBytes(5))
      }
      return completion(try responseBytes(error))
    case .reply(let body):
      let reply = try responseBytes(0, body)
      return .complete(
        TransferCompletion(response: reply, commit: opcode == 38 ? .destroy : .none))
    }
  }

  private mutating func replaceQueue(_ index: Int, with queue: SplitVirtqueue) {
    if index == 0 { highPriorityQueue = queue } else { requestQueues[index - 1] = queue }
  }

  private func brokenQueue(_ queue: SplitVirtqueue) -> SplitVirtqueue {
    SplitVirtqueue(
      nextAvailableIndex: queue.nextAvailableIndex,
      nextUsedIndex: queue.nextUsedIndex, broken: true)
  }

  /// Service one queue entry. Queue zero is hiprio and one through
  /// `requestQueueCount` are normal request queues. `.waiting` means a chain
  /// head and its immutable message snapshot are retained behind definite
  /// folder-service backpressure and no used element was published; the next
  /// service call retries that same operation. A malformed chain or
  /// memory/protocol failure breaks the queue until device reset rather than
  /// letting it be reinterpreted as later input.
  @discardableResult
  public mutating func process(
    queue queueIndex: Int, layout: SplitVirtqueueLayout, memory: any VirtioMemory,
    backend: any VirtioFileSystemBackend
  ) throws -> VirtioFileSystemQueueResult {
    guard state.acceptedFeatures & VirtioFeature.ringPacked == 0 else {
      throw VirtioFileSystemError.ringModeNotNegotiated
    }
    guard queueIndex >= 0 && queueIndex <= requestQueueCount else {
      throw VirtioFileSystemError.invalidQueue
    }
    var queue = queueIndex == 0 ? highPriorityQueue : requestQueues[queueIndex - 1]
    do {
      let request: RetainedFileSystemRequest
      if let retained = retainedChains[queueIndex] {
        guard case .split = retained.chain else {
          throw VirtioFileSystemError.ringModeNotNegotiated
        }
        request = retained
      } else {
        guard let chain = try queue.pop(
          layout: layout, memory: memory, features: state.acceptedFeatures)
        else {
          replaceQueue(queueIndex, with: queue)
          return .idle
        }
        let shape = try Self.validateChainShape(chain.segments)
        let input = try gatherReadableBytes(chain, memory: memory)
        let message = try parseWireMessage(input, shape: shape)
        request = RetainedFileSystemRequest(
          chain: .split(chain), shape: shape, message: message,
          sessionGeneration: sessionGeneration)
      }

      let answer = try execute(
        request.message, shape: request.shape, generation: request.sessionGeneration,
        highPriority: queueIndex == 0, backend: backend)
      switch answer {
      case .wait:
        retainedChains[queueIndex] = request
        replaceQueue(queueIndex, with: queue)
        return .waiting
      case .complete(let completion):
        retainedChains[queueIndex] = nil
        var bytesWritten: UInt64 = 0
        guard case .split(let chain) = request.chain else {
          throw VirtioFileSystemError.ringModeNotNegotiated
        }
        if let response = completion.response {
          try scatterWritableBytes(response, into: chain, memory: memory)
          bytesWritten = UInt64(response.count)
        }
        switch completion.commit {
        case .none:
          break
        case .initialize(let order, let alignment):
          byteOrder = order
          negotiatedDaxAlignment = alignment
          initialized = true
          sessionGeneration += 1
        case .destroy:
          // DESTROY ends every handle lifetime. The backend releases pins as
          // part of accepting destroy; forgetting the extents here is
          // unconditional so a later re-INIT cannot inherit file authority.
          daxWindow?.live = []
          byteOrder = nil
          initialized = false
          negotiatedDaxAlignment = nil
          sessionGeneration += 1
        }
        let interrupt = try queue.complete(
          chain, bytesWritten: bytesWritten, layout: layout, memory: memory,
          features: state.acceptedFeatures)
        replaceQueue(queueIndex, with: queue)
        return .completed(interrupt: interrupt)
      }
    } catch {
      retainedChains[queueIndex] = nil
      replaceQueue(queueIndex, with: brokenQueue(queue))
      throw error
    }
  }

  private mutating func replacePackedQueue(_ index: Int, with queue: PackedVirtqueue) {
    if index == 0 { packedHighPriorityQueue = queue } else { packedRequestQueues[index - 1] = queue }
  }

  private func brokenPackedQueue(_ queue: PackedVirtqueue) -> PackedVirtqueue {
    PackedVirtqueue(
      nextAvailableIndex: queue.nextAvailableIndex,
      availableWrapCounter: queue.availableWrapCounter, broken: true)
  }

  /// Service one queue entry of a packed ring selected by feature
  /// negotiation. Session negotiation, wire validation, ordering,
  /// backpressure and DAX ownership are exactly the split-ring behavior
  /// above; only packed availability detection and the one used descriptor
  /// differ.
  @discardableResult
  public mutating func processPacked(
    queue queueIndex: Int, layout: PackedVirtqueueLayout, memory: any VirtioMemory,
    backend: any VirtioFileSystemBackend
  ) throws -> VirtioFileSystemQueueResult {
    guard state.acceptedFeatures & VirtioFeature.ringPacked != 0 else {
      throw VirtioFileSystemError.ringModeNotNegotiated
    }
    guard queueIndex >= 0 && queueIndex <= requestQueueCount else {
      throw VirtioFileSystemError.invalidQueue
    }
    var queue = queueIndex == 0 ? packedHighPriorityQueue : packedRequestQueues[queueIndex - 1]
    do {
      let request: RetainedFileSystemRequest
      if let retained = retainedChains[queueIndex] {
        guard case .packed = retained.chain else {
          throw VirtioFileSystemError.ringModeNotNegotiated
        }
        request = retained
      } else {
        guard let chain = try queue.pop(
          layout: layout, memory: memory, features: state.acceptedFeatures)
        else {
          replacePackedQueue(queueIndex, with: queue)
          return .idle
        }
        let shape = try Self.validateChainShape(chain.segments)
        let input = try gatherReadableBytes(chain, memory: memory)
        let message = try parseWireMessage(input, shape: shape)
        request = RetainedFileSystemRequest(
          chain: .packed(chain), shape: shape, message: message,
          sessionGeneration: sessionGeneration)
      }

      let answer = try execute(
        request.message, shape: request.shape, generation: request.sessionGeneration,
        highPriority: queueIndex == 0, backend: backend)
      switch answer {
      case .wait:
        retainedChains[queueIndex] = request
        replacePackedQueue(queueIndex, with: queue)
        return .waiting
      case .complete(let completion):
        retainedChains[queueIndex] = nil
        var bytesWritten: UInt64 = 0
        guard case .packed(let chain) = request.chain else {
          throw VirtioFileSystemError.ringModeNotNegotiated
        }
        if let response = completion.response {
          try scatterWritableBytes(response, into: chain, memory: memory)
          bytesWritten = UInt64(response.count)
        }
        switch completion.commit {
        case .none:
          break
        case .initialize(let order, let alignment):
          byteOrder = order
          negotiatedDaxAlignment = alignment
          initialized = true
          sessionGeneration += 1
        case .destroy:
          daxWindow?.live = []
          byteOrder = nil
          initialized = false
          negotiatedDaxAlignment = nil
          sessionGeneration += 1
        }
        let interrupt = try queue.complete(
          chain, bytesWritten: bytesWritten, layout: layout, memory: memory,
          features: state.acceptedFeatures)
        replacePackedQueue(queueIndex, with: queue)
        return .completed(interrupt: interrupt)
      }
    } catch {
      retainedChains[queueIndex] = nil
      replacePackedQueue(queueIndex, with: brokenPackedQueue(queue))
      throw error
    }
  }

  /// Read one shared-memory window scalar. Unmapped bytes read as zero; bytes
  /// outside the window or a width outside the transport's 1...8 byte scalar
  /// range are not part of the region.
  public func readSharedMemory(
    offset: UInt64, width: Int, backend: any VirtioFileSystemBackend
  ) throws -> UInt64 {
    guard width > 0, width <= 8 else { throw VirtioFileSystemError.sharedMemoryWidthInvalid }
    guard let window = daxWindow, offset <= window.size, UInt64(width) <= window.size - offset
    else { throw VirtioFileSystemError.sharedMemoryRangeInvalid }
    var result: UInt64 = 0
    for index in 0..<width {
      let position = offset + UInt64(index)
      guard let extent = window.extent(at: position) else { continue }
      let fileOffset = extent.offset + position - extent.start
      result |= UInt64(backend.readDaxByte(file: extent.file, offset: fileOffset)) << (index * 8)
    }
    return result
  }

  /// Write one shared-memory window scalar. Writes to unmapped bytes are
  /// dropped, but every mapped byte is preflighted for write authority before
  /// the first byte changes, so a read-only extent never observes a partial
  /// scalar write.
  public func writeSharedMemory(
    offset: UInt64, width: Int, value: UInt64, backend: any VirtioFileSystemBackend
  ) throws -> Bool {
    guard width > 0, width <= 8 else { throw VirtioFileSystemError.sharedMemoryWidthInvalid }
    guard let window = daxWindow, offset <= window.size, UInt64(width) <= window.size - offset
    else { throw VirtioFileSystemError.sharedMemoryRangeInvalid }
    var writes: [(file: UInt64, offset: UInt64, value: UInt8)] = []
    writes.reserveCapacity(width)
    for index in 0..<width {
      let position = offset + UInt64(index)
      guard let extent = window.extent(at: position) else { continue }
      guard extent.writable else { return false }
      writes.append((
        extent.file, extent.offset + position - extent.start,
        UInt8(truncatingIfNeeded: value >> (index * 8))
      ))
    }
    for write in writes {
      backend.writeDaxByte(file: write.file, offset: write.offset, value: write.value)
    }
    return true
  }
}
