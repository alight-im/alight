import VirtioGuest

/// A FUSE notification decoded from virtio-fs notification queue zero-copy
/// storage. These are device-originated cache-coherence facts, not replies:
/// their `fuse_out_header.unique` is zero and `error` carries the positive
/// notification code. Payload shapes retain the exact Linux wire minor that introduced them; session consumers decide which codes their negotiated FUSE minor makes legal.
public enum FuseNotification: Equatable, Sendable {
  /// A poll handle became readable. Tarwin's volume has no poll surface, but
  /// preserving the shape keeps the wire decoder total.
  case poll(cookie: UInt64)
  /// Cached attributes/data of one server node are invalid in a byte range.
  case invalidateInode(node: UInt64, offset: Int64, length: Int64)
  /// One exact parent/name directory entry is invalid. Bit zero is FUSE's
  /// EXPIRE_ONLY spelling; this volume treats it as invalidation because
  /// dropping a cache entry is never a correctness loss.
  case invalidateEntry(parent: UInt64, name: [UInt8], expireOnly: Bool)
  /// One exact child link was deleted beneath a parent.
  case delete(parent: UInt64, child: UInt64, name: [UInt8])
  /// Bytes the server asks the client to store in its page cache.
  case store(node: UInt64, offset: UInt64, bytes: [UInt8])
  /// A server retrieve request whose reply protocol this volume does not implement.
  case retrieve(unique: UInt64, node: UInt64, offset: UInt64, count: UInt32)
  /// The server requests resend of unanswered requests.
  case resend
  /// The server advanced its invalidation epoch.
  case incrementEpoch
  /// The server asks the client to prune cached entries.
  case prune(count: UInt32)
  /// A well-framed notification outside the coherent-cache surface this
  /// volume interprets. Consumers must fail closed unless their negotiated
  /// protocol proves the form passive.
  case unknown(code: Int32, payload: [UInt8])
}

/// Decode exactly one notification frame. Nil means malformed device state:
/// length disagreement, a nonzero reply cookie, a negative errno-shaped code,
/// truncated fixed payloads, inexactly sized names or trailing bytes. Unknown
/// positive notification codes are well-framed future evidence rather than
/// malformed bytes.
public func fuseNotification(bytes: [UInt8]) -> FuseNotification? {
  guard bytes.count >= 16 else { return nil }
  let length = Int(FuseWire.readU32(bytes, 0))
  guard length == bytes.count, FuseWire.readU64(bytes, 8) == 0 else { return nil }
  let code = Int32(bitPattern: FuseWire.readU32(bytes, 4))
  guard code > 0 else { return nil }
  let payload = Array(bytes[16...])
  func exact(_ count: Int) -> Bool { payload.count == count }
  func name(fixed: Int, nameLengthOffset: Int) -> [UInt8]? {
    guard payload.count > fixed else { return nil }
    let count = Int(FuseWire.readU32(payload, nameLengthOffset))
    // The wire field is an exact byte count, not a NUL-terminated string
    // and not Tarwin's 255-byte creatable-name limit. Hosts can notify
    // about names this volume could never create; the exact bytes still
    // invalidate conservatively rather than making the wire malformed.
    guard count > 0, count <= payload.count - fixed else { return nil }
    guard payload.count == fixed + count else { return nil }
    return Array(payload[fixed..<(fixed + count)])
  }
  switch code {
  case 1:
    guard exact(8) else { return nil }
    return .poll(cookie: FuseWire.readU64(payload, 0))
  case 2:
    guard exact(24) else { return nil }
    guard FuseWire.readU64(payload, 0) != 0 else { return nil }
    return .invalidateInode(
      node: FuseWire.readU64(payload, 0),
      offset: Int64(bitPattern: FuseWire.readU64(payload, 8)),
      length: Int64(bitPattern: FuseWire.readU64(payload, 16)))
  case 3:
    guard payload.count >= 16, let entryName = name(fixed: 16, nameLengthOffset: 8),
      FuseWire.readU32(payload, 12) & ~UInt32(1) == 0
    else { return nil }
    guard FuseWire.readU64(payload, 0) != 0 else { return nil }
    return .invalidateEntry(
      parent: FuseWire.readU64(payload, 0), name: entryName,
      expireOnly: FuseWire.readU32(payload, 12) & 1 != 0)
  case 4:
    guard payload.count >= 24, FuseWire.readU64(payload, 0) != 0,
      FuseWire.readU32(payload, 20) == 0,
      payload.count == 24 + Int(FuseWire.readU32(payload, 16))
    else { return nil }
    return .store(
      node: FuseWire.readU64(payload, 0), offset: FuseWire.readU64(payload, 8),
      bytes: Array(payload[24...]))
  case 5:
    guard exact(32), FuseWire.readU64(payload, 0) != 0, FuseWire.readU64(payload, 8) != 0,
      FuseWire.readU32(payload, 28) == 0
    else { return nil }
    return .retrieve(
      unique: FuseWire.readU64(payload, 0), node: FuseWire.readU64(payload, 8),
      offset: FuseWire.readU64(payload, 16), count: FuseWire.readU32(payload, 24))
  case 6:
    guard payload.count >= 24, let deletedName = name(fixed: 24, nameLengthOffset: 16)
    else { return nil }
    guard FuseWire.readU64(payload, 0) != 0, FuseWire.readU64(payload, 8) != 0,
      FuseWire.readU32(payload, 20) == 0
    else { return nil }
    return .delete(
      parent: FuseWire.readU64(payload, 0), child: FuseWire.readU64(payload, 8),
      name: deletedName)
  case 7:
    guard payload.isEmpty else { return nil }
    return .resend
  case 8:
    guard payload.isEmpty else { return nil }
    return .incrementEpoch
  case 9:
    guard exact(16), FuseWire.readU32(payload, 4) == 0, FuseWire.readU64(payload, 8) == 0
    else { return nil }
    return .prune(count: FuseWire.readU32(payload, 0))
  default:
    return .unknown(code: code, payload: payload)
  }
}

/// Ring-memory access for the virtio-fs notification queue. Unlike the
/// synchronous request lanes this queue is polled: interrupt waiting and
/// replacement policy belong to machine composition, while these callbacks
/// are exactly the split-ring memory operations.
public struct VirtioFSNotificationQueueAccess {
  public var descriptor: (Int, UInt64, UInt32, UInt16, UInt16) -> Void
  public var available: (Int, UInt16) -> Void
  public var publish: (UInt16) -> Void
  public var acquireUsed: () -> UInt16
  public var usedID: (Int) -> UInt32
  public var usedLength: (Int) -> UInt32
  public var notify: () -> Void

  public init(
    descriptor: @escaping (Int, UInt64, UInt32, UInt16, UInt16) -> Void,
    available: @escaping (Int, UInt16) -> Void,
    publish: @escaping (UInt16) -> Void,
    acquireUsed: @escaping () -> UInt16,
    usedID: @escaping (Int) -> UInt32,
    usedLength: @escaping (Int) -> UInt32,
    notify: @escaping () -> Void
  ) {
    self.descriptor = descriptor
    self.available = available
    self.publish = publish
    self.acquireUsed = acquireUsed
    self.usedID = usedID
    self.usedLength = usedLength
    self.notify = notify
  }
}

/// One exclusively owned notification receptacle. Its whole length is
/// device-writable and must be at least the device configuration's
/// `notify_buf_size`; there is deliberately no device-readable half.
public struct VirtioFSNotificationBuffer {
  public var pin: UnsafeMutableRawBufferPointer
  public var iova: UInt64

  public init(pin: UnsafeMutableRawBufferPointer, iova: UInt64) {
    self.pin = pin
    self.iova = iova
  }
}

/// Source of already decoded server cache-coherence notifications.
/// Implementations return nil after terminal queue damage. The volume fails
/// closed then because accepting further mutations against possibly stale
/// exact-name lineage would corrupt its capability table.
public protocol FuseNotificationPolling: AnyObject {
  func pollNotifications() -> [FuseNotification]?
}

/// Owner of virtio-fs queue one when VIRTIO_FS_F_NOTIFICATION is negotiated.
///
/// Every receptacle is kept posted as one one-descriptor writable chain. A
/// used completion first returns CPU/cache ownership, is decoded as exactly
/// one `fuse_out_header` plus payload, and is then republished.
/// `serviceNotifications` is the interrupt-time replenishment edge;
/// `pollNotifications` is the serialized volume-consumption edge. They are
/// separate so prompt device servicing cannot mutate volume cache state on
/// the wrong execution context and so pending evidence cannot be silently
/// dropped between them. Malformed ring ownership, writable overrun,
/// cache-maintenance failure or malformed FUSE bytes make the queue terminal;
/// they are never silently dropped as a convenient empty batch. Pin pinning,
/// interrupt wakeups, reset draining and final unpinning stay with machine
/// composition. Calls are not internally concurrent: interrupt service must
/// be deferred onto the same serialized driver execution context as volume
/// consumption and teardown, exactly as the other split-ring transports
/// require.
public final class VirtioFSNotificationQueue: FuseNotificationPolling {
  private struct Posted {
    var buffer: VirtioFSNotificationBuffer
    var live: Bool
  }

  private var ring = SplitQueue()
  private let access: VirtioFSNotificationQueueAccess
  private let dma: VirtioFSDmaBoundary
  private var posted: [Posted]
  private var pending: [FuseNotification] = []
  private let pendingEventLimit: Int
  public private(set) var broken = false

  /// Whether any half-open interval pair overlaps or one range is malformed
  /// device geometry. Sorting keeps mount-time validation proportional to
  /// the receptacle count rather than quadratic in the machine's queue size;
  /// because starts are ordered, overlap of any pair implies overlap of an
  /// adjacent pair.
  private static func anyOverlap(_ intervals: [(start: UInt64, bytes: Int)]) -> Bool {
    for interval in intervals {
      guard virtioFSRangeFits(interval.start, interval.bytes) else { return true }
    }
    let ordered = intervals.sorted { $0.start < $1.start }
    guard ordered.count > 1 else { return false }
    for index in 1..<ordered.count {
      if virtioFSRangesOverlap(
        ordered[index - 1].start, ordered[index - 1].bytes,
        ordered[index].start, ordered[index].bytes)
      { return true }
    }
    return false
  }

  /// Construct and initially populate the queue. `descriptorCount` must hold
  /// every buffer because the driver obligation is continuous availability,
  /// not a small best-effort window. Buffer count zero is invalid: a driver
  /// that negotiated the notification feature but posts nothing has only the
  /// appearance of cache coherence. Construction is atomic at the DMA
  /// boundary: a validation or cache-maintenance failure returns nil before
  /// any receptacle is made visible to the device.
  public init?(
    descriptorCount: Int,
    buffers: [VirtioFSNotificationBuffer],
    minimumBytes: Int,
    access: VirtioFSNotificationQueueAccess,
    dma: VirtioFSDmaBoundary,
    pendingEventLimit: Int? = nil
  ) {
    guard !buffers.isEmpty, buffers.count <= descriptorCount,
      (pendingEventLimit.map { $0 > 0 }) ?? true,
      ring.initialize(descriptorCount)
    else { return nil }
    var hostIntervals: [(start: UInt64, bytes: Int)] = []
    var iovaIntervals: [(start: UInt64, bytes: Int)] = []
    for buffer in buffers {
      guard buffer.pin.count >= minimumBytes, buffer.pin.count >= 16,
        buffer.pin.count <= Int(UInt32.max), let host = buffer.pin.baseAddress
      else { return nil }
      hostIntervals.append((UInt64(UInt(bitPattern: host)), buffer.pin.count))
      iovaIntervals.append((buffer.iova, buffer.pin.count))
    }
    guard !Self.anyOverlap(hostIntervals), !Self.anyOverlap(iovaIntervals) else { return nil }

    // Rehearse the fixed sequence of one-segment submissions on value-type
    // ring state before either cache maintenance or a device-visible write.
    // Construction is therefore atomic: validation or cache-maintenance
    // failure cannot strand an earlier receptacle under device ownership.
    var rehearsed = ring
    var descriptorWrites: [(Int, UInt64, UInt32, UInt16, UInt16)] = []
    var availableWrites: [(Int, UInt16)] = []
    var publishWrites: [UInt16] = []
    for (index, buffer) in buffers.enumerated() {
      guard rehearsed.submit(
        UInt64(index + 1),
        [Segment(iova: buffer.iova, length: UInt32(buffer.pin.count), deviceWrites: true)],
        { descriptorWrites.append(($0, $1, $2, $3, $4)) },
        { availableWrites.append(($0, $1)) },
        { publishWrites.append($0) })
      else { return nil }
    }

    var prepared: [UnsafeMutableRawBufferPointer] = []
    for buffer in buffers {
      let input = UnsafeMutableRawBufferPointer(start: buffer.pin.baseAddress, count: buffer.pin.count)
      guard dma.prepareInput(input) else {
        for published in prepared { _ = dma.completeInput(published, 0) }
        return nil
      }
      prepared.append(input)
    }

    self.access = access
    self.dma = dma
    self.pendingEventLimit = pendingEventLimit ?? descriptorCount * 4
    ring = rehearsed
    posted = buffers.map { Posted(buffer: $0, live: true) }
    // Every submission has exactly one descriptor, one available write and
    // one producer-index publication. Replaying the recorded sequence keeps
    // the device-visible ordering of the successful rehearsal exactly.
    for index in buffers.indices {
      let descriptor = descriptorWrites[index]
      access.descriptor(descriptor.0, descriptor.1, descriptor.2, descriptor.3, descriptor.4)
      let available = availableWrites[index]
      access.available(available.0, available.1)
      access.publish(publishWrites[index])
    }
    access.notify()
  }

  /// Publish one CPU-owned receptacle. The cookie is its stable index plus
  /// one; device-supplied used ring ids are never trusted as ownership.
  private func publish(_ index: Int) -> Bool {
    guard !broken, index >= 0, index < posted.count, !posted[index].live else { return false }
    let buffer = posted[index].buffer
    let input = UnsafeMutableRawBufferPointer(start: buffer.pin.baseAddress, count: buffer.pin.count)
    guard dma.prepareInput(input) else { return false }
    let cookie = UInt64(index + 1)
    guard ring.submit(
      cookie,
      [Segment(iova: buffer.iova, length: UInt32(buffer.pin.count), deviceWrites: true)],
      access.descriptor, access.available, access.publish)
    else {
      _ = dma.completeInput(input, 0)
      return false
    }
    posted[index].live = true
    return true
  }

  /// Drain every completed notification without sleeping and replenish its
  /// receptacle. Machine composition calls this from the notification-queue
  /// interrupt path; the volume separately consumes the bounded pending batch
  /// when it is serialized. This separation is what lets interrupt-time
  /// servicing satisfy the virtio replenishment obligation without mutating
  /// volume cache state outside the volume's ownership edge. False is terminal
  /// ring, DMA or wire damage. Pending evidence is deliberately bounded: if a
  /// composition never lets the volume consume it, the safe outcome is failure
  /// rather than unbounded memory growth or silent loss of coherence facts.
  public func serviceNotifications() -> Bool {
    guard !broken else { return false }
    var completed: [(index: Int, bytes: [UInt8])] = []
    while true {
      switch ring.consume(access.acquireUsed, access.usedID, access.usedLength) {
      case .empty:
        if completed.isEmpty { return true }
        var output: [FuseNotification] = []
        for item in completed {
          guard let event = fuseNotification(bytes: item.bytes) else {
            broken = true
            return false
          }
          output.append(event)
        }
        for item in completed {
          guard publish(item.index) else {
            broken = true
            return false
          }
        }
        access.notify()
        guard pending.count + output.count <= pendingEventLimit else {
          broken = true
          return false
        }
        pending.append(contentsOf: output)
        return true
      case .broken:
        broken = true
        return false
      case .completed(let used):
        guard used.cookie != 0, used.cookie <= UInt64(posted.count) else {
          broken = true
          return false
        }
        let index = Int(used.cookie - 1)
        guard posted[index].live, used.written <= posted[index].buffer.pin.count else {
          broken = true
          return false
        }
        posted[index].live = false
        let buffer = posted[index].buffer
        let input = UnsafeMutableRawBufferPointer(start: buffer.pin.baseAddress, count: buffer.pin.count)
        guard dma.completeInput(input, Int(used.written)) else {
          broken = true
          return false
        }
        let frame = UnsafeRawBufferPointer(start: buffer.pin.baseAddress, count: Int(used.written))
        completed.append((index, Array(frame)))
      }
    }
  }

  /// Service interrupt-time ring ownership, then take the volume's pending
  /// coherence batch. Nil means terminal queue damage. The returned events are
  /// removed exactly once; callers must either apply the whole batch or fail
  /// the volume rather than dropping a prefix and continuing.
  public func pollNotifications() -> [FuseNotification]? {
    guard serviceNotifications() else { return nil }
    guard !pending.isEmpty else { return [] }
    let events = pending
    pending.removeAll(keepingCapacity: true)
    return events
  }

  /// Terminate local ownership. Queue reset, retrieval of still-posted
  /// descriptors and pin destruction belong to the machine boundary.
  public func invalidate() { broken = true }
}
