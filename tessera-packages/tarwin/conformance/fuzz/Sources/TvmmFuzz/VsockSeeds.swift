import FuzzCore

extension TvmmVsockFuzz {
  /// Scripts as the harness reads them.
  enum Script {
    static let request: UInt8 = 1, response: UInt8 = 2, rst: UInt8 = 3, shutdown: UInt8 = 4,
      data: UInt8 = 5, credit: UInt8 = 6, creditRequest: UInt8 = 7
    /// Counts of forwarded bytes: all the guest was sent, what it said
    /// last, one more than it was sent, one less than it said.
    static let honest: UInt8 = 0, stale: UInt8 = 1, beyond: UInt8 = 2, back: UInt8 = 3
    static let seqpacket: UInt8 = 4, elsewhere: UInt8 = 8, toItself: UInt8 = 16,
      spoofed: UInt8 = 32

    static func packet(
      _ operation: UInt8, guest: UInt8 = 0, host: UInt8 = 0, buffer: UInt8 = 0,
      forwarded: UInt8 = honest, length: UInt8 = 0, mods: UInt8 = 0, anywhere: UInt32? = nil
    ) -> [UInt8] {
      var writer = FuzzWriter()
      writer.u8(1)
      writer.u8(guest | host << 2 | (operation - 1) << 5)
      writer.u8(buffer | forwarded << 2 | length << 4)
      writer.u8(mods | (anywhere == nil ? 0 : 0x40))
      if let anywhere { writer.u32(anywhere) }
      return writer.bytes
    }
    static func raw(_ packet: [UInt8], mode: UInt8 = 0) -> [UInt8] {
      [0, UInt8(packet.count), mode] + packet
    }
    /// What: 0 stands, 1 refused, 2 room, 3 bytes arrive, 4 the host
    /// ends, 5 reads fail, 6 sends fail, 7 reads return nonsense.
    static func host(_ stream: UInt8 = 0, _ what: UInt8, _ argument: UInt8 = 0) -> [UInt8] {
      [2, stream, what | argument << 3]
    }
    static func take(_ packets: UInt8 = 8, room: UInt8 = 0) -> [UInt8] {
      [3, (packets - 1) | room << 3]
    }
    static func open(guest: UInt8 = 1, again: Bool = false, messages: Bool = false) -> [UInt8] {
      [4, guest | (again ? 0x80 : 0) | (messages ? 0x40 : 0)]
    }
    static let reset: [UInt8] = [5]
    static let transportReset: [UInt8] = [6]
    static let event: [UInt8] = [7]
    /// Ready: 1 readable, 2 writable, 4 failed.
    static func ready(_ stream: UInt8 = 0, _ what: UInt8) -> [UInt8] { [8, stream, what] }
  }

  public static func seeds() -> [[UInt8]] {
    typealias S = Script
    func script(_ shape: UInt8, _ steps: [[UInt8]]) -> [UInt8] { [shape] + steps.flatMap { $0 } }
    let atOnce: UInt8 = 8
    let messages: UInt8 = 32
    return [
      // A guest connects, is answered, both sides send, the host ends, the
      // guest closes.
      script(atOnce, [
        S.packet(S.request), S.take(), S.host(0, 3, 2), S.ready(0, 1), S.take(),
        S.packet(S.credit), S.packet(S.data, length: 3), S.packet(S.data, length: 4),
        S.host(0, 4), S.ready(0, 1), S.take(), S.packet(S.shutdown, mods: 3), S.take(),
      ]),
      // The stream behind the port stands later; the guest waits for it.
      script(0, [
        S.packet(S.request, host: 1), S.take(), S.host(0, 0), S.ready(0, 2), S.take(),
        S.packet(S.data, host: 1, length: 2), S.packet(S.creditRequest, host: 1), S.take(),
        S.packet(S.shutdown, host: 1, mods: 2), S.host(0, 3, 4), S.ready(0, 1),
        S.take(2, room: 3), S.take(8, room: 4), S.packet(S.credit, host: 1), S.take(),
      ]),
      // It is refused instead, and another fails while it is watched.
      script(0, [
        S.packet(S.request), S.packet(S.request, guest: 1), S.host(0, 1), S.ready(0, 2),
        S.ready(1, 4), S.take(),
      ]),
      // The host offers a stream to a guest port; the guest accepts and
      // both send.
      script(0, [
        S.open(), S.take(), S.packet(S.response, guest: 1, host: 3), S.host(0, 3, 3),
        S.ready(0, 1), S.take(), S.packet(S.data, guest: 1, host: 3, length: 4),
        S.packet(S.rst, guest: 1, host: 3), S.take(),
      ]),
      // The guest refuses the offer; another offer is given a stream twice.
      script(0, [
        S.open(), S.take(), S.packet(S.rst, guest: 1, host: 3), S.open(guest: 2),
        S.open(guest: 2, again: true), S.take(), S.packet(S.data, guest: 2, host: 4),
        S.take(),
      ]),
      // Packets that belong to no connection: a port nobody listens on,
      // another address, a datagram-ordered type, data and a reset from
      // nowhere; then more than the switch keeps resets for.
      script(2 | 32, [
        S.packet(S.request, host: 2), S.take(), S.packet(S.request, mods: S.elsewhere),
        S.take(), S.packet(S.request, mods: S.seqpacket), S.take(),
        S.packet(S.data, length: 1), S.packet(S.rst, guest: 2), S.packet(S.credit, guest: 1),
        S.packet(S.creditRequest, guest: 2), S.packet(S.request, guest: 3), S.take(1),
        S.packet(S.request, guest: 3), S.take(),
      ]),
      // Packets the device stops: from another address, to the guest
      // itself, a type nobody negotiated, a shutdown of nothing.
      script(atOnce, [
        S.packet(S.request, mods: S.spoofed), S.packet(S.request, mods: S.toItself),
        S.packet(S.request, mods: S.seqpacket), S.packet(S.request), S.take(),
        S.packet(S.shutdown), S.raw([1, 2, 3]), S.take(),
      ]),
      // A guest that sends more than it was given room for while the
      // host stream takes nothing.
      script(atOnce | 4 | 16, [
        S.packet(S.request), S.take(), S.packet(S.data, length: 5), S.take(),
        S.packet(S.data, length: 1), S.take(),
      ]),
      // The host stream takes a part, then the rest when it has room.
      script(atOnce | 16, [
        S.packet(S.request), S.take(), S.packet(S.data, length: 4), S.host(0, 2, 2),
        S.ready(0, 2), S.packet(S.shutdown, mods: 2), S.host(0, 2, 4), S.ready(0, 2), S.take(),
      ]),
      // Counts that acknowledge what was never sent, a second request, an
      // answer nobody asked for, data after the guest said it had ended.
      script(atOnce, [
        S.packet(S.request), S.take(), S.packet(S.credit, forwarded: S.beyond), S.take(),
        S.packet(S.request, guest: 1), S.take(), S.packet(S.request, guest: 1), S.take(),
        S.packet(S.request, guest: 2), S.take(), S.packet(S.response, guest: 2), S.take(),
        S.packet(S.request, guest: 3), S.take(), S.packet(S.shutdown, guest: 3, mods: 2),
        S.packet(S.data, guest: 3, length: 1), S.take(),
        S.packet(S.request, anywhere: 7), S.take(),
      ]),
      // A guest that grants one byte, then none, then stops listening.
      script(atOnce, [
        S.packet(S.request, buffer: 2), S.take(), S.host(0, 3, 1), S.ready(0, 1), S.take(),
        S.packet(S.credit, buffer: 2), S.take(), S.packet(S.credit, buffer: 1), S.take(),
        S.packet(S.credit, buffer: 3), S.take(2), S.packet(S.shutdown, mods: 1), S.take(),
      ]),
      // Data before the answer was read, and a reset that lies.
      script(0, [
        S.packet(S.request), S.packet(S.data, length: 1), S.take(), S.packet(S.request, guest: 1),
        S.host(1, 0), S.ready(1, 2), S.packet(S.credit, guest: 1), S.take(),
        S.packet(S.rst, guest: 1, forwarded: S.back), S.take(),
      ]),
      // Host streams that fail on read, on send, and return nonsense.
      script(atOnce, [
        S.packet(S.request), S.packet(S.request, guest: 1), S.packet(S.request, guest: 2),
        S.take(), S.host(0, 5), S.ready(0, 1), S.host(1, 6), S.packet(S.data, guest: 1, length: 1),
        S.host(2, 7), S.ready(2, 1), S.take(),
      ]),
      // More connections than the switch keeps, and more than the host has.
      script(atOnce | 1, [
        S.packet(S.request), S.packet(S.request, guest: 1), S.packet(S.request, guest: 2),
        S.open(guest: 3), S.take(),
      ]),
      script(atOnce | 64, [
        S.packet(S.request), S.packet(S.request, guest: 1), S.packet(S.request, guest: 2),
        S.take(),
      ]),
      // The device is reset under live connections; the transport is, and
      // the guest reads its event.
      script(atOnce, [
        S.packet(S.request), S.open(), S.take(1), S.reset, S.event, S.packet(S.request, guest: 1),
        S.take(), S.transportReset, S.event, S.event, S.take(),
      ]),
      // Buffers that hold a header only, less, and nothing.
      script(atOnce, [
        S.packet(S.request), S.take(1, room: 5), S.take(1, room: 6), S.take(1, room: 1),
        S.host(0, 3, 2), S.ready(0, 1), S.take(2, room: 1), S.take(2, room: 2), S.take(),
      ]),
      // A raw packet inside a sound envelope, and the guest guessing the
      // port of an offer it has not read.
      script(0, [
        S.raw([UInt8](repeating: 0, count: 16) + [0xe8, 3, 0, 0, 22, 0, 0, 0, 0, 0, 0, 0, 1, 0, 1, 0], mode: 3),
        S.take(), S.open(),
        S.raw([UInt8](repeating: 0, count: 16) + [0xe9, 3, 0, 0, 0, 0, 0, 0x40, 0, 0, 0, 0, 1, 0, 3, 0], mode: 3),
        S.take(),
      ]),
      // A connection of messages from the guest: a message in two packets
      // reaches the host whole, the host's message is cut to the guest's
      // buffers with its end marked, the host ends, the guest closes.
      script(atOnce | messages, [
        S.packet(S.request, mods: S.seqpacket), S.take(),
        S.packet(S.data, length: 3, mods: S.seqpacket),
        S.packet(S.data, length: 2, mods: S.seqpacket | 1), S.host(0, 3, 3), S.ready(0, 1),
        S.take(3, room: 3), S.take(8, room: 4), S.host(0, 4), S.ready(0, 1), S.take(),
        S.packet(S.shutdown, mods: S.seqpacket | 3), S.take(),
      ]),
      // The host offers a stream of messages; its stream has room for less
      // than a message, then for it; a message with no bytes and one the
      // guest never ends go nowhere.
      script(messages, [
        S.open(messages: true), S.take(), S.packet(S.response, guest: 1, host: 3, mods: S.seqpacket),
        S.host(0, 2, 5), S.packet(S.data, guest: 1, host: 3, length: 3, mods: S.seqpacket | 3),
        S.packet(S.data, guest: 1, host: 3, mods: S.seqpacket | 1), S.host(0, 2, 4),
        S.ready(0, 2), S.packet(S.data, guest: 1, host: 3, length: 2, mods: S.seqpacket),
        S.packet(S.shutdown, guest: 1, host: 3, mods: S.seqpacket | 2), S.take(),
        S.host(0, 3, 0), S.ready(0, 1), S.take(),
      ]),
      // Messages the guest could never hold, a packet of the other kind on
      // each kind of connection, and a stream of messages that fails.
      script(atOnce | messages, [
        S.packet(S.request, buffer: 2, mods: S.seqpacket), S.take(), S.host(0, 3, 2),
        S.ready(0, 1), S.take(),
        S.packet(S.request, guest: 1, mods: S.seqpacket), S.take(),
        S.packet(S.data, guest: 1, length: 1), S.take(),
        S.packet(S.request, guest: 2), S.take(),
        S.packet(S.data, guest: 2, length: 1, mods: S.seqpacket | 1), S.take(),
        S.packet(S.request, guest: 1, host: 1, mods: S.seqpacket), S.take(), S.host(3, 6),
        S.packet(S.data, guest: 1, host: 1, length: 1, mods: S.seqpacket | 1), S.take(),
      ]),
      // The host offers messages to a guest that accepted only streams of
      // bytes: nothing is opened, and a stream of bytes still is.
      script(0, [S.open(messages: true), S.take(), S.open(), S.take()]),
    ]
  }
}
