import TarwinFirmware
import TarwinPower

/// One thermal zone of an ACPI namespace (Tarwin §26.4 rule 1, "thermal
/// zones come from firmware tables").
public struct AcpiThermalZone: Equatable, Sendable {
  /// The zone's namespace node, for the board to tell zones apart by name or
  /// path (which one is the skin zone is board knowledge) and to read its
  /// temperature with `acpiThermalTemperature`.
  public let node: AcpiNodeID
  /// `_TZP` in milliseconds; zero, or no `_TZP`, means the zone reports by
  /// `Notify`.
  public let pollingMilliseconds: UInt32
  /// How many trips the zone has: the leading elements of the scratch.
  public let tripCount: Int
  /// `_RTV` nonzero (ACPI 6.5 §11.4): the zone's temperature values are
  /// relative to a basis firmware does not publish rather than absolute
  /// decikelvin. Ordering inside the zone is preserved — every sample and
  /// trip of one zone shares the basis — so the comparison-only thermal
  /// policy still applies, but the composition must never publish the zone's
  /// numbers as temperatures or compare them with another zone's. False for
  /// an absent or zero `_RTV`.
  public let relativeTemperatures: Bool
  /// `_NTT` in decikelvin (ACPI 6.5 §11.4): the temperature change firmware
  /// uses as its notification granularity for this zone, when it states one.
  /// A zone polling composition can use it as the least change worth an
  /// evaluation rather than re-evaluating on every sample; it is a delta,
  /// never an absolute threshold.
  public let notificationDeciKelvin: UInt32?

  public init(
    node: AcpiNodeID, pollingMilliseconds: UInt32, tripCount: Int,
    relativeTemperatures: Bool = false, notificationDeciKelvin: UInt32? = nil
  ) {
    self.node = node
    self.pollingMilliseconds = pollingMilliseconds
    self.tripCount = tripCount
    self.relativeTemperatures = relativeTemperatures
    self.notificationDeciKelvin = notificationDeciKelvin
  }
}

/// Why an ACPI namespace's thermal zones could not be read.
public enum AcpiThermalFailure: UInt8, Equatable, Sendable, Error {
  /// A zone's object could not be evaluated.
  case evaluation = 1
  /// A zone has no `_TMP`, or one of its objects is not a temperature the
  /// specification allows.
  case malformedZone = 2
  /// A zone has more trips than the caller's scratch holds.
  case capacity = 3
}

/// Read one thermal zone's trip points into caller-pinned scratch: `_CRT`
/// as critical, `_HOT` as hot, `_PSV` as passive and `_AC0` to `_AC9` as
/// active, in that order. The answer is the number of leading initialized
/// elements. A zone must have a `_TMP`; every present trip must evaluate to
/// a temperature the ACPI thermal model allows. Nothing is written beyond
/// the trips that the whole successful read produced.
///
/// This is the single-zone form used both at boot enumeration and when ACPI
/// `Notify` 0x81 says firmware changed the thresholds. A failed re-read
/// leaves the caller's prior registered policy in place; the event router
/// then invalidates the sample rather than weakening thermal protection.
public func acpiThermalTrips<Host: AcpiHost>(
  _ acpi: inout AcpiInterpreter<Host>, zone node: AcpiNodeID,
  into trips: UnsafeMutableBufferPointer<ThermalTrip>
) -> Result<Int, AcpiThermalFailure> {
  guard acpi.ownObject(node, acpiName("_TMP")) != nil else { return .failure(.malformedZone) }
  var tripCount = 0
  var failure: AcpiThermalFailure?
  func trip(_ name: [UInt8], _ kind: ThermalTripKind) {
    guard failure == nil else { return }
    switch acpi.ownValue(node, name) {
    case .absent: return
    case .failed: failure = .evaluation
    case .value(let value):
      guard let deciKelvin = acpiUInt32(value),
        let trip = ThermalTrip(kind: kind, deciKelvin: deciKelvin)
      else {
        failure = .malformedZone
        return
      }
      guard tripCount < trips.count else {
        failure = .capacity
        return
      }
      trips.initializeElement(at: tripCount, to: trip)
      tripCount += 1
    }
  }
  trip(acpiName("_CRT"), .critical)
  trip(acpiName("_HOT"), .hot)
  trip(acpiName("_PSV"), .passive)
  var active = acpiName("_AC0")
  for index in 0..<10 {
    active[3] = 0x30 + UInt8(index)
    trip(active, .active)
  }
  if let failure { return .failure(failure) }
  return .success(tripCount)
}

/// Read every thermal zone of the namespace, in tree order, handing each to
/// `zone` with its trip points. Returns how many zones were handed over.
///
/// A zone that cannot be read fails the whole read: a zone left out would be
/// heat the policy never sees. Zones already handed over have been seen by
/// the caller, who discards them on failure. `trips` is scratch, reused for
/// each zone.
public func acpiThermalZones<Host: AcpiHost>(
  _ acpi: inout AcpiInterpreter<Host>, trips: UnsafeMutableBufferPointer<ThermalTrip>,
  _ zone: (AcpiThermalZone, UnsafeBufferPointer<ThermalTrip>) -> Void
) -> Result<Int, AcpiThermalFailure> {
  let zones = acpi.namespaceObjects { $0 == .thermalZone }
  for node in zones {
    let tripCount: Int
    switch acpiThermalTrips(&acpi, zone: node, into: trips) {
    case .success(let count): tripCount = count
    case .failure(let failure): return .failure(failure)
    }

    var polling: UInt32 = 0
    switch acpi.ownValue(node, acpiName("_TZP")) {
    case .absent: break
    case .failed: return .failure(.evaluation)
    case .value(let value):
      // Tenths of a second.
      guard let tenths = acpiUInt32(value), tenths <= UInt32.max / 100 else {
        return .failure(.malformedZone)
      }
      polling = tenths * 100
    }
    var relative = false
    switch acpi.ownValue(node, acpiName("_RTV")) {
    case .absent: break
    case .failed: return .failure(.evaluation)
    case .value(let value):
      // An integer of which only zero means absolute. Anything that is not
      // an integer cannot state the values' basis, so the zone's samples
      // could never be trusted as either absolute or relative.
      guard case .integer(let basis) = value else { return .failure(.malformedZone) }
      relative = basis != 0
    }

    var notification: UInt32?
    switch acpi.ownValue(node, acpiName("_NTT")) {
    case .absent: break
    case .failed: return .failure(.evaluation)
    case .value(let value):
      // Tenths of a kelvin of change. Zero is no granularity at all, which
      // cannot be what firmware means by a threshold.
      guard let deciKelvin = acpiUInt32(value), deciKelvin != 0 else {
        return .failure(.malformedZone)
      }
      notification = deciKelvin
    }

    zone(
      AcpiThermalZone(
        node: node, pollingMilliseconds: polling, tripCount: tripCount,
        relativeTemperatures: relative, notificationDeciKelvin: notification),
      UnsafeBufferPointer(rebasing: trips[0..<tripCount]))
  }
  return .success(zones.count)
}

/// A zone's current temperature in millidegrees Celsius, from its `_TMP`.
/// Nil when the firmware gives none: the caller reports no sample, and the
/// zone goes stale.
public func acpiThermalTemperature<Host: AcpiHost>(
  _ acpi: inout AcpiInterpreter<Host>, zone: AcpiNodeID
) -> Int? {
  guard case .value(let value) = acpi.ownValue(zone, acpiName("_TMP")),
    let deciKelvin = acpiUInt32(value),
    let reading = ThermalTrip(kind: .active, deciKelvin: deciKelvin)
  else { return nil }
  return reading.millidegrees
}
