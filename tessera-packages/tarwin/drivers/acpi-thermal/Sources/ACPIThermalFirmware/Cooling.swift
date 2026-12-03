// Active cooling (ACPI 6.4 section 11.1.2): what the zones ask of their
// cooling devices carried to the fans. Several zones may name one fan; it
// runs as fast as the zone that needs it most asks.

import ACPIThermalDevices
import TarwinDeviceKit

/// What the platform process holds between its thermal zones and its
/// fans, by namespace path. Used where the zones' and fans' drivers are
/// called: the process serializes it with them.
///
/// A zone's change costs the devices that zone names and the zones that
/// name those; no other zone or fan is looked at.
public struct ACPIThermalCooling {
  /// A fan that was not set to what its zones ask.
  public struct Failure: Equatable, Sendable {
    public let device: String
    public let request: CoolingRequest
    public let error: DriverError
  }

  private var fans: [String: any CoolingDeviceEndpoint] = [:]
  /// What each zone asks, in the zone's order.
  private var zones: [String: [CoolingAssignment]] = [:]
  /// For each device, what each zone that names it asks.
  private var asked: [String: [String: CoolingRequest]] = [:]
  /// What each fan was last set to. Absent while it is not known to be
  /// where it was asked to be.
  private var set: [String: CoolingRequest] = [:]

  public init() {}

  /// What `device` is to do: the most any zone asks of it; nil when no
  /// zone names it, and it is left as it is.
  public func request(for device: String) -> CoolingRequest? {
    guard let requests = asked[device], var most = requests.first?.value else { return nil }
    for (_, request) in requests where request.exceeds(most) { most = request }
    return most
  }

  /// What `device` was last set to, when that is known to have reached it.
  public func applied(to device: String) -> CoolingRequest? { set[device] }

  private mutating func settle(_ device: String) -> Failure? {
    guard let request = request(for: device), set[device] != request,
      let fan = fans[device]
    else { return nil }
    switch fan.setCooling(request) {
    case .success:
      set[device] = request
      return nil
    case .failure(let error):
      set[device] = nil
      return Failure(device: device, request: request, error: error)
    }
  }

  /// The fan at `path` has a driver. It is set to what its zones already
  /// ask.
  @discardableResult
  public mutating func attach(fan path: String, _ fan: any CoolingDeviceEndpoint) -> Failure? {
    fans[path] = fan
    set[path] = nil
    return settle(path)
  }

  /// The fan's driver is gone.
  public mutating func detach(fan path: String) {
    fans[path] = nil
    set[path] = nil
  }

  private mutating func replace(_ zone: String, _ cooling: [CoolingAssignment]) -> [Failure] {
    var touched: [String] = []
    for old in zones[zone] ?? [] {
      asked[old.device]?[zone] = nil
      if asked[old.device]?.isEmpty == true { asked[old.device] = nil }
      touched.append(old.device)
    }
    for new in cooling {
      asked[new.device, default: [:]][zone] = new.request
      if !touched.contains(new.device) { touched.append(new.device) }
    }
    zones[zone] = cooling.isEmpty ? nil : cooling
    return touched.compactMap { settle($0) }
  }

  /// The zone at `path` asks `cooling` of its devices now: every fan
  /// whose request changes is set. A fan that could not be set, or that
  /// earlier could not, is tried again on each call that concerns it. A
  /// device with no driver is not a failure: what is asked of it is kept
  /// for when one attaches.
  @discardableResult
  public mutating func update(zone path: String, cooling: [CoolingAssignment]) -> [Failure] {
    replace(path, cooling)
  }

  /// The zone's driver is gone while the zone is still there: nobody
  /// reads its temperature, so its devices are asked for all they have
  /// until a driver reads it again.
  @discardableResult
  public mutating func detach(zone path: String) -> [Failure] {
    replace(
      path, (zones[path] ?? []).map { CoolingAssignment(device: $0.device, request: .maximum) })
  }

  /// The zone itself is gone: it asks nothing any more. A fan no zone
  /// names is left as it is.
  @discardableResult
  public mutating func remove(zone path: String) -> [Failure] { replace(path, []) }
}
