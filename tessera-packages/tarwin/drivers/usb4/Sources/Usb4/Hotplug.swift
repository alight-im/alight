import TarwinDeviceKit
import UsbHost

// Hot-plug fabric management (DeviceKit.md section 10.2 item 3). A USB4
// fabric is never still: docks, cables and devices arrive and leave while
// the machine runs. The control channel delivers one plug event per port
// and direction; the connection manager below is what answers them. A plug
// re-reads only the subtree that appeared, an unplug tears down the tunnels
// and the approval state of what left without writing to the dead routers,
// and an approval refused while the system was locked is asked again when
// it unlocks.

extension Usb4Route {
  /// Whether this route is `ancestor` itself or somewhere below it. The
  /// host router's route is zero bytes long, so everything is below it.
  public func isAtOrBelow(_ ancestor: Usb4Route) -> Bool {
    let bytes = ancestor.depth
    guard depth >= bytes else { return false }
    let mask = bytes == 0 ? UInt64(0) : (UInt64(1) << (UInt64(bytes) * 8)) - 1
    return raw & mask == ancestor.raw & mask
  }
}

extension Usb4Topology {
  /// Drops every router at or below `root` and the inaccessible entries
  /// that belong to them.
  public mutating func removeSubtree(below root: Usb4Route) {
    routers.removeAll { $0.route.isAtOrBelow(root) }
    inaccessible.removeAll { $0.route.isAtOrBelow(root) }
  }
}

extension Usb4Enumerator {
  /// Re-reads the subtree at and below `root` into `topology`, replacing
  /// what the topology held there. Nothing above `root` is read again:
  /// one plug event costs the accesses of the subtree that appeared, not
  /// of the fabric.
  public func rescan(root: Usb4Route, into topology: inout Usb4Topology, now: inout UInt64) {
    topology.removeSubtree(below: root)
    var queue: [Usb4Route] = [root]
    var seen: Set<UInt64> = []
    while !queue.isEmpty {
      let route = queue.removeFirst()
      guard seen.insert(route.raw).inserted, route.depth <= 6 else { continue }
      guard case let .success(routerSpace) = channel.readConfig(
        route: route, space: .router, offset: 0, length: 9, delay: delay, now: &now)
      else {
        topology.inaccessible.append((route, 0))
        continue
      }
      let upstreamPort = Int(routerSpace[1] >> 8 & 0x3f)
      let maxPort = Int(routerSpace[1] >> 14 & 0x3f)
      let depth = Int(routerSpace[1] >> 20 & 0x7)
      var adapters: [Usb4Adapter] = []
      for number in 0...maxPort {
        guard case let .success(space) = channel.readConfig(
          route: route, port: UInt8(number), space: .port, offset: 0, length: 6, delay: delay,
          now: &now)
        else {
          topology.inaccessible.append((route, UInt8(number)))
          continue
        }
        var adapter = Usb4Adapter(number: UInt8(number), type: Usb4AdapterType(rawValue: space[2] & 0xff_ffff))
        adapter.maxInputHopID = UInt16(truncatingIfNeeded: space[5]) & 0x7ff
        adapter.maxOutputHopID = UInt16(truncatingIfNeeded: space[5] >> 11) & 0x7ff
        if adapter.type == .lane {
          guard case let .success(lane) = channel.readConfig(
            route: route, port: UInt8(number), space: .port, offset: 1, length: 1, delay: delay,
            now: &now)
          else {
            topology.inaccessible.append((route, UInt8(number)))
            adapters.append(adapter)
            continue
          }
          adapter.currentSpeed = lane[0] >> 16 & 0xf
          adapter.currentWidth = lane[0] >> 20 & 0x3f
          adapter.linkUp = adapter.currentSpeed != 0
        }
        adapters.append(adapter)
        if adapter.type == .lane, adapter.linkUp, number != upstreamPort {
          queue.append(route.down(UInt8(number)))
        }
      }
      var drom: Usb4DromIdentity?
      var dromError: Usb4DromError?
      if route != .host {
        switch channel.readDrom(route: route, delay: delay, now: &now) {
        case let .success(identity):
          drom = identity
        case .failure(.operation(.unsupported)):
          break
        case let .failure(error):
          dromError = error
        }
      }
      topology.routers.append(
        Usb4RouterNode(
          route: route, vendorID: UInt16(truncatingIfNeeded: routerSpace[0]),
          deviceID: UInt16(truncatingIfNeeded: routerSpace[0] >> 16),
          uid: UInt64(routerSpace[7]) | UInt64(routerSpace[8]) << 32,
          drom: drom, dromError: dromError, depth: depth, maxPort: maxPort,
          upstreamPort: upstreamPort, adapters: adapters))
    }
  }
}

/// The connection manager of a USB4 host router: enumeration at start,
/// tunnel policy applied to what is there, and the answers to hot-plug
/// events. This is the object the DeviceKit driver of the PCIe function
/// drives on every interrupt round; it holds no state of its own beyond
/// the topology and what `Usb4Tunneling` and `Usb4TunnelManager` keep.
public final class Usb4ConnectionManager {
  public let channel: Usb4ControlChannel
  public let delay: any UsbDelay
  public let policy: any Usb4TunnelPolicy
  public private(set) var tunneling: Usb4Tunneling
  public private(set) var tunnelManager: Usb4TunnelManager
  public private(set) var topology = Usb4Topology()

  private var enumerator: Usb4Enumerator { Usb4Enumerator(channel: channel, delay: delay) }

  public init(channel: Usb4ControlChannel, delay: any UsbDelay, policy: any Usb4TunnelPolicy) {
    self.channel = channel
    self.delay = delay
    self.policy = policy
    tunneling = Usb4Tunneling(channel: channel, delay: delay)
    tunnelManager = Usb4TunnelManager(tunneling: tunneling, policy: policy)
  }

  /// First enumeration and connection at start: the whole fabric is read
  /// once and every tunnel the policy allows is established. Returns the
  /// routes newly given a tunnel.
  @discardableResult
  public func begin(now: inout UInt64) -> [Usb4Route] {
    topology = enumerator.enumerate(now: &now)
    var established = tunnelManager.apply(topology: topology, now: &now)
    // Enumeration's synchronous accesses may already have received plug
    // events. They were returned to the channel's pending stream rather
    // than dropped; answer them before the first interrupt round depends
    // on another event arriving.
    let events = channel.service(now: now).plugEvents
    if !events.isEmpty {
      established += handle(events: events, now: &now)
    }
    return established
  }

  /// Answers one round of hot-plug events in arrival order. An unplug
  /// retracts the subtree that left: its tunnels, its pending approvals
  /// and its topology entries. A plug re-reads only what appeared and the
  /// round ends with the tunnel policy applied to the newcomers. Returns
  /// the routes newly given a tunnel.
  @discardableResult
  public func handle(events: [Usb4PlugEvent], now: inout UInt64) -> [Usb4Route] {
    var pending = events
    var established: [Usb4Route] = []
    while !pending.isEmpty {
      established += handleNow(events: pending, now: &now)
      // The accesses above pump the control channel. Events they observed
      // are pending there and belong to this same fabric round, ahead of
      // whatever a later interrupt carries.
      pending = channel.service(now: now).plugEvents
    }
    return established
  }

  /// One batch of plug events, without yet draining events the accesses it
  /// performs observe.
  private func handleNow(events: [Usb4PlugEvent], now: inout UInt64) -> [Usb4Route] {
    var scanRoots: [Usb4Route] = []
    var changed = false
    for event in events {
      if event.unplug {
        // A link down on the reporting router's own upstream port strands
        // the whole router; on any other port it strands what is below it.
        let root: Usb4Route
        if let reporting = topology.router(at: event.route),
          reporting.upstreamPort == Int(event.port), event.route != .host
        {
          root = event.route
        } else {
          root = event.route.down(event.port)
        }
        tunneling.removeUnpluggedTunnels(below: root, now: &now)
        tunnelManager.forgetPending(below: root)
        topology.removeSubtree(below: root)
        changed = true
      } else {
        // A link up on the reporting router's upstream port means this
        // router itself appeared; anything else means what is below the
        // port did. The router at the root is read either way.
        let root: Usb4Route
        if let reporting = topology.router(at: event.route),
          reporting.upstreamPort == Int(event.port), event.route != .host
        {
          root = event.route
        } else {
          root = event.route.down(event.port)
        }
        if !scanRoots.contains(where: { root.isAtOrBelow($0) }) {
          scanRoots.removeAll { $0.isAtOrBelow(root) }
          scanRoots.append(root)
        }
      }
    }
    for root in scanRoots {
      enumerator.rescan(root: root, into: &topology, now: &now)
      changed = true
    }
    guard changed else { return [] }
    return tunnelManager.apply(topology: topology, now: &now)
  }

  /// Tears down every tunnel in force, in both directions and with every
  /// adapter write reaching a live router, for a power state that removes
  /// the host interface's power. The fabric this leaves behind is clean:
  /// a device router that keeps its own power through the machine's sleep
  /// holds no enabled entries of the machine's tunnels, so what resume
  /// reprograms cannot meet stale state.
  public func tearDownForPowerDown(now: inout UInt64) {
    tunneling.removeAllTunnels(topology: topology, now: &now)
  }

  /// Rebuilds the manager's whole fabric state after the host interface
  /// returns from power loss and re-runs first enumeration and connection.
  /// Every tunnel record and pending approval is forgotten rather than
  /// carried: nothing the old fabric programmed survived the power loss on
  /// the host's side (the teardown before it cleaned the device side), and
  /// what arrived or left while the machine slept is exactly what the
  /// fresh enumeration finds. The policy object is the same live object,
  /// so a device the user approved before sleep is approved again without
  /// asking.
  @discardableResult
  public func restart(now: inout UInt64) -> [Usb4Route] {
    let fresh = Usb4Tunneling(channel: channel, delay: delay)
    tunneling = fresh
    tunnelManager = Usb4TunnelManager(tunneling: fresh, policy: policy)
    topology = Usb4Topology()
    return begin(now: &now)
  }

  /// Asks again for the tunnels that wait on approval. The driver calls
  /// this when the system leaves the locked state, since approval is
  /// impossible while it is locked and the events that would otherwise
  /// re-ask — plug and unplug — do not repeat by themselves.
  @discardableResult
  public func retryPending(now: inout UInt64) -> [Usb4Route] {
    var established = tunnelManager.apply(topology: topology, now: &now)
    let events = channel.service(now: now).plugEvents
    if !events.isEmpty {
      established += handle(events: events, now: &now)
    }
    return established
  }
}
