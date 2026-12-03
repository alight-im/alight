import KCore
import TarwinBoot
import TarwinPower

/// One zone of a devicetree's `/thermal-zones` node (Tarwin §26.4 rule 1,
/// "thermal zones come from firmware tables").
public struct DeviceTreeThermalZone: Equatable, Sendable {
  /// Where the zone's node name is in the blob, for the board to tell zones
  /// apart (which one is the skin zone is board knowledge, not in the tree).
  public let nameOffset: UInt64
  public let nameLength: UInt64
  /// `polling-delay` in milliseconds; zero, or no property, means the sensor
  /// reports by interrupt.
  public let pollingMilliseconds: UInt32
  /// `polling-delay-passive`: the period while a passive trip is crossed.
  public let passivePollingMilliseconds: UInt32
  /// The handle of the sensor in `thermal-sensors`, and the first cell of
  /// its specifier (zero when the sensor takes none).
  public let sensorHandle: UInt32
  public let sensorChannel: UInt32
  /// How many trips the zone has: the leading elements of the scratch.
  public let tripCount: Int

  /// Whether the zone's node is named `name`.
  public func isNamed<Tree: ByteSource>(_ name: StaticString, in tree: Tree) -> Bool {
    treeBytesEqual(tree, at: nameOffset, length: nameLength, name)
  }
}

/// Why a devicetree's thermal zones could not be read.
public enum DeviceTreeThermalFailure: UInt8, Equatable, Sendable, Error {
  /// The blob is not a well-formed flattened devicetree.
  case malformedTree = 1
  /// A zone or trip lacks a required property, repeats one, or states a
  /// value the binding does not allow.
  case malformedZone = 2
  /// A zone has more trips than the caller's scratch holds.
  case capacity = 3
}

/// Read every enabled zone of `/thermal-zones`, in tree order, handing each
/// to `zone` with its trip points in millidegrees Celsius. Returns how many
/// zones were handed over; a tree without the node has none.
///
/// A zone that cannot be read fails the whole read: a zone left out would be
/// heat the policy never sees. Zones already handed over have been seen by
/// the caller, who discards them on failure. `trips` is scratch, reused for
/// each zone. Nothing is allocated; the tree is read once.
public func deviceTreeThermalZones<Tree: ByteSource>(
  _ tree: Tree, trips: UnsafeMutableBufferPointer<ThermalTrip>,
  _ zone: (DeviceTreeThermalZone, UnsafeBufferPointer<ThermalTrip>) -> Void
) -> Result<Int, DeviceTreeThermalFailure> {
  var c = openTree(tree)
  var inZones = false
  var sawZones = false
  var inZone = false
  var inTrips = false
  var inTrip = false
  var zoneCount = 0

  var nameOffset: UInt64 = 0
  var nameLength: UInt64 = 0
  var enabled = true
  var polling: UInt32?
  var passivePolling: UInt32?
  var sensor: (handle: UInt32, channel: UInt32)?
  var tripCount = 0
  var temperature: Int?
  var kind: ThermalTripKind?

  while !c.ended {
    let item = nextItem(tree, c: &c)
    guard !c.failed else { return .failure(.malformedTree) }
    switch item.token {
    case 1:
      if c.depth == 2 {
        inZones = treeBytesEqual(tree, at: item.nameAt, length: item.nameLength, "thermal-zones")
        if inZones {
          guard !sawZones else { return .failure(.malformedTree) }
          sawZones = true
        }
      } else if c.depth == 3, inZones {
        inZone = true
        nameOffset = item.nameAt
        nameLength = item.nameLength
        enabled = true
        polling = nil
        passivePolling = nil
        sensor = nil
        tripCount = 0
      } else if c.depth == 4, inZone {
        inTrips = treeBytesEqual(tree, at: item.nameAt, length: item.nameLength, "trips")
      } else if c.depth == 5, inTrips {
        inTrip = true
        temperature = nil
        kind = nil
      }
    case 3:
      func named(_ name: StaticString) -> Bool {
        treeBytesEqual(tree, at: item.nameAt, length: item.nameLength, name)
      }
      func text(_ value: StaticString) -> Bool {
        treeBytesEqual(tree, at: item.valueAt, length: item.valueLength, value, terminated: true)
      }
      if c.depth == 3, inZone {
        if named("status") {
          enabled = treeStatusIsOkay(tree, item)
        } else if named("polling-delay") {
          guard polling == nil, let value = treeOneCell(tree, item) else {
            return .failure(.malformedZone)
          }
          polling = value
        } else if named("polling-delay-passive") {
          guard passivePolling == nil, let value = treeOneCell(tree, item) else {
            return .failure(.malformedZone)
          }
          passivePolling = value
        } else if named("thermal-sensors") {
          // One sensor per zone: its handle, then at most one specifier cell.
          guard sensor == nil, item.valueLength == 4 || item.valueLength == 8 else {
            return .failure(.malformedZone)
          }
          let handle = treeCell(tree, at: item.valueAt)
          guard handle != 0, handle != .max else { return .failure(.malformedZone) }
          sensor = (handle, item.valueLength == 8 ? treeCell(tree, at: item.valueAt + 4) : 0)
        }
      } else if c.depth == 5, inTrip {
        if named("temperature") {
          guard temperature == nil, let value = treeOneCell(tree, item) else {
            return .failure(.malformedZone)
          }
          temperature = Int(Int32(bitPattern: value))
        } else if named("type") {
          guard kind == nil else { return .failure(.malformedZone) }
          if text("active") {
            kind = .active
          } else if text("passive") {
            kind = .passive
          } else if text("hot") {
            kind = .hot
          } else if text("critical") {
            kind = .critical
          } else {
            return .failure(.malformedZone)
          }
        }
      }
    case 2:
      // The cursor now reports the parent's depth.
      if c.depth == 4, inTrip {
        inTrip = false
        guard enabled else { continue }
        guard let temperature, let kind,
          let trip = ThermalTrip(kind: kind, millidegrees: temperature)
        else { return .failure(.malformedZone) }
        guard tripCount < trips.count else { return .failure(.capacity) }
        trips.initializeElement(at: tripCount, to: trip)
        tripCount += 1
      } else if c.depth == 3 {
        inTrips = false
      } else if c.depth == 2, inZone {
        inZone = false
        guard enabled else { continue }
        guard let sensor else { return .failure(.malformedZone) }
        zone(
          DeviceTreeThermalZone(
            nameOffset: nameOffset, nameLength: nameLength, pollingMilliseconds: polling ?? 0,
            passivePollingMilliseconds: passivePolling ?? 0, sensorHandle: sensor.handle,
            sensorChannel: sensor.channel, tripCount: tripCount),
          UnsafeBufferPointer(rebasing: trips[0..<tripCount]))
        zoneCount += 1
      } else if c.depth == 1 {
        inZones = false
      }
    default: break
    }
  }
  return .success(zoneCount)
}
