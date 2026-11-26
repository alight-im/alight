import TarwinDeviceKit
import UsbHost

// Paths and PCIe tunnels through the fabric (DeviceKit.md section 10.2
// item 3). A path is a chain of hop entries, one in each adapter the
// tunnel crosses; a PCIe tunnel is one path in each direction between the
// host router's PCIe downstream adapter and the device router's PCIe
// upstream adapter, with the adapters' link training on top.

/// One hop entry of the HOPS configuration space: two dwords per entry,
/// indexed by the input hop ID on the input adapter.
public struct Usb4HopEntry: Equatable, Sendable {
  public var nextHop: UInt16 = 0
  public var outPort: UInt8 = 0
  public var initialCredits: UInt8 = 0
  public var enable = false
  public var weight: UInt8 = 0
  public var priority: UInt8 = 0
  public var dropPackets = false
  public var ingressFlowControl = false
  public var egressFlowControl = false

  public init() {}

  public var dwords: [UInt32] {
    var lo: UInt32 = UInt32(nextHop & 0x7ff) | UInt32(outPort & 0x3f) << 11
      | UInt32(initialCredits & 0x7f) << 17
    if enable { lo |= 1 << 31 }
    var hi: UInt32 = UInt32(weight & 0xf) | UInt32(priority & 7) << 8
    if dropPackets { hi |= 1 << 11 }
    if ingressFlowControl { hi |= 1 << 24 }
    if egressFlowControl { hi |= 1 << 25 }
    return [lo, hi]
  }

  public init(dwords: [UInt32]) {
    guard dwords.count == 2 else { return }
    nextHop = UInt16(truncatingIfNeeded: dwords[0]) & 0x7ff
    outPort = UInt8(truncatingIfNeeded: dwords[0] >> 11) & 0x3f
    initialCredits = UInt8(truncatingIfNeeded: dwords[0] >> 17) & 0x7f
    enable = dwords[0] & 1 << 31 != 0
    weight = UInt8(truncatingIfNeeded: dwords[1]) & 0xf
    priority = UInt8(truncatingIfNeeded: dwords[1] >> 8) & 7
    dropPackets = dwords[1] & 1 << 11 != 0
    ingressFlowControl = dwords[1] & 1 << 24 != 0
    egressFlowControl = dwords[1] & 1 << 25 != 0
  }
}

/// PCIe adapter configuration register facts.
public enum Usb4PcieAdapter {
  /// ADP_PCIE_CS_0: LTSSM state in bits 28:25, path enable in bit 31.
  public static let stateRegister = 0
  public static let pathEnable: UInt32 = 1 << 31
  /// ADP_PCIE_CS_1: bit 0 enables the link's training.
  public static let controlRegister = 1
  public static let trainingEnable: UInt32 = 1

  public static func ltssm(_ dword: UInt32) -> UInt32 { dword >> 25 & 0xf }
  public static let ltssmL0: UInt32 = 6
}

/// Which way a tunnel's one-directional path runs.
public enum Usb4PathDirection: Sendable {
  case downstream
  case upstream
}

public enum Usb4TunnelError: Error, Equatable {
  /// The fabric has no unbroken lane chain to this router.
  case noRoute
  /// A hop ID is free nowhere along the chain.
  case noHopIDs
  /// An adapter the tunnel needs is missing or of the wrong type.
  case noAdapter
  /// A configuration access failed.
  case access(Usb4AccessError)
  /// The PCIe link did not train inside the time limit.
  case linkTrainingFailed
}

/// Establishes and tears down PCIe tunnels over an enumerated fabric.
public final class Usb4Tunneling {
  public let channel: Usb4ControlChannel
  public let delay: any UsbDelay
  /// Hop IDs 8 and up are free for tunnels (0 through 7 are the fabric's
  /// own); each direction takes one, as a pair.
  public private(set) var hopIDsInUse: Set<UInt16> = []
  /// PCIe tunnels in force, by the device router's route.
  public private(set) var pciTunnels: [UInt64: (downHop: UInt16, upHop: UInt16)] = [:]

  public init(channel: Usb4ControlChannel, delay: any UsbDelay) {
    self.channel = channel
    self.delay = delay
  }

  /// The lane links from the host router to `route`: each element is one
  /// crossing as (upstream router, its lane adapter toward the child,
  /// child router), in walking order. Nil when no trained lane chain
  /// leads there.
  public func links(to route: Usb4Route, topology: Usb4Topology)
    -> [(router: Usb4Route, lane: UInt8, child: Usb4Route)]?
  {
    guard route != .host else { return [] }
    var reversed: [(Usb4Route, UInt8, Usb4Route)] = []
    var current = route
    while current != .host {
      guard let up = current.up else { return nil }
      guard let node = topology.router(at: current) else { return nil }
      // This router's upstream lane must be trained, or nothing below it
      // is reachable.
      guard let lane = node.adapters.first(where: { $0.number == UInt8(node.upstreamPort) }),
        lane.type == .lane, lane.linkUp
      else { return nil }
      reversed.append((up.route, up.port, current))
      current = up.route
    }
    return reversed.reversed()
  }

  /// The hop legs of a PCIe tunnel in one direction, as (router, input
  /// adapter, output adapter) in wire order.
  func pcieLegs(to route: Usb4Route, topology: Usb4Topology, direction: Usb4PathDirection)
    -> [(router: Usb4Route, input: UInt8, output: UInt8)]?
  {
    guard let links = links(to: route, topology: topology), !links.isEmpty else { return nil }
    guard let hostNode = topology.router(at: .host),
      let hostPcie = hostNode.adapters.first(where: { $0.type == .pcieDown })?.number,
      let deviceNode = topology.router(at: route),
      let devicePcie = deviceNode.adapters.first(where: { $0.type == .pcieUp })?.number
    else { return nil }

    switch direction {
    case .downstream:
      // In at the host's PCIe downstream adapter, out on the first lane;
      // each router enters on its upstream lane and leaves toward the
      // next; the last router ends at its PCIe upstream adapter.
      var legs: [(router: Usb4Route, input: UInt8, output: UInt8)] = [
        (.host, hostPcie, links[0].lane)
      ]
      for index in links.indices {
        let child = links[index].child
        guard let node = topology.router(at: child) else { return nil }
        let inLane = UInt8(node.upstreamPort)
        let output = index + 1 < links.count ? links[index + 1].lane : devicePcie
        legs.append((child, inLane, output))
      }
      return legs

    case .upstream:
      // The mirror: in at the device's PCIe upstream adapter, out on its
      // upstream lane; each intermediate router enters on the lane facing
      // the device and leaves on its upstream lane; the host ends at its
      // PCIe downstream adapter.
      var legs: [(router: Usb4Route, input: UInt8, output: UInt8)] = []
      let last = links.count - 1
      let deviceUpstream = UInt8(deviceNode.upstreamPort)
      legs.append((links[last].child, devicePcie, deviceUpstream))
      if links.count == 1 {
        legs.append((.host, links[0].lane, hostPcie))
      } else {
        for index in stride(from: last - 1, through: 0, by: -1) {
          let child = links[index].child
          guard let node = topology.router(at: child) else { return nil }
          let inLane = links[index + 1].lane
          let output = index == 0 ? hostPcie : UInt8(node.upstreamPort)
          let router = index == 0 ? Usb4Route.host : child
          legs.append((router, inLane, output))
        }
        if last - 1 < 0 { return nil }
      }
      return legs
    }
  }

  private func allocateHopPair() -> (UInt16, UInt16)? {
    var candidate: UInt16 = 8
    while hopIDsInUse.contains(candidate) || hopIDsInUse.contains(candidate &+ 1) {
      candidate &+= 2
      if candidate > 0x7fe { return nil }
    }
    hopIDsInUse.insert(candidate)
    hopIDsInUse.insert(candidate &+ 1)
    return (candidate, candidate &+ 1)
  }

  private func releaseHopPair(_ hop: UInt16) {
    hopIDsInUse.remove(hop)
    hopIDsInUse.remove(hop &+ 1)
  }

  /// Writes one hop entry. Entries are indexed by input hop ID on the
  /// input adapter, two dwords each.
  private func writeHop(
    route: Usb4Route, adapter: UInt8, hopID: UInt16, entry: Usb4HopEntry, now: inout UInt64
  ) -> Result<Void, Usb4TunnelError> {
    switch channel.writeConfig(
      route: route, port: adapter, space: .hops, offset: Int(hopID) * 2, data: entry.dwords,
      delay: delay, now: &now)
    {
    case .success: return .success(())
    case let .failure(error): return .failure(.access(error))
    }
  }

  /// Establishes a PCIe tunnel to the device router at `route`. The
  /// tunnel is in force when this returns success.
  public func establishPCIeTunnel(
    to route: Usb4Route, topology: Usb4Topology, now: inout UInt64
  ) -> Result<Void, Usb4TunnelError> {
    guard pciTunnels[route.raw] == nil else { return .success(()) }
    guard let downLegs = pcieLegs(to: route, topology: topology, direction: .downstream),
      let upLegs = pcieLegs(to: route, topology: topology, direction: .upstream)
    else { return .failure(.noRoute) }
    guard let hostNode = topology.router(at: .host),
      let hostPcie = hostNode.adapters.first(where: { $0.type == .pcieDown })?.number,
      let deviceNode = topology.router(at: route),
      let devicePcie = deviceNode.adapters.first(where: { $0.type == .pcieUp })?.number
    else { return .failure(.noAdapter) }
    guard let (downHop, upHop) = allocateHopPair() else { return .failure(.noHopIDs) }

    // Program both directions: an enabled, flow-controlled entry in every
    // adapter the path crosses, terminating at the far end's PCIe
    // adapter.
    var programmed = true
    for (legs, hop) in [(downLegs, downHop), (upLegs, upHop)] {
      for index in legs.indices where programmed {
        let leg = legs[index]
        var entry = Usb4HopEntry()
        entry.enable = true
        entry.initialCredits = 1
        entry.weight = 1
        entry.ingressFlowControl = true
        entry.egressFlowControl = true
        entry.outPort = leg.output
        entry.nextHop = index == legs.indices.last ? 0 : hop
        if case .failure = writeHop(
          route: leg.router, adapter: leg.input, hopID: hop, entry: entry, now: &now)
        {
          programmed = false
        }
      }
    }
    guard programmed else {
      releaseHopPair(downHop)
      return .failure(.access(.timedOut))
    }

    // Enable both ends' paths and the device end's link training.
    for (router, adapter) in [(Usb4Route.host, hostPcie), (route, devicePcie)] {
      guard case let .success(dword) = channel.readConfig(
        route: router, port: adapter, space: .port, offset: Usb4PcieAdapter.stateRegister,
        length: 1, delay: delay, now: &now)
      else {
        releaseHopPair(downHop)
        return .failure(.access(.timedOut))
      }
      if case let .failure(error) = channel.writeConfig(
        route: router, port: adapter, space: .port, offset: Usb4PcieAdapter.stateRegister,
        data: [dword[0] | Usb4PcieAdapter.pathEnable], delay: delay, now: &now)
      {
        releaseHopPair(downHop)
        return .failure(.access(error))
      }
    }
    if case let .failure(error) = channel.writeConfig(
      route: route, port: devicePcie, space: .port, offset: Usb4PcieAdapter.controlRegister,
      data: [Usb4PcieAdapter.trainingEnable], delay: delay, now: &now)
    {
      releaseHopPair(downHop)
      return .failure(.access(error))
    }

    // Poll LTSSM for L0, bounded.
    var waited: UInt64 = 0
    var trained = false
    while waited < 100_000 {
      if case let .success(dword) = channel.readConfig(
        route: route, port: devicePcie, space: .port, offset: Usb4PcieAdapter.stateRegister,
        length: 1, delay: delay, now: &now),
        Usb4PcieAdapter.ltssm(dword[0]) == Usb4PcieAdapter.ltssmL0
      {
        trained = true
        break
      }
      delay.wait(microseconds: 100)
      now &+= 100
      waited &+= 100
    }
    guard trained else {
      releaseHopPair(downHop)
      return .failure(.linkTrainingFailed)
    }
    pciTunnels[route.raw] = (downHop, upHop)
    return .success(())
  }

  /// Tears the tunnel to `route` down: entries dropped, hop IDs given
  /// back.
  public func removePCIeTunnel(to route: Usb4Route, topology: Usb4Topology, now: inout UInt64) {
    guard let tunnel = pciTunnels.removeValue(forKey: route.raw) else { return }
    var dead = Usb4HopEntry()
    dead.enable = false
    for direction in [Usb4PathDirection.downstream, .upstream] {
      guard let legs = pcieLegs(to: route, topology: topology, direction: direction) else {
        continue
      }
      let hop = direction == .downstream ? tunnel.downHop : tunnel.upHop
      for leg in legs {
        _ = writeHop(route: leg.router, adapter: leg.input, hopID: hop, entry: dead, now: &now)
      }
    }
    releaseHopPair(tunnel.downHop)
  }
}

/// The approval decision of DeviceKit.md 10.2 item 3: a PCIe tunnel to a
/// device the system has not seen is established only after the user
/// approves the device while the system is unlocked. The policy is the
/// system service's; the driver never approves by itself.
public protocol Usb4TunnelPolicy: Sendable {
  /// Whether the system is unlocked right now; approval is impossible
  /// while it is not.
  var systemUnlocked: Bool { get }
  /// Whether this device identity is approved for PCIe tunneling, either
  /// from before or by asking the user now.
  func approvePCIeTunnel(vendorID: UInt16, deviceID: UInt16, route: Usb4Route) -> Bool
}

/// Applies the tunnel policy to a fabric: for every device router with a
/// PCIe upstream adapter, the tunnel the policy allows, never more.
public struct Usb4TunnelManager {
  public let tunneling: Usb4Tunneling
  public let policy: any Usb4TunnelPolicy

  public init(tunneling: Usb4Tunneling, policy: any Usb4TunnelPolicy) {
    self.tunneling = tunneling
    self.policy = policy
  }

  /// Routers whose tunnel waits on approval, by route.
  public private(set) var pendingApproval: Set<UInt64> = []

  /// Walks the topology and establishes every approvable PCIe tunnel.
  /// Returns the routes newly tunneled.
  @discardableResult
  public mutating func apply(topology: Usb4Topology, now: inout UInt64) -> [Usb4Route] {
    var established: [Usb4Route] = []
    for router in topology.routers where router.route != .host {
      guard router.adapters.contains(where: { $0.type == .pcieUp }) else { continue }
      guard tunneling.pciTunnels[router.route.raw] == nil else { continue }
      guard policy.systemUnlocked,
        policy.approvePCIeTunnel(
          vendorID: router.vendorID, deviceID: router.deviceID, route: router.route)
      else {
        pendingApproval.insert(router.route.raw)
        continue
      }
      if case .success = tunneling.establishPCIeTunnel(to: router.route, topology: topology, now: &now) {
        pendingApproval.remove(router.route.raw)
        established.append(router.route)
      }
    }
    return established
  }
}
