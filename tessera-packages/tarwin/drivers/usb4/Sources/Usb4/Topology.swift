import TarwinDeviceKit
import UsbHost

// Topology discovery over the control channel: the waited-for access
// operations the connection manager is built of, and the enumerator that
// walks the router tree.

public enum Usb4AccessError: Error, Equatable, Sendable {
  case refused(Usb4ConfigError)
  case timedOut
  case channel(DriverError)
}

extension Usb4ControlChannel {
  /// Reads `length` dwords and waits for the answer, pumping `service`
  /// and letting time pass through `delay`. The time limit of the single
  /// request applies per retry; this returns once the answer or the final
  /// timeout arrives.
  public func readConfig(
    route: Usb4Route, port: UInt8 = 0, space: Usb4ConfigSpace, offset: Int, length: Int,
    delay: any UsbDelay, now: inout UInt64
  ) -> Result<[UInt32], Usb4AccessError> {
    switch submitRead(route: route, port: port, space: space, offset: offset, length: length) {
    case let .failure(error): return .failure(.channel(error))
    case let .success(id):
      var waited: UInt64 = 0
      var plugEvents: [Usb4PlugEvent] = []
      defer { deferPlugEvents(plugEvents) }
      let limit = requestTimeLimitMicroseconds * UInt64(Usb4Limits.retries + 1) + 1000
      while waited < limit {
        let result = service(now: now)
        plugEvents.append(contentsOf: result.plugEvents)
        for completion in result.completions {
          switch completion {
          case let .readData(completed, _, data) where completed == id:
            return .success(data)
          case let .refused(completed, _, error, _) where completed == id:
            return .failure(.refused(error))
          case let .timedOut(completed, _) where completed == id:
            return .failure(.timedOut)
          default: break
          }
        }
        delay.wait(microseconds: 20)
        now &+= 20
        waited &+= 20
      }
      return .failure(.timedOut)
    }
  }

  /// Writes dwords and waits for the answer the same way.
  public func writeConfig(
    route: Usb4Route, port: UInt8 = 0, space: Usb4ConfigSpace, offset: Int, data: [UInt32],
    delay: any UsbDelay, now: inout UInt64
  ) -> Result<Void, Usb4AccessError> {
    switch submitWrite(route: route, port: port, space: space, offset: offset, data: data) {
    case let .failure(error): return .failure(.channel(error))
    case let .success(id):
      var waited: UInt64 = 0
      var plugEvents: [Usb4PlugEvent] = []
      defer { deferPlugEvents(plugEvents) }
      let limit = requestTimeLimitMicroseconds * UInt64(Usb4Limits.retries + 1) + 1000
      while waited < limit {
        let result = service(now: now)
        plugEvents.append(contentsOf: result.plugEvents)
        for completion in result.completions {
          switch completion {
          case let .written(completed, _) where completed == id:
            return .success(())
          case let .refused(completed, _, error, _) where completed == id:
            return .failure(.refused(error))
          case let .timedOut(completed, _) where completed == id:
            return .failure(.timedOut)
          default: break
          }
        }
        delay.wait(microseconds: 20)
        now &+= 20
        waited &+= 20
      }
      return .failure(.timedOut)
    }
  }
}

/// One adapter of a router as enumeration found it.
public struct Usb4Adapter: Equatable, Sendable {
  public var number: UInt8
  public var type: Usb4AdapterType
  /// Lane adapters: whether the link is trained, and its speed and width
  /// encoding as LANE_ADP_CS_1 carries them.
  public var linkUp = false
  public var currentSpeed: UInt32 = 0
  public var currentWidth: UInt32 = 0
  /// The inclusive HopID limits of ADP_CS_5. HopIDs 0 through 7 belong
  /// to the fabric's own paths.
  public var maxInputHopID: UInt16 = 0
  public var maxOutputHopID: UInt16 = 0
}

/// One router of the fabric.
public struct Usb4RouterNode: Equatable, Sendable {
  public var route: Usb4Route
  public var vendorID: UInt16
  public var deviceID: UInt16
  /// The router-unique ID of ROUTER_CS_7 and ROUTER_CS_8 when the router
  /// answered its required configuration space. Unlike a route string this
  /// survives unplugging and replugging at another port.
  public var uid: UInt64?
  /// Validated device-ROM identity evidence. Absence means the router has
  /// no usable DROM or does not implement the operation; it is never filled
  /// in from strings or descriptors of another device.
  public var drom: Usb4DromIdentity?
  /// Why DROM evidence was read but could not be trusted. An unsupported
  /// operation is legitimate absence and is not recorded as an error.
  public var dromError: Usb4DromError?
  public var depth: Int
  public var maxPort: Int
  public var upstreamPort: Int
  public var adapters: [Usb4Adapter]

  /// The exact identity a tunnel-approval service may display and remember.
  public var identity: Usb4DeviceIdentity {
    Usb4DeviceIdentity(vendorID: vendorID, deviceID: deviceID, uid: uid, drom: drom)
  }
}

/// The fabric as one enumeration pass found it, host router first.
public struct Usb4Topology: Sendable {
  public var routers: [Usb4RouterNode] = []
  /// What could not be read, as (route, port, error); a fabric is still
  /// published with the holes named rather than guessed.
  public var inaccessible: [(route: Usb4Route, port: UInt8)] = []

  public func router(at route: Usb4Route) -> Usb4RouterNode? {
    routers.first { $0.route == route }
  }
}

/// Walks the router tree through the control channel.
public struct Usb4Enumerator {
  public let channel: Usb4ControlChannel
  public let delay: any UsbDelay

  public init(channel: Usb4ControlChannel, delay: any UsbDelay) {
    self.channel = channel
    self.delay = delay
  }

  /// Enumerates the fabric below the host router. The cost is one access
  /// per router plus one per adapter, never rescanning: each router is
  /// read once.
  public func enumerate(now: inout UInt64) -> Usb4Topology {
    var topology = Usb4Topology()
    var queue: [Usb4Route] = [.host]
    var seen: Set<UInt64> = []
    while !queue.isEmpty {
      let route = queue.removeFirst()
      guard seen.insert(route.raw).inserted, route.depth <= 6 else { continue }
      // One control read covers the router identity, topology fields and
      // the two UID dwords at ROUTER_CS_7/8. Reading them together keeps
      // enumeration at one router-space access per router rather than making
      // identity a second pass whose cost scales with history.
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
          // LANE_ADP_CS_1: current speed bits 19:16, width bits 25:20.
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
        // A trained lane port other than the upstream one may lead to a
        // downstream router; look for it. Depth-first order comes from
        // the queue order either way.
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
          // A router without a DROM operation is within the architecture.
          // Approval receives the configuration-space identity alone.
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
    return topology
  }
}
