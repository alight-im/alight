public enum DatagramPublish { case empty, blocked, denied, published }
struct DatagramEgress {
  /// `departure`: the sender's transmit time (NET-047), zero for none.
  struct Packet { let route: UdpRoute, ip: [UInt8], departure: UInt64 }
  var byteLimit: Int
  private var storage: [Packet?], head = 0
  private(set) var count = 0, bytes = 0
  var room: Int { storage.count - count }
  var next: Packet? { storage[head] }
  init(packets: Int, bytes: Int) {
    storage = .init(repeating: nil, count: packets)
    byteLimit = bytes
  }
  mutating func append(_ packet: Packet) {
    precondition(room > 0 && packet.ip.count <= byteLimit - bytes)
    storage[(head + count) % storage.count] = packet
    count += 1
    bytes += packet.ip.count
  }
  mutating func remove() {
    bytes -= storage[head]!.ip.count
    storage[head] = nil
    head = (head + 1) % storage.count
    count -= 1
  }
  mutating func clear() { while count > 0 { remove() } }
}
extension UdpMailbox {
  /// Under the endpoint's worker lock. Pacing / neighbor resolution belongs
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
    guard !closed, let packet = egress.next else { return .empty }
    guard interface == self.interface, epoch == self.epoch else { return .denied }
    guard permit(binding.process, packet.route) else {
      egress.remove()
      return .denied
    }
    guard send(packet.route, packet.ip, packet.departure) else { return .blocked }
    egress.remove()
    return .published
  }
}
