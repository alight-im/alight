import FuzzCore
import TVMM

/// Malformed-input harness for the socket switch behind tvmm's
/// virtio-vsock device (Tarwin sections 24.3 and 25.2, decisions VM-016
/// and VM-054). `TvmmVsockSwitch` joins a guest's stream connections to
/// host streams, and neither end is sound: the guest sends any packet the
/// device model lets through, in any order, with any credit, and the host
/// streams stand, are refused, take part of what they are given, fail and
/// end. The harness plays both. As the host (`VsockWorld`) it judges every
/// stream the switch asks for and every byte it sends against what the
/// guest sent; as the guest it judges every packet it is given against
/// the connections it has, the credit it granted and what the host's
/// streams supplied.
///
/// Input layout: byte 0 shapes the switch and the host, then a script of
/// operations, one opcode byte each followed by its fields: raw packets,
/// packets placed on a connection with chosen credit, host streams
/// changing state and being reported ready, packets taken into buffers of
/// several sizes, the host offering a stream to a guest port, the
/// device's reset, the transport reset and its event.
public enum TvmmVsockFuzz: FuzzTarget {
  public static let name = "tvmm-vsock"
  public static let surface = "tvmm-hostile-guest-sockets"
  public static let maximumInputBytes = 256
  public static let failureVocabulary = [
    "sound-configuration-refused", "used-unknown-stream", "used-foreign-stream",
    "used-closed-stream", "connected-without-request", "connected-twice-for-one-packet",
    "connection-limit-exceeded", "sent-before-connect-stood", "sent-after-finish",
    "held-beyond-receive-limit", "stream-bytes-never-sent", "stream-bytes-differ",
    "read-before-connect-stood", "read-after-end", "read-twice-for-one-packet",
    "read-past-buffer", "read-outside-receive", "read-beyond-credit",
    "read-after-guest-stopped-receiving", "finished-twice", "finished-before-guest",
    "finish-before-last-byte", "closed-twice", "established-without-answer",
    "established-port-differs", "connection-packet-held", "violation-kept-connection",
    "guest-reset-kept-stream", "established-not-told", "transmit-held-without-cause",
    "held-packet-connected", "sound-connection-refused", "connection-count-differs",
    "pending-connect-not-watched", "held-bytes-not-watched", "read-bytes-not-delivered",
    "packet-without-notice", "packet-longer-than-asked", "packet-malformed",
    "reset-nobody-owed", "held-transmit-never-resumed", "packet-from-foreign-address",
    "request-nobody-made", "packet-without-connection", "buffer-differs-from-limit",
    "forwarded-differs-from-taken", "answer-nobody-asked", "answered-before-connect-stood",
    "shutdown-before-host-end", "shutdown-twice", "host-bytes-differ", "data-before-connected",
    "data-after-guest-stopped-receiving", "credit-exceeded", "sound-open-refused",
    "stream-joined-twice", "reset-kept-stream", "reset-kept-packet", "reset-kept-event",
    "event-without-notice", "event-nobody-owed", "event-differs", "event-never-given",
    "unbounded-packets", "connect-stood-without-answer", "refused-stream-kept",
    "request-never-sent", "host-bytes-not-delivered", "host-end-not-told",
    "sound-data-not-delivered", "guest-end-not-told", "closed-connection-kept",
    "credit-request-not-answered", "reset-never-sent", "connected-as-other-kind",
    "stream-used-as-other-kind", "stream-message-differs", "message-read-before-last-ended",
    "message-beyond-guest-buffer", "long-message-kept-connection", "message-end-misplaced",
    "unnegotiated-kind-sent", "unaccepted-kind-opened",
  ]

  public static func evaluate(_ input: [UInt8]) -> FuzzEvaluation {
    var bytes = FuzzBytes(input)
    let shape = bytes.u8()
    guard let session = VsockSession(shape: shape) else {
      var refused = FuzzEvaluation(outcome: "refused")
      refused.fail("sound-configuration-refused")
      return refused
    }
    var operations = 0
    while bytes.remaining > 0, operations < 64 {
      operations += 1
      session.step(&bytes)
    }
    session.quiesce()
    return session.world.evaluation
  }
}

final class VsockSession {
  static let guestPorts: [UInt32] = [1000, 1001, 5000, 0xffff_ffff]
  /// Host ports a packet can name; 3 to 5 are the ports of the requests
  /// the guest has been sent, in the order it saw them.
  static let hostPorts: [UInt32] = [22, 80, 7, 9, 9, 9, 443, 0]
  static let operations: [UInt64] = [1, 2, 3, 4, 5, 6, 7, 5]
  static let lengths = [0, 1, 16, 100, 1000, 4096, 4097, 16385]
  static let buffers: [UInt64] = [16384, 0, 1, 0xffff_ffff]
  static let rooms = [65580, 44, 45, 64, 4140, 43, 0, 1 << 20]
  static let amounts = [1, 10, 100, 1000, 5000, 16384, 44, 0]
  static let capacities = [0, 1, 100, 4096, Int.max, 16, 1000, 0]

  let world: VsockWorld
  let engine: TvmmVsockSwitch
  let configuration: TvmmVsockConfiguration
  let seqpacket: Bool
  var guest: UInt64 { configuration.guestCid }

  var links: [VsockKey: VsockStream] = [:]
  /// Streams the host offered whose request the guest has not seen.
  var unresolved: [VsockStream] = []
  var owed: [VsockOwed] = []
  var optional: [VsockOwed] = []
  var seenPorts: [UInt32] = []
  /// The switch said it had nothing for the guest.
  var idle = false
  var heldTransmit = false
  var eventOwed = false
  var sent = 0

  init?(shape: UInt8) {
    var configuration = TvmmVsockConfiguration(guestCid: shape & 128 != 0 ? 0x1234_5678 : 3)
    if shape & 1 != 0 { configuration.connectionLimit = 2 }
    if shape & 2 != 0 { configuration.strayLimit = 2 }
    configuration.receiveLimit = shape & 4 != 0 ? 4096 : 16384
    self.configuration = configuration
    seqpacket = shape & 32 != 0
    world = VsockWorld(configuration: configuration)
    world.standAtOnce = shape & 8 != 0
    world.capacityAtFirst = shape & 16 != 0 ? 0 : Int.max
    if shape & 64 != 0 { world.hostLimit = 2 }
    guard let engine = TvmmVsockSwitch(configuration: configuration, streams: world) else {
      return nil
    }
    self.engine = engine
    // What the device model tells the switch of the features the guest
    // accepted (`VsockHost.guestAccepted`, decision VM-059).
    engine.guestTakesMessages = seqpacket
    world.live = { [unowned self] in self.links.count + self.unresolved.count }
    engine.onDeliverable = { [unowned world] in world.notified = true }
    engine.onTransmittable = { [unowned world] in world.transmittable = true }
    engine.onEvent = { [unowned world] in world.eventNoticed = true }
  }

  var live: Int { links.count + unresolved.count }

  func hostPort(_ index: Int) -> UInt32 {
    if (3...5).contains(index), index - 3 < seenPorts.count { return seenPorts[index - 3] }
    return Self.hostPorts[index]
  }

  // MARK: The script

  func step(_ bytes: inout FuzzBytes) {
    switch bytes.u8() % 9 {
    case 0:
      let count = Int(bytes.u8())
      let mode = bytes.u8()
      var packet = bytes.take(count)
      if mode & 1 != 0 {
        // The envelope a device passes, around whatever the script wrote.
        while packet.count < VsockFields.header { packet.append(0) }
        var writer = FuzzWriter()
        writer.bytes = packet
        writer.put(guest, at: 0, width: 8)
        writer.put(2, at: 8, width: 8)
        writer.put(UInt64(packet.count - VsockFields.header), at: 24, width: 4)
        if mode & 2 != 0 { writer.put(1, at: 28, width: 2) }
        packet = writer.bytes
      }
      offer(packet)
    case 1:
      let a = bytes.u8()
      let b = bytes.u8()
      let c = bytes.u8()
      let key = VsockKey(
        guestPort: Self.guestPorts[Int(a & 3)], hostPort: hostPort(Int(a >> 2 & 7)))
      let operation = Self.operations[Int(a >> 5)]
      let link = links[key]
      var forwarded: UInt64
      switch b >> 2 & 3 {
      case 0: forwarded = link?.sentToGuest ?? 0
      case 1: forwarded = link?.guestForwarded ?? 0
      case 2: forwarded = (link?.sentToGuest ?? 0) + 1
      default: forwarded = (link?.guestForwarded ?? 0) &- 1
      }
      if c & 0x40 != 0 { forwarded = UInt64(bytes.u32()) }
      var payload: [UInt8] = []
      if operation == 5 {
        for _ in 0..<Self.lengths[Int(b >> 4 & 7)] {
          payload.append(UInt8(truncatingIfNeeded: sent &* 13 &+ 5))
          sent += 1
        }
      }
      offer(
        VsockFields.encode(
          source: c & 0x20 != 0 ? 2 : guest,
          destination: c & 0x10 != 0 ? guest : c & 8 != 0 ? 5 : 2,
          sourcePort: key.guestPort, destinationPort: key.hostPort, type: c & 4 != 0 ? 2 : 1,
          operation: operation,
          flags: operation == 4 || (operation == 5 && c & 4 != 0) ? UInt64(c & 3) : 0,
          buffer: Self.buffers[Int(b & 3)], forwarded: forwarded & 0xffff_ffff,
          payload: payload))
    case 2:
      let slot = Int(bytes.u8())
      let what = bytes.u8()
      guard !world.order.isEmpty else { return }
      let stream = world.order[slot % world.order.count]
      let argument = Int(what >> 3 & 7)
      world.evaluation.edge("host:\(what & 7)")
      world.evaluation.edge(
        "host:\(what & 7):\(stream.closed ? "closed" : "\(stream.state):\(stream.phase)")")
      switch what & 7 {
      case 0: if stream.state == .pending { stream.state = .connected }
      case 1: if stream.state == .pending { stream.state = .refused }
      case 2: stream.capacity = Self.capacities[argument]
      case 3:
        let amount = Self.amounts[argument]
        if !stream.ended, !stream.messages || amount > 0 {
          stream.supplied += amount
          // Of a stream of messages: one message.
          if stream.messages { stream.hostMessages.append(amount) }
        }
      case 4: stream.ended = true
      case 5: stream.readFails = true
      case 6: stream.sendFails = true
      default:
        stream.brokenRead = true
        stream.ambiguous = true
      }
    case 3:
      let how = bytes.u8()
      _ = drain(Int(how & 7) + 1, room: Self.rooms[Int(how >> 3 & 7)])
    case 4:
      let how = bytes.u8()
      let guestPort = Self.guestPorts[Int(how & 3)]
      if how & 0x80 != 0, let taken = world.order.last(where: { $0.ours && !$0.closed }) {
        // A stream the switch already has cannot be joined again.
        world.evaluation.require(
          !engine.open(guestPort: guestPort, stream: taken.id, messages: how & 0x40 != 0),
          "stream-joined-twice")
        world.evaluation.edge("open:again")
      } else {
        let stream = world.make(hostHeld: true)
        stream.guestPort = guestPort
        stream.messages = how & 0x40 != 0
        let room = live < configuration.connectionLimit
        let resets = owed.count + optional.count
        // A guest that did not accept connections of messages is offered
        // none: the stream stays the caller's.
        let accepted = !stream.messages || seqpacket
        if engine.open(guestPort: guestPort, stream: stream.id, messages: stream.messages) {
          world.evaluation.require(room, "connection-limit-exceeded")
          world.evaluation.require(accepted, "unaccepted-kind-opened")
          unresolved.append(stream)
          world.evaluation.edge("open:true")
        } else {
          world.evaluation.require(
            !accepted || !room || resets >= configuration.strayLimit, "sound-open-refused")
          stream.ours = false
          world.evaluation.edge(accepted ? "open:false" : "open:unaccepted")
        }
      }
    case 5:
      engine.reset()
      afterReset()
      world.evaluation.require(engine.receiveEvent() == .wait, "reset-kept-event")
      world.evaluation.edge("reset")
    case 6:
      world.eventNoticed = false
      engine.transportReset()
      afterReset()
      world.evaluation.require(world.eventNoticed, "event-without-notice")
      eventOwed = true
      world.evaluation.edge("transport-reset")
    case 7:
      switch engine.receiveEvent() {
      case .event(let identifier):
        world.evaluation.require(eventOwed, "event-nobody-owed")
        world.evaluation.require(
          identifier == VirtioVsock.transportResetEvent, "event-differs")
        eventOwed = false
        world.evaluation.edge("event")
      case .wait:
        world.evaluation.require(!eventOwed, "event-never-given")
      }
    default:
      let slot = Int(bytes.u8())
      let ready = bytes.u8()
      guard !world.order.isEmpty else { return }
      let stream = world.order[slot % world.order.count]
      // The host says what it likes, of streams the switch never had or
      // has closed as well.
      if stream.ours, !stream.closed { stream.watching = nil }
      engine.streamReady(
        stream.id, readable: ready & 1 != 0, writable: ready & 2 != 0, failed: ready & 4 != 0)
      world.evaluation.edge("ready:\(ready & 7)")
      world.evaluation.edge(
        "ready:\(ready & 7):\(stream.closed ? "closed" : stream.ours ? "\(stream.phase)" : "never")")
    }
    sweep()
    invariants()
  }

  private func afterReset() {
    for stream in world.order where stream.ours {
      world.evaluation.require(stream.closed, "reset-kept-stream")
    }
    links.removeAll()
    unresolved.removeAll()
    owed.removeAll()
    optional.removeAll()
    heldTransmit = false
    eventOwed = false
    world.receiving = Self.rooms[0]
    world.evaluation.require(
      engine.receivePacket(maximumBytes: Self.rooms[0]) == .wait, "reset-kept-packet")
    world.receiving = nil
    idle = true
    world.notified = false
  }

  // MARK: The guest's packets

  /// Hand the switch a packet as the device would: only one that is whole,
  /// from the guest's address and of a negotiated type gets that far.
  func offer(_ bytes: [UInt8]) {
    guard
      VsockFields.sound(
        bytes, guest: guest, fromGuest: true, seqpacket: seqpacket,
        limit: Int(DeviceIoLimit.bytes)),
      let packet = VsockFields(bytes)
    else {
      world.evaluation.edge("guest:filtered")
      return
    }
    let key = VsockKey(guestPort: packet.sourcePort, hostPort: packet.destinationPort)
    let ours = packet.destination == 2
    let link = ours ? links[key] : nil
    // The guest cannot know the port of a request it has not been sent;
    // one that names a port nothing else explains may have guessed it.
    let guess =
      ours && link == nil && !Self.hostPorts.contains(key.hostPort)
      && unresolved.contains { $0.guestPort == key.guestPort }
    world.expectingConnect =
      ours && link == nil && packet.operation == 1 ? (key.hostPort, packet.type == 2) : nil
    world.connectAsked = 0
    world.connectedNow = nil
    world.accepting = nil

    var doomed = false
    var answering = false
    if let link {
      let advance = (packet.forwarded &- link.guestForwarded) & 0xffff_ffff
      // A packet of the other kind is not the connection's.
      let honest = advance <= link.outstanding && packet.type == link.type
      let early = !link.hostHeld && !link.responseSeen
      if link.ambiguous {
        if packet.operation == 5 { link.guestSent(packet.payload, flags: packet.flags) }
        world.evaluation.edge("guest:\(packet.operation):unjudged")
      } else if packet.operation == 3 {
        link.guestReset = true
        // Whether a reset with a false count is answered is not said.
        if !honest { link.ambiguous = true }
        world.evaluation.edge("guest:3:\(honest)")
      } else if early {
        // Sent before the answer was read: the switch may or may not
        // have the stream connected by now.
        link.ambiguous = true
        if packet.operation == 5 { link.guestSent(packet.payload, flags: packet.flags) }
        world.evaluation.edge("guest:\(packet.operation):early")
      } else {
        if !honest {
          doomed = true
        } else {
          switch packet.operation {
          case 2:
            if link.phase == .requested {
              link.phase = .open
              world.accepting = link
              answering = true
            } else {
              doomed = true
            }
          case 4:
            if link.phase == .open { link.shut |= packet.flags } else { doomed = true }
          case 5:
            if link.phase == .open, link.shut & 2 == 0,
              packet.payload.count <= Int(configuration.receiveLimit) - link.held
            {
              link.guestSent(packet.payload, flags: packet.flags)
            } else {
              doomed = true
            }
          case 6, 7:
            if link.phase == .open {
              if packet.operation == 7 { link.creditOwed = true }
            } else {
              doomed = true
            }
          default:
            doomed = true
          }
        }
        if !doomed {
          link.guestForwarded = packet.forwarded
          link.guestBuffer = packet.buffer
        }
        world.evaluation.edge("guest:\(packet.operation):\(doomed ? "refused" : "sound")")
        world.evaluation.edge(
          "guest:\(packet.operation):\(link.hostHeld):\(link.phase):\(link.shut):\(doomed):\(link.type):\(packet.flags)")
      }
    }

    if guess {
      for stream in unresolved where stream.guestPort == key.guestPort {
        stream.ambiguous = true
      }
    }
    let resets = owed.count + optional.count
    let room = live < configuration.connectionLimit
    let answer = engine.transmitPacket(bytes)

    if let link {
      world.evaluation.require(answer == .completed, "connection-packet-held")
      if doomed { world.evaluation.require(link.closed, "violation-kept-connection") }
      if link.guestReset { world.evaluation.require(link.closed, "guest-reset-kept-stream") }
      if answering {
        world.evaluation.require(link.establishedTold, "established-not-told")
      }
    } else if guess {
      optional.append(
        VsockOwed(source: 2, hostPort: key.hostPort, guestPort: key.guestPort, type: nil))
      world.evaluation.edge("guest:guess")
    } else if packet.operation == 3 {
      world.evaluation.edge("guest:stray-reset")
    } else if answer == .wait {
      world.evaluation.require(
        resets >= configuration.strayLimit, "transmit-held-without-cause")
      world.evaluation.require(world.connectAsked == 0, "held-packet-connected")
      heldTransmit = true
      world.transmittable = false
      world.evaluation.edge("transmit:wait")
    } else if let made = world.connectedNow {
      made.guestPort = key.guestPort
      made.hostPort = key.hostPort
      made.guestBuffer = packet.buffer
      links[key] = made
      // Nothing was sent that a request could acknowledge.
      if packet.forwarded != 0 {
        world.evaluation.require(made.closed, "violation-kept-connection")
      }
      world.evaluation.edge("guest:request")
    } else {
      if world.expectingConnect != nil, room {
        world.evaluation.require(world.connectAsked == 1, "sound-connection-refused")
      }
      owed.append(
        VsockOwed(
          source: packet.destination, hostPort: key.hostPort, guestPort: key.guestPort,
          type: packet.type))
      world.evaluation.edge("guest:stray")
    }
    world.expectingConnect = nil
    world.accepting = nil
  }

  /// Connections whose stream the switch closed are gone, and the guest
  /// is owed a reset for each it did not reset itself.
  func sweep() {
    for (key, stream) in links where stream.closed {
      links[key] = nil
      let reset = VsockOwed(
        source: 2, hostPort: key.hostPort, guestPort: key.guestPort, type: stream.type)
      if stream.ambiguous {
        optional.append(reset)
      } else if !stream.guestReset {
        owed.append(reset)
      }
    }
    for stream in unresolved where stream.closed {
      let reset = VsockOwed(
        source: 2, hostPort: nil, guestPort: stream.guestPort, type: stream.type)
      if stream.ambiguous { optional.append(reset) } else { owed.append(reset) }
    }
    unresolved.removeAll { $0.closed }
  }

  func invariants() {
    world.evaluation.require(engine.connectionCount == live, "connection-count-differs")
    for stream in links.values where !stream.ambiguous {
      if !stream.hostHeld, stream.state == .pending {
        world.evaluation.require(stream.watching?.1 == true, "pending-connect-not-watched")
      }
      if stream.phase == .open, stream.stuck {
        world.evaluation.require(stream.watching?.1 == true, "held-bytes-not-watched")
      }
    }
  }

  // MARK: What the guest is given

  /// Take up to `count` packets into buffers of `room` bytes; how many came.
  func drain(_ count: Int, room: Int) -> Int {
    var taken = 0
    for _ in 0..<count {
      let wasIdle = idle
      let noticed = world.notified
      world.notified = false
      world.receiving = room
      world.lastRead = nil
      world.messageRead = nil
      let answer = engine.receivePacket(maximumBytes: room)
      world.receiving = nil
      for stream in world.order where stream.tooLong {
        world.evaluation.require(stream.closed, "long-message-kept-connection")
      }
      sweep()
      switch answer {
      case .wait:
        world.evaluation.require(world.lastRead == nil, "read-bytes-not-delivered")
        if room > VsockFields.header {
          idle = true
        } else {
          world.notified = world.notified || noticed
        }
        return taken
      case .packet(let packet):
        if wasIdle { world.evaluation.require(noticed, "packet-without-notice") }
        idle = false
        taken += 1
        judge(packet, room: room)
      }
    }
    return taken
  }

  private func judge(_ bytes: [UInt8], room: Int) {
    world.evaluation.require(bytes.count <= room, "packet-longer-than-asked")
    guard
      VsockFields.sound(
        bytes, guest: guest, fromGuest: false, seqpacket: true, limit: Int(DeviceIoLimit.bytes)),
      let packet = VsockFields(bytes)
    else {
      world.evaluation.fail("packet-malformed")
      return
    }
    // A kind of socket the guest did not negotiate: its device refuses the
    // packet. Only a host that offered such a stream brings one.
    if packet.type == 2 { world.evaluation.require(seqpacket, "unnegotiated-kind-sent") }
    world.evaluation.edge("packet:\(packet.operation)")
    world.evaluation.edge("packet:\(packet.operation):room:\(room):live:\(min(live, 3))")
    if packet.operation != 5 {
      world.evaluation.require(world.lastRead == nil, "read-bytes-not-delivered")
    }
    if packet.operation == 3 {
      // A reset that names its connection settles that one before one
      // owed to a request the guest never saw, whose port it cannot know.
      func matches(_ reset: VsockOwed, exactly: Bool) -> Bool {
        reset.source == packet.source && reset.guestPort == packet.destinationPort
          && (exactly ? reset.hostPort == packet.sourcePort : reset.hostPort == nil)
          && (reset.type == nil || reset.type == packet.type)
      }
      if let index = owed.firstIndex(where: { matches($0, exactly: true) }) {
        owed.remove(at: index)
      } else if let index = optional.firstIndex(where: { matches($0, exactly: true) }) {
        optional.remove(at: index)
      } else if let index = owed.firstIndex(where: { matches($0, exactly: false) }) {
        owed.remove(at: index)
      } else if let index = optional.firstIndex(where: { matches($0, exactly: false) }) {
        optional.remove(at: index)
      } else {
        world.evaluation.fail("reset-nobody-owed")
      }
      if heldTransmit {
        world.evaluation.require(world.transmittable, "held-transmit-never-resumed")
        heldTransmit = false
      }
      return
    }
    world.evaluation.require(packet.source == 2, "packet-from-foreign-address")
    let key = VsockKey(guestPort: packet.destinationPort, hostPort: packet.sourcePort)
    var found = links[key]
    if packet.operation == 1 {
      guard found == nil,
        let index = unresolved.firstIndex(where: {
          $0.guestPort == key.guestPort && $0.type == packet.type
        })
      else {
        world.evaluation.fail("request-nobody-made")
        return
      }
      let stream = unresolved.remove(at: index)
      stream.hostPort = key.hostPort
      links[key] = stream
      seenPorts.append(key.hostPort)
      found = stream
    }
    guard let stream = found else {
      world.evaluation.fail("packet-without-connection")
      return
    }
    world.evaluation.require(packet.type == stream.type, "packet-from-foreign-address")
    world.evaluation.require(
      packet.buffer == configuration.receiveLimit, "buffer-differs-from-limit")
    if !(stream.messages && stream.ambiguous) {
      world.evaluation.require(
        packet.forwarded == UInt64(stream.passed) & 0xffff_ffff, "forwarded-differs-from-taken")
    }
    stream.creditOwed = false
    switch packet.operation {
    case 2:
      world.evaluation.require(!stream.hostHeld && !stream.responseSeen, "answer-nobody-asked")
      world.evaluation.require(stream.state == .connected, "answered-before-connect-stood")
      stream.responseSeen = true
      stream.phase = .open
    case 4:
      world.evaluation.require(
        packet.flags == 2 && stream.ended && stream.read == stream.supplied
          && stream.inflightAt == stream.inflight.count,
        "shutdown-before-host-end")
      world.evaluation.require(!stream.shutdownTold, "shutdown-twice")
      stream.shutdownTold = true
    case 5:
      if stream.messages {
        // The next bytes of the message being given, its last packet marked.
        let end = stream.inflightAt + packet.payload.count
        if !packet.payload.isEmpty, end <= stream.inflight.count,
          packet.payload.elementsEqual(stream.inflight[stream.inflightAt..<end])
        {
          stream.inflightAt = end
          world.evaluation.require(
            (packet.flags & 1 != 0) == (end == stream.inflight.count), "message-end-misplaced")
        } else {
          world.evaluation.fail("host-bytes-differ")
        }
      } else if let read = world.lastRead, read.stream === stream, read.bytes == packet.payload {
      } else {
        world.evaluation.fail("host-bytes-differ")
      }
      if !stream.ambiguous {
        world.evaluation.require(stream.phase == .open, "data-before-connected")
        world.evaluation.require(stream.shut & 1 == 0, "data-after-guest-stopped-receiving")
        world.evaluation.require(
          stream.outstanding + packet.length <= stream.guestBuffer, "credit-exceeded")
      }
      world.evaluation.edge(
        "data:\(packet.length == 0 ? "none" : packet.length == stream.credit ? "credit" : "some"):\(stream.hostHeld):\(stream.shut):\(stream.type):\(packet.flags)")
      stream.sentToGuest = (stream.sentToGuest + packet.length) & 0xffff_ffff
    default:
      break
    }
  }

  // MARK: The end

  /// A careful host and a guest that only reads: every stream is reported
  /// ready for what the switch watches it for, and the guest takes what
  /// comes, until nothing moves. What is still owed then is never given.
  func quiesce() {
    var rounds = 0
    var packets = 0
    while rounds < 64 {
      rounds += 1
      let came = drain(512, room: Self.rooms[0])
      packets += came
      var signalled = false
      for stream in world.order where stream.ours && !stream.closed {
        guard let watching = stream.watching else { continue }
        let readable =
          watching.0
          && (stream.read < stream.supplied || (stream.ended && !stream.endReported)
            || stream.readFails || stream.brokenRead)
        let writable =
          watching.1 && stream.state != .pending && (stream.room || stream.sendFails
            || stream.phase == .connecting)
        guard readable || writable else { continue }
        stream.watching = nil
        signalled = true
        engine.streamReady(stream.id, readable: readable, writable: writable, failed: false)
      }
      sweep()
      // The switch may find a packet to give while it says it has none,
      // and say so through its notice.
      if came == 0, !signalled, !world.notified { break }
    }
    world.evaluation.require(packets < 4096 && rounds < 64, "unbounded-packets")
    invariants()

    world.evaluation.require(owed.isEmpty, "reset-never-sent")
    world.evaluation.require(
      unresolved.allSatisfy { $0.ambiguous }, "request-never-sent")
    for stream in links.values where !stream.ambiguous {
      if !stream.hostHeld {
        switch stream.state {
        case .connected:
          world.evaluation.require(stream.responseSeen, "connect-stood-without-answer")
        case .refused: world.evaluation.fail("refused-stream-kept")
        case .pending: break
        }
      }
      guard stream.phase == .open else { continue }
      world.evaluation.require(!stream.creditOwed, "credit-request-not-answered")
      if stream.shut & 1 == 0, stream.credit > 0, !stream.readFails {
        world.evaluation.require(
          stream.read == stream.supplied && stream.inflightAt == stream.inflight.count,
          "host-bytes-not-delivered")
        if stream.ended {
          world.evaluation.require(stream.shutdownTold, "host-end-not-told")
        }
      }
      if stream.stuck {
        world.evaluation.require(!stream.room, "sound-data-not-delivered")
      } else {
        if stream.shut & 2 != 0 {
          world.evaluation.require(stream.finished, "guest-end-not-told")
        }
        world.evaluation.require(stream.shut != 3, "closed-connection-kept")
      }
    }
  }
}
