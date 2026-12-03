// What a thermal zone's temperature asks of its cooling devices (ACPI 6.4
// section 11.1.2, active cooling): arithmetic on the zone's trip points,
// touching nothing.

/// What a cooling device is asked to do.
public enum CoolingRequest: Equatable, Sendable {
  case off
  /// The temperature has reached active trip point `tripPoint` (`_ACx`),
  /// which is the `step`th of the `of` trip points that name the device,
  /// counted from the coolest.
  case active(tripPoint: UInt8, step: UInt8, of: UInt8)
  /// Everything the device has: the zone's temperature is not known.
  case maximum

  /// Whether this asks for more cooling than `other`.
  public func exceeds(_ other: CoolingRequest) -> Bool {
    switch (self, other) {
    case (.off, _), (_, .maximum): return false
    case (_, .off), (.maximum, _): return true
    case (.active(_, let step, let of), .active(_, let otherStep, let otherOf)):
      return UInt32(step) * UInt32(otherOf) > UInt32(otherStep) * UInt32(of)
    }
  }
}

/// One cooling device of a zone, by its namespace path, and what the zone
/// asks of it.
public struct CoolingAssignment: Equatable, Sendable {
  public let device: String
  public let request: CoolingRequest

  public init(device: String, request: CoolingRequest) {
    self.device = device
    self.request = request
  }
}

/// An active cooling trip point: `_ACx` and the devices of `_ALx`.
public struct ThermalActiveTrip: Equatable, Sendable {
  /// The `x` of `_ACx`: 0 is the hottest.
  public let number: UInt8
  public let millidegrees: Int
  /// Namespace paths, in firmware's order.
  public let devices: [String]

  public init(number: UInt8, millidegrees: Int, devices: [String]) {
    self.number = number
    self.millidegrees = millidegrees
    self.devices = devices
  }
}

/// A zone's trip points, in millidegrees Celsius; nil where firmware
/// defines none.
public struct ThermalTrips: Equatable, Sendable {
  /// `_CRT`: the system must shut down.
  public let critical: Int?
  /// `_HOT`: the system must save its state and stop.
  public let hot: Int?
  /// `_PSV`: performance must be given up for temperature.
  public let passive: Int?
  /// By number, lowest (hottest) first.
  public let active: [ThermalActiveTrip]

  /// Each cooling device with its trip points, coolest first: worked out
  /// when the trip points are read, so that a temperature costs only a
  /// walk over it.
  private struct Device: Equatable, Sendable {
    let path: String
    var trips: [(number: UInt8, millidegrees: Int)] = []
    static func == (left: Device, right: Device) -> Bool {
      left.path == right.path && left.trips.elementsEqual(right.trips, by: ==)
    }
  }
  private let devices: [Device]

  public init(critical: Int?, hot: Int?, passive: Int?, active: [ThermalActiveTrip]) {
    self.critical = critical
    self.hot = hot
    self.passive = passive
    self.active = active.sorted { $0.number < $1.number }
    // Devices in firmware's order of first naming, hottest trip point's
    // list first.
    var devices: [Device] = []
    var place: [String: Int] = [:]
    for trip in self.active {
      for device in trip.devices where place[device] == nil {
        place[device] = devices.count
        devices.append(Device(path: device))
      }
    }
    // Firmware that numbers its trip points out of order is taken by
    // temperature, not by number.
    for trip in self.active.sorted(by: {
      $0.millidegrees != $1.millidegrees
        ? $0.millidegrees < $1.millidegrees : $0.number > $1.number
    }) {
      for device in trip.devices {
        guard let index = place[device], devices[index].trips.last?.number != trip.number else {
          continue
        }
        devices[index].trips.append((trip.number, trip.millidegrees))
      }
    }
    self.devices = devices
  }

  public static let none = ThermalTrips(critical: nil, hot: nil, passive: nil, active: [])

  /// What every cooling device the zone names is to do at `millidegrees`,
  /// in the order firmware first names them. A device is asked for the
  /// hottest of its trip points the temperature has reached, and for
  /// nothing below the coolest. With no temperature, every device is asked
  /// for all it has.
  public func cooling(at millidegrees: Int?) -> [CoolingAssignment] {
    devices.map { device in
      guard let millidegrees else {
        return CoolingAssignment(device: device.path, request: .maximum)
      }
      var reached = 0
      while reached < device.trips.count, millidegrees >= device.trips[reached].millidegrees {
        reached += 1
      }
      guard reached > 0 else { return CoolingAssignment(device: device.path, request: .off) }
      return CoolingAssignment(
        device: device.path,
        request: .active(
          tripPoint: device.trips[reached - 1].number, step: UInt8(reached),
          of: UInt8(device.trips.count)))
    }
  }
}
