import TarwinFirmware

// Shared namespace evidence for ACPI's two-digit event-method vocabulary.
// GPIO-signaled and interrupt-signaled events both use `_Lxx`/`_Exx` for
// event numbers below 255 and both reserve `_EVT` as the one-argument
// fallback rather than as an edge-triggered `V`-`T` event number.

enum AcpiNumberedEventName: Equatable {
  case notEvent
  case malformed
  case event(UInt8, AcpiGPEEventTrigger)
}

func acpiNumberedEventHexDigit(_ byte: UInt8) -> UInt8? {
  switch byte {
  case UInt8(ascii: "0")...UInt8(ascii: "9"): return byte - UInt8(ascii: "0")
  case UInt8(ascii: "A")...UInt8(ascii: "F"): return byte - UInt8(ascii: "A") + 10
  default: return nil
  }
}

func acpiNumberedEventName(_ name: [UInt8]?) -> AcpiNumberedEventName {
  guard let name, name.count == 4 else { return .notEvent }
  guard name[0] == UInt8(ascii: "_") else { return .notEvent }
  // `_EVT` is the generic fallback method, not a malformed two-digit `_Exx`
  // name: `V` and `T` are ordinary letters in its separately specified name.
  if name == [UInt8(ascii: "_"), UInt8(ascii: "E"), UInt8(ascii: "V"), UInt8(ascii: "T")] {
    return .notEvent
  }
  let trigger: AcpiGPEEventTrigger
  switch name[1] {
  case UInt8(ascii: "L"): trigger = .level
  case UInt8(ascii: "E"): trigger = .edge
  default: return .notEvent
  }
  guard let high = acpiNumberedEventHexDigit(name[2]),
    let low = acpiNumberedEventHexDigit(name[3])
  else { return .malformed }
  let number = high << 4 | low
  // ACPI gives the numbered-method fallback to event numbers less than 255.
  // Although two hexadecimal digits can spell FF, event number 255 is outside
  // that rule and remains `_EVT` evidence rather than a numbered method.
  guard number < UInt8.max else { return .notEvent }
  return .event(number, trigger)
}

struct AcpiNumberedEventMethods {
  var level: [AcpiNodeID?] = [AcpiNodeID?](repeating: nil, count: 256)
  var edge: [AcpiNodeID?] = [AcpiNodeID?](repeating: nil, count: 256)
}

enum AcpiNumberedEventScanFailure: UInt8, Equatable, Error {
  case malformed = 1
  case conflicting = 2
}

/// Validate the `_Lxx`/`_Exx` namespace evidence directly under one event
/// device. Ordinary methods are irrelevant, but the reserved event-name form
/// is exact: a malformed hexadecimal name, a nonzero argument count,
/// duplicate methods or dual-trigger evidence make the device's event
/// evidence unusable rather than leaving dispatch to guess which firmware
/// statement is authoritative.
func acpiScanNumberedEventMethods<Host: AcpiHost>(
  _ acpi: inout AcpiInterpreter<Host>, device: AcpiNodeID
) -> Result<AcpiNumberedEventMethods, AcpiNumberedEventScanFailure> {
  var methods = AcpiNumberedEventMethods()
  var child = acpi.firstChild(of: device)
  while let node = child {
    defer { child = acpi.nextSibling(of: node) }
    guard case .method(let arguments) = acpi.kind(of: node) else { continue }
    switch acpiNumberedEventName(acpi.name(of: node)) {
    case .notEvent:
      continue
    case .malformed:
      return .failure(.malformed)
    case .event(let number, let trigger):
      guard arguments == 0 else { return .failure(.malformed) }
      let index = Int(number)
      switch trigger {
      case .level:
        guard methods.level[index] == nil, methods.edge[index] == nil else {
          return .failure(.conflicting)
        }
        methods.level[index] = node
      case .edge:
        guard methods.level[index] == nil, methods.edge[index] == nil else {
          return .failure(.conflicting)
        }
        methods.edge[index] = node
      }
    }
  }
  return .success(methods)
}
