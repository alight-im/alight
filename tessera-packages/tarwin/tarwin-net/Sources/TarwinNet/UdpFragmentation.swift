import TarwinNetIPv6

/// How writing one oversized UDP/IPv6 datagram through fixed fragmentation
/// scratch ended (decision NET-180).
public enum UdpFragmentationWrite: Equatable {
  /// Path or UDP facts cannot describe wire traffic.
  case invalid
  /// The datagram is outside the non-jumbogram IPv6 profile, the path MTU
  /// cannot carry the required first-fragment header chain, or fragmentation
  /// would be atomic.
  case tooLarge
  /// The caller-supplied scratch cannot hold the unfragmented datagram or a
  /// wire fragment. Nothing is published in that case.
  case noRoom
  /// The datagram fits its path without fragmentation, so this mechanism
  /// correctly did nothing.
  case unfragmented
  /// Every fragment was written and offered exactly once. `finalBytes` is
  /// the byte count of the last fragment left in the fragment scratch.
  case written(fragments: Int, finalBytes: Int)
}

/// Fixed-memory UDP/IPv6 source fragmentation (decision NET-180). The
/// unfragmented datagram and the one fragment currently being published are
/// the only packet copies the mechanism needs, so oversized-output memory is
/// a composition fact rather than a vector growing with fragment count.
/// Scratch views are synchronous: a publisher must finish consuming or
/// copying the bytes before returning and must never retain the view.
public struct UdpFragmentation {
  /// Largest wire packet the non-jumbogram UDP/IPv6 profile can encode:
  /// forty fixed-header bytes, eight UDP-header bytes and the largest UDP
  /// payload whose length still fits the sixteen-bit IPv6 payload field.
  public static var packetByteLimit: Int { 40 + 8 + 65_527 }

  /// Encode `payload` as one UDP datagram on `path`, divide it with the RFC
  /// 8200/7112 planner and offer every fragment to `publish` in wire order.
  /// Fragment publication is deliberately synchronous and non-atomic at the
  /// UDP layer: publication refusal is ordinary datagram loss, but it never
  /// makes the encoder reuse or overwrite bytes while the publisher is still
  /// running. The final fragment remains in `fragmentStorage` when the
  /// result is `.written`.
  public static func write(
    path: IpPath, sourcePort: UInt16, destinationPort: UInt16, payload: PacketBytes,
    identification: UInt32, datagramStorage: UnsafeMutableRawBufferPointer,
    fragmentStorage: UnsafeMutableRawBufferPointer, publish: (PacketBytes) -> Void
  ) -> UdpFragmentationWrite {
    guard path.usable, path.source.family == .v6, path.mtu >= 1280 else { return .invalid }
    guard payload.count > Int(path.mtu) - 48 else { return .unfragmented }
    let openPath = IpPath(
      source: path.source, destination: path.destination, hops: path.hops,
      mtu: UInt32.max, dscp: path.dscp)
    var datagramWriter = PacketWriter(datagramStorage)
    switch writeUdpPacket(
      openPath, sourcePort: sourcePort, destinationPort: destinationPort,
      payload: payload, checksumOffload: false, to: &datagramWriter)
    {
    case .written:
      break
    case .invalid:
      return .invalid
    case .tooLarge:
      return .tooLarge
    case .noRoom:
      return .noRoom
    }
    let datagram = datagramWriter.written
    guard let plan = IPv6FragmentationPlan(
      packet: datagram, identification: identification, mtu: Int(path.mtu))
    else { return .tooLarge }
    // Settle the worst fragment extent before offering anything. A fragment
    // train is either encodable as a whole or no fragment of it is published;
    // UDP loss policy applies to publication backpressure, never to encoder
    // scratch exhaustion part-way through the train.
    var requiredFragmentBytes = 0
    var probe = 0
    while probe < plan.fragmentCount {
      guard let piece = plan.fragment(probe) else { return .tooLarge }
      let firstOnlyChain = probe == 0 ? plan.headerChainPayloadBytes - plan.perFragmentPayloadBytes : 0
      let bytes = 40 + plan.perFragmentPayloadBytes + 8 + firstOnlyChain + piece.bytes
      requiredFragmentBytes = max(requiredFragmentBytes, bytes)
      probe += 1
    }
    guard fragmentStorage.count >= requiredFragmentBytes else { return .noRoom }
    var finalBytes = 0
    var index = 0
    while index < plan.fragmentCount {
      var fragmentWriter = PacketWriter(fragmentStorage)
      guard plan.write(fragment: index, from: datagram, into: &fragmentWriter) else {
        return .noRoom
      }
      finalBytes = fragmentWriter.count
      publish(fragmentWriter.written)
      index += 1
    }
    return .written(fragments: plan.fragmentCount, finalBytes: finalBytes)
  }
}
