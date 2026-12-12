import TarwinNetIPv6
import TarwinNetWire

/// One frame for an Ethernet interface's transmit ring. `bytes` is the
/// whole frame. When `offloads` carries the VLAN bit the device inserts
/// `vlanTag`; otherwise any tag is already in `bytes`.
public struct LinkFrame: Equatable {
  public let bytes: [UInt8]
  public let offloads: UInt32, segmentSize: UInt32
  public let vlanTag: UInt16

  public init(bytes: [UInt8], offloads: UInt32, segmentSize: UInt32, vlanTag: UInt16) {
    self.bytes = bytes
    self.offloads = offloads
    self.segmentSize = segmentSize
    self.vlanTag = vlanTag
  }

  init(_ view: EthernetTransmitView) {
    self.init(
      bytes: Array(view.bytes.base), offloads: view.offloads,
      segmentSize: view.segmentSize, vlanTag: view.vlanTag)
  }
}

public enum LinkInput: Equatable {
  /// An IP packet for the network worker, with link framing and any frame
  /// padding removed.
  case packet([UInt8])
  /// Address resolution or router discovery consumed the frame.
  case consumed
  case dropped(LinkDrop)
}

public enum LinkOutput: Equatable {
  /// The frame was handed to `emit`.
  case sent
  /// The link holds the packet until the next hop's address is known.
  case queued
  /// `emit` refused, or the held-packet budget is spent. The caller still
  /// owns the packet.
  case backpressure
  case unreachable(LinkUnreachable)
  /// Not an IPv4 or IPv6 packet.
  case malformed
}

/// One scatter/gather IP packet after Ethernet next-hop resolution, where
/// its parts already lie. Both views are synchronous transmit-call memory:
/// the Ethernet header belongs to the resolution call and the vector list
/// belongs to the pin owner. A ring that needs either beyond the call copies
/// it explicitly; payload memory remains referenced by the vectors.
public struct LinkScatterView {
  public let header: PacketBytes
  public let vectors: UnsafeBufferPointer<NetDmaVector>
  public let offloads: UInt32, segmentSize: UInt32
  public let vlanTag: UInt16

  init(
    header: PacketBytes, vectors: UnsafeBufferPointer<NetDmaVector>, offloads: UInt32,
    segmentSize: UInt32, vlanTag: UInt16
  ) {
    self.header = header
    self.vectors = vectors
    self.offloads = offloads
    self.segmentSize = segmentSize
    self.vlanTag = vlanTag
  }
}

/// One scatter/gather IP packet after Ethernet next-hop resolution. The
/// vectors are the packet's original DMA vectors (IP header first); `header`
/// is the contiguous Ethernet header the driver transmits ahead of them.
public struct LinkScatterFrame: Equatable {
  public let header: [UInt8]
  public let vectors: [NetDmaVector]
  public let offloads: UInt32, segmentSize: UInt32
  public let vlanTag: UInt16

  public init(
    header: [UInt8], vectors: [NetDmaVector], offloads: UInt32, segmentSize: UInt32,
    vlanTag: UInt16
  ) {
    self.header = header
    self.vectors = vectors
    self.offloads = offloads
    self.segmentSize = segmentSize
    self.vlanTag = vlanTag
  }
}

public enum LinkHeader: Equatable {
  /// The bytes that precede the IP packet on the wire, and the tag for the
  /// device to insert (meaningful when `hardwareTag` is true).
  case header([UInt8], vlanTag: UInt16, hardwareTag: Bool)
  /// Address resolution is in flight; ask again later.
  case waiting
  case unreachable(LinkUnreachable)
  case malformed
}

/// Hosted owner of an `EthernetLinkCore` (decision NET-121). The mechanism
/// is allocation-free over memory fixed before the link exists; this class
/// allocates that memory, exposes packet and transmit views for composition,
/// and adapts the array packet surface the hosted worker and interop
/// harnesses use. A kernel composition supplies its own memory and runtime
/// implementation directly.
public final class EthernetLink {
  public let mac: [UInt8]
  /// VLAN identifier (1...4094) every frame of this link carries; nil for
  /// an untagged link.
  public let vlan: UInt16?
  /// 802.1p priority put in transmitted tags.
  public let priority: UInt8
  /// The interface negotiated tag insertion and removal (§21.4).
  public let vlanOffload: Bool

  fileprivate var runtimes: [NdRuntime] = []
  private let runtimeLimit: Int
  private let routeStorage: UnsafeMutableBufferPointer<UInt64>
  private let wordStorage: UnsafeMutableBufferPointer<UInt64>
  private let byteStorage: UnsafeMutableRawBufferPointer
  private let routes: EthernetRouteTable
  private let core: EthernetLinkCore

  private struct RuntimeAccess: EthernetLinkRuntimes {
    let owner: EthernetLink
    var runtimeCount: Int { owner.runtimes.count }
    func runtimeAddress(at index: Int) -> NetAddress? {
      guard index >= 0, index < owner.runtimes.count else { return nil }
      return NetAddress(owner.runtimes[index].interface.address)
    }
    private func emitArray(_ frame: [UInt8], emit: (PacketBytes) -> Bool) -> Bool {
      frame.withUnsafeBytes { emit(PacketBytes($0)) }
    }
    mutating func inputRuntime(
      _ index: Int, frame: PacketBytes, at now: UInt64, emit: (PacketBytes) -> Bool
    ) -> Bool {
      owner.runtimes[index].inputFrame(Array(frame.base), at: now) {
        emitArray($0, emit: emit)
      }
    }
    func resolveRuntime(
      _ index: Int, _ ip: NetAddress, at now: UInt64, emit: (PacketBytes) -> Bool
    ) -> NeighborResolution {
      switch owner.runtimes[index].resolve(ip.bytes, at: now, emit: {
        emitArray($0, emit: emit)
      }) {
      case .send: return .send
      case .resolved(let mac):
        guard let address = LinkAddress(mac) else { return .unavailable }
        return .resolved(address)
      case .waiting: return .waiting
      case .unavailable: return .unavailable
      }
    }
    mutating func serviceRuntime(
      _ index: Int, at now: UInt64, emit: (PacketBytes) -> Bool
    ) -> UInt64? {
      owner.runtimes[index].service(at: now) { emitArray($0, emit: emit) }
    }
    mutating func firstRouterRuntime(_ index: Int, at now: UInt64) -> NetAddress? {
      guard let first = owner.runtimes[index].defaultRouters(at: now).first else { return nil }
      return NetAddress(first)
    }
    func confirmRuntime(_ index: Int, _ ip: NetAddress, at now: UInt64) -> Bool {
      owner.runtimes[index].confirmReachability(ip.bytes, at: now)
    }
    mutating func learnRuntime(
      _ index: Int, _ ip: NetAddress, mac: LinkAddress, at now: UInt64
    ) -> Bool {
      owner.runtimes[index].learn(ip, mac: mac, at: now)
    }
  }

  private func withRuntimes<R>(_ body: (inout RuntimeAccess) -> R) -> R {
    var access = RuntimeAccess(owner: self)
    return body(&access)
  }

  /// `heldPerHop` packets wait per unresolved next hop, `heldLimit` in
  /// total across `hopLimit` next hops, each for at most `holdNs`. The
  /// hosted memory is exact for valid non-jumbogram IP packets: one fixed
  /// slot per held packet, so admission remains packet-count backpressure
  /// rather than allocation growth.
  public init?(
    mac: [UInt8], vlan: UInt16? = nil, priority: UInt8 = 0, vlanOffload: Bool = false,
    heldPerHop: Int = 3, heldLimit: Int = 256, hopLimit: Int = 64,
    holdNs: UInt64 = 3_000_000_000, runtimeLimit: Int = 16, prefixLimit: Int = 64,
    redirectLimit: Int = 64,
    routeKey: (UInt64, UInt64) = (0, 0), pendingKey: (UInt64, UInt64) = (0, 0)
  ) {
    guard unicastMac(mac), let station = LinkAddress(mac),
      vlan == nil || (1...4094).contains(vlan ?? 0), priority < 8,
      heldPerHop > 0, heldLimit >= heldPerHop, hopLimit > 0, holdNs > 0,
      runtimeLimit > 0, prefixLimit > 0, vlan != nil || priority == 0,
      let routeCount = EthernetRouteTable.storageWords(capacity: prefixLimit),
      let wordCount = EthernetLinkCore.storageWords(
        hopLimit: hopLimit, heldLimit: heldLimit, redirectLimit: redirectLimit),
      let byteCount = EthernetLinkCore.storageBytes(
        hopLimit: hopLimit, heldLimit: heldLimit,
        packetSlotBytes: EthernetLinkCore.maximumPacketBytes)
    else { return nil }

    let routeStorage = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: routeCount)
    routeStorage.initialize(repeating: 0)
    guard let routes = EthernetRouteTable(
      formatting: routeStorage, capacity: prefixLimit, key: routeKey)
    else {
      routeStorage.deinitialize()
      routeStorage.deallocate()
      return nil
    }
    let wordStorage = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: wordCount)
    wordStorage.initialize(repeating: 0)
    let byteStorage = UnsafeMutableRawBufferPointer.allocate(byteCount: byteCount, alignment: 8)
    guard let core = EthernetLinkCore(
      mac: station, vlan: vlan, priority: priority, vlanOffload: vlanOffload,
      heldPerHop: heldPerHop, heldLimit: heldLimit, hopLimit: hopLimit,
      redirectLimit: redirectLimit, holdNs: holdNs,
      packetSlotBytes: EthernetLinkCore.maximumPacketBytes, routes: routes,
      pendingKey: pendingKey, words: wordStorage, bytes: byteStorage)
    else {
      byteStorage.deallocate()
      wordStorage.deinitialize()
      wordStorage.deallocate()
      routeStorage.deinitialize()
      routeStorage.deallocate()
      return nil
    }

    self.mac = mac
    self.vlan = vlan
    self.priority = priority
    self.vlanOffload = vlanOffload
    self.runtimeLimit = runtimeLimit
    self.routeStorage = routeStorage
    self.wordStorage = wordStorage
    self.byteStorage = byteStorage
    self.routes = routes
    self.core = core
  }

  deinit {
    byteStorage.deallocate()
    wordStorage.deinitialize()
    wordStorage.deallocate()
    routeStorage.deinitialize()
    routeStorage.deallocate()
  }

  /// Add the address runtime of one assigned address. Its interface must
  /// carry this link's hardware address. The first runtime of a family
  /// resolves for packets whose source has no runtime of its own.
  @discardableResult
  public func attach(_ runtime: NdRuntime) -> Bool {
    guard runtime.interface.mac == mac, runtimes.count < runtimeLimit,
      !runtimes.contains(where: { $0.interface.address == runtime.interface.address })
    else { return false }
    runtimes.append(runtime)
    return true
  }

  /// Remove the runtime of an address that left the interface. Packets
  /// held for resolution from that source are dropped.
  @discardableResult
  public func detach(address: [UInt8]) -> Bool {
    guard let index = runtimes.firstIndex(where: { $0.interface.address == address }) else {
      return false
    }
    runtimes.remove(at: index)
    if let source = NetAddress(address) { core.discardPending(source: source) }
    return true
  }

  @discardableResult
  public func addOnLink(prefix: [UInt8], length: Int) -> Bool {
    guard let address = NetAddress(prefix) else { return false }
    return routes.add(prefix: address, length: length)
  }

  @discardableResult
  public func removeOnLink(prefix: [UInt8], length: Int) -> Bool {
    guard let address = NetAddress(prefix) else { return false }
    return routes.remove(prefix: address, length: length)
  }

  /// Set or clear the router for destinations no on-link prefix covers.
  @discardableResult
  public func setGateway(family: IpFamily, _ address: [UInt8]?) -> Bool {
    let inline: NetAddress?
    if let address {
      guard let parsed = NetAddress(address) else { return false }
      inline = parsed
    } else {
      inline = nil
    }
    return routes.setGateway(family: family, inline)
  }

  /// The VLAN identifier a received frame belongs to: 0 for an untagged or
  /// priority-tagged frame, nil for a frame no link accepts.
  public static func vlanIdentifier(
    ofFrame frame: [UInt8], offloads: UInt32 = 0, vlanTag: UInt16 = 0
  ) -> UInt16? {
    frame.withPacketBytes {
      EthernetLinkCore.vlanIdentifier(ofFrame: $0, offloads: offloads, vlanTag: vlanTag)
    }
  }

  private func adaptDrop(_ drop: LinkDrop) -> LinkInput { .dropped(drop) }

  /// One received Ethernet frame where it lies, with the driver's offload
  /// report. An IP packet answer is a view of `frame`, or of the link's
  /// fixed input scratch when tag removal restated the frame; consume or
  /// copy it before changing either. Runtime control frames are also views
  /// whose bytes end with `emitView`, so no hosted array detour is needed.
  public func inputViews(
    _ frame: PacketBytes, offloads: UInt32 = 0, vlanTag: UInt16 = 0, at now: UInt64,
    emitView: (EthernetTransmitView) -> Bool
  ) -> EthernetLinkInput {
    withRuntimes { runtimes in
      core.input(
        frame, offloads: offloads, vlanTag: vlanTag, at: now,
        runtimes: &runtimes,
        emit: emitView)
    }
  }

  /// One received Ethernet frame, with the driver's offload report.
  public func input(
    _ frame: [UInt8], offloads: UInt32 = 0, vlanTag: UInt16 = 0, at now: UInt64,
    emit: (LinkFrame) -> Bool
  ) -> LinkInput {
    frame.withUnsafeBytes { raw in
      switch inputViews(
        PacketBytes(raw), offloads: offloads, vlanTag: vlanTag, at: now,
        emitView: { emit(LinkFrame($0)) })
      {
      case .packet(let packet): return .packet(Array(packet.base))
      case .consumed: return .consumed
      case .dropped(let drop): return adaptDrop(drop)
      }
    }
  }

  /// Write the link header of a packet whose payload is transmitted by
  /// reference into memory the caller owns. `packet` needs only the IP
  /// header. Control frames produced by resolution are synchronous views.
  /// This is the scatter transmit composition surface: no hosted array or
  /// packet copy is needed to resolve and publish one header.
  public func writeHeader(
    forPacket packet: UnsafeRawBufferPointer, at now: UInt64,
    into writer: inout PacketWriter, emitView: (EthernetTransmitView) -> Bool
  ) -> EthernetLinkHeader {
    withRuntimes { runtimes in
      core.writeHeader(
        forPacket: PacketBytes(packet), at: now, runtimes: &runtimes, into: &writer,
        emit: emitView)
    }
  }

  /// The link header for a packet whose payload is transmitted by
  /// reference. `packet` needs only the IP header.
  public func header(
    forPacket packet: UnsafeRawBufferPointer, at now: UInt64, emit: (LinkFrame) -> Bool
  ) -> LinkHeader {
    var room = [UInt8](repeating: 0, count: 18)
    let result: (EthernetLinkHeader, Int) = room.withUnsafeMutableBytes { raw in
      var writer = PacketWriter(raw)
      let answer = writeHeader(
        forPacket: packet, at: now, into: &writer,
        emitView: { emit(LinkFrame($0)) })
      return (answer, writer.count)
    }
    switch result.0 {
    case .written(let tag, let hardware):
      return .header(Array(room[..<result.1]), vlanTag: tag, hardwareTag: hardware)
    case .waiting: return .waiting
    case .unreachable(let reason): return .unreachable(reason)
    case .malformed: return .malformed
    }
  }

  /// Transmit one IP packet where it lies. `packet` is read synchronously;
  /// a packet the link holds for resolution is copied into its fixed
  /// output storage before this call returns. Each wire frame is likewise a
  /// view whose bytes end with `emitView`; a ring publishes or copies it
  /// before returning. `offloads` and `segmentSize` are the worker's
  /// request for the frame and pass through unchanged.
  public func outputViews(
    _ packet: PacketBytes, offloads: UInt32 = 0, segmentSize: UInt32 = 0, at now: UInt64,
    emitView: (EthernetTransmitView) -> Bool
  ) -> EthernetLinkOutput {
    withRuntimes { runtimes in
      core.output(
        packet, offloads: offloads, segmentSize: segmentSize, at: now,
        runtimes: &runtimes,
        emit: emitView)
    }
  }

  /// Transmit one IP packet. `offloads` and `segmentSize` are the worker's
  /// request for the frame and pass through unchanged.
  public func output(
    _ packet: [UInt8], offloads: UInt32 = 0, segmentSize: UInt32 = 0, at now: UInt64,
    emit: (LinkFrame) -> Bool
  ) -> LinkOutput {
    packet.withUnsafeBytes { raw in
      switch outputViews(
        PacketBytes(raw), offloads: offloads, segmentSize: segmentSize, at: now,
        emitView: { emit(LinkFrame($0)) })
      {
      case .sent: return .sent
      case .queued: return .queued
      case .backpressure: return .backpressure
      case .unreachable(let reason): return .unreachable(reason)
      case .malformed: return .malformed
      }
    }
  }

  /// Timer and transmit-ready service: retransmits probes, sends held
  /// packets whose next hop resolved and expires the rest. Frames are
  /// offered where the link wrote them; each view ends with `emitView`.
  public func serviceViews(at now: UInt64, emitView: (EthernetTransmitView) -> Bool) -> UInt64? {
    withRuntimes { runtimes in
      core.service(at: now, runtimes: &runtimes, emit: emitView)
    }
  }

  /// Hosted array compatibility form of link service.
  public func service(at now: UInt64, emit: (LinkFrame) -> Bool) -> UInt64? {
    serviceViews(at: now, emitView: { emit(LinkFrame($0)) })
  }

  /// Next hops that did not answer since the last call.
  public func takeUnreachable() -> [[UInt8]] {
    var out: [[UInt8]] = []
    core.drainUnreachable { out.append($0.bytes) }
    return out
  }

  /// Destination-unreachable messages for packets that had no route or
  /// whose next hop never answered, as IP packets for this worker.
  public func takeErrors() -> [[UInt8]] {
    var out: [[UInt8]] = []
    core.drainErrors { out.append(Array($0.base)) }
    return out
  }

  /// Packets currently held for address resolution.
  public var held: Int { core.held }
  public var droppedFrames: UInt64 { core.droppedFrames }
  public var droppedPackets: UInt64 { core.droppedPackets }

  /// A transport's forward progress confirms the next hop it goes through.
  @discardableResult
  public func confirmReachability(
    source: [UInt8], destination: [UInt8], at now: UInt64
  ) -> Bool {
    guard let sourceAddress = NetAddress(source), let destinationAddress = NetAddress(destination)
    else { return false }
    return withRuntimes { runtimes in
      core.confirmReachability(
        source: sourceAddress, destination: destinationAddress, at: now, runtimes: &runtimes)
    }
  }
}
