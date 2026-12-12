import TarwinNetIPv6
/// The allocation-free mechanism of one UDP endpoint mailbox. Receive
/// messages, registered direct destinations, multicast membership, corked
/// payload bytes and packets waiting for egress all live in memory fixed
/// before the mailbox exists. Buffer budgets may move inside that memory
/// but never past it; a larger budget is refused when set rather than
/// stored for admission to misreport. Copies are forbidden because one
/// endpoint has one admission state and, when storage is owned, one owner
/// that releases it.
public struct UdpMailboxCore: ~Copyable {
  deinit {
    if storageOwned {
      byteStorage.deallocate()
      wordStorage.deallocate()
    }
  }

  public let koid: UInt64
  public let interface: UInt32
  public let epoch: UInt64
  private var endpoint: DatagramBinding

  public var receiveTimestamps = false
  /// ReceiveErrorQueue: transient ICMP errors are extended diagnostics and
  /// are recorded only while this socket option is enabled.
  public var receiveErrorQueue = false
  public private(set) var closed = false
  /// EndpointInfo payload counters. bytesSent is application payload the
  /// endpoint accepted for transmission; bytesReceived is payload actually
  /// delivered by a non-peek receive operation. Queue admission alone and
  /// close-time drops count neither.
  public private(set) var bytesSent: UInt64 = 0
  public private(set) var bytesReceived: UInt64 = 0

  private var receiveByteLimit: Int
  private var sendByteLimit: Int
  /// MSG_MORE accumulation state. The bytes are in cork storage.
  private var cork = DatagramCork()
  /// The most recent ICMP hard error quoting this endpoint's traffic.
  /// Socket semantics: the next operation consumes it, never a queue.
  public private(set) var icmpError: (kind: IcmpErrorKind, at: UInt64, extended: Bool)?

  private let wordStorage: UnsafeMutableBufferPointer<UInt64>
  private let byteStorage: UnsafeMutableRawBufferPointer
  private let storageOwned: Bool
  private let messages: MessageRing
  private let direct: DirectReceiveList
  private let egress: DatagramEgressRing
  private let groups: DatagramGroups
  private let corkStorage: UnsafeMutableRawBufferPointer

  /// The endpoint surface's budget limit for either direction.
  public static var surfaceByteLimit: Int { 16 * 1024 * 1024 }

  /// Words of storage for one mailbox of `packets` receive, direct and
  /// egress slots. Nil outside the shared packet capacity range.
  public static func storageWords(packets: Int) -> Int? {
    guard let message = MessageRing.storageWords(packets: packets),
      let registered = DirectReceiveList.storageWords(capacity: packets),
      let sending = DatagramEgressRing.storageWords(packets: packets)
    else { return nil }
    return message + registered + sending + DatagramGroups.storageWords
  }

  /// Bytes of storage for the three fixed byte regions. Receive memory is
  /// payload the input ring can hold, send memory is complete packets the
  /// egress ring can hold and cork memory is the fragments of one datagram
  /// still being formed. Zero cork memory honestly makes corking
  /// unavailable rather than pretending it has storage.
  public static func storageBytes(receiveMemoryBytes: Int, sendMemoryBytes: Int, corkMemoryBytes: Int)
    -> Int?
  {
    guard receiveMemoryBytes >= 0, receiveMemoryBytes <= Self.surfaceByteLimit,
      sendMemoryBytes >= 0, sendMemoryBytes <= Self.surfaceByteLimit,
      corkMemoryBytes >= 0, corkMemoryBytes <= DatagramCork.payloadLimit
    else { return nil }
    return receiveMemoryBytes + sendMemoryBytes + corkMemoryBytes
  }

  /// Format a mailbox over owner storage. `words` must have at least
  /// `storageWords(packets:)` words and `bytes` at least the count of
  /// `storageBytes`. `receiveBudget` and `sendBudget` are the initial
  /// admission budgets and may later move inside their memories. When
  /// `ownsStorage` is true the mailbox releases both buffers at destruction;
  /// otherwise they remain composition memory. Nil creation leaves both in
  /// the caller's hands either way.
  public init?(
    koid: UInt64, binding: DatagramBinding, interface: UInt32, epoch: UInt64,
    packets: Int, receiveMemoryBytes: Int, receiveBudget: Int,
    sendMemoryBytes: Int, sendBudget: Int, corkMemoryBytes: Int,
    words: UnsafeMutableBufferPointer<UInt64>, bytes: UnsafeMutableRawBufferPointer,
    ownsStorage: Bool
  ) {
    guard koid != 0, binding.process != 0, binding.port != 0, !binding.closed,
      interface != 0, binding.interfaceId == 0 || binding.interfaceId == UInt64(interface),
      epoch != 0, (1...4096).contains(packets),
      receiveBudget >= 0, receiveBudget <= receiveMemoryBytes,
      sendBudget >= 0, sendBudget <= sendMemoryBytes,
      let wordCount = Self.storageWords(packets: packets), words.count >= wordCount,
      let byteCount = Self.storageBytes(
        receiveMemoryBytes: receiveMemoryBytes, sendMemoryBytes: sendMemoryBytes,
        corkMemoryBytes: corkMemoryBytes), bytes.count >= byteCount
    else { return nil }
    if let local = binding.local {
      guard local.family == binding.family else { return nil }
    }
    if let peer = binding.peer {
      guard peer.family == binding.family || binding.dualStack else { return nil }
    }

    guard let messageWords = MessageRing.storageWords(packets: packets),
      let directWords = DirectReceiveList.storageWords(capacity: packets),
      let egressWords = DatagramEgressRing.storageWords(packets: packets)
    else { return nil }
    let directAt = messageWords
    let egressAt = directAt + directWords
    let groupsAt = egressAt + egressWords
    let sendAt = receiveMemoryBytes
    let corkAt = sendAt + sendMemoryBytes
    let receiveStorage = UnsafeMutableRawBufferPointer(rebasing: bytes[0..<sendAt])
    let sendStorage = UnsafeMutableRawBufferPointer(rebasing: bytes[sendAt..<corkAt])
    let corkStorage = UnsafeMutableRawBufferPointer(
      rebasing: bytes[corkAt..<corkAt + corkMemoryBytes])
    guard
      let messages = MessageRing(
        formatting: UnsafeMutableBufferPointer(rebasing: words[0..<directAt]),
        bytes: receiveStorage, packets: packets),
      let direct = DirectReceiveList(
        formatting: UnsafeMutableBufferPointer(rebasing: words[directAt..<egressAt]),
        capacity: packets),
      let egress = DatagramEgressRing(
        formatting: UnsafeMutableBufferPointer(rebasing: words[egressAt..<groupsAt]),
        bytes: sendStorage, packets: packets),
      let groups = DatagramGroups(
        formatting: UnsafeMutableBufferPointer(
          rebasing: words[groupsAt..<groupsAt + DatagramGroups.storageWords]),
        family: binding.family)
    else { return nil }

    self.koid = koid
    self.interface = interface
    self.epoch = epoch
    endpoint = binding
    receiveByteLimit = receiveBudget
    sendByteLimit = sendBudget
    wordStorage = words
    byteStorage = bytes
    storageOwned = ownsStorage
    self.messages = messages
    self.direct = direct
    self.egress = egress
    self.groups = groups
    self.corkStorage = corkStorage
  }

  /// The inline binding the mechanism matches. It is a value snapshot;
  /// mutation goes through `setBinding` so every input path sees one
  /// coherent tuple.
  public var binding: DatagramBinding { endpoint }

  /// Replace the endpoint's mutable tuple facts after a connect or option
  /// mutation. Group membership is separate fixed state and is not carried
  /// by this value.
  public mutating func setBinding(_ binding: DatagramBinding) {
    var binding = binding
    binding.closed = closed
    endpoint = binding
  }

  func acceptsIo(object: UInt64) -> Bool { object == koid && !closed }

  public mutating func recordIcmpError(_ kind: IcmpErrorKind, at now: UInt64, extended: Bool) {
    icmpError = (kind, now, extended)
  }

  public mutating func takeIcmpError() -> IcmpErrorKind? {
    defer { icmpError = nil }
    return icmpError?.kind
  }

  public var count: Int { messages.count }
  public var bytesQueued: Int { messages.bytesQueued }
  public var receiveMemoryBytes: Int { messages.byteCapacity }
  public var receiveBufferBytes: Int { receiveByteLimit }
  public var sendMemoryBytes: Int { egress.byteCapacity }
  public var sendBufferBytes: Int { sendByteLimit }
  public var egressCount: Int { egress.count }
  public var egressBytes: Int { egress.bytesQueued }
  public var egressRoom: Int { egress.room }
  public var directReceiveCount: Int { direct.registered }
  /// Filled direct destinations whose outcome no operation has consumed.
  public var directCompletionCount: Int { direct.completed }
  public var corkState: DatagramCork { cork }

  /// Move the receive budget inside its fixed memory. Shrinking never drops
  /// queued units; it only refuses later admission until the older queue
  /// drains. False, changing nothing, when the budget exceeds memory.
  @discardableResult
  public mutating func setReceiveBufferBytes(_ bytes: Int) -> Bool {
    guard bytes >= 0, bytes <= Self.surfaceByteLimit, bytes <= messages.byteCapacity else {
      return false
    }
    receiveByteLimit = bytes
    return true
  }

  /// Move the send budget inside its fixed memory. Existing queued packets
  /// remain owned; the new budget applies to later admission.
  @discardableResult
  public mutating func setSendBufferBytes(_ bytes: Int) -> Bool {
    guard bytes >= 0, bytes <= Self.surfaceByteLimit, bytes <= egress.byteCapacity else {
      return false
    }
    sendByteLimit = bytes
    return true
  }

  /// Register one direct destination. False means closed, duplicate token
  /// or a full bounded ring. Registration is one-shot: input removes the
  /// entry before writing, so a fault can never write twice.
  @discardableResult
  public mutating func postDirectReceive(token: UInt64, capacity: Int) -> Bool {
    guard !closed else { return false }
    return direct.post(token: token, capacity: capacity)
  }

  /// Withdraw a still-unfilled registration. A filled entry is already
  /// committed and must report through takeDirectCompletion instead.
  @discardableResult
  public mutating func withdrawDirectReceive(token: UInt64) -> Bool {
    direct.withdraw(token: token)
  }

  /// Consume one direct completion. Payload delivery is counted here,
  /// exactly once, because the bytes became user-visible when input filled
  /// the registered memory rather than when the kernel queued them.
  public mutating func takeDirectCompletion(token: UInt64) -> DirectCompletion? {
    guard let completion = direct.takeCompletion(token: token) else { return nil }
    if !completion.fault { bytesReceived += UInt64(completion.bytes) }
    return completion
  }

  /// Join a multicast group in the endpoint's fixed membership list.
  @discardableResult
  public mutating func joinGroup(_ group: NetAddress) -> Bool {
    endpoint.join(group, in: groups)
  }

  /// Leave a multicast group. Leaving a group never joined succeeds.
  @discardableResult
  public mutating func leaveGroup(_ group: NetAddress) -> Bool {
    endpoint.leave(group, in: groups)
  }

  /// Whether membership state currently holds `group`.
  public func holdsGroup(_ group: NetAddress) -> Bool { groups.contains(group) }

  /// Append one cork fragment into fixed cork storage. False rejects a
  /// destination change, UDP overflow or memory exhaustion without changing
  /// the accumulation.
  @discardableResult
  public mutating func appendCork(
    destination: NetAddress, port: UInt16, chunk: PacketBytes
  ) -> Bool {
    cork.append(chunk, destination: destination, port: port, in: corkStorage) == .held
  }

  /// Append exactly `payloadBytes` of one datagram as fragments written by
  /// `write`. Admission is decided before the first byte copies, so a
  /// destination change, UDP overflow or fixed-memory exhaustion cannot
  /// leave a partial application message in the cork.
  @discardableResult
  public mutating func appendCork(
    destination: NetAddress, port: UInt16, payloadBytes: Int,
    write: (inout PacketWriter) -> Void
  ) -> Bool {
    cork.append(
      payloadBytes: payloadBytes, destination: destination, port: port, in: corkStorage,
      write: write) == .held
  }

  /// Append exactly `payloadBytes` copied synchronously by `write`,
  /// preserving the exact failure outcome. `.writeFailed` means admission
  /// had room but the copy did not supply the whole fragment; in every
  /// outcome other than `.held` the cork's committed state is unchanged.
  @discardableResult
  public mutating func appendCorkIfWritten(
    destination: NetAddress, port: UInt16, payloadBytes: Int,
    write: (inout PacketWriter) -> Bool
  ) -> DatagramCork.Append {
    cork.appendIfWritten(
      payloadBytes: payloadBytes, destination: destination, port: port, in: corkStorage,
      write: write)
  }

  /// The corked payload in the mailbox's fixed cork storage. The view
  /// stands until the next cork mutation.
  public func corkPayload() -> PacketBytes? {
    cork.payload(in: UnsafeRawBufferPointer(corkStorage))
  }

  public mutating func clearCork() { cork.clear() }

  /// Reserve and hold one complete egress packet. `write` fills the
  /// reservation's payload; nothing is committed unless it writes exactly
  /// the reserved length and the ring is unchanged.
  @discardableResult
  public mutating func appendEgress(
    _ route: DatagramPath, payloadBytes: Int, departure: UInt64,
    write: (DatagramEgressRing, inout DatagramReservation) -> Bool
  ) -> Bool {
    guard case (.written, var reservation?) = egress.reserve(
      route, payloadBytes: payloadBytes, budget: sendByteLimit)
    else { return false }
    guard write(egress, &reservation) else { return false }
    return egress.commit(reservation, departure: departure)
  }

  /// Offer the oldest egress packet once. Permission refusal drops it as
  /// denied; send refusal leaves it held as blocked.
  public mutating func publishEgress(
    permit: (DatagramPath) -> Bool, send: (HeldPacket) -> Bool
  ) -> DatagramPublish {
    egress.publish(permit: permit, send: send)
  }

  public mutating func clearEgress() { egress.removeAll() }

  /// The message `offset` units after the oldest one held. Its byte views
  /// are of the fixed ring and stand until the ring changes.
  public func message(at offset: Int) -> HeldMessage {
    messages.message(at: offset)
  }

  public mutating func dequeue(deliveredBytes: Int? = nil) {
    precondition(count > 0)
    if let deliveredBytes { bytesReceived += UInt64(deliveredBytes) }
    messages.removeFirst()
  }

  public mutating func noteSent(bytes: Int) { bytesSent += UInt64(bytes) }
  public mutating func noteReceived(bytes: Int) { bytesReceived += UInt64(bytes) }

  public mutating func close() {
    closed = true
    endpoint.closed = true
    messages.removeAll()
    direct.removeAll()
    egress.removeAll()
    cork.clear()
  }

  /// Admit only whole, validated messages; a zero-length payload still
  /// costs one queue slot. `fillDirect` is the owner's write for the token
  /// input selected; it is called at most once and never retained.
  public mutating func input(
    _ packet: PacketBytes, interface: UInt32, epoch: UInt64, at now: UInt64,
    permit: (UInt64, UInt32, PacketBytes) -> Bool, looped: Bool = false,
    checksumValidated: Bool = false,
    fillDirect: (UInt64, PacketBytes) -> Bool
  ) -> DatagramAdmission {
    guard case .accepted(let wire) = decodeUdp(packet, checksumValidated: checksumValidated)
    else { return .ignored }
    return inputAccepted(
      packet, datagram: wire, interface: interface, epoch: epoch, at: now,
      permit: permit, looped: looped, fillDirect: fillDirect)
  }

  /// Admission with wire decode already performed by the demux owner, so a
  /// replicated multicast packet is checksummed once rather than once per
  /// candidate endpoint.
  public mutating func inputAccepted(
    _ packet: PacketBytes, datagram wire: Datagram, interface: UInt32, epoch: UInt64,
    at now: UInt64, permit: (UInt64, UInt32, PacketBytes) -> Bool, looped: Bool = false,
    fillDirect: (UInt64, PacketBytes) -> Bool
  ) -> DatagramAdmission {
    guard !closed, self.interface == interface, self.epoch == epoch,
      endpoint.matches(wire, packet, interface: UInt64(interface), groups: groups)
    else { return .ignored }
    let width = wire.family == .v4 ? 4 : 16
    let start = wire.family == .v4 ? 12 : 8
    guard let destination = NetAddress(packet, at: start + width, family: wire.family)
    else { return .ignored }
    // A looped multicast copy whose source port is this endpoint's own is
    // suppressed when the endpoint disabled loop. Genuine wire traffic with
    // the same port is never suppressed: only the looped signal proves the
    // reflection is the endpoint's own.
    if looped, !endpoint.multicastLoop, wire.sourcePort == endpoint.port,
      destination.isMulticast
    {
      return .ignored
    }
    guard permit(endpoint.process, interface, packet) else { return .denied }
    guard let payload = packet.slice(wire.payload, wire.length),
      let source = NetAddress(packet, at: start, family: wire.family)
    else { return .ignored }
    let origin = MessageOrigin(source: source, sourcePort: wire.sourcePort, receivedAt: now)
    return admitMessage(
      payload, origin: origin, budget: receiveByteLimit, ring: messages, direct: direct,
      fill: fillDirect)
  }

  /// Publish under the endpoint owner's serialization. Interface epoch
  /// mismatch means the packet belongs to a dead generation and is denied;
  /// permission and ring outcomes remain the egress ring's own.
  public mutating func publish(
    interface: UInt32, epoch: UInt64, permit: (UInt64, DatagramPath) -> Bool,
    send: (HeldPacket) -> Bool
  ) -> DatagramPublish {
    guard !closed, egress.count > 0 else { return .empty }
    guard interface == self.interface, epoch == self.epoch else { return .denied }
    let process = endpoint.process
    return publishEgress(permit: { permit(process, $0) }, send: send)
  }
}
