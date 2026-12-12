import TarwinNetIPv6
/// Hosted array-and-object form of the raw/ICMP endpoint mailbox. The
/// endpoint object remains a class because the object system and endpoint
/// operation grants are hosted object-graph surfaces; its receive mechanism
/// is `RawMailboxCore` over memory fixed at creation. This file is the
/// allocation owner and is deliberately outside the kernel-profile set.
public struct RawEndpointMessage {
  public let bytes: [UInt8]
  public let source: [UInt8]
  public let sourcePort: UInt16
  public let receivedAt: UInt64
}

public final class RawMailbox: EndpointPayload {
  public let koid: UInt64
  public let process: UInt64
  public let kind: RawEndpointKind
  public let family: IpFamily
  public let local: [UInt8]
  /// Raw protocol selector; zero is wildcard. ICMP is always family-fixed
  /// protocol 1 or 58 and does not use this selector.
  public let protocolNumber: UInt8
  public let interface: UInt32
  public let epoch: UInt64
  private var core: RawMailboxCore

  public var closed: Bool { core.closed }
  public var count: Int { core.count }
  public var bytesQueued: Int { core.bytesQueued }
  public var bytesSent: UInt64 { core.bytesSent }
  public var bytesReceived: UInt64 { core.bytesReceived }

  public init?(
    koid: UInt64, process: UInt64, kind: RawEndpointKind, family: IpFamily,
    local: [UInt8], protocolNumber: UInt8, interface: UInt32, epoch: UInt64,
    packets: Int, bytes: Int
  ) {
    let width = family == .v4 ? 4 : 16
    guard koid != 0, process != 0, local.count == width, interface != 0, epoch != 0,
      (1...4096).contains(packets), (0...16 * 1024 * 1024).contains(bytes),
      let address = NetAddress(local), let wordCount = RawMailboxCore.storageWords(packets: packets)
    else { return nil }

    let words = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: wordCount)
    let byteStorage = UnsafeMutableRawBufferPointer.allocate(
      byteCount: max(bytes, 1), alignment: 8)
    let byteView = UnsafeMutableRawBufferPointer(start: byteStorage.baseAddress, count: bytes)
    guard
      let created = RawMailboxCore(
        koid: koid, process: process, kind: kind, family: family, local: address,
        protocolNumber: protocolNumber, interface: interface, epoch: epoch,
        packets: packets, byteBudget: bytes, words: words, bytes: byteView,
        ownsStorage: true)
    else {
      byteStorage.deallocate()
      words.deallocate()
      return nil
    }

    self.koid = koid
    self.process = process
    self.kind = kind
    self.family = family
    self.local = local
    self.protocolNumber = protocolNumber
    self.interface = interface
    self.epoch = epoch
    core = consume created
  }

  func acceptsIo(object: UInt64) -> Bool { core.acceptsIo(object: object) }

  public func close() { core.close() }

  public func noteSent(bytes: Int) { core.noteSent(bytes: bytes) }
  public func noteReceived(bytes: Int) { core.noteReceived(bytes: bytes) }

  /// Move the admission budget inside the fixed receive memory. False,
  /// changing nothing, when memory fixed at endpoint creation cannot hold
  /// the requested budget.
  @discardableResult
  func setReceiveBufferBytes(_ bytes: Int) -> Bool {
    core.setReceiveBufferBytes(bytes)
  }

  public func message(at offset: Int) -> RawEndpointMessage {
    precondition(offset >= 0 && offset < count)
    let held = core.message(at: offset)
    var copy = [UInt8](repeating: 0, count: held.length)
    copy.withUnsafeMutableBytes {
      var writer = PacketWriter($0)
      _ = held.write(prefix: held.length, to: &writer)
    }
    return RawEndpointMessage(
      bytes: copy, source: held.origin.source.bytes, sourcePort: held.origin.sourcePort,
      receivedAt: held.origin.receivedAt)
  }

  public func dequeue(deliveredBytes: Int? = nil) {
    core.dequeue(deliveredBytes: deliveredBytes)
  }

  /// Admit one already validated input unit read where it lies. The fixed
  /// ring copies it synchronously before the packet view expires; this is the
  /// wire-input form and does not first render payload or source into arrays.
  @discardableResult
  func enqueue(_ payload: PacketBytes, source: NetAddress, sourcePort: UInt16, at now: UInt64)
    -> Bool
  {
    core.enqueue(payload, source: source, sourcePort: sourcePort, at: now)
  }

  /// Admit one already validated input unit. A zero-length payload still
  /// costs a packet slot; byte admission follows the datagram budget rule.
  @discardableResult
  func enqueue(_ bytes: [UInt8], source: [UInt8], sourcePort: UInt16, at now: UInt64) -> Bool {
    guard let source = NetAddress(source) else { return false }
    return bytes.withPacketBytes {
      core.enqueue($0, source: source, sourcePort: sourcePort, at: now)
    }
  }
}
