import TarwinNetIPv6
/// Hosted array-and-object form of the UDP endpoint mailbox. The endpoint
/// object remains a class because the object system and endpoint operation
/// grants are hosted object-graph surfaces; its receive, direct-fill,
/// membership, cork and egress mechanisms are `UdpMailboxCore` over memory
/// fixed at creation. This file is the allocation owner and is deliberately
/// outside the kernel-profile set.
struct UdpMessage {
  let bytes: [UInt8], source: [UInt8], sourcePort: UInt16, receivedAt: UInt64
}

/// A direct fill waiting for its operation's serialized completion pass.
/// Payload bytes are already in user memory; only metadata remains here.
struct DirectDatagramCompletion {
  let token: UInt64
  let bytes: Int
  let truncated: Bool
  let fault: Bool
  let source: [UInt8]
  let sourcePort: UInt16
  let receivedAt: UInt64
}

private func copied(_ bytes: PacketBytes) -> [UInt8] {
  var copy = [UInt8](repeating: 0, count: bytes.count)
  if bytes.count > 0, let source = bytes.base.baseAddress {
    copy.withUnsafeMutableBytes { destination in
      destination.baseAddress!.copyMemory(from: source, byteCount: bytes.count)
    }
  }
  return copy
}

private func copied(_ message: HeldMessage) -> [UInt8] {
  var copy = [UInt8](repeating: 0, count: message.length)
  copy.withUnsafeMutableBytes {
    var writer = PacketWriter($0)
    precondition(message.write(prefix: message.length, to: &writer))
  }
  return copy
}

private func copied(_ packet: HeldPacket) -> [UInt8] {
  var copy = [UInt8](repeating: 0, count: packet.length)
  copy.withUnsafeMutableBytes {
    var writer = PacketWriter($0)
    precondition(packet.write(to: &writer))
  }
  return copy
}

/// Reference owner of the noncopyable core so the hosted endpoint and its
/// egress facade share exactly one mechanism state. Hosted-only object
/// graph glue; the memory inside the core remains fixed at creation.
final class UdpMailboxCoreBox {
  var core: UdpMailboxCore

  init(_ core: consuming UdpMailboxCore) {
    self.core = consume core
  }
}

/// Hosted memory owner of direct-receive destination writes. Kernel
/// composition measures the closure table beside the mailbox's direct
/// metadata ring; this owner only retains the memory for the object-graph
/// facade.
private final class DirectWriteStore {
  let objects: UnsafeMutableRawBufferPointer
  let words: UnsafeMutableBufferPointer<UInt64>
  let table: DirectWriteTable

  init?(capacity: Int) {
    guard let objectBytes = DirectWriteTable.objectBytes(capacity: capacity),
      let wordCount = DirectWriteTable.storageWords(capacity: capacity)
    else { return nil }
    let objects = UnsafeMutableRawBufferPointer.allocate(
      byteCount: objectBytes, alignment: MemoryLayout<DirectWriteTable.Write>.alignment)
    let words = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: wordCount)
    guard let table = DirectWriteTable(formatting: objects, words: words, capacity: capacity)
    else {
      words.deallocate()
      objects.deallocate()
      return nil
    }
    self.objects = objects
    self.words = words
    self.table = table
  }

  deinit {
    table.removeAll()
    words.deallocate()
    objects.deallocate()
  }
}

/// The hosted array adapter over the core egress ring. It intentionally
/// keeps the old surface: callers measure and plan against byte budget,
/// occupancy and room exactly as before, while storage never grows.
final class UdpMailboxEgress {
  private let box: UdpMailboxCoreBox

  init(_ box: UdpMailboxCoreBox) {
    self.box = box
  }

  var byteLimit: Int {
    get { box.core.sendBufferBytes }
    set { _ = box.core.setSendBufferBytes(newValue) }
  }
  var count: Int { box.core.egressCount }
  var bytes: Int { box.core.egressBytes }
  var room: Int { box.core.egressRoom }

  /// Hold one datagram on `route` whose payload is `prefix` followed by
  /// `spans`. False, holding nothing, when the fixed ring refuses it.
  func append(
    _ route: UdpRoute, prefix: [UInt8]?, spans: [UnsafeRawBufferPointer], departure: UInt64
  ) -> Bool {
    guard let path = DatagramPath(route) else { return false }
    var payloadBytes = prefix?.count ?? 0
    for span in spans { payloadBytes += span.count }
    return box.core.appendEgress(path, payloadBytes: payloadBytes, departure: departure) {
      ring, reservation in
      if let prefix {
        guard prefix.withPacketBytes({ ring.write($0, to: &reservation) }) else { return false }
      }
      for span in spans {
        guard ring.write(PacketBytes(span), to: &reservation) else { return false }
      }
      return true
    }
  }

  /// `DatagramEgressRing.publish`, with the packet copied out for the
  /// hosted array sender. The kernel-profile core publishes the held views
  /// without that copy.
  func publish(
    permit: (UdpRoute) -> Bool, send: (UdpRoute, [UInt8], UInt64) -> Bool
  ) -> DatagramPublish {
    box.core.publishEgress(permit: { permit($0.udpRoute) }) { packet in
      send(packet.route.udpRoute, copied(packet), packet.departure)
    }
  }

  func clear() { box.core.clearEgress() }
}

/// The network worker serializes admission, reads and revocation. The object
/// is bound to one authorized interface generation, not just an address.
public final class UdpMailbox: EndpointPayload {
  /// Interface checksum-offload consumption for transmit: when the
  /// interface completes UDP checksums in hardware, datagrams are encoded
  /// partial and the TX ring entry carries the offload request bit.
  public var checksumOffload = false
  public let koid: UInt64, epoch: UInt64, interface: UInt32
  var binding: UdpEndpoint
  let egress: UdpMailboxEgress
  private let coreBox: UdpMailboxCoreBox

  public var receiveTimestamps: Bool {
    get { coreBox.core.receiveTimestamps }
    set { coreBox.core.receiveTimestamps = newValue }
  }
  /// ReceiveErrorQueue: transient ICMP errors are extended diagnostics and
  /// are recorded only while this socket option is enabled.
  public var receiveErrorQueue: Bool {
    get { coreBox.core.receiveErrorQueue }
    set { coreBox.core.receiveErrorQueue = newValue }
  }
  public var closed: Bool { coreBox.core.closed }
  /// EndpointInfo payload counters. bytesSent is application payload the
  /// endpoint accepted for transmission; bytesReceived is payload actually
  /// delivered by a non-peek receive operation. Queue admission alone and
  /// close-time drops count neither.
  public var bytesSent: UInt64 { coreBox.core.bytesSent }
  public var bytesReceived: UInt64 { coreBox.core.bytesReceived }
  /// MSG_MORE accumulation state. Mutation goes through applyCork and
  /// takeCork; the bytes live in fixed cork storage.
  var cork: DatagramCork { coreBox.core.corkState }
  /// The most recent ICMP hard error quoting this endpoint's traffic.
  public var icmpError: (kind: IcmpErrorKind, at: UInt64, extended: Bool)? {
    coreBox.core.icmpError
  }

  /// The write of each direct destination, by token, in fixed owner memory.
  /// The core metadata ring and this closure table have exactly the same
  /// packet geometry; this hosted table is object-graph glue and is never
  /// consulted after close.
  private let directWriteStore: DirectWriteStore
  private let directWrites: DirectWriteTable

  public init?(
    koid: UInt64, binding: UdpEndpoint, interface: UInt32, epoch: UInt64, packets: Int, bytes: Int,
    receiveMemoryBytes: Int? = nil, sendMemoryBytes: Int? = nil,
    corkMemoryBytes: Int? = nil, receiveBudget: Int? = nil, sendBudget: Int? = nil
  ) {
    let width = binding.family == .v4 ? 4 : 16
    let receiveMemory = receiveMemoryBytes ?? bytes
    let sendMemory = sendMemoryBytes ?? bytes
    let corkMemory = corkMemoryBytes ?? min(sendMemory, DatagramCork.payloadLimit)
    let initialReceiveBudget = receiveBudget ?? bytes
    let initialSendBudget = sendBudget ?? bytes
    guard koid != 0, binding.process != 0, binding.port != 0, !binding.closed,
      binding.receives.isEmpty,
      binding.local.isEmpty || binding.local.count == width,
      binding.peer.isEmpty || binding.peer.count == width,
      interface != 0, binding.interfaceId == 0 || binding.interfaceId == UInt64(interface),
      epoch != 0, (1...4096).contains(packets), (0...16 * 1024 * 1024).contains(bytes),
      let converted = binding.binding,
      let wordCount = UdpMailboxCore.storageWords(packets: packets),
      let byteCount = UdpMailboxCore.storageBytes(
        receiveMemoryBytes: receiveMemory, sendMemoryBytes: sendMemory,
        corkMemoryBytes: corkMemory)
    else { return nil }

    guard let directWriteStore = DirectWriteStore(capacity: packets) else { return nil }
    let words = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: wordCount)
    let byteStorage = UnsafeMutableRawBufferPointer.allocate(
      byteCount: max(byteCount, 1), alignment: 8)
    let byteView = UnsafeMutableRawBufferPointer(start: byteStorage.baseAddress, count: byteCount)
    guard
      var created = UdpMailboxCore(
        koid: koid, binding: converted, interface: interface, epoch: epoch,
        packets: packets, receiveMemoryBytes: receiveMemory, receiveBudget: initialReceiveBudget,
        sendMemoryBytes: sendMemory, sendBudget: initialSendBudget, corkMemoryBytes: corkMemory,
        words: words, bytes: byteView, ownsStorage: true)
    else {
      byteStorage.deallocate()
      words.deallocate()
      return nil
    }

    // Membership joined before the object was created is endpoint state,
    // not a new wire report; import it into the fixed core list. A valid
    // hosted join is always valid here because both lists have the same
    // family, multicast rule and fixed capacity.
    for group in binding.groups {
      guard let address = NetAddress(group), created.joinGroup(address) else {
        return nil
      }
    }

    self.directWriteStore = directWriteStore
    directWrites = directWriteStore.table
    self.koid = koid
    self.binding = binding
    self.interface = interface
    self.epoch = epoch
    let box = UdpMailboxCoreBox(consume created)
    coreBox = box
    egress = UdpMailboxEgress(box)
  }

  /// Copy the hosted array binding's mutable tuple facts into the core.
  /// Membership is fixed core state maintained by joinGroup/leaveGroup.
  private func synchronizeBinding() {
    guard let converted = binding.binding else { return }
    coreBox.core.setBinding(converted)
  }

  func acceptsIo(object: UInt64) -> Bool { coreBox.core.acceptsIo(object: object) }

  public func recordIcmpError(_ kind: IcmpErrorKind, at now: UInt64, extended: Bool) {
    coreBox.core.recordIcmpError(kind, at: now, extended: extended)
  }
  public func takeIcmpError() -> IcmpErrorKind? {
    coreBox.core.takeIcmpError()
  }

  public var count: Int { coreBox.core.count }
  public var bytesQueued: Int { coreBox.core.bytesQueued }
  var directReceiveCount: Int { coreBox.core.directReceiveCount }
  var directCompletionCount: Int { coreBox.core.directCompletionCount }

  /// Register one direct destination whose synchronous writer consumes
  /// checked packet memory. false means closed, duplicate token, or the
  /// bounded ring metadata is full. Registration is one-shot: input removes
  /// the entry before writing, so a fault can never write twice.
  @discardableResult
  func postDirectReceivePacket(
    token: UInt64, capacity: Int, write: @escaping (PacketBytes) -> Bool
  ) -> Bool {
    guard coreBox.core.postDirectReceive(token: token, capacity: capacity) else { return false }
    guard directWrites.insert(token, write: write) else {
      // The tables share one geometry, so this is unreachable owner-memory
      // damage. Keep the core and closure table atomic even then.
      _ = coreBox.core.withdrawDirectReceive(token: token)
      return false
    }
    return true
  }

  /// Hosted array-slice compatibility form of direct registration. The
  /// endpoint operation path registers `PacketBytes` directly; this adapter
  /// remains for tests and object-graph callers still spelled in arrays.
  @discardableResult
  func postDirectReceive(
    token: UInt64, capacity: Int, write: @escaping (ArraySlice<UInt8>) -> Bool
  ) -> Bool {
    postDirectReceivePacket(token: token, capacity: capacity) { payload in
      let copy = copied(payload)
      return write(copy[...])
    }
  }

  /// Withdraw a still-unfilled registration. A filled entry is already
  /// committed and must report through takeDirectCompletion instead.
  @discardableResult
  func withdrawDirectReceive(token: UInt64) -> Bool {
    guard coreBox.core.withdrawDirectReceive(token: token) else { return false }
    _ = directWrites.remove(token)
    return true
  }

  /// Consume one direct completion for its operation. Payload delivery is
  /// counted in the core exactly once.
  func takeDirectCompletion(token: UInt64) -> DirectDatagramCompletion? {
    guard let completion = coreBox.core.takeDirectCompletion(token: token) else { return nil }
    return DirectDatagramCompletion(
      token: token, bytes: completion.bytes, truncated: completion.truncated,
      fault: completion.fault, source: completion.origin.source.bytes,
      sourcePort: completion.origin.sourcePort, receivedAt: completion.origin.receivedAt)
  }

  var receiveBufferBytes: Int { coreBox.core.receiveBufferBytes }
  @discardableResult
  func setReceiveBufferBytes(_ bytes: Int) -> Bool {
    coreBox.core.setReceiveBufferBytes(bytes)
  }

  @discardableResult
  func setSendBufferBytes(_ bytes: Int) -> Bool {
    coreBox.core.setSendBufferBytes(bytes)
  }

  /// Append one cork fragment. A nil successful result means More is set
  /// and emission is deferred; a non-nil result is the complete payload to
  /// emit now. Destination changes, UDP overflow or fixed-memory exhaustion
  /// reject without mutating the accumulation.
  func applyCork(
    destination: [UInt8], port: UInt16, chunk: [UInt8], more: Bool
  ) -> (emit: [UInt8]?, error: UInt32) {
    guard let address = NetAddress(destination) else { return (nil, 1) }
    let appended = chunk.withPacketBytes {
      coreBox.core.appendCork(destination: address, port: port, chunk: $0)
    }
    guard appended else { return (nil, 1) }
    return more ? (nil, 0) : (takeCork(), 0)
  }

  /// Append one multi-span datagram to the cork without materializing it.
  /// The fixed core decides admission for the exact total before copying
  /// any span, so a refused datagram leaves no partial fragment behind.
  func applyCork(
    destination: [UInt8], port: UInt16, chunks: [UnsafeRawBufferPointer], payloadBytes: Int,
    more: Bool
  ) -> (emit: [UInt8]?, error: UInt32) {
    guard let address = NetAddress(destination) else { return (nil, 1) }
    let appended = coreBox.core.appendCork(
      destination: address, port: port, payloadBytes: payloadBytes
    ) { writer in
      for chunk in chunks {
        _ = writer.append(PacketBytes(chunk))
      }
    }
    guard appended else { return (nil, 1) }
    return more ? (nil, 0) : (takeCork(), 0)
  }

  /// Append one datagram written synchronously into fixed cork memory. The
  /// exact core outcome is preserved so a user-copy fault remains distinct
  /// inside the worker even though endpoint status maps it to the same
  /// public failure as other invalid traffic. Only `.held` commits bytes.
  func applyCorkIfWritten(
    destination: [UInt8], port: UInt16, payloadBytes: Int,
    write: (inout PacketWriter) -> Bool, more: Bool
  ) -> (emit: [UInt8]?, outcome: DatagramCork.Append) {
    guard let address = NetAddress(destination) else { return (nil, .mismatch) }
    let outcome = coreBox.core.appendCorkIfWritten(
      destination: address, port: port, payloadBytes: payloadBytes, write: write)
    guard outcome == .held else { return (nil, outcome) }
    return more ? (nil, .held) : (takeCork(), .held)
  }

  /// The fragments held, copied out for the hosted emission path, which are
  /// then forgotten; nil when none is held.
  func takeCork() -> [UInt8]? {
    guard coreBox.core.corkState.isHeld, let payload = coreBox.core.corkPayload() else {
      return nil
    }
    let copy = copied(payload)
    coreBox.core.clearCork()
    return copy
  }

  func message(at offset: Int) -> UdpMessage {
    precondition(offset >= 0 && offset < count)
    let held = coreBox.core.message(at: offset)
    return UdpMessage(
      bytes: copied(held), source: held.origin.source.bytes, sourcePort: held.origin.sourcePort,
      receivedAt: held.origin.receivedAt)
  }

  func dequeue(deliveredBytes: Int? = nil) {
    coreBox.core.dequeue(deliveredBytes: deliveredBytes)
  }
  func noteSent(bytes: Int) { coreBox.core.noteSent(bytes: bytes) }
  func noteReceived(bytes: Int) { coreBox.core.noteReceived(bytes: bytes) }

  public func close() {
    coreBox.core.close()
    directWrites.removeAll()
  }

  /// Endpoint multicast membership mutation. The pump owns the wire-side
  /// IGMP/MLD reporting these imply; this is only the endpoint state. The
  /// hosted facade and fixed core list are changed together.
  @discardableResult
  public func joinGroup(_ group: [UInt8]) -> Bool {
    guard !closed, let address = NetAddress(group), binding.join(group) else { return false }
    return coreBox.core.joinGroup(address)
  }
  @discardableResult
  public func leaveGroup(_ group: [UInt8]) -> Bool {
    guard binding.leave(group) else { return false }
    if let address = NetAddress(group) { return coreBox.core.leaveGroup(address) }
    return true
  }

  /// Admit only whole, validated messages; a zero-length payload still costs
  /// one queue slot. Never retain padding or the input driver's frame storage.
  public func input(
    _ ip: [UInt8], interface: UInt32, epoch: UInt64, at now: UInt64,
    permit: (UInt64, UInt32, [UInt8]) -> Bool, looped: Bool = false,
    checksumValidated: Bool = false
  ) -> DatagramAdmission {
    guard case .accepted(let wire) = decodeUdp(ip, checksumValidated: checksumValidated)
    else { return .ignored }
    return inputAccepted(
      ip, datagram: wire, interface: interface, epoch: epoch, at: now,
      permit: permit, looped: looped)
  }

  /// Admission with wire decode already performed by the demux owner. The
  /// network pump uses this fast path so a replicated multicast packet is
  /// checksummed once rather than once per candidate endpoint.
  func inputAccepted(
    _ ip: [UInt8], datagram wire: Datagram, interface: UInt32, epoch: UInt64, at now: UInt64,
    permit: (UInt64, UInt32, [UInt8]) -> Bool, looped: Bool = false
  ) -> DatagramAdmission {
    ip.withPacketBytes {
      inputAccepted(
        $0, datagram: wire, interface: interface, epoch: epoch, at: now,
        permit: { process, interface, _ in permit(process, interface, ip) },
        looped: looped)
    }
  }

  /// The fixed-memory admission form used by the pump's synchronous wire
  /// pipeline. `ip` and the packet views the core passes to `permit` are
  /// valid only for this call; an array-facing composition renders at its
  /// own boundary while the mailbox payload copy itself remains direct.
  func inputAccepted(
    _ ip: PacketBytes, datagram wire: Datagram, interface: UInt32, epoch: UInt64, at now: UInt64,
    permit: (UInt64, UInt32, PacketBytes) -> Bool, looped: Bool = false
  ) -> DatagramAdmission {
    synchronizeBinding()
    return coreBox.core.inputAccepted(
      ip, datagram: wire, interface: interface, epoch: epoch, at: now,
      permit: permit, looped: looped
    ) { token, bytes in
      guard let write = directWrites.remove(token) else { return false }
      return write(bytes)
    }
  }

  /// Under the endpoint's worker lock. Pacing and neighbor resolution belong
  /// to publish. It takes ownership only on success. Never reroute stale TX.
  public func publish(
    interface: UInt32, epoch: UInt64, permit: (UInt64, UdpRoute) -> Bool,
    send: (UdpRoute, [UInt8]) -> Bool
  ) -> DatagramPublish {
    publish(interface: interface, epoch: epoch, permit: permit) { route, ip, _ in send(route, ip) }
  }

  /// The same, for a composition that paces: `send` is also given the
  /// packet's transmit time (zero for none), which it queues the packet by.
  /// Sends reach here with a time only when their operation began with
  /// `transmitTimes`.
  public func publish(
    interface: UInt32, epoch: UInt64, permit: (UInt64, UdpRoute) -> Bool,
    send: (UdpRoute, [UInt8], UInt64) -> Bool
  ) -> DatagramPublish {
    synchronizeBinding()
    return coreBox.core.publish(
      interface: interface, epoch: epoch,
      permit: { process, path in permit(process, path.udpRoute) }
    ) { packet in
      send(packet.route.udpRoute, copied(packet), packet.departure)
    }
  }
}
