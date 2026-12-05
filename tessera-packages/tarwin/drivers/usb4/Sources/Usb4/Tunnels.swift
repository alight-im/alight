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

private enum Usb4TunnelProtocol {
  case pcie, usb3

  var priority: UInt8 { 3 }
  var weight: UInt8 {
    switch self {
    case .pcie: return 1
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

/// Establishes and tears down PCIe and USB3 tunnels over an enumerated
/// fabric.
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

  private static let firstTunnelHop: UInt16 = 8
  private var inputHopIDs: [Usb4HopKey: Set<UInt16>] = [:]
  private var outputHopIDs: [Usb4HopKey: Set<UInt16>] = [:]
  private var pciPaths: [UInt64: (downstream: [Usb4AllocatedHop], upstream: [Usb4AllocatedHop])] = [:]
  private var usb3Paths: [UInt64: (downstream: [Usb4AllocatedHop], upstream: [Usb4AllocatedHop])] = [:]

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
    hostType: Usb4AdapterType, deviceType: Usb4AdapterType
  ) -> [Usb4Leg]? {
    guard let links = links(to: route, topology: topology), !links.isEmpty else { return nil }
    guard let hostNode = topology.router(at: .host),
      let hostAdapter = hostNode.adapters.first(where: { $0.type == hostType })?.number,
      let deviceNode = topology.router(at: route),
      let deviceAdapter = deviceNode.adapters.first(where: { $0.type == deviceType })?.number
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
  /// entry names. Protocol ends are fixed at HopID 8. An intermediate HopID
  /// must be free both as output on this side of the lane and as input on
  /// the next input adapter, because the same number crosses the lane.
  private func allocatePath(_ legs: [Usb4Leg], topology: Usb4Topology) -> [Usb4AllocatedHop]? {
    var allocated: [(hop: UInt16, key: Usb4HopKey)] = []
    var path: [Usb4AllocatedHop] = []
    var inputHop = Self.firstTunnelHop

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
        nextHop = Self.firstTunnelHop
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
    // A lane adapter's input buffer is larger than a protocol adapter's.
    // Without credit allocation the architectural fallback is sixteen
    // credits on a lane and seven on a protocol adapter.
    let inputType = adapter(topology, route: hop.leg.router, number: hop.leg.input)?.type
    entry.initialCredits = inputType == .lane ? 16 : 7
    entry.weight = protocolKind.weight
    entry.priority = protocolKind.priority
    entry.ingressFlowControl = true
    entry.egressFlowControl = true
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
    deviceType: Usb4AdapterType
  ) -> (downstream: [Usb4Leg], upstream: [Usb4Leg], hostAdapter: UInt8, deviceAdapter: UInt8)? {
    guard let downstream = protocolLegs(
      to: route, topology: topology, direction: .downstream, hostType: hostType,
      deviceType: deviceType),
      let upstream = protocolLegs(
        to: route, topology: topology, direction: .upstream, hostType: hostType,
        deviceType: deviceType),
      let hostNode = topology.router(at: .host),
      let hostAdapter = hostNode.adapters.first(where: { $0.type == hostType })?.number,
      let deviceNode = topology.router(at: route),
      let deviceAdapter = deviceNode.adapters.first(where: { $0.type == deviceType })?.number
    else { return nil }
    return (downstream, upstream, hostAdapter, deviceAdapter)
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
  /// from before or by asking the user now.
  func approvePCIeTunnel(vendorID: UInt16, deviceID: UInt16, route: Usb4Route) -> Bool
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
          policy.approvePCIeTunnel(
            vendorID: router.vendorID, deviceID: router.deviceID, route: router.route)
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
