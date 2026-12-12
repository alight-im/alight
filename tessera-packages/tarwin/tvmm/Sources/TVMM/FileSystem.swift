// Virtio 1.3 §5.11 file-system transport over the modern PCI transport.
// The device is the FUSE daemon endpoint; the host object is a VM-scoped,
// picker-granted folder service. Node identifiers and handles are meaningful
// only inside that service, never host paths or file descriptors.
public enum FuseByteOrder: Sendable {
  case little, big

  func load16(_ bytes: [UInt8], _ offset: Int) -> UInt16 {
    if self == .little {
      return UInt16(bytes[offset]) | UInt16(bytes[offset + 1]) << 8
    }
    return UInt16(bytes[offset]) << 8 | UInt16(bytes[offset + 1])
  }

  func load32(_ bytes: [UInt8], _ offset: Int) -> UInt32 {
    if self == .little {
      return UInt32(bytes[offset]) | UInt32(bytes[offset + 1]) << 8
        | UInt32(bytes[offset + 2]) << 16 | UInt32(bytes[offset + 3]) << 24
    }
    return UInt32(bytes[offset]) << 24 | UInt32(bytes[offset + 1]) << 16
      | UInt32(bytes[offset + 2]) << 8 | UInt32(bytes[offset + 3])
  }

  func load64(_ bytes: [UInt8], _ offset: Int) -> UInt64 {
    if self == .little {
      return UInt64(load32(bytes, offset)) | UInt64(load32(bytes, offset + 4)) << 32
    }
    return UInt64(load32(bytes, offset)) << 32 | UInt64(load32(bytes, offset + 4))
  }

  func append16(_ value: UInt16, to bytes: inout [UInt8]) {
    if self == .little {
      bytes.append(UInt8(truncatingIfNeeded: value))
      bytes.append(UInt8(truncatingIfNeeded: value >> 8))
    } else {
      bytes.append(UInt8(truncatingIfNeeded: value >> 8))
      bytes.append(UInt8(truncatingIfNeeded: value))
    }
  }

  func append32(_ value: UInt32, to bytes: inout [UInt8]) {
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

  func append64(_ value: UInt64, to bytes: inout [UInt8]) {
    if self == .little {
      append32(UInt32(truncatingIfNeeded: value), to: &bytes)
      append32(UInt32(truncatingIfNeeded: value >> 32), to: &bytes)
    } else {
      append32(UInt32(truncatingIfNeeded: value >> 32), to: &bytes)
      append32(UInt32(truncatingIfNeeded: value), to: &bytes)
    }
  }
}

/// One validated FUSE transport message. Operation-specific payload bytes stay
/// in the negotiated session byte order; only the folder service interprets
/// them beneath its grant. The device never treats a guest-supplied string as
/// a host path.
public struct FuseRequest {
  public let opcode: UInt32
  public let unique: UInt64
  public let nodeid: UInt64
  public let uid: UInt32
  public let gid: UInt32
  public let pid: UInt32
  public let payload: [UInt8]
  public let byteOrder: FuseByteOrder
  public let highPriority: Bool
}

public enum FuseHostAnswer: Equatable {
  /// Operation-specific payload, already in the session byte order. The
  /// transport supplies the common FUSE output header itself.
  case reply([UInt8])
  /// A positive Linux errno value. The wire field is its negative int32.
  case error(UInt32)
  /// Definite pre-operation backpressure; neither guest memory nor file-system
  /// state changed. The descriptor head remains owned by the device.
  case wait
}

public enum FuseSessionResetAnswer: Equatable {
  case completed, wait, failed
}

/// The folder service's validated authority for one already-open file handle.
/// `file` is a service-local nonzero file identity, never a host path or file
/// descriptor; `size` and `writable` are authoritative beneath the picker
/// grant. The transport uses these facts only to construct the DAX extent.
/// `size` is how far the file may be mapped: its length, for a service whose
/// mappings end with the file, and more for one that can show a range the
/// file does not reach yet (a Linux guest maps whole 2 MiB ranges whatever
/// the file's length, and extends the file under them).
public struct FuseDaxFile: Equatable {
  public let file: UInt64
  public let size: UInt64
  public let writable: Bool

  public init(file: UInt64, size: UInt64, writable: Bool) {
    self.file = file
    self.size = size
    self.writable = writable
  }
}

public enum FuseDaxResolution: Equatable {
  case file(FuseDaxFile)
  case error(UInt32)
  /// Definite pre-resolution backpressure; the descriptor head is retained.
  case wait
}

public protocol FileSystemHost: AnyObject, PinnedQueueMemory {
  var ram: GuestAperture { get }
  /// Capability bits the folder service can honor in FUSE_INIT. The transport
  /// strips bits whose device-side composition is not present (currently the
  /// DAX map-alignment bit), so a service cannot advertise a window the PCI
  /// machine did not expose.
  var fuseInitFlags: UInt32 { get }
  /// Log2 of the folder service's DAX mapping alignment, or nil when the
  /// service has no authenticated file objects it can pin into a window. A
  /// device composition requesting a window fails instead of advertising an
  /// unsupported alignment.
  var daxMapAlignment: UInt16? { get }
  /// Resolve an already-open FUSE handle beneath the active picker grant.
  /// The service must reject a handle whose open mode does not admit the
  /// requested write access and must never resolve through a symlink or alias
  /// newly substituted by the guest.
  func resolveDaxFile(nodeid: UInt64, handle: UInt64, write: Bool) -> FuseDaxResolution
  /// Atomically replace every pinned DAX translation with `extents`, waiting
  /// for translation invalidation before releasing any old pin. False means
  /// the previous complete set remains installed.
  func installDaxExtents(_ extents: [DaxExtent]) -> Bool
  /// Pinned file bytes are direct memory after installation: these accessors
  /// are infallible in a correct composition. They exist so hosted tests use
  /// the same bounds and ownership rules without representing host pointers
  /// in the device model.
  func readDaxByte(file: UInt64, offset: UInt64) -> UInt8
  func writeDaxByte(file: UInt64, offset: UInt64, value: UInt8)
  /// Where the guest now has the DAX window: its guest-physical address, or
  /// nil while the window has no place (the function does not decode memory,
  /// or its BAR is unset). A host that maps the window's memory straight into
  /// the guest follows this; one that does not has every access arrive
  /// through `readDaxByte` and `writeDaxByte`.
  func daxWindowPlaced(at address: UInt64?)
  func pin(queue: Int, layout: SplitQueueLayout) -> Bool
  /// Reset queue, session and device-owned file-pin state atomically from the
  /// transport's perspective. For a DAX composition this includes releasing
  /// every currently installed extent's backing pin.
  func reset() -> Bool
  func setBusMaster(_ enabled: Bool) -> Bool
  func withPinnedPayload(_ spans: [Segment], _ body: () -> QueueTransfer) -> QueueTransfer
  func readByte(_ address: UInt64) -> UInt8
  func writeByte(_ address: UInt64, _ value: UInt8)
  func writeBytes(_ address: UInt64, _ contents: ArraySlice<UInt8>)
  /// Destroy all per-session node/handle state before a reinitialization,
  /// including every file pin backing the session's DAX extents. `.wait` is
  /// definite pre-destruction backpressure; `.failed` is a definite failure
  /// and is reported to the guest without changing transport state.
  func resetFuseSession() -> FuseSessionResetAnswer
  func fuseRequest(_ request: FuseRequest, writableCapacity: UInt64) -> FuseHostAnswer
  func schedule(queue: Int, waiting: Bool)
  func inject(message: UInt64, data: UInt32) -> Bool
  func setINTx(asserted: Bool)
}

extension FileSystemHost {
  public var daxMapAlignment: UInt16? { nil }
  public func resolveDaxFile(nodeid: UInt64, handle: UInt64, write: Bool) -> FuseDaxResolution {
    .error(38)  // ENOSYS
  }
  public func installDaxExtents(_ extents: [DaxExtent]) -> Bool { false }
  public func readDaxByte(file: UInt64, offset: UInt64) -> UInt8 { 0 }
  public func writeDaxByte(file: UInt64, offset: UInt64, value: UInt8) {}
  public func daxWindowPlaced(at address: UInt64?) {}

  public func writeBytes(_ address: UInt64, _ contents: ArraySlice<UInt8>) {
    for (index, byte) in contents.enumerated() { writeByte(address + UInt64(index), byte) }
  }
}

final class VirtioFSDaxState {
  var window: DaxWindow
  let alignmentBits: UInt16

  init(size: UInt64, align: UInt64, extentLimit: Int, epoch: UInt64) {
    window = DaxWindow(size: size, align: align, extentLimit: extentLimit, epoch: epoch)
    var bits: UInt16 = 0
    var remaining = align
    while remaining > 1 {
      bits += 1
      remaining >>= 1
    }
    alignmentBits = bits
  }
}

public final class FuseSessionState {
  public private(set) var byteOrder: FuseByteOrder?
  public private(set) var initialized = false
  /// Log2 alignment negotiated through FUSE_MAP_ALIGNMENT. Mapping requests
  /// are meaningful only while this exact session bit is active.
  public private(set) var daxMapAlignment: UInt16?

  public init() {}

  func reset() {
    byteOrder = nil
    initialized = false
    daxMapAlignment = nil
  }

  func initialize(as byteOrder: FuseByteOrder, daxMapAlignment: UInt16?) {
    self.byteOrder = byteOrder
    self.daxMapAlignment = daxMapAlignment
    initialized = true
  }
}

/// A virtio-fs PCI function without the optional notification queue. Queue zero
/// is hiprio; queues one through num_request_queues are equivalent request
/// queues. When the machine supplies a nonzero DAX window, shared-memory
/// region zero is published in the PCI BAR and FUSE mapping operations are
/// executed atomically against picker-granted file pins.
public struct VirtioFS {
  public let function: VirtioPCIFunction
  public let requestQueueCount: Int
  private let backend: FileSystemBackend

  public static let queueLimit = 64
  public static let fuseMinorMaximum: UInt32 = 34
  /// The most pages one request carries, and so the most bytes one WRITE
  /// or READ holds. A driver gives each page a descriptor of its own beside
  /// the request's headers, and the device takes chains of at most 128
  /// descriptors and frames of at most `DeviceIoLimit.bytes`: what INIT
  /// advertises is a size whose largest request, headers included, the
  /// device takes.
  public static let maximumPages: UInt64 = 120
  public static let maximumWrite = maximumPages * 4096

  public init?(
    queueSize: UInt16, requestQueues: Int, vectors: UInt16, tag: [UInt8],
    host: any FileSystemHost, daxWindowSize: UInt64 = 0, daxExtentLimit: Int = 256,
    daxEpoch: UInt64 = 1, daxWindowBar: Bool = false
  ) {
    guard (1...Self.queueLimit).contains(requestQueues), queueSize >= 4,
      !tag.isEmpty, tag.count <= 36, Self.validUTF8Tag(tag),
      daxExtentLimit > 0, daxExtentLimit <= 4096
    else { return nil }
    var shared: [VirtioSharedMemoryRegion] = []
    var dax: VirtioFSDaxState? = nil
    if daxWindowSize != 0 {
      guard let alignmentBits = host.daxMapAlignment, alignmentBits < 63,
        let region = VirtioSharedMemoryRegion(
          id: 0, length: daxWindowSize, window: daxWindowBar)
      else { return nil }
      let align = UInt64(1) << UInt64(alignmentBits)
      guard align != 0, daxWindowSize % align == 0, daxWindowSize >= align else { return nil }
      shared = [region]
      dax = VirtioFSDaxState(
        size: daxWindowSize, align: align, extentLimit: daxExtentLimit, epoch: daxEpoch)
    }
    let backend = FileSystemBackend(host, tag: tag, requestQueues: requestQueues, dax: dax)
    var sizes = [UInt16](repeating: queueSize, count: requestQueues + 1)
    sizes[0] = queueSize
    guard
      let function = VirtioPCIFunction(
        device: 26, classCode: 0xff0000,
        features: (1 << 32) | VirtioPCITransportFeature.standardRingFeatures,
        queues: sizes,
        vectors: vectors, configLength: 40, backend: backend, sharedMemory: shared)
    else { return nil }
    self.backend = backend
    self.function = function
    requestQueueCount = requestQueues
    backend.function = function
  }

  var daxState: VirtioFSDaxState? { backend.dax }

  /// Retry a queue whose head is retained for folder-service backpressure.
  /// Called on the serialized VM device loop; a second guest kick is never
  /// required. Queue zero is hiprio and 1...requestQueueCount are normal.
  @discardableResult public func resume(queue: Int) -> Bool {
    guard function.common.transport.ready(), function.common.queues.indices.contains(queue),
      function.common.queues[queue].enabled
    else { return false }
    return backend.kick(queue: queue, layout: function.common.queues[queue])
  }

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
    unique: UInt64, error: UInt32, payload: [UInt8], byteOrder: FuseByteOrder
  ) -> [UInt8] {
    var bytes: [UInt8] = []
    byteOrder.append32(UInt32(16 + payload.count), to: &bytes)
    byteOrder.append32(wireError(error), to: &bytes)
    byteOrder.append64(unique, to: &bytes)
    bytes.append(contentsOf: payload)
    return bytes
  }

  private static func scatteredCapacity(_ segments: [Segment]) -> UInt64 {
    var capacity: UInt64 = 0
    for span in segments where span.writable { capacity += span.length }
    return capacity
  }

  private static func scatter(_ segments: [Segment], _ bytes: [UInt8], _ host: any FileSystemHost)
    -> Bool
  {
    guard UInt64(bytes.count) <= scatteredCapacity(segments) else { return false }
    var done = 0
    for span in segments where span.writable && done < bytes.count {
      let take = min(Int(span.length), bytes.count - done)
      host.writeBytes(span.address, bytes[done..<(done + take)])
      done += take
    }
    return done == bytes.count
  }

  private static func gather(_ segments: [Segment], _ host: any FileSystemHost) -> [UInt8]? {
    var total = 0
    for span in segments where !span.writable { total += Int(span.length) }
    var bytes: [UInt8] = []
    bytes.reserveCapacity(total)
    for span in segments where !span.writable {
      let part = host.read(span.address, count: Int(span.length))
      guard part.count == Int(span.length) else { return nil }
      bytes.append(contentsOf: part)
    }
    return bytes
  }

  private static func encodeInitReply(
    input: [UInt8], byteOrder: FuseByteOrder, hostFlags: UInt32,
    daxAlignment: UInt16?
  ) -> (payload: [UInt8], daxAlignment: UInt16?) {
    let requestedFlags = byteOrder.load32(input, 12)
    let mapBit = UInt32(1) << 26
    // FUSE_MAP_ALIGNMENT is negotiable only when both the folder service can
    // pin aligned file extents and this PCI function publishes shared-memory
    // region zero. Otherwise the bit is filtered rather than being left as a
    // promise the machine cannot honor.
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

  /// Validate and execute one descriptor chain. Every guest byte and the
  /// output capacity are preflighted before a session-reset or folder-service
  /// operation; therefore `.waitForHost` is always pre-effect and a definite
  /// reply is written atomically as one used element.
  static func transfer(
    segments: [Segment], highPriority: Bool, host: any FileSystemHost,
    state: FuseSessionState, dax: VirtioFSDaxState? = nil,
    inputOverride: [UInt8]? = nil, snapshot: (([UInt8]) -> Void)? = nil
  ) -> QueueTransfer {
    guard !segments.isEmpty, segments.count <= 128 else { return .invalid }
    var readableTotal: UInt64 = 0
    var writableTotal: UInt64 = 0
    var sawWritable = false
    for span in segments {
      guard span.length == 0 || span.length - 1 <= UInt64.max - span.address else {
        return .invalid
      }
      if span.writable {
        sawWritable = true
        guard span.length <= DeviceIoLimit.bytes - writableTotal else { return .invalid }
        writableTotal += span.length
      } else {
        guard !sawWritable else { return .invalid }
        guard span.length <= DeviceIoLimit.bytes - readableTotal else { return .invalid }
        readableTotal += span.length
      }
    }
    guard readableTotal >= 40, readableTotal <= DeviceIoLimit.bytes,
      writableTotal <= DeviceIoLimit.bytes
    else { return .invalid }

    return host.withPinnedPayload(segments) {
      let input: [UInt8]
      if let inputOverride {
        guard UInt64(inputOverride.count) == readableTotal else { return .invalid }
        input = inputOverride
      } else {
        guard let gathered = gather(segments, host), gathered.count == Int(readableTotal)
        else { return .invalid }
        input = gathered
        snapshot?(gathered)
      }
      guard let opcodes = opcodeBytes(input) else { return .invalid }

      let initLittle = opcodes.little == 26
      let initBig = opcodes.big == 26
      let order: FuseByteOrder
      if initLittle || initBig {
        // Every INIT is self-describing, including a reinitialization that
        // changes the session's byte order.
        order = initLittle ? .little : .big
      } else {
        guard let active = state.byteOrder else { return .invalid }
        order = active
      }

      let length = order.load32(input, 0)
      guard length == readableTotal, length >= 40 else { return .invalid }
      let opcode = order.load32(input, 4)
      let unique = order.load64(input, 8)
      let payload = Array(input[40...])

      func complete(_ error: UInt32, _ body: [UInt8] = []) -> QueueTransfer {
        guard UInt64(body.count) + 16 <= writableTotal,
          UInt64(body.count) <= DeviceIoLimit.bytes - 16
        else { return .invalid }
        let reply = response(unique: unique, error: error, payload: body, byteOrder: order)
        guard scatter(segments, reply, host) else { return .invalid }
        return .complete(UInt64(reply.count))
      }

      let highPriorityOpcode = opcode == 2 || opcode == 36 || opcode == 42
      guard highPriority == highPriorityOpcode else { return .invalid }

      // FUSE_INTERRUPT, FUSE_FORGET and FUSE_BATCH_FORGET are one-way daemon
      // messages: Linux submits them with device-readable descriptors only.
      // The transport consumes the chain after the folder service accepts it
      // and publishes a zero-length used element; there is no output header.
      if highPriority {
        guard state.initialized, order == state.byteOrder, writableTotal == 0 else {
          return .invalid
        }
        // Validate the fixed envelope of each one-way operation before the
        // folder service sees it. A service error after this point cannot be
        // reported to the driver and is therefore a transport failure rather
        // than a silent drop of lookup ownership.
        let highPriorityShape: Bool
        switch opcode {
        case 2, 36:
          highPriorityShape = payload.count == 8
        case 42:
          highPriorityShape = payload.count >= 8 && (payload.count - 8) % 16 == 0
            && order.load32(payload, 0) == UInt32((payload.count - 8) / 16)
        default:
          highPriorityShape = false
        }
        guard highPriorityShape else { return .invalid }
        let request = FuseRequest(
          opcode: opcode, unique: unique, nodeid: order.load64(input, 16),
          uid: order.load32(input, 24), gid: order.load32(input, 28),
          pid: order.load32(input, 32), payload: payload, byteOrder: order,
          highPriority: true)
        switch host.fuseRequest(request, writableCapacity: 0) {
        case .wait: return .waitForHost
        case .error: return .invalid
        case .reply(let body): return body.isEmpty ? .complete(0) : .invalid
        }
      }

      guard writableTotal >= 16 else { return .invalid }
      if opcode == 26 {
        // A driver of a later minor sends a longer INIT (7.36 made it 64
        // bytes): what 7.34 reads of it is its first sixteen.
        guard payload.count >= 16 else { return .invalid }
        let major = order.load32(payload, 0)
        let minor = order.load32(payload, 4)
        // This compositional profile implements protocol 7.34 exactly. It
        // does not silently answer an older minor with the 7.31+ response
        // layout; a guest then either retries with a major/minor it can use
        // or mounts another filesystem. Current Linux and Tarwin guests
        // negotiate minor 34 here because the response uses the smaller of
        // the two minor versions. Only a successful negotiation needs the
        // full 64-byte init payload; the error header fits every reply chain.
        guard major == 7 && minor >= fuseMinorMaximum else { return complete(71) }  // EPROTO
        guard writableTotal >= 80 else { return .invalid }
        if state.initialized {
          switch host.resetFuseSession() {
          case .wait: return .waitForHost
          case .failed: return complete(5)  // EIO
          case .completed:
            dax?.window.live = []
            break
          }
        }
        let initReply = encodeInitReply(
          input: payload, byteOrder: order, hostFlags: host.fuseInitFlags,
          daxAlignment: dax?.alignmentBits)
        let result = complete(0, initReply.payload)
        if result != .invalid {
          state.initialize(as: order, daxMapAlignment: initReply.daxAlignment)
        }
        return result
      }

      guard state.initialized, order == state.byteOrder else { return complete(5) }  // EIO

      // FUSE_SETUPMAPPING and FUSE_REMOVEMAPPING are device operations, not
      // ordinary folder-service requests: only the PCI function can make the
      // shared-memory translation and the FUSE reply one atomic ownership
      // transition. The folder service still owns handle validation beneath
      // its picker grant through resolveDaxFile.
      if opcode == 48 || opcode == 49 {
        guard let dax, let alignmentBits = state.daxMapAlignment else {
          return complete(38)  // ENOSYS: this session has no DAX window.
        }
        let alignment = UInt64(1) << UInt64(alignmentBits)
        func aligned(_ value: UInt64) -> Bool { value % alignment == 0 }
        func invalidMapping() -> QueueTransfer { complete(22) }  // EINVAL
        func positiveError(_ error: UInt32) -> QueueTransfer {
          error != 0 && error <= UInt32(Int32.max) ? complete(error) : complete(5)
        }

        if opcode == 48 {
          guard payload.count == 40 else { return invalidMapping() }
          let handle = order.load64(payload, 0)
          let fileOffset = order.load64(payload, 8)
          let length = order.load64(payload, 16)
          let flags = order.load64(payload, 24)
          let windowOffset = order.load64(payload, 32)
          guard length != 0, flags != 0, flags & ~UInt64(3) == 0,
            aligned(fileOffset), aligned(length), aligned(windowOffset),
            windowOffset <= dax.window.size, length <= dax.window.size - windowOffset
          else { return invalidMapping() }
          let wantsWrite = flags & 1 != 0
          switch host.resolveDaxFile(nodeid: order.load64(input, 16), handle: handle, write: wantsWrite) {
          case .wait:
            return .waitForHost
          case .error(let error):
            return positiveError(error)
          case .file(let file):
            guard file.file != 0, fileOffset <= file.size, length <= file.size - fileOffset
            else { return invalidMapping() }
            if wantsWrite && !file.writable { return complete(13) }  // EACCES
            let installed = dax.window.replace(
              dax.window.epoch, windowOffset, length, file.file, fileOffset, file.size,
              wantsWrite, file.writable
            ) { host.installDaxExtents($0) }
            return installed ? complete(0) : complete(12)  // ENOMEM
          }
        }

        guard payload.count >= 4 else { return invalidMapping() }
        let count = order.load32(payload, 0)
        guard count != 0, count <= 256 else { return invalidMapping() }
        let entryCount = Int(count)
        guard payload.count == 4 + entryCount * 16 else { return invalidMapping() }
        var ranges: [(start: UInt64, length: UInt64)] = []
        ranges.reserveCapacity(entryCount)
        for index in 0..<entryCount {
          let at = 4 + index * 16
          let start = order.load64(payload, at)
          let length = order.load64(payload, at + 8)
          guard length != 0, aligned(start), aligned(length),
            start <= dax.window.size, length <= dax.window.size - start
          else { return invalidMapping() }
          ranges.append((start, length))
        }
        let ordered = ranges.sorted { $0.start < $1.start }
        for index in 1..<ordered.count {
          let previous = ordered[index - 1]
          if ordered[index].start < previous.start + previous.length {
            return invalidMapping()
          }
        }
        let removed = dax.window.removeBatch(dax.window.epoch, ranges) {
          host.installDaxExtents($0)
        }
        return removed ? complete(0) : complete(12)  // ENOMEM
      }

      let request = FuseRequest(
        opcode: opcode, unique: unique, nodeid: order.load64(input, 16),
        uid: order.load32(input, 24), gid: order.load32(input, 28),
        pid: order.load32(input, 32), payload: payload, byteOrder: order,
        highPriority: highPriority)
      switch host.fuseRequest(request, writableCapacity: writableTotal - 16) {
      case .wait: return .waitForHost
      case .error(let error):
        guard error != 0 && error <= UInt32(Int32.max) else { return complete(5) }
        return complete(error)
      case .reply(let body):
        if opcode == 38 {
          let result = complete(0, body)
          if result != .invalid {
            // DESTROY ends every handle lifetime. The folder service releases
            // the pins as part of its accepted destroy operation; forgetting
            // the extents here is unconditional so a later re-INIT cannot
            // inherit file authority from the destroyed session.
            dax?.window.live = []
            state.reset()
          }
          return result
        }
        return complete(0, body)
      }
    }
  }
}

private final class FileSystemBackend: VirtioPCIBackend {
  let host: any FileSystemHost
  let requestQueues: Int
  weak var function: VirtioPCIFunction?
  var pumps: [Int: QueuePump] = [:]
  /// The exact FUSE frame of each queue's retained head. Folder-service
  /// `.wait` is pre-effect backpressure, so a retry must not reinterpret
  /// memory the still-uncompleted driver could have overwritten.
  var retainedInputs: [Int: [UInt8]] = [:]
  var master = false
  var configuration: [UInt8]
  var session = FuseSessionState()
  let dax: VirtioFSDaxState?
  var ram: GuestAperture { host.ram }

  init(_ host: any FileSystemHost, tag: [UInt8], requestQueues: Int, dax: VirtioFSDaxState?) {
    self.host = host
    self.requestQueues = requestQueues
    self.dax = dax
    configuration = [UInt8](repeating: 0, count: 40)
    configuration.replaceSubrange(0..<tag.count, with: tag)
    configuration[36] = UInt8(truncatingIfNeeded: requestQueues)
    configuration[37] = UInt8(truncatingIfNeeded: requestQueues >> 8)
    configuration[38] = UInt8(truncatingIfNeeded: requestQueues >> 16)
    configuration[39] = UInt8(truncatingIfNeeded: requestQueues >> 24)
  }

  private func supported(_ queue: Int) -> Bool {
    queue >= 0 && queue <= requestQueues
  }

  func pin(queue: Int, layout: SplitQueueLayout) -> Bool {
    guard supported(queue), pumps[queue] == nil, host.pin(queue: queue, layout: layout)
    else { return false }
    pumps[queue] = QueuePump(slots: Int(layout.size))
    return true
  }

  func resetQueue(queue: Int) -> Bool {
    guard supported(queue) else { return false }
    pumps[queue] = nil
    // A retained FUSE frame had no folder-service effect. Dropping it with
    // the queue cannot therefore change session, node, handle or DAX state.
    retainedInputs[queue] = nil
    return true
  }

  func reset() -> Bool {
    // The host reset contract includes dropping the pins installed for the
    // current DAX extent set. Only after that definite teardown does the
    // transport forget its own mapping state; no guest-visible mapping can
    // survive a device reset with a dead file handle.
    guard host.reset() else { return false }
    dax?.window.live = []
    pumps.removeAll()
    // Reset is the cancellation point of pre-effect backpressure: no frame
    // moved to the folder service, so these snapshots are dropped with the
    // queue pumps rather than replayed into the next session.
    retainedInputs.removeAll()
    session.reset()
    return true
  }

  func setBusMaster(_ enabled: Bool) -> Bool {
    guard host.setBusMaster(enabled) else { return false }
    master = enabled
    if enabled {
      for queue in pumps.keys { host.schedule(queue: queue, waiting: false) }
    }
    return true
  }

  func kick(queue: Int, layout: SplitQueueLayout) -> Bool {
    guard supported(queue), master, let function, var pump = pumps[queue] else { return false }
    var delivered = true
    let result = pump.notify(
      layout, in: ram,
      eventIndex: (function.common.transport.accepted
        & VirtioPCITransportFeature.eventIndex) != 0,
      indirectDescriptors: (function.common.transport.accepted
        & VirtioPCITransportFeature.indirectDescriptors) != 0,
      memory: host,
      attempt: { segments in
        var gathered: [UInt8]?
        let transfer = VirtioFS.transfer(
          segments: segments, highPriority: queue == 0, host: host, state: session,
          dax: dax, inputOverride: retainedInputs[queue], snapshot: { gathered = $0 })
        if transfer == .waitForHost {
          if retainedInputs[queue] == nil { retainedInputs[queue] = gathered }
        } else {
          retainedInputs[queue] = nil
        }
        return transfer
      },
      interrupt: { delivered = function.queueInterrupt(queue) })
    pumps[queue] = pump
    if result == .waiting || result == .reschedule {
      host.schedule(queue: queue, waiting: result == .waiting)
    }
    return result != .broken && delivered
  }

  func sharedMemoryPlaced(region: Int, at address: UInt64?) {
    if region == 0, dax != nil { host.daxWindowPlaced(at: address) }
  }

  func readSharedMemory(region: Int, offset: UInt64, width: Int) -> UInt64? {
    guard region == 0, let dax, width > 0, width <= 8 else { return nil }
    var result: UInt64 = 0
    for index in 0..<width {
      let position = offset + UInt64(index)
      guard let extent = dax.window.extent(at: position) else { continue }
      let fileOffset = extent.offset + position - extent.start
      result |= UInt64(host.readDaxByte(file: extent.file, offset: fileOffset)) << (index * 8)
    }
    return result
  }

  func writeSharedMemory(region: Int, offset: UInt64, width: Int, value: UInt64) -> Bool {
    guard region == 0, let dax, width > 0, width <= 8 else { return false }
    var writes: [(file: UInt64, offset: UInt64, value: UInt8)] = []
    writes.reserveCapacity(width)
    for index in 0..<width {
      let position = offset + UInt64(index)
      guard let extent = dax.window.extent(at: position) else { continue }
      // A write to a read-only file extent faults as a device access failure;
      // preflight every byte so no partial scalar write becomes visible.
      guard extent.writable else { return false }
      writes.append((
        extent.file, extent.offset + position - extent.start,
        UInt8(truncatingIfNeeded: value >> (index * 8))
      ))
    }
    for write in writes {
      host.writeDaxByte(file: write.file, offset: write.offset, value: write.value)
    }
    return true
  }

  func inject(message: UInt64, data: UInt32) -> Bool {
    host.inject(message: message, data: data)
  }
  func setINTx(asserted: Bool) { host.setINTx(asserted: asserted) }

  // The folder service's node, handle and file-pin state exists only while a
  // FUSE session is initialized. Queue positions are exact device state and
  // can move; an initialized session, a retained pre-effect frame or a live
  // DAX translation is host-owned state no record here can reconstruct, so
  // the device is snapshottable only before INIT or after a completed
  // DESTROY/reset dropped every one of those effects.
  private var withoutSessionEffects: Bool {
    !session.initialized && retainedInputs.isEmpty && (dax?.window.live.isEmpty ?? true)
  }

  private var queueOrder: [QueuePump?] {
    (0...requestQueues).map { pumps[$0] }
  }

  func stoppedState() -> [UInt8]? {
    guard stoppedMasterMatches(master, function: function), withoutSessionEffects else {
      return nil
    }
    return encodeQueues(queueOrder, master: master)
  }

  func restoreStoppedState(_ bytes: [UInt8], queues: [SplitQueueLayout]) -> Bool {
    guard pumps.isEmpty, withoutSessionEffects,
      let state = decodeQueues(bytes, count: requestQueues + 1, layouts: queues),
      stoppedMasterMatches(state.master, function: function)
    else { return false }
    for (queue, position) in state.queues.enumerated() {
      guard let position else { continue }
      guard pin(queue: queue, layout: queues[queue]) else {
        _ = reset()
        return false
      }
      pumps[queue]?.nextAvail = position.nextAvail
      pumps[queue]?.nextUsed = position.nextUsed
      pumps[queue]?.broken = position.broken
    }
    // Requests the driver queued before the state was taken are served now;
    // none had reached the folder service, since a retained frame refuses
    // the record above.
    return setBusMaster(state.master)
  }

  func readConfig(offset: Int, width: Int) -> UInt64? {
    guard [1, 2, 4].contains(width), offset >= 0, offset + width <= configuration.count
    else { return nil }
    var result: UInt64 = 0
    for byte in 0..<width { result |= UInt64(configuration[offset + byte]) << (byte * 8) }
    return result
  }

  // virtio-fs device configuration is immutable to the driver.
  func writeConfig(offset: Int, width: Int, value: UInt64) -> Bool { false }
}
