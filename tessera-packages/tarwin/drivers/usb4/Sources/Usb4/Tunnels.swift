import TarwinDeviceKit
import UsbHost

// Paths and protocol tunnels through the fabric (DeviceKit.md section 10.2
// item 3). A path is a chain of hop entries, one in each adapter the tunnel
// crosses. The protocol adapters at its ends are reached on HopID 8, as USB4
// gives PCIe and USB3 tunnels; lane adapters in between are given HopIDs that
// are free on both sides of the link, so tunnels that share a lane do not
// overwrite one another.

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

/// USB3 adapter configuration register facts.
public enum Usb4Usb3Adapter {
  /// ADP_USB3_CS_0: path enable in bit 31. Bit 30 is the adapter's own
  /// valid bit and is never written by the connection manager.
  public static let stateRegister = 0
  public static let pathEnable: UInt32 = 1 << 31
}

/// DisplayPort adapter configuration register facts. USB4 fixes the
/// protocol-end HopIDs: video is 9 and AUX is 8 in both directions.
public enum Usb4DisplayPortAdapter {
  /// ADP_DP_CS_0: video enable in bit 31, AUX enable in bit 30.
  public static let stateRegister = 0
  public static let videoEnable: UInt32 = 1 << 31
  public static let auxEnable: UInt32 = 1 << 30
  /// DP_STATUS_CTRL on the OUT adapter and ADP_DP_CS_3 on the IN adapter.
  public static let statusControlRegister = 6
  public static let hotplugClearRegister = 3
  public static let connectionManagerHandshake: UInt32 = 1 << 25
  public static let usb4Flag: UInt32 = 1 << 26
  public static let hotplugClear: UInt32 = 1 << 9
  /// DP_LOCAL_CAP and DP_REMOTE_CAP.
  public static let localCapabilityRegister = 4
  public static let remoteCapabilityRegister = 5

  public static let videoHop: UInt16 = 9
  public static let auxHop: UInt16 = 8
}

/// One DisplayPort tunnel's protocol adapters. Several tunnels can end at
/// routers on the same route only when their adapter pair differs, so the
/// pair is part of the tunnel's identity.
public struct Usb4DisplayPortTunnel: Hashable, Sendable {
  public var route: UInt64
  public var hostAdapter: UInt8
  public var deviceAdapter: UInt8

  public init(route: Usb4Route, hostAdapter: UInt8, deviceAdapter: UInt8) {
    self.route = route.raw
    self.hostAdapter = hostAdapter
    self.deviceAdapter = deviceAdapter
  }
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
  /// The DisplayPort OUT adapter did not answer the connection-manager
  /// capability-exchange handshake inside the time limit.
  case displayPortHandshakeTimedOut
}

private enum Usb4TunnelProtocol {
  case pcie, usb3, displayPortVideo, displayPortAux

  var priority: UInt8 {
    switch self {
    case .displayPortVideo: return 1
    case .displayPortAux: return 2
    case .pcie, .usb3: return 3
    }
  }
  var weight: UInt8 {
    switch self {
    case .pcie, .displayPortVideo, .displayPortAux: return 1
    case .usb3: return 2
    }
  }
}

private struct Usb4Leg {
  var router: Usb4Route
  var input: UInt8
  var output: UInt8
}

private struct Usb4AllocatedHop {
  var leg: Usb4Leg
  var inputHop: UInt16
  var nextHop: UInt16
}

private struct Usb4HopKey: Hashable {
  var route: UInt64
  var adapter: UInt8
  var output: Bool
}

/// Establishes and tears down PCIe, USB3 and DisplayPort tunnels over an
/// enumerated fabric.
public final class Usb4Tunneling {
  public let channel: Usb4ControlChannel
  public let delay: any UsbDelay
  /// Hop IDs currently reserved anywhere in the fabric. HopID 8 and up are
  /// free for tunnels; 0 through 7 are the fabric's own.
  public private(set) var hopIDsInUse: Set<UInt16> = []
  /// PCIe tunnels in force, by the device router's route, with the HopID
  /// each direction has at its protocol adapters. USB4 PCIe tunnels use
  /// HopID 8 at both ends.
  public private(set) var pciTunnels: [UInt64: (downHop: UInt16, upHop: UInt16)] = [:]
  /// USB3 tunnels in force, by the device router's route.
  public private(set) var usb3Tunnels: Set<UInt64> = []
  /// DisplayPort tunnels in force, by their adapter pair.
  public private(set) var displayPortTunnels: Set<Usb4DisplayPortTunnel> = []

  private static let firstTunnelHop: UInt16 = 8
  private var inputHopIDs: [Usb4HopKey: Set<UInt16>] = [:]
  private var outputHopIDs: [Usb4HopKey: Set<UInt16>] = [:]
  private var pciPaths: [UInt64: (downstream: [Usb4AllocatedHop], upstream: [Usb4AllocatedHop])] = [:]
  private var usb3Paths: [UInt64: (downstream: [Usb4AllocatedHop], upstream: [Usb4AllocatedHop])] = [:]
  private var displayPortPaths: [
    Usb4DisplayPortTunnel: (
      video: [Usb4AllocatedHop], auxOut: [Usb4AllocatedHop], auxIn: [Usb4AllocatedHop])
  ] = [:]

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

  /// The hop legs of a protocol tunnel in one direction, as (router, input
  /// adapter, output adapter) in wire order.
  private func protocolLegs(
    to route: Usb4Route, topology: Usb4Topology, direction: Usb4PathDirection,
    hostType: Usb4AdapterType, deviceType: Usb4AdapterType,
    hostAdapter requestedHostAdapter: UInt8? = nil, deviceAdapter requestedDeviceAdapter: UInt8? = nil
  ) -> [Usb4Leg]? {
    guard let links = links(to: route, topology: topology), !links.isEmpty else { return nil }
    guard let hostNode = topology.router(at: .host),
      let deviceNode = topology.router(at: route)
    else { return nil }
    func adapterNumber(in node: Usb4RouterNode, type: Usb4AdapterType, requested: UInt8?) -> UInt8? {
      if let requested {
        guard node.adapters.contains(where: { $0.number == requested && $0.type == type }) else {
          return nil
        }
        return requested
      }
      return node.adapters.first(where: { $0.type == type })?.number
    }
    guard let hostAdapter = adapterNumber(in: hostNode, type: hostType, requested: requestedHostAdapter),
      let deviceAdapter = adapterNumber(in: deviceNode, type: deviceType, requested: requestedDeviceAdapter)
    else { return nil }

    switch direction {
    case .downstream:
      // In at the host's protocol downstream adapter, out on the first
      // lane; each router enters on its upstream lane and leaves toward
      // the next; the last router ends at its protocol upstream adapter.
      var legs = [Usb4Leg(router: .host, input: hostAdapter, output: links[0].lane)]
      for index in links.indices {
        let child = links[index].child
        guard let node = topology.router(at: child) else { return nil }
        let output = index + 1 < links.count ? links[index + 1].lane : deviceAdapter
        legs.append(Usb4Leg(router: child, input: UInt8(node.upstreamPort), output: output))
      }
      return legs

    case .upstream:
      // The mirror: in at the device's protocol upstream adapter, out on
      // its upstream lane; every intermediate router enters on the lane
      // facing the device and leaves on its upstream lane; the host ends
      // at its protocol downstream adapter.
      let deviceUpstream = UInt8(deviceNode.upstreamPort)
      var legs = [Usb4Leg(router: route, input: deviceAdapter, output: deviceUpstream)]
      if links.count > 1 {
        for index in stride(from: links.count - 2, through: 0, by: -1) {
          let child = links[index].child
          guard let node = topology.router(at: child) else { return nil }
          legs.append(
            Usb4Leg(
              router: child, input: links[index + 1].lane, output: UInt8(node.upstreamPort)))
        }
      }
      legs.append(Usb4Leg(router: .host, input: links[0].lane, output: hostAdapter))
      return legs
    }
  }

  /// The hop legs of a PCIe tunnel in one direction, as (router, input
  /// adapter, output adapter) in wire order.
  func pcieLegs(to route: Usb4Route, topology: Usb4Topology, direction: Usb4PathDirection)
    -> [(router: Usb4Route, input: UInt8, output: UInt8)]?
  {
    protocolLegs(
      to: route, topology: topology, direction: direction, hostType: .pcieDown,
      deviceType: .pcieUp)?.map { ($0.router, $0.input, $0.output) }
  }

  /// The hop legs of a USB3 tunnel in one direction, as (router, input
  /// adapter, output adapter) in wire order.
  func usb3Legs(to route: Usb4Route, topology: Usb4Topology, direction: Usb4PathDirection)
    -> [(router: Usb4Route, input: UInt8, output: UInt8)]?
  {
    protocolLegs(
      to: route, topology: topology, direction: direction, hostType: .usb3Down,
      deviceType: .usb3Up)?.map { ($0.router, $0.input, $0.output) }
  }

  private func key(_ route: Usb4Route, _ adapter: UInt8, output: Bool) -> Usb4HopKey {
    Usb4HopKey(route: route.raw, adapter: adapter, output: output)
  }

  private func hopIDs(_ key: Usb4HopKey) -> Set<UInt16> {
    key.output ? outputHopIDs[key] ?? [] : inputHopIDs[key] ?? []
  }

  private func reserve(_ hop: UInt16, _ key: Usb4HopKey) -> Bool {
    guard !hopIDs(key).contains(hop) else { return false }
    if key.output {
      outputHopIDs[key, default: []].insert(hop)
    } else {
      inputHopIDs[key, default: []].insert(hop)
    }
    hopIDsInUse.insert(hop)
    return true
  }

  private func release(_ hop: UInt16, _ key: Usb4HopKey) {
    if key.output {
      outputHopIDs[key]?.remove(hop)
      if outputHopIDs[key]?.isEmpty == true { outputHopIDs[key] = nil }
    } else {
      inputHopIDs[key]?.remove(hop)
      if inputHopIDs[key]?.isEmpty == true { inputHopIDs[key] = nil }
    }
    hopIDsInUse = Set(inputHopIDs.values.flatMap { $0 }.map { $0 })
      .union(outputHopIDs.values.flatMap { $0 }.map { $0 })
  }

  private func adapter(_ topology: Usb4Topology, route: Usb4Route, number: UInt8) -> Usb4Adapter? {
    topology.router(at: route)?.adapters.first { $0.number == number }
  }

  private func releaseAllocated(_ path: [Usb4AllocatedHop]) {
    for hop in path {
      release(hop.inputHop, key(hop.leg.router, hop.leg.input, output: false))
      release(hop.nextHop, key(hop.leg.router, hop.leg.output, output: true))
    }
  }

  /// Allocates the input HopID of every leg and the output HopID each hop
  /// entry names. Protocol ends are fixed at `endpointHop` (8 for PCIe,
  /// USB3 and DisplayPort AUX, 9 for DisplayPort video). An intermediate
  /// HopID must be free both as output on this side of the lane and as
  /// input on the next input adapter, because the same number crosses the
  /// lane.
  private func allocatePath(
    _ legs: [Usb4Leg], topology: Usb4Topology, endpointHop: UInt16 = Usb4Tunneling.firstTunnelHop
  ) -> [Usb4AllocatedHop]? {
    var allocated: [(hop: UInt16, key: Usb4HopKey)] = []
    var path: [Usb4AllocatedHop] = []
    var inputHop = endpointHop

    func rollback() {
      for allocation in allocated.reversed() { release(allocation.hop, allocation.key) }
    }

    for index in legs.indices {
      let leg = legs[index]
      guard let inputAdapter = adapter(topology, route: leg.router, number: leg.input),
        inputHop <= inputAdapter.maxInputHopID
      else {
        rollback()
        return nil
      }
      let inputKey = key(leg.router, leg.input, output: false)
      guard reserve(inputHop, inputKey) else {
        rollback()
        return nil
      }
      allocated.append((inputHop, inputKey))

      let outputKey = key(leg.router, leg.output, output: true)
      let nextHop: UInt16
      if index == legs.count - 1 {
        nextHop = endpointHop
        guard let outputAdapter = adapter(topology, route: leg.router, number: leg.output),
          nextHop <= outputAdapter.maxOutputHopID,
          reserve(nextHop, outputKey)
        else {
          rollback()
          return nil
        }
        allocated.append((nextHop, outputKey))
      } else {
        guard let outputAdapter = adapter(topology, route: leg.router, number: leg.output),
          let nextInput = adapter(
            topology, route: legs[index + 1].router, number: legs[index + 1].input)
        else {
          rollback()
          return nil
        }
        let nextInputKey = key(legs[index + 1].router, legs[index + 1].input, output: false)
        let ceiling = min(outputAdapter.maxOutputHopID, nextInput.maxInputHopID)
        var chosen: UInt16?
        var candidate = Self.firstTunnelHop
        while candidate <= ceiling {
          if !hopIDs(outputKey).contains(candidate), !hopIDs(nextInputKey).contains(candidate) {
            chosen = candidate
            break
          }
          candidate &+= 1
        }
        guard let found = chosen, reserve(found, outputKey) else {
          rollback()
          return nil
        }
        nextHop = found
        allocated.append((found, outputKey))
      }
      path.append(Usb4AllocatedHop(leg: leg, inputHop: inputHop, nextHop: nextHop))
      inputHop = nextHop
    }
    return path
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

  private func entry(
    for hop: Usb4AllocatedHop, topology: Usb4Topology, protocolKind: Usb4TunnelProtocol
  ) -> Usb4HopEntry {
    var entry = Usb4HopEntry()
    entry.enable = true
    let inputType = adapter(topology, route: hop.leg.router, number: hop.leg.input)?.type
    switch protocolKind {
    case .pcie, .usb3:
      // A lane adapter's input buffer is larger than a protocol adapter's.
      // Without credit allocation the architectural fallback is sixteen
      // credits on a lane and seven on a protocol adapter.
      entry.initialCredits = inputType == .lane ? 16 : 7
      entry.ingressFlowControl = true
      entry.egressFlowControl = true
    case .displayPortVideo:
      // Video is isochronous: packets are never flow-controlled. In the
      // architectural fallback a video input is given as many dedicated
      // credits as the small fabric model can guarantee, capped by the
      // specification's non-flow-controlled allocation.
      entry.initialCredits = inputType == .lane ? 12 : 7
    case .displayPortAux:
      // AUX is control traffic: one credit is the architectural fallback,
      // with flow control on so a slow display endpoint cannot lose it.
      entry.initialCredits = 1
      entry.ingressFlowControl = true
      entry.egressFlowControl = true
    }
    entry.weight = protocolKind.weight
    entry.priority = protocolKind.priority
    entry.outPort = hop.leg.output
    entry.nextHop = hop.nextHop
    return entry
  }

  private func disable(_ written: [Usb4AllocatedHop], now: inout UInt64) {
    var dead = Usb4HopEntry()
    dead.enable = false
    for hop in written.reversed() {
      _ = writeHop(
        route: hop.leg.router, adapter: hop.leg.input, hopID: hop.inputHop, entry: dead, now: &now)
    }
  }

  private func programPath(
    _ path: [Usb4AllocatedHop], topology: Usb4Topology, protocolKind: Usb4TunnelProtocol,
    now: inout UInt64
  ) -> Usb4TunnelError? {
    var written: [Usb4AllocatedHop] = []
    for hop in path {
      switch writeHop(
        route: hop.leg.router, adapter: hop.leg.input, hopID: hop.inputHop,
        entry: entry(for: hop, topology: topology, protocolKind: protocolKind), now: &now)
      {
      case .success:
        written.append(hop)
      case let .failure(error):
        disable(written, now: &now)
        return error
      }
    }
    return nil
  }

  private func programTunnel(
    downstream: [Usb4AllocatedHop], upstream: [Usb4AllocatedHop], topology: Usb4Topology,
    protocolKind: Usb4TunnelProtocol, now: inout UInt64
  ) -> Usb4TunnelError? {
    if let error = programPath(
      downstream, topology: topology, protocolKind: protocolKind, now: &now)
    {
      return error
    }
    if let error = programPath(upstream, topology: topology, protocolKind: protocolKind, now: &now) {
      disable(downstream, now: &now)
      return error
    }
    return nil
  }

  private func discardTunnel(
    downstream: [Usb4AllocatedHop], upstream: [Usb4AllocatedHop], now: inout UInt64
  ) {
    disable(downstream, now: &now)
    disable(upstream, now: &now)
    releaseAllocated(downstream)
    releaseAllocated(upstream)
  }

  private func tunnelLegs(
    to route: Usb4Route, topology: Usb4Topology, hostType: Usb4AdapterType,
    deviceType: Usb4AdapterType, hostAdapter requestedHostAdapter: UInt8? = nil,
    deviceAdapter requestedDeviceAdapter: UInt8? = nil
  ) -> (downstream: [Usb4Leg], upstream: [Usb4Leg], hostAdapter: UInt8, deviceAdapter: UInt8)? {
    guard let downstream = protocolLegs(
      to: route, topology: topology, direction: .downstream, hostType: hostType,
      deviceType: deviceType, hostAdapter: requestedHostAdapter,
      deviceAdapter: requestedDeviceAdapter),
      let upstream = protocolLegs(
        to: route, topology: topology, direction: .upstream, hostType: hostType,
        deviceType: deviceType, hostAdapter: requestedHostAdapter,
        deviceAdapter: requestedDeviceAdapter),
      let first = downstream.first, let last = downstream.last
    else { return nil }
    return (downstream, upstream, first.input, last.output)
  }

  /// Establishes a PCIe tunnel to the device router at `route`. The
  /// tunnel is in force when this returns success.
  public func establishPCIeTunnel(
    to route: Usb4Route, topology: Usb4Topology, now: inout UInt64
  ) -> Result<Void, Usb4TunnelError> {
    guard pciTunnels[route.raw] == nil else { return .success(()) }
    guard links(to: route, topology: topology) != nil else { return .failure(.noRoute) }
    guard let legs = tunnelLegs(
      to: route, topology: topology, hostType: .pcieDown, deviceType: .pcieUp)
    else { return .failure(.noAdapter) }
    guard let downPath = allocatePath(legs.downstream, topology: topology) else {
      return .failure(.noHopIDs)
    }
    guard let upPath = allocatePath(legs.upstream, topology: topology) else {
      releaseAllocated(downPath)
      return .failure(.noHopIDs)
    }

    if let error = programTunnel(
      downstream: downPath, upstream: upPath, topology: topology, protocolKind: .pcie, now: &now)
    {
      releaseAllocated(downPath)
      releaseAllocated(upPath)
      return .failure(error)
    }

    func abandon() {
      // The adapter writes are idempotent: whether the failure came
      // before or after either one, a failed establishment leaves neither
      // end enabled.
      _ = setAdapterBit(
        router: .host, adapter: legs.hostAdapter, register: Usb4PcieAdapter.stateRegister,
        bit: Usb4PcieAdapter.pathEnable, enabled: false, now: &now)
      _ = setAdapterBit(
        router: route, adapter: legs.deviceAdapter, register: Usb4PcieAdapter.stateRegister,
        bit: Usb4PcieAdapter.pathEnable, enabled: false, now: &now)
      _ = channel.writeConfig(
        route: route, port: legs.deviceAdapter, space: .port,
        offset: Usb4PcieAdapter.controlRegister, data: [0], delay: delay, now: &now)
      discardTunnel(downstream: downPath, upstream: upPath, now: &now)
    }

    // Enable both ends' paths and the device end's link training.
    for (router, adapter) in [(Usb4Route.host, legs.hostAdapter), (route, legs.deviceAdapter)] {
      switch setAdapterBit(
        router: router, adapter: adapter, register: Usb4PcieAdapter.stateRegister,
        bit: Usb4PcieAdapter.pathEnable, enabled: true, now: &now)
      {
      case .success: break
      case let .failure(error):
        abandon()
        return .failure(error)
      }
    }
    if case let .failure(error) = channel.writeConfig(
      route: route, port: legs.deviceAdapter, space: .port,
      offset: Usb4PcieAdapter.controlRegister, data: [Usb4PcieAdapter.trainingEnable],
      delay: delay, now: &now)
    {
      abandon()
      return .failure(.access(error))
    }

    // Poll LTSSM for L0, bounded.
    var waited: UInt64 = 0
    var trained = false
    while waited < 100_000 {
      if case let .success(dword) = channel.readConfig(
        route: route, port: legs.deviceAdapter, space: .port,
        offset: Usb4PcieAdapter.stateRegister, length: 1, delay: delay, now: &now),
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
      abandon()
      return .failure(.linkTrainingFailed)
    }
    pciPaths[route.raw] = (downPath, upPath)
    pciTunnels[route.raw] = (Self.firstTunnelHop, Self.firstTunnelHop)
    return .success(())
  }

  /// Tears the PCIe tunnel to `route` down: entries dropped, hop IDs
  /// given back and both adapters' path enable bits cleared.
  public func removePCIeTunnel(to route: Usb4Route, topology: Usb4Topology, now: inout UInt64) {
    guard let paths = pciPaths.removeValue(forKey: route.raw) else { return }
    pciTunnels.removeValue(forKey: route.raw)
    if let first = paths.downstream.first, let last = paths.downstream.last {
      _ = setAdapterBit(
        router: .host, adapter: first.leg.input, register: Usb4PcieAdapter.stateRegister,
        bit: Usb4PcieAdapter.pathEnable, enabled: false, now: &now)
      _ = setAdapterBit(
        router: route, adapter: last.leg.output, register: Usb4PcieAdapter.stateRegister,
        bit: Usb4PcieAdapter.pathEnable, enabled: false, now: &now)
      _ = channel.writeConfig(
        route: route, port: last.leg.output, space: .port,
        offset: Usb4PcieAdapter.controlRegister, data: [0], delay: delay, now: &now)
    }
    discardTunnel(downstream: paths.downstream, upstream: paths.upstream, now: &now)
  }

  /// Establishes a USB3 tunnel to the device router at `route`. USB3
  /// devices are part of the platform's own I/O and need no user approval;
  /// the tunnel is in force when this returns success.
  public func establishUSB3Tunnel(
    to route: Usb4Route, topology: Usb4Topology, now: inout UInt64
  ) -> Result<Void, Usb4TunnelError> {
    guard !usb3Tunnels.contains(route.raw) else { return .success(()) }
    guard links(to: route, topology: topology) != nil else { return .failure(.noRoute) }
    guard let legs = tunnelLegs(
      to: route, topology: topology, hostType: .usb3Down, deviceType: .usb3Up)
    else { return .failure(.noAdapter) }
    guard let downPath = allocatePath(legs.downstream, topology: topology) else {
      return .failure(.noHopIDs)
    }
    guard let upPath = allocatePath(legs.upstream, topology: topology) else {
      releaseAllocated(downPath)
      return .failure(.noHopIDs)
    }

    if let error = programTunnel(
      downstream: downPath, upstream: upPath, topology: topology, protocolKind: .usb3, now: &now)
    {
      releaseAllocated(downPath)
      releaseAllocated(upPath)
      return .failure(error)
    }

    var enabledAdapters: [(router: Usb4Route, adapter: UInt8)] = []
    for (router, adapter) in [(Usb4Route.host, legs.hostAdapter), (route, legs.deviceAdapter)] {
      switch setAdapterBit(
        router: router, adapter: adapter, register: Usb4Usb3Adapter.stateRegister,
        bit: Usb4Usb3Adapter.pathEnable, enabled: true, now: &now)
      {
      case .success:
        enabledAdapters.append((router, adapter))
      case let .failure(error):
        for enabled in enabledAdapters.reversed() {
          _ = setAdapterBit(
            router: enabled.router, adapter: enabled.adapter,
            register: Usb4Usb3Adapter.stateRegister, bit: Usb4Usb3Adapter.pathEnable,
            enabled: false, now: &now)
        }
        discardTunnel(downstream: downPath, upstream: upPath, now: &now)
        return .failure(error)
      }
    }
    usb3Paths[route.raw] = (downPath, upPath)
    usb3Tunnels.insert(route.raw)
    return .success(())
  }

  /// Tears the USB3 tunnel to `route` down: adapters disabled, entries
  /// dropped and hop IDs given back.
  public func removeUSB3Tunnel(to route: Usb4Route, topology: Usb4Topology, now: inout UInt64) {
    guard let paths = usb3Paths.removeValue(forKey: route.raw) else { return }
    usb3Tunnels.remove(route.raw)
    if let first = paths.downstream.first, let last = paths.downstream.last {
      _ = setAdapterBit(
        router: .host, adapter: first.leg.input, register: Usb4Usb3Adapter.stateRegister,
        bit: Usb4Usb3Adapter.pathEnable, enabled: false, now: &now)
      _ = setAdapterBit(
        router: route, adapter: last.leg.output, register: Usb4Usb3Adapter.stateRegister,
        bit: Usb4Usb3Adapter.pathEnable, enabled: false, now: &now)
    }
    discardTunnel(downstream: paths.downstream, upstream: paths.upstream, now: &now)
  }

  // MARK: DisplayPort

  private func discardDisplayPortTunnel(
    video: [Usb4AllocatedHop], auxOut: [Usb4AllocatedHop], auxIn: [Usb4AllocatedHop],
    now: inout UInt64
  ) {
    disable(video, now: &now)
    disable(auxOut, now: &now)
    disable(auxIn, now: &now)
    releaseAllocated(video)
    releaseAllocated(auxOut)
    releaseAllocated(auxIn)
  }

  /// The bounded connection-manager handshake of a USB4 DisplayPort OUT
  /// adapter. Setting CMHS with UF asks the adapter to take part in the
  /// capability exchange; the adapter clears CMHS when it is ready.
  private func displayPortHandshake(
    route: Usb4Route, adapter: UInt8, now: inout UInt64
  ) -> Usb4TunnelError? {
    func read() -> Result<UInt32, Usb4TunnelError> {
      switch channel.readConfig(
        route: route, port: adapter, space: .port,
        offset: Usb4DisplayPortAdapter.statusControlRegister, length: 1, delay: delay, now: &now)
      {
      case let .failure(error): return .failure(.access(error))
      case let .success(dword):
        guard let value = dword.first else { return .failure(.access(.timedOut)) }
        return .success(value)
      }
    }
    let current: UInt32
    switch read() {
    case let .failure(error): return error
    case let .success(value): current = value
    }
    if case let .failure(error) = channel.writeConfig(
      route: route, port: adapter, space: .port,
      offset: Usb4DisplayPortAdapter.statusControlRegister,
      data: [current | Usb4DisplayPortAdapter.usb4Flag | Usb4DisplayPortAdapter.connectionManagerHandshake],
      delay: delay, now: &now)
    {
      return .access(error)
    }
    var waited: UInt64 = 0
    while waited < 3_000_000 {
      switch read() {
      case let .failure(error): return error
      case let .success(value):
        if value & Usb4DisplayPortAdapter.connectionManagerHandshake == 0 { return nil }
      }
      delay.wait(microseconds: 100)
      now &+= 100
      waited &+= 100
    }
    return .displayPortHandshakeTimedOut
  }

  /// Exchanges the local capabilities of the two protocol ends. This
  /// implementation carries the adapters' unreduced rate and lane fields:
  /// the fabric path allocator does not yet model lane bandwidth, so it has
  /// no narrower constraint it could honestly write back.
  private func exchangeDisplayPortCapabilities(
    route: Usb4Route, hostAdapter: UInt8, deviceAdapter: UInt8, now: inout UInt64
  ) -> Usb4TunnelError? {
    if let error = displayPortHandshake(route: route, adapter: deviceAdapter, now: &now) {
      return error
    }
    func local(_ router: Usb4Route, _ adapter: UInt8) -> Result<UInt32, Usb4TunnelError> {
      switch channel.readConfig(
        route: router, port: adapter, space: .port,
        offset: Usb4DisplayPortAdapter.localCapabilityRegister, length: 1, delay: delay, now: &now)
      {
      case let .failure(error): return .failure(.access(error))
      case let .success(dword):
        guard let value = dword.first else { return .failure(.access(.timedOut)) }
        return .success(value)
      }
    }
    let inputCapability: UInt32
    let outputCapability: UInt32
    switch local(.host, hostAdapter) {
    case let .failure(error): return error
    case let .success(value): inputCapability = value
    }
    switch local(route, deviceAdapter) {
    case let .failure(error): return error
    case let .success(value): outputCapability = value
    }
    for (router, adapter, capability) in [
      (route, deviceAdapter, inputCapability), (Usb4Route.host, hostAdapter, outputCapability)
    ] {
      if case let .failure(error) = channel.writeConfig(
        route: router, port: adapter, space: .port,
        offset: Usb4DisplayPortAdapter.remoteCapabilityRegister, data: [capability],
        delay: delay, now: &now)
      {
        return .access(error)
      }
    }
    return nil
  }

  /// Sets or clears both DisplayPort path-enable bits of one adapter in
  /// one read-modify-write.
  private func setDisplayPortEnabled(
    router: Usb4Route, adapter: UInt8, enabled: Bool, now: inout UInt64
  ) -> Result<Void, Usb4TunnelError> {
    switch channel.readConfig(
      route: router, port: adapter, space: .port,
      offset: Usb4DisplayPortAdapter.stateRegister, length: 1, delay: delay, now: &now)
    {
    case let .failure(error): return .failure(.access(error))
    case let .success(dword):
      guard let current = dword.first else { return .failure(.access(.timedOut)) }
      let bits = Usb4DisplayPortAdapter.videoEnable | Usb4DisplayPortAdapter.auxEnable
      let value = enabled ? current | bits : current & ~bits
      switch channel.writeConfig(
        route: router, port: adapter, space: .port,
        offset: Usb4DisplayPortAdapter.stateRegister, data: [value], delay: delay, now: &now)
      {
      case .success: return .success(())
      case let .failure(error): return .failure(.access(error))
      }
    }
  }

  /// Establishes the three paths of one DisplayPort tunnel: downstream
  /// video on protocol HopID 9, downstream AUX on HopID 8, and upstream
  /// AUX on HopID 8. Without an explicit adapter number the first DP IN or
  /// DP OUT adapter not already carrying a tunnel is used; explicit numbers
  /// let a platform policy pair several sources and outputs deterministically.
  /// The tunnel is enabled and its capabilities exchanged when this returns
  /// success.
  public func establishDisplayPortTunnel(
    to route: Usb4Route, topology: Usb4Topology, hostAdapter requestedHostAdapter: UInt8? = nil,
    deviceAdapter requestedDeviceAdapter: UInt8? = nil, now: inout UInt64
  ) -> Result<Usb4DisplayPortTunnel, Usb4TunnelError> {
    guard links(to: route, topology: topology) != nil else { return .failure(.noRoute) }
    guard let hostNode = topology.router(at: .host), let deviceNode = topology.router(at: route)
    else { return .failure(.noRoute) }

    func adapter(
      in node: Usb4RouterNode, type: Usb4AdapterType, requested: UInt8?, host: Bool
    ) -> UInt8? {
      if let requested {
        return (node.adapters.contains { $0.number == requested && $0.type == type }) ? requested : nil
      }
      return node.adapters.first { candidate in
        guard candidate.type == type else { return false }
        return !displayPortTunnels.contains { tunnel in
          host
            ? tunnel.hostAdapter == candidate.number
            : tunnel.route == route.raw && tunnel.deviceAdapter == candidate.number
        }
      }?.number
    }
    guard let hostAdapter = adapter(in: hostNode, type: .dpIn, requested: requestedHostAdapter, host: true),
      let deviceAdapter = adapter(
        in: deviceNode, type: .dpOut, requested: requestedDeviceAdapter, host: false)
    else { return .failure(.noAdapter) }
    let identity = Usb4DisplayPortTunnel(
      route: route, hostAdapter: hostAdapter, deviceAdapter: deviceAdapter)
    guard !displayPortTunnels.contains(identity) else { return .success(identity) }
    // Fixed protocol-end HopIDs make each DP adapter a single-tunnel
    // resource. In particular an explicitly requested pair may not reuse an
    // adapter merely because its other end differs.
    guard !displayPortTunnels.contains(where: {
      $0.hostAdapter == hostAdapter || ($0.route == route.raw && $0.deviceAdapter == deviceAdapter)
    }) else { return .failure(.noAdapter) }
    guard let legs = tunnelLegs(
      to: route, topology: topology, hostType: .dpIn, deviceType: .dpOut,
      hostAdapter: hostAdapter, deviceAdapter: deviceAdapter)
    else { return .failure(.noAdapter) }

    guard let video = allocatePath(
      legs.downstream, topology: topology, endpointHop: Usb4DisplayPortAdapter.videoHop)
    else { return .failure(.noHopIDs) }
    guard let auxOut = allocatePath(
      legs.downstream, topology: topology, endpointHop: Usb4DisplayPortAdapter.auxHop)
    else {
      releaseAllocated(video)
      return .failure(.noHopIDs)
    }
    guard let auxIn = allocatePath(
      legs.upstream, topology: topology, endpointHop: Usb4DisplayPortAdapter.auxHop)
    else {
      releaseAllocated(video)
      releaseAllocated(auxOut)
      return .failure(.noHopIDs)
    }

    func abandonPaths() {
      discardDisplayPortTunnel(video: video, auxOut: auxOut, auxIn: auxIn, now: &now)
    }
    if let error = programPath(
      video, topology: topology, protocolKind: .displayPortVideo, now: &now)
    {
      releaseAllocated(video)
      releaseAllocated(auxOut)
      releaseAllocated(auxIn)
      return .failure(error)
    }
    if let error = programPath(
      auxOut, topology: topology, protocolKind: .displayPortAux, now: &now)
    {
      disable(video, now: &now)
      releaseAllocated(video)
      releaseAllocated(auxOut)
      releaseAllocated(auxIn)
      return .failure(error)
    }
    if let error = programPath(
      auxIn, topology: topology, protocolKind: .displayPortAux, now: &now)
    {
      disable(video, now: &now)
      disable(auxOut, now: &now)
      releaseAllocated(video)
      releaseAllocated(auxOut)
      releaseAllocated(auxIn)
      return .failure(error)
    }

    if let error = exchangeDisplayPortCapabilities(
      route: route, hostAdapter: hostAdapter, deviceAdapter: deviceAdapter, now: &now)
    {
      abandonPaths()
      return .failure(error)
    }
    var enabled: [(router: Usb4Route, adapter: UInt8)] = []
    for end in [(Usb4Route.host, hostAdapter), (route, deviceAdapter)] {
      switch setDisplayPortEnabled(router: end.0, adapter: end.1, enabled: true, now: &now) {
      case .success:
        enabled.append(end)
      case let .failure(error):
        for prior in enabled.reversed() {
          _ = setDisplayPortEnabled(router: prior.0, adapter: prior.1, enabled: false, now: &now)
        }
        abandonPaths()
        return .failure(error)
      }
    }
    displayPortPaths[identity] = (video, auxOut, auxIn)
    displayPortTunnels.insert(identity)
    return .success(identity)
  }

  /// Tears a DisplayPort tunnel down: hot-plug is cleared at the IN end,
  /// both ends' video and AUX paths are disabled, hop entries are dropped
  /// and their HopIDs given back.
  public func removeDisplayPortTunnel(_ tunnel: Usb4DisplayPortTunnel, now: inout UInt64) {
    guard let paths = displayPortPaths.removeValue(forKey: tunnel) else { return }
    displayPortTunnels.remove(tunnel)
    _ = setAdapterBit(
      router: .host, adapter: tunnel.hostAdapter,
      register: Usb4DisplayPortAdapter.hotplugClearRegister,
      bit: Usb4DisplayPortAdapter.hotplugClear, enabled: true, now: &now)
    _ = setDisplayPortEnabled(router: .host, adapter: tunnel.hostAdapter, enabled: false, now: &now)
    _ = setDisplayPortEnabled(
      router: Usb4Route(raw: tunnel.route), adapter: tunnel.deviceAdapter, enabled: false, now: &now)
    discardDisplayPortTunnel(
      video: paths.video, auxOut: paths.auxOut, auxIn: paths.auxIn, now: &now)
  }

  /// Tears down the tunnels whose target router is at or below `root`
  /// after the link into that subtree is gone. The dead routers are never
  /// written — each such write would cost the channel's full retry time
  /// for nothing, since the receiver is off the fabric. Hop entries are
  /// cleared only in the routers that survive, whose input adapters would
  /// otherwise keep forwarding the tunnels' HopIDs into a void, and every
  /// HopID is given back so the next device on the same port is not
  /// starved by the one that left.
  public func removeUnpluggedTunnels(below root: Usb4Route, now: inout UInt64) {
    var dead = Usb4HopEntry()
    dead.enable = false

    func clearHops(_ paths: (downstream: [Usb4AllocatedHop], upstream: [Usb4AllocatedHop])) {
      for hop in paths.downstream + paths.upstream where !hop.leg.router.isAtOrBelow(root) {
        _ = writeHop(
          route: hop.leg.router, adapter: hop.leg.input, hopID: hop.inputHop, entry: dead, now: &now)
      }
      releaseAllocated(paths.downstream)
      releaseAllocated(paths.upstream)
    }

    for key in pciPaths.keys.filter({ Usb4Route(raw: $0).isAtOrBelow(root) }) {
      guard let paths = pciPaths.removeValue(forKey: key) else { continue }
      pciTunnels.removeValue(forKey: key)
      // The host end always survives; the device end is inside the dead
      // subtree by definition, so only the host adapter is cleared.
      if let first = paths.downstream.first {
        _ = setAdapterBit(
          router: .host, adapter: first.leg.input, register: Usb4PcieAdapter.stateRegister,
          bit: Usb4PcieAdapter.pathEnable, enabled: false, now: &now)
      }
      clearHops(paths)
    }
    for key in usb3Paths.keys.filter({ Usb4Route(raw: $0).isAtOrBelow(root) }) {
      guard let paths = usb3Paths.removeValue(forKey: key) else { continue }
      usb3Tunnels.remove(key)
      if let first = paths.downstream.first {
        _ = setAdapterBit(
          router: .host, adapter: first.leg.input, register: Usb4Usb3Adapter.stateRegister,
          bit: Usb4Usb3Adapter.pathEnable, enabled: false, now: &now)
      }
      clearHops(paths)
    }
    for tunnel in displayPortPaths.keys.filter({ Usb4Route(raw: $0.route).isAtOrBelow(root) }) {
      guard let paths = displayPortPaths.removeValue(forKey: tunnel) else { continue }
      displayPortTunnels.remove(tunnel)
      // The IN adapter is on the host router and survives. Clear its hot-
      // plug state and paths; nothing is written to the dead OUT end.
      _ = setAdapterBit(
        router: .host, adapter: tunnel.hostAdapter,
        register: Usb4DisplayPortAdapter.hotplugClearRegister,
        bit: Usb4DisplayPortAdapter.hotplugClear, enabled: true, now: &now)
      _ = setDisplayPortEnabled(
        router: .host, adapter: tunnel.hostAdapter, enabled: false, now: &now)
      for path in [paths.video, paths.auxOut, paths.auxIn] {
        for hop in path where !hop.leg.router.isAtOrBelow(root) {
          _ = writeHop(
            route: hop.leg.router, adapter: hop.leg.input, hopID: hop.inputHop, entry: dead,
            now: &now)
        }
        releaseAllocated(path)
      }
    }
  }

  /// Tears down every tunnel in force while the fabric is still powered:
  /// the orderly power-down of DeviceKit.md section 16, the opposite of
  /// `removeUnpluggedTunnels`' dead-fabric retraction. Every adapter write
  /// reaches a live router, so both ends of every tunnel are disabled and
  /// every hop entry is dropped before the machine removes power; nothing
  /// is left enabled in a router that keeps its own power through sleep,
  /// which means resume reprograms a clean fabric rather than merging with
  /// entries written before it. A write the fabric does not answer is
  /// abandoned: power is leaving either way, and the retry limit bounds
  /// what the teardown costs.
  public func removeAllTunnels(topology: Usb4Topology, now: inout UInt64) {
    for raw in pciTunnels.keys.sorted() {
      removePCIeTunnel(to: Usb4Route(raw: raw), topology: topology, now: &now)
    }
    for raw in usb3Tunnels.sorted() {
      removeUSB3Tunnel(to: Usb4Route(raw: raw), topology: topology, now: &now)
    }
    for tunnel in displayPortTunnels.sorted(by: { left, right in
      if left.route != right.route { return left.route < right.route }
      if left.hostAdapter != right.hostAdapter { return left.hostAdapter < right.hostAdapter }
      return left.deviceAdapter < right.deviceAdapter
    }) {
      removeDisplayPortTunnel(tunnel, now: &now)
    }
  }

  private func setAdapterBit(
    router: Usb4Route, adapter: UInt8, register: Int, bit: UInt32, enabled: Bool,
    now: inout UInt64
  ) -> Result<Void, Usb4TunnelError> {
    switch channel.readConfig(
      route: router, port: adapter, space: .port, offset: register, length: 1, delay: delay,
      now: &now)
    {
    case let .failure(error): return .failure(.access(error))
    case let .success(dword):
      guard let current = dword.first else { return .failure(.access(.timedOut)) }
      let value = enabled ? current | bit : current & ~bit
      switch channel.writeConfig(
        route: router, port: adapter, space: .port, offset: register, data: [value],
        delay: delay, now: &now)
      {
      case .success: return .success(())
      case let .failure(error): return .failure(.access(error))
      }
    }
  }
}

/// The approval decision of DeviceKit.md 10.2 item 3: a PCIe tunnel to a
/// device the system has not seen is established only after the user
/// approves the device while the system is unlocked. USB3 tunnels carry
/// the machine's own USB controller traffic and are not user-controlled.
public protocol Usb4TunnelPolicy: Sendable {
  /// Whether the system is unlocked right now; approval is impossible
  /// while it is not.
  var systemUnlocked: Bool { get }
  /// Whether this device identity is approved for PCIe tunneling, either
  /// from before or by asking the user now. The identity carries the
  /// router's silicon vendor/device, stable UID and validated DROM product
  /// evidence when the router proved it, so approval can be of the device
  /// rather than of the accidental port at which it appeared.
  func approvePCIeTunnel(identity: Usb4DeviceIdentity, route: Usb4Route) -> Bool
}

/// Applies the tunnel policy to a fabric: USB3 wherever a device router
/// offers it, and for every device router with a PCIe upstream adapter the
/// tunnel the policy allows, never more.
public struct Usb4TunnelManager {
  public let tunneling: Usb4Tunneling
  public let policy: any Usb4TunnelPolicy

  public init(tunneling: Usb4Tunneling, policy: any Usb4TunnelPolicy) {
    self.tunneling = tunneling
    self.policy = policy
  }

  /// Routers whose PCIe tunnel waits on approval, by route.
  public private(set) var pendingApproval: Set<UInt64> = []

  /// Drops the pending-approval entries of the routers at or below `root`:
  /// a device that left while its approval was undecided must not be
  /// remembered against the next device on the same port, which is another
  /// identity even at the same route.
  public mutating func forgetPending(below root: Usb4Route) {
    pendingApproval = pendingApproval.filter { !Usb4Route(raw: $0).isAtOrBelow(root) }
  }

  /// Walks the topology and establishes every USB3 tunnel and every
  /// approvable PCIe tunnel. Returns the routes newly given either tunnel.
  @discardableResult
  public mutating func apply(topology: Usb4Topology, now: inout UInt64) -> [Usb4Route] {
    var established: [Usb4Route] = []
    for router in topology.routers where router.route != .host {
      var newly = false
      if router.adapters.contains(where: { $0.type == .usb3Up }),
        !tunneling.usb3Tunnels.contains(router.route.raw),
        case .success = tunneling.establishUSB3Tunnel(to: router.route, topology: topology, now: &now)
      {
        newly = true
      }
      if router.adapters.contains(where: { $0.type == .pcieUp }),
        tunneling.pciTunnels[router.route.raw] == nil
      {
        guard policy.systemUnlocked,
          policy.approvePCIeTunnel(identity: router.identity, route: router.route)
        else {
          pendingApproval.insert(router.route.raw)
          if newly { established.append(router.route) }
          continue
        }
        if case .success = tunneling.establishPCIeTunnel(to: router.route, topology: topology, now: &now) {
          pendingApproval.remove(router.route.raw)
          newly = true
        }
      }
      if newly { established.append(router.route) }
    }
    return established
  }
}
