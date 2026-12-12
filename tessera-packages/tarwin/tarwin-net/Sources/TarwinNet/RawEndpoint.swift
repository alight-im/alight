import TarwinNetIPv6
/// Raw/ICMP endpoint receive state. Raw endpoint units are transport
/// payloads below IP; NetAddress.port carries the IP protocol number. ICMP
/// endpoint units are ICMP type/code/body messages with checksum bytes
/// kernel-owned and zeroed on receive. Mailboxes are copy taps: delivery to
/// one never consumes or steals the packet from normal protocol demux.
public enum RawEndpointKind {
  case raw
  case icmp
}

/// The allocation-free receive mechanism of one raw or ICMP endpoint. The
/// message ring is owner memory fixed before the mailbox exists; the
/// receive-byte budget may move inside that memory but never past it. A
/// budget larger than the memory is refused when set, never stored for a
/// later admission failure to misreport. Copies are forbidden because one
/// endpoint has one admission state and, when storage is owned, one owner
/// that releases it.
public struct RawMailboxCore: ~Copyable {
  deinit {
    if storageOwned {
      byteStorage.deallocate()
      wordStorage.deallocate()
    }
  }

  public let koid: UInt64
  public let process: UInt64
  public let kind: RawEndpointKind
  public let family: IpFamily
  public let local: NetAddress
  /// Raw protocol selector; zero is wildcard. ICMP is always family-fixed
  /// protocol 1 or 58 and does not use this selector.
  public let protocolNumber: UInt8
  public let interface: UInt32
  public let epoch: UInt64
  private var byteLimit: Int
  public private(set) var closed = false
  public private(set) var bytesSent: UInt64 = 0
  public private(set) var bytesReceived: UInt64 = 0

  private let wordStorage: UnsafeMutableBufferPointer<UInt64>
  private let byteStorage: UnsafeMutableRawBufferPointer
  private let storageOwned: Bool
  private let ring: MessageRing

  /// Words of message-ring storage for `packets` units; nil outside the
  /// ring's own capacity range.
  public static func storageWords(packets: Int) -> Int? {
    MessageRing.storageWords(packets: packets)
  }

  /// Format a mailbox over owner storage. `words` must have at least
  /// `storageWords(packets:)` words and `bytes` is the fixed receive memory.
  /// `byteBudget` is the initial admission budget and may later move anywhere
  /// inside `bytes.count`. When `ownsStorage` is true the mailbox releases
  /// both buffers at destruction; when false they remain composition memory.
  /// Nil creation leaves both buffers in the caller's hands either way.
  public init?(
    koid: UInt64, process: UInt64, kind: RawEndpointKind, family: IpFamily,
    local: NetAddress, protocolNumber: UInt8, interface: UInt32, epoch: UInt64,
    packets: Int, byteBudget: Int,
    words: UnsafeMutableBufferPointer<UInt64>, bytes: UnsafeMutableRawBufferPointer,
    ownsStorage: Bool
  ) {
    guard koid != 0, process != 0, local.family == family, interface != 0, epoch != 0,
      (1...4096).contains(packets), (0...16 * 1024 * 1024).contains(byteBudget),
      byteBudget <= bytes.count,
      let ring = MessageRing(formatting: words, bytes: bytes, packets: packets)
    else { return nil }
    self.koid = koid
    self.process = process
    self.kind = kind
    self.family = family
    self.local = local
    self.protocolNumber = protocolNumber
    self.interface = interface
    self.epoch = epoch
    byteLimit = byteBudget
    wordStorage = words
    byteStorage = bytes
    storageOwned = ownsStorage
    self.ring = ring
  }

  public var count: Int { ring.count }
  public var bytesQueued: Int { ring.bytesQueued }
  /// Fixed memory the receive-byte budget can occupy. This is composition
  /// geometry, not the currently configured budget.
  public var receiveMemoryBytes: Int { ring.byteCapacity }
  public var receiveBufferBytes: Int { byteLimit }

  func acceptsIo(object: UInt64) -> Bool { object == koid && !closed }

  /// Move the admission budget inside the fixed receive memory. Shrinking
  /// never drops queued units; it only refuses later admission until the
  /// older queue drains. False, changing nothing, when the budget exceeds
  /// either the endpoint surface limit or the owner memory.
  @discardableResult
  public mutating func setReceiveBufferBytes(_ bytes: Int) -> Bool {
    guard bytes >= 0, bytes <= 16 * 1024 * 1024, bytes <= ring.byteCapacity else { return false }
    byteLimit = bytes
    return true
  }

  public mutating func close() {
    closed = true
    ring.removeAll()
  }

  public mutating func noteSent(bytes: Int) { bytesSent += UInt64(bytes) }
  public mutating func noteReceived(bytes: Int) { bytesReceived += UInt64(bytes) }

  /// The message `offset` units after the oldest one held. Its byte views
  /// are of the mailbox's fixed ring and stand until the ring changes.
  public func message(at offset: Int) -> HeldMessage {
    ring.message(at: offset)
  }

  public mutating func dequeue(deliveredBytes: Int? = nil) {
    precondition(count > 0)
    if let deliveredBytes { bytesReceived += UInt64(deliveredBytes) }
    ring.removeFirst()
  }

  /// Admit one already validated input unit read where it lies. A zero-
  /// length payload still costs a packet slot; byte admission follows the
  /// datagram budget rule. ICMP checksum bytes are kernel-owned evidence:
  /// they are zeroed while the fixed ring copies the message, so the input
  /// packet itself is never mutated or first materialized as a hosted array.
  @discardableResult
  public mutating func enqueue(
    _ payload: PacketBytes, source: NetAddress, sourcePort: UInt16, at now: UInt64
  ) -> Bool {
    guard !closed else { return false }
    let origin = MessageOrigin(source: source, sourcePort: sourcePort, receivedAt: now)
    if kind == .icmp {
      guard payload.count <= byteLimit - ring.bytesQueued else { return false }
      return ring.appendZeroingIcmpChecksum(payload, origin: origin)
    }
    return admitMessage(payload, origin: origin, budget: byteLimit, ring: ring, direct: nil) {
      _, _ in false
    } == .queued
  }
}
