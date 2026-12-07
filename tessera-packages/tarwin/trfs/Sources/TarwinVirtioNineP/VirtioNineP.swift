import TarwinNetFS
import VirtioGuest

/// QEMU's virtio-9p device boundary.
///
/// Virtio device ID 9 carries one framed 9P byte stream on virtqueue zero.
/// The device configuration begins with a little-endian unsigned sixteen-bit
/// mount-tag length followed by that many non-null-terminated tag bytes. The
/// mount-tag feature is bit zero; the ordinary virtio ring/layout bits are
/// mandatory through `isolatedSplitFeatures` exactly as for the other split
/// ring devices. This namespace gives composition the device-specific half
/// of MMIO set-up without hiding the transport's register accesses or DMA
/// domain behind a second abstraction.
public enum VirtioNinePDevice {
  /// The reserved virtio device ID of a 9P transport device.
  public static let deviceID: UInt32 = 9
  /// `VIRTIO_9P_F_MOUNT_TAG`: the device configuration carries the mount tag.
  public static let mountTagFeature: UInt64 = 1
  /// The sole architected request virtqueue.
  public static let queueIndex: UInt32 = 0

  /// Device feature bits this driver can acknowledge. Unknown device bits
  /// remain unacknowledged; transport and future-extension bits are filtered
  /// by the shared virtio negotiation helper.
  public static var deviceBits: UInt64 { mountTagFeature }

  /// Negotiate a modern MMIO virtio-9p device. The caller owns ordered
  /// little-endian register accesses and the reset timeout. A successful
  /// result still requires queue installation and `driverReady` before the
  /// first frame is submitted.
  public static func negotiateMmio(
    read: (UInt32) -> UInt32,
    write: (UInt32, UInt32) -> Void,
    resetTimedOut: () -> Bool
  ) -> MmioFeatures {
    VirtioGuest.negotiateMmio(deviceID, deviceBits, read, write, { resetTimedOut() })
  }

  /// Install queue zero from already translated, pinned and validated split
  /// queue memory. The IOVAs in `memory` must belong to this device's DMA
  /// domain and remain pinned until the device is reset and every completion
  /// has been drained.
  public static func installQueue(
    memory: QueueMemory,
    read: (UInt32) -> UInt32,
    write: (UInt32, UInt32) -> Void
  ) -> Bool {
    installSplitQueue(queueIndex, memory, read, write)
  }

  /// Mark the negotiated device driver-ready. Composition calls this only
  /// after queue zero and every long-lived DMA pin it will use are installed.
  public static func driverReady(
    read: (UInt32) -> UInt32,
    write: (UInt32, UInt32) -> Void
  ) -> Bool {
    VirtioGuest.driverReady(read, write)
  }

  /// Discover the modern virtio PCI transport windows of a 9P device.
  ///
  /// QEMU exposes virtio-9p through PCI on most machine types and through
  /// MMIO on the small number of machines that use virtio-mmio. This helper
  /// performs the device-specific half of discovery while the shared virtio
  /// PCI implementation validates vendor/device identity, capability loop
  /// termination, BAR bounds, alignment and required window presence. BAR
  /// mapping, MSI-X table programming and interrupt routing remain with
  /// DeviceKit composition.
  public static func discoverPci(configBytes: [UInt8], bars: [UInt64]) -> PciDiscovery {
    guard case .found(let windows) = VirtioGuest.discoverVirtioPci(
      configBytes, bars, UInt16(deviceID)),
      windows.config.length >= 2
    else { return .invalid }
    return .found(windows)
  }

  /// Negotiate a modern PCI virtio-9p device through ordered accessors
  /// relative to its discovered common configuration window. Widths are in
  /// bytes and are exactly those required by virtio PCI; the caller supplies
  /// the little-endian MMIO implementation and serialization.
  public static func negotiatePci(
    read: (UInt32, UInt32) -> UInt32,
    write: (UInt32, UInt32, UInt32) -> Void,
    resetTimedOut: () -> Bool
  ) -> MmioFeatures {
    VirtioGuest.negotiatePci(deviceBits, read, write, { resetTimedOut() })
  }

  /// Install queue zero in an already discovered PCI transport. `memory` is
  /// pinned and translated exactly as for MMIO. `vector` is an allocated
  /// MSI-X vector when composition uses MSI-X, or nil for the shared
  /// interrupt/polling plan. The returned offset is the queue doorbell's
  /// byte offset inside the notify window; its BAR comes from the same
  /// discovered transport window.
  public static func installPciQueue(
    memory: QueueMemory,
    transport: TransportWindows,
    read: (UInt32, UInt32) -> UInt32,
    write: (UInt32, UInt32, UInt32) -> Void,
    vector: UInt16? = nil
  ) -> QueueNotify {
    VirtioGuest.setupPciQueue(UInt16(queueIndex), memory, transport, read, write, vector: vector)
  }

  /// Read a generation-consistent mount tag from the device-specific
  /// configuration window.
  ///
  /// `maximumTagBytes` is explicit composition policy: a virtual device is
  /// not trusted with unbounded driver memory work merely because it can
  /// write a large length word. The tag itself is byte exact. It must be
  /// nonempty, fit in the exposed window and contain no zero byte. A zero
  /// byte is rejected because QEMU and the Linux client treat the tag as a
  /// string in several composition paths; accepting an interior terminator
  /// would give the same bytes two meanings. Bytes after `tag_len` inside a
  /// larger configuration window are outside the virtio-9p contract and are
  /// not interpreted.
  public static func mountTag(
    features: UInt64,
    configBytes: UInt64,
    maximumTagBytes: Int,
    generation: () -> UInt32,
    read: (Int) -> UInt8
  ) -> [UInt8]? {
    guard features & mountTagFeature != 0, configBytes >= 2, maximumTagBytes > 0 else {
      return nil
    }
    func littleEndian16(_ offset: Int) -> UInt16 {
      UInt16(read(offset)) | UInt16(read(offset + 1)) << 8
    }
    for _ in 0..<8 {
      let before = generation()
      let length = Int(littleEndian16(0))
      guard length > 0, length <= maximumTagBytes, UInt64(length) <= configBytes - 2 else {
        return nil
      }
      var tag: [UInt8] = []
      tag.reserveCapacity(length)
      var valid = true
      for index in 0..<length {
        let byte = read(2 + index)
        if byte == 0 { valid = false }
        tag.append(byte)
      }
      guard valid, generation() == before else {
        if !valid { return nil }
        continue
      }
      return tag
    }
    return nil
  }
}

/// The outcome of polling the virtio-9p completion ring.
public enum VirtioNinePQueuePoll: Equatable {
  /// No completed request was present.
  case empty
  /// The device completed the live request with this many reply bytes.
  case completed(Int)
  /// Device-visible queue state was malformed or the live request can no
  /// longer be trusted. The transport is terminal.
  case broken
}

/// Serialized split-queue state for one synchronous virtio-9p transaction.
///
/// Virtio-9p is framed rather than a byte stream: each request is one chain
/// of device-readonly frame bytes followed by device-writable reply space.
/// This owner deliberately permits one live transaction because
/// `NinePClient` is synchronous and because the staging pins beneath the
/// byte-stream adapter are exclusive. The queue logic itself does not copy
/// frame bytes, program registers or interpret replies; those remain with
/// the transport and protocol layers. It enforces the ownership facts that
/// make those layers safe: exact descriptor order, one live cookie, bounded
/// writable completion length and failure rather than reuse after malformed
/// device-visible ring state.
public struct VirtioNinePTransactions {
  private var ring = SplitQueue()
  private var nextCookie: UInt64 = 0
  private var liveCookie: UInt64 = 0
  public private(set) var broken = false

  /// Creates queue state for a power-of-two descriptor count of at least
  /// two, the minimum size of one request/reply chain.
  public init?(descriptorCount: Int) {
    guard descriptorCount >= 2, ring.initialize(descriptorCount) else { return nil }
  }

  /// Whether a request has been published and not yet retired by a valid
  /// completion. A transport invalidated while this is true cannot know the
  /// request's outcome and must remain terminal.
  public var live: Bool { liveCookie != 0 }

  /// Publish one framed request. `frameBytes` and `replyCapacity` are the
  /// exact byte lengths of their contiguous pinned DMA spans. The callbacks
  /// are the split-ring memory writes supplied by composition; this function
  /// either publishes a complete two-descriptor chain or publishes nothing.
  public mutating func submit(
    frameBytes: UInt32,
    requestIova: UInt64,
    replyIova: UInt64,
    replyCapacity: UInt32,
    descriptor: (Int, UInt64, UInt32, UInt16, UInt16) -> Void,
    available: (Int, UInt16) -> Void,
    publish: (UInt16) -> Void
  ) -> Bool {
    guard !broken, liveCookie == 0, nextCookie != .max, frameBytes >= 7,
      replyCapacity >= 7, frameBytes != 0, replyCapacity != 0
    else { return false }
    let cookie = nextCookie + 1
    let parts = [
      Segment(iova: requestIova, length: frameBytes, deviceWrites: false),
      Segment(iova: replyIova, length: replyCapacity, deviceWrites: true),
    ]
    guard ring.submit(cookie, parts, descriptor, available, publish) else { return false }
    nextCookie = cookie
    liveCookie = cookie
    return true
  }

  /// Consume at most one completion. The used-ring accessors must perform
  /// the virtio-required acquire ordering in the transport's register or
  /// shared-memory implementation. A completion for any other cookie, an
  /// impossible used index, a writable overrun or a reply shorter than the
  /// fixed 9P frame header breaks the queue: continuing would turn device
  /// damage into protocol bytes or reuse a live grant.
  public mutating func poll(
    acquireUsed: () -> UInt16,
    usedID: (Int) -> UInt32,
    usedLength: (Int) -> UInt32
  ) -> VirtioNinePQueuePoll {
    guard !broken else { return .broken }
    guard liveCookie != 0 else { return .empty }
    switch ring.consume(acquireUsed, usedID, usedLength) {
    case .empty:
      return .empty
    case .broken:
      broken = true
      return .broken
    case .completed(let used):
      guard used.cookie == liveCookie, used.written >= 7 else {
        broken = true
        return .broken
      }
      liveCookie = 0
      return .completed(Int(used.written))
    }
  }

  /// Mark the queue terminal. This is used for device removal, reset,
  /// timeout and any failure of the staging or cache-maintenance boundary.
  /// The caller still owns slow-path draining and unpinning; this state only
  /// prevents later reuse as though the transaction outcome were known.
  public mutating func stop() {
    broken = true
    liveCookie = 0
  }
}

/// Split-ring register/shared-memory access supplied by composition.
///
/// The callbacks have exactly the meanings of `SplitQueue` plus device
/// notification. They must use little-endian device memory accesses with the
/// required acquire/release ordering. `waitForCompletion` is the scheduler
/// boundary: it may sleep for an interrupt, yield a polled loop or enforce a
/// timeout/removal deadline. False means the request did not complete within
/// composition policy and makes the transport terminal; no timeout is
/// invented inside the filesystem package.
public struct VirtioNinePQueueAccess {
  public var descriptor: (Int, UInt64, UInt32, UInt16, UInt16) -> Void
  public var available: (Int, UInt16) -> Void
  public var publish: (UInt16) -> Void
  public var acquireUsed: () -> UInt16
  public var usedID: (Int) -> UInt32
  public var usedLength: (Int) -> UInt32
  public var notify: () -> Void
  public var waitForCompletion: () -> Bool

  public init(
    descriptor: @escaping (Int, UInt64, UInt32, UInt16, UInt16) -> Void,
    available: @escaping (Int, UInt16) -> Void,
    publish: @escaping (UInt16) -> Void,
    acquireUsed: @escaping () -> UInt16,
    usedID: @escaping (Int) -> UInt32,
    usedLength: @escaping (Int) -> UInt32,
    notify: @escaping () -> Void,
    waitForCompletion: @escaping () -> Bool
  ) {
    self.descriptor = descriptor
    self.available = available
    self.publish = publish
    self.acquireUsed = acquireUsed
    self.usedID = usedID
    self.usedLength = usedLength
    self.notify = notify
    self.waitForCompletion = waitForCompletion
  }
}

/// DMA cache and ownership maintenance for the two long-lived staging pins.
///
/// `prepareOutput` makes request bytes visible to the device before a
/// descriptor chain is published. `prepareInput` makes the whole reply pin
/// safe for a device write before publication. After a completion has been
/// consumed and the device can no longer own either span, `completeOutput`
/// prepares the request pin for reuse by the CPU and `completeInput` makes
/// exactly `written` leading reply bytes visible to the CPU while maintaining
/// the cache over the whole pin as the platform requires. Every closure
/// returns false if the pin cannot be placed in that state; the transport is
/// then terminal rather than exposing incoherent bytes. Pin creation, IOMMU
/// translation, revocation, draining and erasure remain composition
/// responsibilities.
public struct VirtioNinePDmaBoundary {
  public var prepareOutput: (UnsafeRawBufferPointer) -> Bool
  public var prepareInput: (UnsafeMutableRawBufferPointer) -> Bool
  public var completeOutput: (UnsafeRawBufferPointer) -> Bool
  public var completeInput: (UnsafeMutableRawBufferPointer, Int) -> Bool

  public init(
    prepareOutput: @escaping (UnsafeRawBufferPointer) -> Bool,
    prepareInput: @escaping (UnsafeMutableRawBufferPointer) -> Bool,
    completeOutput: @escaping (UnsafeRawBufferPointer) -> Bool,
    completeInput: @escaping (UnsafeMutableRawBufferPointer, Int) -> Bool
  ) {
    self.prepareOutput = prepareOutput
    self.prepareInput = prepareInput
    self.completeOutput = completeOutput
    self.completeInput = completeInput
  }
}

/// A synchronous `NinePByteTransport` over the sole virtqueue of a virtio-9p
/// device.
///
/// This adapter exists for the serialized transaction pattern of
/// `NinePClient`: one complete 9P request frame is written, the device is
/// polled or slept until its exact reply frame is complete, and reads then
/// consume that frame. The byte-stream protocol requirement is preserved for
/// the client, but the transport is intentionally not a general full-duplex
/// stream. A caller that writes a partial frame, starts another frame while
/// reply bytes remain unread, or asks for bytes beyond the buffered reply
/// has violated the transaction boundary; the transport fails closed.
///
/// The request and reply pins are long-lived, disjoint, exclusively owned
/// spans supplied by composition together with their device IOVAs. No host
/// address is ever published to the device. The adapter copies exactly the
/// request frame into the request pin, publishes only its declared length,
/// copies exactly the completed reply out after DMA retirement, and never
/// treats a short or malformed device completion as a valid prefix. Device
/// timeout, reset, removal, queue damage, cache-maintenance failure or a
/// reply whose internal length does not equal its virtio written length is
/// terminal because the outcome of later protocol state cannot be trusted.
public final class VirtioNinePSynchronousTransport: NinePByteTransport {
  private var transactions: VirtioNinePTransactions
  private let access: VirtioNinePQueueAccess
  private let dma: VirtioNinePDmaBoundary
  private let requestPin: UnsafeMutableRawBufferPointer
  private let requestIova: UInt64
  private let replyPin: UnsafeMutableRawBufferPointer
  private let replyIova: UInt64
  private var response: [UInt8] = []
  private var responseOffset = 0
  private var open = true

  private static func end(_ address: UInt64, _ bytes: Int) -> UInt64? {
    guard bytes > 0, UInt64(bytes - 1) <= UInt64.max - address else { return nil }
    return address + UInt64(bytes)
  }

  private static func overlaps(
    _ firstAddress: UInt64, _ firstBytes: Int,
    _ secondAddress: UInt64, _ secondBytes: Int
  ) -> Bool {
    guard let firstEnd = end(firstAddress, firstBytes),
      let secondEnd = end(secondAddress, secondBytes)
    else { return true }
    return firstAddress < secondEnd && secondAddress < firstEnd
  }

  /// Creates the transport over already installed queue zero. The pins must
  /// remain valid and exclusively owned for the life of this object; they
  /// are not copied because copying them would either allocate unboundedly or
  /// hide DMA ownership. The two host spans and the two device address
  /// ranges must be disjoint and large enough for every frame the caller
  /// chooses to send or receive.
  public init?(
    descriptorCount: Int,
    requestPin: UnsafeMutableRawBufferPointer,
    requestIova: UInt64,
    replyPin: UnsafeMutableRawBufferPointer,
    replyIova: UInt64,
    access: VirtioNinePQueueAccess,
    dma: VirtioNinePDmaBoundary
  ) {
    guard let transactions = VirtioNinePTransactions(descriptorCount: descriptorCount),
      requestPin.count >= 7, replyPin.count >= 7,
      requestPin.count <= Int(UInt32.max), replyPin.count <= Int(UInt32.max),
      let requestHost = requestPin.baseAddress, let replyHost = replyPin.baseAddress,
      !Self.overlaps(
        UInt64(UInt(bitPattern: requestHost)), requestPin.count,
        UInt64(UInt(bitPattern: replyHost)), replyPin.count),
      !Self.overlaps(requestIova, requestPin.count, replyIova, replyPin.count)
    else { return nil }
    self.transactions = transactions
    self.requestPin = requestPin
    self.requestIova = requestIova
    self.replyPin = replyPin
    self.replyIova = replyIova
    self.access = access
    self.dma = dma
  }

  private func close() {
    open = false
    transactions.stop()
    response.removeAll(keepingCapacity: false)
    responseOffset = 0
  }

  /// Makes every later operation fail. Queue reset, interrupt draining,
  /// descriptor-memory retirement and pin release belong to the composition,
  /// which knows whether the device was reset or removed.
  public func invalidate() { close() }

  private static func littleEndian32(_ bytes: UnsafeRawBufferPointer) -> UInt32 {
    UInt32(bytes[0]) | UInt32(bytes[1]) << 8 | UInt32(bytes[2]) << 16
      | UInt32(bytes[3]) << 24
  }

  /// Write one complete framed 9P request and synchronously complete its
  /// device transaction. The frame's leading length must equal the byte
  /// count exactly. Returning true means the complete reply frame has been
  /// retired from the device and buffered for `readAll`; it does not mean
  /// the 9P server accepted the operation, which remains protocol data for
  /// `NinePClient` to decode.
  public func writeAll(_ bytes: [UInt8]) -> Bool {
    guard open, responseOffset == response.count, bytes.count >= 7,
      bytes.count <= requestPin.count, bytes.count <= Int(UInt32.max)
    else {
      close()
      return false
    }
    let declared = bytes.withUnsafeBytes { Self.littleEndian32($0) }
    guard declared == UInt32(bytes.count) else {
      close()
      return false
    }

    let output = UnsafeRawBufferPointer(start: requestPin.baseAddress, count: bytes.count)
    let input = UnsafeMutableRawBufferPointer(start: replyPin.baseAddress, count: replyPin.count)
    bytes.withUnsafeBytes { source in
      requestPin.copyMemory(from: source)
    }
    guard dma.prepareOutput(output), dma.prepareInput(input),
      transactions.submit(
        frameBytes: UInt32(bytes.count), requestIova: requestIova,
        replyIova: replyIova, replyCapacity: UInt32(replyPin.count),
        descriptor: access.descriptor, available: access.available, publish: access.publish)
    else {
      close()
      return false
    }
    access.notify()

    var written: Int?
    while written == nil {
      switch transactions.poll(
        acquireUsed: access.acquireUsed, usedID: access.usedID,
        usedLength: access.usedLength)
      {
      case .completed(let amount):
        written = amount
      case .empty:
        guard access.waitForCompletion() else {
          close()
          return false
        }
      case .broken:
        close()
        return false
      }
    }
    guard let amount = written else {
      close()
      return false
    }
    // DMA ownership of both spans has been retired by the used-ring
    // completion. Maintain both even if one side reports a failure: skipping
    // the other would leave unnecessarily incoherent memory behind for the
    // composition's error teardown.
    let outputCompleted = dma.completeOutput(output)
    let inputCompleted = dma.completeInput(input, amount)
    guard outputCompleted, inputCompleted else {
      close()
      return false
    }

    let reply = UnsafeRawBufferPointer(start: replyPin.baseAddress, count: amount)
    guard amount >= 7, Self.littleEndian32(reply) == UInt32(amount) else {
      close()
      return false
    }
    response = Array(reply)
    responseOffset = 0
    return true
  }

  /// Read exactly bytes from the completed reply frame. The client normally
  /// reads the four-byte length and then the remainder. A request beyond the
  /// completed frame is connection damage rather than a short read because
  /// virtio already supplied the exact message boundary.
  public func readAll(_ count: Int) -> [UInt8]? {
    guard open, count >= 0 else {
      close()
      return nil
    }
    if count == 0 { return [] }
    guard response.count - responseOffset >= count else {
      close()
      return nil
    }
    let result = Array(response[responseOffset..<(responseOffset + count)])
    responseOffset += count
    if responseOffset == response.count {
      response.removeAll(keepingCapacity: false)
      responseOffset = 0
    }
    return result
  }
}
