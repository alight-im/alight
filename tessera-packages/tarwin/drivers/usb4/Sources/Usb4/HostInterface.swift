import TarwinDeviceKit
import UsbHost

// The native host interface (NHI) of a USB4 host router: the register block
// behind the PCIe function's BAR0, the ring pair the control channel runs
// on, and the request matching of the control channel.
//
// Hardware facts are untrusted: every index the interface reports is checked
// against the ring it names, a frame with a bad CRC, a bad size or the wrong
// end-of-frame type is dropped, and a response is matched to its request by
// route, port, space, offset and sequence number, never by arrival order.

/// The NHI's register block, 32 bits at a time.
public protocol Usb4RegisterBlock: AnyObject {
  func read32(_ offset: UInt64) -> UInt32
  func write32(_ offset: UInt64, _ value: UInt32)
}

public enum Usb4Registers {
  public static let txRingBase: UInt64 = 0x00000
  public static let rxRingBase: UInt64 = 0x08000
  public static let txOptionsBase: UInt64 = 0x19800
  public static let rxOptionsBase: UInt64 = 0x29800
  public static let ringNotifyBase: UInt64 = 0x37800
  public static let ringInterruptClearBase: UInt64 = 0x37808
  public static let ringInterruptBase: UInt64 = 0x38200
  public static let capabilities: UInt64 = 0x39640
  public static let reset: UInt64 = 0x39898
  /// Raw frames carry their CRC and use no hardware EOF/SOF interpretation.
  public static let ringRaw: UInt32 = 1 << 30
  public static let ringEnable: UInt32 = 1 << 31
  public static let hostRouterReset: UInt32 = 1
  /// Bits 23:16 of the capabilities register; version 2 is encoded 0x40.
  public static let capabilitiesVersion2: UInt32 = 0x40
  /// Bytes of one ring's register entry.
  public static let ringEntryStride: UInt64 = 16
  public static let ringOptionsStride: UInt64 = 32
}

enum RingDescFlags {
  static let posted: UInt32 = 1 << 0
  static let interrupt: UInt32 = 1 << 1
  static let completed: UInt32 = 1 << 2
}

/// One ring descriptor, little-endian in DMA memory.
struct RingDescriptor {
  var phys: UInt64 = 0
  /// length:12, eof:4, sof:4, flags:12 packed as the hardware has them.
  var fields: UInt32 = 0
  var time: UInt32 = 0

  var length: Int { Int(fields & 0xfff) }
  var eof: UInt32 { fields >> 12 & 0xf }
  var sof: UInt32 { fields >> 16 & 0xf }
  var flags: UInt32 { fields >> 20 & 0xfff }

  init() {}

  init(bytes: [UInt8], at offset: Int) {
    phys = UInt64(le32(bytes, offset)) | UInt64(le32(bytes, offset + 4)) << 32
    fields = le32(bytes, offset + 8)
    time = le32(bytes, offset + 12)
  }

  func write(into memory: any UsbDmaMemory, at address: UInt64) throws(DriverError) {
    var bytes = [UInt8]()
    bytes.reserveCapacity(16)
    for shift in stride(from: 0, to: 64, by: 8) {
      bytes.append(UInt8(truncatingIfNeeded: phys >> UInt64(shift)))
    }
    for shift in stride(from: 0, to: 32, by: 8) {
      bytes.append(UInt8(truncatingIfNeeded: fields >> UInt32(shift)))
    }
    for shift in stride(from: 0, to: 32, by: 8) {
      bytes.append(UInt8(truncatingIfNeeded: time >> UInt32(shift)))
    }
    try memory.write(address, bytes).get()
  }

  static func makePosted(phys: UInt64, length: Int, eof: UInt32, sof: UInt32) -> RingDescriptor {
    var descriptor = RingDescriptor()
    descriptor.phys = phys
    descriptor.fields =
      UInt32(length & 0xfff) | (eof & 0xf) << 12 | (sof & 0xf) << 16
      | ((RingDescFlags.posted | RingDescFlags.interrupt) & 0xfff) << 20
    return descriptor
  }
}

private func le32(_ bytes: [UInt8], _ offset: Int) -> UInt32 {
  UInt32(bytes[offset]) | UInt32(bytes[offset + 1]) << 8 | UInt32(bytes[offset + 2]) << 16
    | UInt32(bytes[offset + 3]) << 24
}

/// One ring of the control pair.
struct ControlRing {
  static let size = 32
  let entryBase: UInt64
  let optionsBase: UInt64
  let descriptorsAddress: UInt64
  let isTx: Bool
  /// Driver-side producer and consumer positions, modular.
  var head = 0
  var tail = 0

  init(hop: Int, isTx: Bool, descriptorsAddress: UInt64) {
    entryBase =
      (isTx ? Usb4Registers.txRingBase : Usb4Registers.rxRingBase)
      + UInt64(hop) * Usb4Registers.ringEntryStride
    optionsBase =
      (isTx ? Usb4Registers.txOptionsBase : Usb4Registers.rxOptionsBase)
      + UInt64(hop) * Usb4Registers.ringOptionsStride
    self.isTx = isTx
    self.descriptorsAddress = descriptorsAddress
  }

  var isFull: Bool { (head + 1) % ControlRing.size == tail }

  func descriptorAddress(_ index: Int) -> UInt64 {
    descriptorsAddress + UInt64(index * 16)
  }
}

/// What a completed control request carries.
public enum Usb4Completion: Equatable, Sendable {
  /// A read answered: the dwords of the space, first dword first.
  case readData(id: UInt16, route: Usb4Route, data: [UInt32])
  /// A write the router took.
  case written(id: UInt16, route: Usb4Route)
  /// The router or the link refused: the error and the port reporting it.
  case refused(id: UInt16, route: Usb4Route, error: Usb4ConfigError, port: UInt8)
  /// No answer inside the time limit after every retry; the request is dead.
  case timedOut(id: UInt16, route: Usb4Route)
}

/// A hot-plug event the control channel delivered.
public struct Usb4PlugEvent: Equatable, Sendable {
  public var route: Usb4Route
  public var port: UInt8
  public var unplug: Bool
}

public struct Usb4ServiceResult: Sendable {
  public var completions: [Usb4Completion] = []
  public var plugEvents: [Usb4PlugEvent] = []
  /// Frames dropped as malformed, corrupt or not matching anything.
  public var dropped = 0
}

/// What the control channel may carry in one configuration access.
public enum Usb4Limits {
  /// Dwords of one read or write (the wire field is six bits, the hardware
  /// caps at 60).
  public static let configDwords = 60
  /// Control frame bytes: three header dwords plus the data plus the CRC.
  public static let frameBytes = (3 + configDwords) * 4 + 4
  /// Retries of an unanswered request before it is given up.
  public static let retries = 3
}

/// The control channel of one USB4 host interface.
///
/// One request is on the wire per sequence number (four at most). Requests
/// are posted with `submitRead`/`submitWrite`; `service` — called on the
/// interface's interrupt and on polling — retires transmit frames, takes
/// receive frames apart, matches answers to their request and surfaces
/// hot-plug events. Time passes through the `now` argument of `service` in
/// microseconds on the driver's monotonic clock.
public final class Usb4ControlChannel {
  public let registers: any Usb4RegisterBlock
  public let memory: any UsbDmaMemory
  private var tx: ControlRing
  private var rx: ControlRing
  /// One DMA page of transmit frames and one of receive frames, sixteen
  /// frames of 256 bytes each.
  private let txFramesBase: UInt64
  private let rxFramesBase: UInt64
  private let txDescriptors: UInt64
  private let rxDescriptors: UInt64
  private var started = false

  struct Pending {
    let id: UInt16
    let packet: Usb4Packet
    let seq: UInt8
    var deadline: UInt64
    var retriesLeft: Int
    /// Frame slot the packet was last written to.
    var frameSlot: Int
  }

  /// Outstanding requests by their sequence number slot.
  private var pending: [UInt8: Pending] = [:]
  /// Sequence slots in the order the requests were queued: an error
  /// packet carries no sequence number, so it answers the oldest.
  private var pendingOrder: [UInt8] = []
  /// Request ids wait for a free sequence slot in order.
  private var waiting: [(id: UInt16, packet: Usb4Packet)] = []
  /// Plug-event acknowledgements waiting for a transmit frame. They are
  /// fire-and-forget: nothing answers them, so they must never enter the
  /// request machinery, whose sequence slots and retransmissions exist for
  /// packets that expect an answer.
  private var acknowledgements: [Usb4Packet] = []
  /// Events a waited-for configuration access saw but could not consume.
  /// They belong to the driver's next interrupt round, in their original
  /// order before anything the fabric raises later.
  private var deferredPlugEvents: [Usb4PlugEvent] = []
  private var nextId: UInt16 = 1
  private var nextSeq: UInt8 = 0
  /// Transmit frame slots in flight, by ring order.
  private var txSlotsInFlight: [Int: Int] = [:]  // ring index -> frame slot
  private var freeTxFrames: [Int] = Array(0..<16)
  /// Receive frames posted: frame slot per ring index.
  private var rxFramesPosted: [Int: Int] = [:]

  /// A request's time on the wire before a retry, microseconds.
  public var requestTimeLimitMicroseconds: UInt64 = 50_000

  public init?(registers: any Usb4RegisterBlock, memory: any UsbDmaMemory) {
    self.registers = registers
    self.memory = memory
    func allocate(_ bytes: Int) -> UInt64? {
      if case let .success(address) = memory.allocate(bytes: bytes) { return address }
      return nil
    }
    guard let txd = allocate(ControlRing.size * 16) else { return nil }
    guard let rxd = allocate(ControlRing.size * 16) else {
      memory.release(txd, bytes: ControlRing.size * 16)
      return nil
    }
    guard let txf = allocate(4096) else {
      memory.release(txd, bytes: ControlRing.size * 16)
      memory.release(rxd, bytes: ControlRing.size * 16)
      return nil
    }
    guard let rxf = allocate(4096) else {
      memory.release(txd, bytes: ControlRing.size * 16)
      memory.release(rxd, bytes: ControlRing.size * 16)
      memory.release(txf, bytes: 4096)
      return nil
    }
    txDescriptors = txd
    rxDescriptors = rxd
    txFramesBase = txf
    rxFramesBase = rxf
    tx = ControlRing(hop: 0, isTx: true, descriptorsAddress: txd)
    rx = ControlRing(hop: 0, isTx: false, descriptorsAddress: rxd)
  }

  deinit {
    memory.release(txDescriptors, bytes: ControlRing.size * 16)
    memory.release(rxDescriptors, bytes: ControlRing.size * 16)
    memory.release(txFramesBase, bytes: 4096)
    memory.release(rxFramesBase, bytes: 4096)
  }

  private func frameAddress(base: UInt64, slot: Int) -> UInt64 {
    base + UInt64(slot) * 256
  }

  /// Programs both rings and enables them. Called once when the driver
  /// starts; the interface is reset before this by the caller.
  public func start() throws(DriverError) {
    for ring in [tx, rx] {
      try writeRingEntry(ring)
      if ring.isTx {
        registers.write32(ring.optionsBase + 4, 0)
      } else {
        // Maximum frame size of the receive ring: anything longer is not
        // delivered. Raw mode ignores the EOF/SOF mask; the control channel
        // nevertheless programs the all-protocols mask the interface expects
        // there.
        registers.write32(ring.entryBase + 12, UInt32(ControlRing.size) | UInt32(256) << 16)
        registers.write32(ring.optionsBase + 4, 0xffff_ffff)
      }
      registers.write32(ring.optionsBase, Usb4Registers.ringEnable | Usb4Registers.ringRaw)
    }
    // Post every receive frame.
    for slot in 0..<16 {
      try postReceiveFrame(slot: slot)
    }
    started = true
  }

  /// Forgets every driver-side ring, frame and request fact after the
  /// interface lost power. The hardware this bookkeeping described is gone:
  /// no completion will ever arrive for what was on the wire, the frames it
  /// was using are free again, and the rings start empty when `start`
  /// programs the powered interface anew. Plug events a synchronous access
  /// deferred are dropped with the rest: a connection manager resuming from
  /// power loss re-reads the whole fabric rather than trusting what the old
  /// fabric last said.
  public func resetAfterPowerLoss() {
    pending = [:]
    pendingOrder = []
    waiting = []
    acknowledgements = []
    deferredPlugEvents = []
    txSlotsInFlight = [:]
    freeTxFrames = Array(0..<16)
    rxFramesPosted = [:]
    tx.head = 0
    tx.tail = 0
    rx.head = 0
    rx.tail = 0
    started = false
  }

  /// Stops both control rings and clears their register entries. After this
  /// the DMA memory the channel holds may be released: hardware is no longer
  /// told where any of it is. Requests still unanswered are abandoned with
  /// the driver instance, never replayed.
  public func stop() {
    guard started else { return }
    for ring in [tx, rx] {
      registers.write32(ring.optionsBase, 0)
      registers.write32(ring.entryBase + 0, 0)
      registers.write32(ring.entryBase + 4, 0)
      registers.write32(ring.entryBase + 8, 0)
      registers.write32(ring.entryBase + 12, 0)
    }
    started = false
  }

  private func writeRingEntry(_ ring: ControlRing) throws(DriverError) {
    let address = ring.descriptorsAddress
    registers.write32(ring.entryBase + 0, UInt32(truncatingIfNeeded: address))
    registers.write32(ring.entryBase + 4, UInt32(truncatingIfNeeded: address >> 32))
    registers.write32(ring.entryBase + 12, UInt32(ControlRing.size))
  }

  private func postReceiveFrame(slot: Int) throws(DriverError) {
    guard !rx.isFull else { return }
    let index = rx.head
    var rxRing = rx
    rxRing.head = (rxRing.head + 1) % ControlRing.size
    rx = rxRing
    let descriptor = RingDescriptor.makePosted(phys: frameAddress(base: rxFramesBase, slot: slot), length: 0, eof: 0, sof: 0)
    try descriptor.write(into: memory, at: rx.descriptorAddress(index))
    rxFramesPosted[index] = slot
    // The receive doorbell carries how far the driver has posted in the
    // low half of the index register (the high half is the interface's).
    registers.write32(rx.entryBase + 8, UInt32(rx.head))
  }

  // MARK: - Requests

  /// Queues a configuration-space read. The answer comes back through
  /// `service`. Length is in dwords, 1...60.
  @discardableResult
  public func submitRead(route: Usb4Route, port: UInt8, space: Usb4ConfigSpace, offset: Int, length: Int)
    -> Result<UInt16, DriverError>
  {
    guard length >= 1, length <= Usb4Limits.configDwords, offset >= 0, offset + length <= 0x2000,
      port < 64
    else { return .failure(.invalidRequest("out of range")) }
    return enqueue(
      .readRequest(
        route: route, port: port, space: space, offset: offset, length: length, seq: 0))
  }

  /// Queues a configuration-space write of whole dwords.
  @discardableResult
  public func submitWrite(route: Usb4Route, port: UInt8, space: Usb4ConfigSpace, offset: Int, data: [UInt32])
    -> Result<UInt16, DriverError>
  {
    guard !data.isEmpty, data.count <= Usb4Limits.configDwords, offset >= 0,
      offset + data.count <= 0x2000, port < 64
    else { return .failure(.invalidRequest("out of range")) }
    return enqueue(
      .writeRequest(
        route: route, port: port, space: space, offset: offset, length: data.count, seq: 0,
        data: data))
  }

  private func enqueue(_ packet: Usb4Packet) -> Result<UInt16, DriverError> {
    guard started else { return .failure(.invalidRequest("channel is not started")) }
    guard waiting.count + pending.count < 256 else { return .failure(.outOfMemory) }
    let id = nextId
    nextId = nextId &+ 1
    if nextId == 0 { nextId = 1 }
    waiting.append((id, packet))
    return .success(id)
  }

  /// Encodes a packet into big-endian bytes plus its CRC.
  static func encode(type: Usb4PacketType, packet: Usb4Packet) -> [UInt8] {
    var bytes = beBytes(packet.words)
    var crcBytes = [UInt8]()
    let crc = Crc32c.checksum(bytes)
    crcBytes.append(UInt8(truncatingIfNeeded: crc >> 24))
    crcBytes.append(UInt8(truncatingIfNeeded: crc >> 16))
    crcBytes.append(UInt8(truncatingIfNeeded: crc >> 8))
    crcBytes.append(UInt8(truncatingIfNeeded: crc))
    bytes.append(contentsOf: crcBytes)
    return bytes
  }

  /// Returns false when nothing was sent (no frame or no ring entry).
  @discardableResult
  private func transmit(_ item: Pending) throws(DriverError) -> Bool {
    guard let slot = freeTxFrames.first, !tx.isFull else { return false }
    freeTxFrames.removeFirst()
    let type: Usb4PacketType
    var packet = item.packet
    switch packet {
    case let .readRequest(route, port, space, offset, length, _):
      packet = .readRequest(
        route: route, port: port, space: space, offset: offset, length: length, seq: item.seq)
      type = .read
    case let .writeRequest(route, port, space, offset, length, _, data):
      packet = .writeRequest(
        route: route, port: port, space: space, offset: offset, length: length, seq: item.seq,
        data: data)
      type = .write
    case .reset: type = .reset
    case .error: type = .error
    case .plugEvent: type = .event
    case let .other(rawType, _): type = Usb4PacketType(rawValue: rawType) ?? .override
    }
    let bytes = Self.encode(type: type, packet: packet)
    guard bytes.count <= 256 else {
      freeTxFrames.append(slot)
      return false
    }
    let frame = frameAddress(base: txFramesBase, slot: slot)
    try memory.write(frame, bytes).get()
    let index = tx.head
    let descriptor = RingDescriptor.makePosted(
      phys: frame, length: bytes.count, eof: type.rawValue, sof: type.rawValue)
    try descriptor.write(into: memory, at: tx.descriptorAddress(index))
    txSlotsInFlight[index] = slot
    tx.head = (tx.head + 1) % ControlRing.size
    registers.write32(tx.entryBase + 8, UInt32(tx.head) << 16)
    return true
  }

  // MARK: - Service

  /// Drives the channel: moves queued requests onto the wire, retires
  /// transmits, takes receive frames apart and matches them, retransmits
  /// or expires what ran out of time. `now` is microseconds on the
  /// driver's monotonic clock.
  @discardableResult
  public func service(now: UInt64) -> Usb4ServiceResult {
    var result = Usb4ServiceResult()
    guard started else { return result }
    result.plugEvents = deferredPlugEvents
    deferredPlugEvents.removeAll()

    // Move waiting requests into free sequence slots.
    while !waiting.isEmpty, pending.count < 4 {
      var seq = nextSeq
      var guardCount = 0
      while pending[seq] != nil, guardCount < 4 {
        seq = (seq + 1) & 3
        guardCount += 1
      }
      guard pending[seq] == nil else { break }
      let (id, packet) = waiting.removeFirst()
      nextSeq = (seq + 1) & 3
      pending[seq] = Pending(
        id: id, packet: packet, seq: seq, deadline: now &+ requestTimeLimitMicroseconds,
        retriesLeft: Usb4Limits.retries, frameSlot: -1)
      pendingOrder.append(seq)
    }
    pumpTransmit()
    pumpAcknowledgements()

    retireTransmitted()
    result.dropped += receive(into: &result, now: now)
    expireRequests(now: now, into: &result)
    pumpTransmit()
    return result
  }

  /// Returns events a synchronous configuration access observed to the
  /// channel's pending event stream. The access could not act on them; the
  /// connection manager must still see them once, ahead of later events.
  func deferPlugEvents(_ events: [Usb4PlugEvent]) {
    deferredPlugEvents.append(contentsOf: events)
  }

  /// Writes every pending request that has not reached the wire yet into a
  /// transmit frame, while frames and ring entries last.
  private func pumpTransmit() {
    for (seq, item) in pending where item.frameSlot == -1 {
      do {
        if try transmit(item) { pending[seq]?.frameSlot = 0 }
      } catch {
        pending[seq] = nil
        pendingOrder.removeAll { $0 == seq }
      }
    }
  }

  private func packetRoute(_ packet: Usb4Packet) -> Usb4Route {
    switch packet {
    case let .readRequest(route, _, _, _, _, _): return route
    case let .writeRequest(route, _, _, _, _, _, _): return route
    case let .error(route, _, _, _): return route
    case let .plugEvent(route, _, _): return route
    case let .reset(route): return route
    case .other: return .host
    }
  }

  /// Frees the frames of transmits the interface has consumed.
  private func retireTransmitted() {
    var progressed = true
    while progressed, tx.tail != tx.head {
      progressed = false
      guard let bytes = try? memory.read(tx.descriptorAddress(tx.tail), count: 16).get() else {
        return
      }
      let descriptor = RingDescriptor(bytes: bytes, at: 0)
      guard descriptor.flags & RingDescFlags.completed != 0 else { return }
      if let slot = txSlotsInFlight.removeValue(forKey: tx.tail) {
        freeTxFrames.append(slot)
        freeTxFrames.sort()
      }
      tx.tail = (tx.tail + 1) % ControlRing.size
      progressed = true
    }
  }

  /// Takes apart every completed receive frame. Returns the drop count.
  private func receive(into result: inout Usb4ServiceResult, now: UInt64) -> Int {
    var dropped = 0
    while rx.tail != rx.head {
      guard let bytes = try? memory.read(rx.descriptorAddress(rx.tail), count: 16).get() else {
        return dropped
      }
      let descriptor = RingDescriptor(bytes: bytes, at: 0)
      guard descriptor.flags & RingDescFlags.completed != 0 else { return dropped }
      let ringIndex = rx.tail
      rx.tail = (rx.tail + 1) % ControlRing.size
      guard let slot = rxFramesPosted.removeValue(forKey: ringIndex) else {
        dropped += 1
        continue
      }
      handleFrame(descriptor: descriptor, slot: slot, into: &result, dropped: &dropped)
      try? postReceiveFrame(slot: slot)
    }
    return dropped
  }

  private func handleFrame(
    descriptor: RingDescriptor, slot: Int, into result: inout Usb4ServiceResult, dropped: inout Int
  ) {
    let length = descriptor.length
    // A frame is dword-aligned, at least a header plus the CRC, at most
    // the frame size, and its two type fields agree.
    guard length >= 8, length <= Usb4Limits.frameBytes, length % 4 == 0,
      descriptor.eof == descriptor.sof, length <= 256
    else {
      dropped += 1
      return
    }
    guard let bytes = try? memory.read(frameAddress(base: rxFramesBase, slot: slot), count: length).get()
    else {
      dropped += 1
      return
    }
    let payload = Array(bytes.dropLast(4))
    guard Crc32c.checksum(payload) == be32(bytes, bytes.count - 4) else {
      dropped += 1
      return
    }
    let words = beWords(payload, count: payload.count / 4)
    guard let packet = Usb4Packet.decode(type: descriptor.eof, words: words) else {
      dropped += 1
      return
    }
    switch packet {
    case let .plugEvent(route, port, unplug):
      // Plug events are acknowledged so the router sends the next one.
      acknowledgePlug(route: route, port: port, unplug: unplug)
      result.plugEvents.append(Usb4PlugEvent(route: route, port: port, unplug: unplug))
    case let .writeRequest(route, port, space, offset, _, seq, data):
      match(
        route: route, port: port, space: space, offset: offset, seq: seq, into: &result
      ) { item in
        .readData(id: item.id, route: route, data: data)
      }
    case let .readRequest(route, port, space, offset, _, seq):
      match(
        route: route, port: port, space: space, offset: offset, seq: seq, into: &result
      ) { item in
        .written(id: item.id, route: route)
      }
    case let .error(route, error, port, _):
      // An error carries no sequence number: it answers the oldest
      // request still on the wire, whatever it was.
      if let seq = pendingOrder.first, let item = pending[seq] {
        pending[seq] = nil
        pendingOrder.removeFirst()
        result.completions.append(.refused(id: item.id, route: route, error: error, port: port))
      }
    default:
      break
    }
  }

  private func match(
    route: Usb4Route, port: UInt8, space: Usb4ConfigSpace, offset: Int, seq: UInt8,
    into result: inout Usb4ServiceResult, completion: (Pending) -> Usb4Completion
  ) {
    guard let item = pending[seq] else { return }
    let matches: Bool
    switch item.packet {
    case let .readRequest(r, p, s, o, _, _):
      // A read is answered by write-shaped packets.
      matches = r == route && p == port && s == space && o == offset
    case let .writeRequest(r, p, s, o, _, _, _):
      matches = r == route && p == port && s == space && o == offset
    default:
      matches = false
    }
    guard matches else { return }
    pending[seq] = nil
    pendingOrder.removeAll { $0 == seq }
    result.completions.append(completion(item))
  }

  /// Tells the router the plug event was seen (a shaped error packet).
  /// The ack is queued apart from the requests: it is transmitted once
  /// and forgotten, since a router never answers an acknowledgement, and
  /// one unacknowledged event per port is all the fabric raises, which
  /// bounds the queue by the fabric's size.
  private func acknowledgePlug(route: Usb4Route, port: UInt8, unplug: Bool) {
    let ack = Usb4Packet.error(
      route: route, error: .ackPlugEvent, port: port, pg: unplug ? 3 : 2)
    if acknowledgements.count < 256 {
      acknowledgements.append(ack)
    }
  }

  /// Transmits queued acknowledgements into whatever frames the requests
  /// leave, first come first served. An acknowledgement that does not fit
  /// this round waits for the next; it is never retransmitted and never
  /// expires, because it expects no answer.
  private func pumpAcknowledgements() {
    while !acknowledgements.isEmpty {
      guard let first = acknowledgements.first else { return }
      let item = Pending(
        id: 0, packet: first, seq: 0, deadline: 0, retriesLeft: 0, frameSlot: -1)
      guard let sent = try? transmit(item), sent else { return }
      acknowledgements.removeFirst()
    }
  }

  private func expireRequests(now: UInt64, into result: inout Usb4ServiceResult) {
    for (seq, item) in pending {
      guard now &- item.deadline < (1 << 62) else { continue }
      var item = item
      if item.retriesLeft > 0 {
        item.retriesLeft -= 1
        item.deadline = now &+ requestTimeLimitMicroseconds
        item.frameSlot = -1
        pending[seq] = item
      } else {
        pending[seq] = nil
        pendingOrder.removeAll { $0 == seq }
        result.completions.append(.timedOut(id: item.id, route: packetRoute(item.packet)))
      }
    }
  }
}
