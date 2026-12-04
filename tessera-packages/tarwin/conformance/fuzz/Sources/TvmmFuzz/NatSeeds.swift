import FuzzCore

extension TvmmNatFuzz {
  /// Scripts as the harness reads them.
  enum Script {
    static let careful: UInt8 = 0x80
    /// Destinations by their place in `NatSession.destinations`.
    static let outside: UInt8 = 0, gateway: UInt8 = 2, nameServer: UInt8 = 3, link: UInt8 = 4,
      loopback: UInt8 = 6, group: UInt8 = 7, everyone: UInt8 = 8
    static let fin: UInt8 = 1, syn: UInt8 = 2, rst: UInt8 = 4, psh: UInt8 = 8, ack: UInt8 = 16

    static func raw(_ frame: [UInt8], mode: UInt8 = 0) -> [UInt8] {
      [0, UInt8(frame.count), mode] + frame
    }
    static func segment(
      port: UInt8 = 0, to: UInt8 = outside, from: UInt8 = 0, remote: UInt8 = 0,
      sequence: UInt8 = 0, acknowledge: UInt8 = 0, mods: UInt8 = careful, flags: UInt8,
      length: UInt8 = 0, nibble: UInt8 = 0, window: UInt16 = 0xffff, anywhere: UInt32? = nil
    ) -> [UInt8] {
      var writer = FuzzWriter()
      writer.u8(1)
      writer.u8(port | to << 2 | from << 6)
      writer.u8(remote | sequence << 3 | acknowledge << 5 | mods)
      writer.u8(flags)
      writer.u8(length | nibble << 4)
      writer.u16(window)
      if let anywhere { writer.u32(anywhere) }
      return writer.bytes
    }
    static func datagram(
      port: UInt8 = 0, to: UInt8 = outside, from: UInt8 = 0, remote: UInt8 = 1, length: UInt8 = 2,
      mods: UInt8 = careful
    ) -> [UInt8] { [2, port | to << 2 | from << 6, remote | length << 3 | mods] }
    static func echo(
      to: UInt8 = gateway, from: UInt8 = 0, type: UInt8 = 0, length: UInt8 = 1,
      mods: UInt8 = careful, identifier: UInt8 = 9
    ) -> [UInt8] { [3, to << 2 | from << 6, type | length << 3 | mods, identifier] }
    static func resolution(_ target: UInt8 = gateway, sender: UInt8 = 0, mods: UInt8 = careful)
      -> [UInt8]
    { [4, target | sender << 4 | mods] }
    static func lease(
      kind: UInt8 = 0, requested: UInt8 = 0, server: UInt8 = 0, mods: UInt8 = careful,
      shape: UInt8 = 0
    ) -> [UInt8] { [5, kind | requested << 3 | server << 5 | mods, shape] }
    /// What: 0 stands, 1 refused or broken, 2 capacity, 3 bytes arrive,
    /// 4 the peer ends, 5 reads fail, 6 sends fail, 7 nothing; then
    /// readable 0x20, writable 0x40, failed 0x80.
    static func host(_ socket: UInt8 = 0, _ what: UInt8, amount: UInt8 = 0, ready: UInt8 = 0x60)
      -> [UInt8]
    { [6, socket, what | amount << 3 | ready] }
    static func take(_ frames: UInt8 = 7, buffer: UInt8 = 0) -> [UInt8] {
      [7, frames | buffer << 3]
    }
    static func time(_ step: UInt8) -> [UInt8] { [8, step] }
    static let reset: [UInt8] = [9]
    static func hostDatagram(
      _ socket: UInt8 = 0, from: UInt8 = 0, port: UInt8 = 0, length: UInt8 = 2,
      mods: UInt8 = careful
    ) -> [UInt8] { [10, socket | port << 6, from | length << 3 | mods] }
  }

  public static func seeds() -> [[UInt8]] {
    typealias S = Script
    // Shape: loopback 1, resolver 2, resolver on loopback 4, small tables 8,
    // small link 16, host of three sockets 32, connects stand at once 64,
    // sockets take nothing at first 128.
    let open = S.segment(flags: S.syn, nibble: 4) + S.host(0, 0)
    let established = open + S.segment(flags: S.ack)
    let scaled = S.segment(flags: S.syn | 0x40, nibble: 4) + S.host(0, 0) + S.segment(flags: S.ack)
    var lost = established + S.host(0, 3, amount: 1)
    for _ in 0..<10 { lost += S.take() + S.time(3) }
    var flood = [UInt8]([0x80]) + scaled
    for _ in 0..<6 { flood += S.segment(flags: S.ack, length: 11) }
    flood += S.take() + S.host(0, 2, amount: 3, ready: 0x40) + S.take()
    var flows: [UInt8] = [0x08]
    for port in UInt8(0)..<3 { flows += S.datagram(port: port, remote: port) }
    flows += S.hostDatagram(1) + S.take()
    for port in UInt8(0)..<3 { flows += S.segment(port: port, flags: S.syn) }

    return [
      // A connection opened, used in both directions and closed by each
      // side in turn.
      [0x02] + established + S.segment(flags: S.ack | S.psh, length: 5)
        + S.host(0, 3, amount: 1) + S.take() + S.segment(flags: S.ack)
        + S.segment(flags: S.ack | S.fin) + S.host(0, 4) + S.take() + S.segment(flags: S.ack)
        + S.take(),
      // The same with a scaled window and a small link.
      [0x12] + scaled + S.segment(flags: S.ack, length: 7) + S.host(0, 3, amount: 2) + S.take()
        + S.segment(flags: S.ack) + S.take(),
      // Connects that stand at once, are refused, and that the host has no
      // socket for.
      [0x40] + S.segment(flags: S.syn) + S.segment(flags: S.ack)
        + S.segment(flags: S.ack, length: 6),
      [0x00] + S.segment(flags: S.syn) + S.host(0, 1) + S.take(),
      [0x20] + S.segment(port: 0, flags: S.syn) + S.segment(port: 1, flags: S.syn)
        + S.segment(port: 2, flags: S.syn) + S.datagram() + S.take(),
      // Destinations a guest has no claim on, with and without the
      // embedder's leave.
      [0x00] + S.segment(to: S.gateway, flags: S.syn) + S.segment(to: S.link, flags: S.syn)
        + S.segment(to: S.loopback, flags: S.syn) + S.segment(to: S.group, flags: S.syn)
        + S.segment(to: S.everyone, flags: S.syn) + S.segment(to: S.nameServer, flags: S.syn)
        + S.datagram(to: S.loopback) + S.datagram(to: S.group) + S.datagram(to: S.gateway)
        + S.take(),
      [0x03] + S.segment(to: S.gateway, flags: S.syn) + S.host(0, 0)
        + S.segment(to: S.nameServer, remote: 1, flags: S.syn) + S.datagram(to: S.nameServer)
        + S.hostDatagram(0, from: 2, port: 0) + S.datagram(to: S.gateway, remote: 5)
        + S.hostDatagram(1, from: 3, port: 3) + S.take(),
      [0x07] + S.datagram(to: S.nameServer) + S.hostDatagram(0, from: 4, port: 0)
        + S.datagram(to: S.nameServer, remote: 0) + S.take(),
      // Segments that belong to nothing, that come again, out of order,
      // before the answer, from another station and in fragments.
      [0x02] + S.segment(flags: S.ack, length: 4) + S.segment(flags: S.rst)
        + S.segment(flags: S.syn | S.ack) + S.segment(flags: S.fin) + S.take(),
      [0x02] + established + S.segment(sequence: 1, flags: S.ack, length: 5, nibble: 12)
        + S.segment(flags: S.ack, length: 5) + S.segment(sequence: 2, mods: 0, flags: S.ack, length: 5)
        + S.segment(sequence: 1, mods: 0, flags: S.ack, length: 5, nibble: 7)
        + S.segment(acknowledge: 2, mods: 0, flags: S.ack) + S.take()
        + S.segment(sequence: 1, mods: 0, flags: S.syn, nibble: 9) + S.take(),
      [0x02] + established + S.segment(from: 2, flags: S.ack, length: 4)
        + S.segment(from: 3, flags: S.rst) + S.segment(flags: S.ack, length: 13)
        + S.segment(flags: S.ack, length: 14) + S.segment(flags: S.rst | S.ack) + S.take(),
      [0x02] + open + S.segment(flags: S.syn, nibble: 4) + S.take() + S.segment(flags: S.ack)
        + S.segment(sequence: 3, flags: S.rst, anywhere: 0x1234_5678) + S.take(),
      // The host's side: bytes that never get acknowledged, a peer that
      // ends, reads and sends that fail, a socket that takes nothing.
      [0x02] + lost,
      [0x02] + established + S.host(0, 3, amount: 3) + S.take() + S.segment(flags: S.ack)
        + S.take() + S.segment(flags: S.ack, window: 0) + S.host(0, 3, amount: 1) + S.take()
        + S.host(0, 5) + S.take(),
      [0x02] + established + S.host(0, 2) + S.segment(flags: S.ack, length: 6)
        + S.segment(flags: S.ack | S.fin) + S.host(0, 2, amount: 3, ready: 0x40) + S.take()
        + S.host(0, 6) + S.segment(flags: S.ack, length: 4) + S.take(),
      [0x02] + established + S.host(0, 6) + S.segment(flags: S.ack, length: 4) + S.take(),
      // A reader with no room for a connection's segment gets nothing and
      // loses nothing: the segment is the next reader's.
      [0x02] + established + S.host(0, 3, amount: 3) + S.take(3, buffer: 1) + S.take()
        + S.segment(flags: S.ack) + S.take(1, buffer: 1) + S.take(),
      flood,
      // Datagrams: answered, too long for the link, more flows than the
      // table holds, lengths that lie, a host that refuses them.
      [0x02] + S.datagram() + S.hostDatagram(0) + S.hostDatagram(0, length: 5)
        + S.hostDatagram(0, length: 7) + S.datagram(length: 6) + S.datagram(length: 7)
        + S.datagram(mods: 0x40) + S.datagram(from: 2) + S.datagram(remote: 3) + S.take(),
      [0x12] + S.datagram() + S.hostDatagram(0, length: 6) + S.take(7, buffer: 3) + S.take(),
      flows,
      // Echoes: of the router, of a host outside, of nothing.
      [0x02] + S.echo() + S.echo(to: S.nameServer, length: 3) + S.echo(to: S.outside)
        + S.hostDatagram(0) + S.echo(type: 2) + S.echo(to: S.link) + S.echo(from: 2)
        + S.echo(mods: 0x40) + S.take(),
      // Address resolution and the lease.
      [0x02] + S.resolution() + S.resolution(S.nameServer) + S.resolution(S.link)
        + S.resolution(S.gateway, sender: 2) + S.resolution(S.gateway, mods: 0x40) + S.take(),
      [0x02] + S.lease() + S.lease(kind: 1, requested: 1, server: 1)
        + S.lease(kind: 1, requested: 2) + S.lease(kind: 1, requested: 1, server: 2)
        + S.lease(kind: 2, shape: 4) + S.lease(kind: 3) + S.lease(kind: 5) + S.lease(shape: 1)
        + S.lease(shape: 2) + S.lease(kind: 6, shape: 4) + S.take(),
      // Frames the link does not carry, buffers too short for a frame, and
      // the device's reset in the middle of everything.
      [0x02] + S.raw([0x52, 0x55, 0x0a, 0, 2, 2, 0x52, 0x54, 0, 0x12, 0x34, 0x56, 0x86, 0xdd, 0x60])
        + S.raw([0x45, 0, 0, 20, 0, 0, 0, 0, 64, 6, 0, 0, 10, 0, 2, 15, 1, 1, 1, 1], mode: 2)
        + S.raw([0x46, 0, 0, 24], mode: 3) + S.raw([1, 2, 3]) + S.take(),
      [0x42] + S.segment(mods: 0, flags: S.syn) + S.take(0, buffer: 5) + S.echo(mods: 0)
        + S.take(0, buffer: 7) + S.take(),
      // A buffer too short for a connection's answer, and a segment the
      // guest addresses to itself.
      [0x40] + S.segment(mods: 0, flags: S.syn) + S.take(7, buffer: 7),
      [0x02] + S.segment(to: 10, mods: 0, flags: S.syn),
      [0x02] + established + S.datagram() + S.host(0, 3, amount: 1) + S.reset + S.take()
        + S.segment(flags: S.ack) + S.take(),
    ]
  }
}
