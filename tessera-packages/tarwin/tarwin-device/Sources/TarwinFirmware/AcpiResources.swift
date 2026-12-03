/// ACPI resource templates (ACPI 6.5 §6.4): the byte stream `_CRS` returns.

import TarwinDevice

public enum AcpiAddressKind: UInt8, Equatable, Sendable {
  case memory = 0
  case io = 1
  case bus = 2
}

public struct AcpiInterruptResource: Equatable, Sendable {
  /// A legacy IRQ line or a global system interrupt.
  public let number: UInt32
  public let levelTriggered: Bool
  public let activeLow: Bool
  public let shared: Bool
  public let wakeCapable: Bool
  public init(
    number: UInt32, levelTriggered: Bool, activeLow: Bool, shared: Bool, wakeCapable: Bool
  ) {
    self.number = number
    self.levelTriggered = levelTriggered
    self.activeLow = activeLow
    self.shared = shared
    self.wakeCapable = wakeCapable
  }
}

public enum AcpiResource: Equatable, Sendable {
  /// A memory range the device decodes at a fixed address.
  case memory(base: UInt64, length: UInt64, writable: Bool)
  /// An I/O port range.
  case io(base: UInt64, length: UInt64)
  case interrupt(AcpiInterruptResource)
  /// A bridge window or a decoded range in an address space descriptor.
  /// `produced` is true when the device forwards the range to its children.
  case address(
    kind: AcpiAddressKind, base: UInt64, length: UInt64, translation: UInt64, produced: Bool)
  /// A descriptor this inventory does not interpret (GPIO, serial bus, DMA,
  /// vendor data): `large` and `type` are the descriptor's tag.
  case other(large: Bool, type: UInt8)
}

/// Walks a resource template. Calls `visit` with each descriptor's tag byte
/// and body range, and returns the offset of the end tag, or nil when the
/// template is malformed or has no end tag.
private func acpiResourceWalk(
  _ bytes: [UInt8], _ visit: (_ tag: UInt8, _ body: Range<Int>) -> Bool
) -> Int? {
  var at = 0
  while at < bytes.count {
    let tag = bytes[at]
    let body: Range<Int>
    if tag & 0x80 != 0 {
      guard bytes.count - at >= 3 else { return nil }
      let length = Int(bytes[at + 1]) | Int(bytes[at + 2]) << 8
      guard bytes.count - at - 3 >= length else { return nil }
      body = (at + 3)..<(at + 3 + length)
    } else {
      let length = Int(tag & 7)
      guard bytes.count - at - 1 >= length else { return nil }
      if tag >> 3 == 0x0f { return at }
      body = (at + 1)..<(at + 1 + length)
    }
    guard visit(tag, body) else { return nil }
    at = body.upperBound
  }
  return nil
}

/// The offset of a resource template's end tag.
func acpiResourceEnd(_ bytes: [UInt8]) -> Int? {
  acpiResourceWalk(bytes) { _, _ in true }
}

/// Decodes a resource template. Nil when any descriptor is truncated, has
/// an impossible length or range, or the end tag is missing: a device's
/// resources are known exactly or not at all.
public func acpiResources(_ bytes: [UInt8]) -> [AcpiResource]? {
  var resources: [AcpiResource] = []
  func little(_ at: Int, _ count: Int) -> UInt64 {
    var value: UInt64 = 0
    for i in 0..<count { value |= UInt64(bytes[at + i]) << (8 * UInt64(i)) }
    return value
  }
  func range(_ base: UInt64, _ length: UInt64) -> Bool {
    !base.addingReportingOverflow(length).overflow
  }
  let end = acpiResourceWalk(bytes) { tag, body in
    let at = body.lowerBound
    let length = body.count
    if tag & 0x80 == 0 {
      switch tag >> 3 {
      case 0x04:  // IRQ
        guard length == 2 || length == 3 else { return false }
        let mask = little(at, 2)
        let flags: UInt8 = length == 3 ? bytes[at + 2] : 0x01
        for line in 0..<16 where mask >> UInt64(line) & 1 != 0 {
          resources.append(
            .interrupt(
              AcpiInterruptResource(
                number: UInt32(line), levelTriggered: flags & 0x01 == 0,
                activeLow: flags & 0x08 != 0, shared: flags & 0x10 != 0,
                wakeCapable: flags & 0x20 != 0)))
        }
      case 0x08:  // I/O port: the current setting's base is the range minimum
        guard length == 7 else { return false }
        resources.append(.io(base: little(at + 1, 2), length: UInt64(bytes[at + 6])))
      case 0x09:  // fixed I/O port
        guard length == 3 else { return false }
        resources.append(.io(base: little(at, 2) & 0x3ff, length: UInt64(bytes[at + 2])))
      default:
        resources.append(.other(large: false, type: tag >> 3))
      }
      return true
    }
    switch tag & 0x7f {
    case 0x01:  // 24-bit memory range
      guard length == 9 else { return false }
      resources.append(
        .memory(
          base: little(at + 1, 2) << 8, length: little(at + 7, 2) << 8,
          writable: bytes[at] & 1 != 0))
    case 0x05:  // 32-bit memory range
      guard length == 17, range(little(at + 1, 4), little(at + 13, 4)) else { return false }
      resources.append(
        .memory(
          base: little(at + 1, 4), length: little(at + 13, 4), writable: bytes[at] & 1 != 0))
    case 0x06:  // 32-bit fixed memory range
      guard length == 9 else { return false }
      resources.append(
        .memory(base: little(at + 1, 4), length: little(at + 5, 4), writable: bytes[at] & 1 != 0))
    case 0x07, 0x08, 0x0a, 0x0b:  // DWord, Word, QWord, Extended address space
      let size: Int
      var fields = at + 3
      switch tag & 0x7f {
      case 0x07: size = 4
      case 0x08: size = 2
      case 0x0a: size = 8
      default:
        size = 8
        fields = at + 5
        guard length == 53 else { return false }
      }
      guard length >= fields - at + 5 * size, bytes[at] <= 2,
        let kind = AcpiAddressKind(rawValue: bytes[at])
      else {
        // Vendor-defined address space types (192...255) are not ours.
        guard length >= fields - at + 5 * size else { return false }
        resources.append(.other(large: true, type: tag & 0x7f))
        return true
      }
      let base = little(fields + size, size)
      let count = little(fields + 4 * size, size)
      guard range(base, count) else { return false }
      resources.append(
        .address(
          kind: kind, base: base, length: count, translation: little(fields + 3 * size, size),
          // General flags bit 0: 0 = producer, 1 = consumer.
          produced: bytes[at + 1] & 1 == 0))
    case 0x09:  // extended interrupt
      guard length >= 2 else { return false }
      let flags = bytes[at]
      let count = Int(bytes[at + 1])
      guard count > 0, length >= 2 + 4 * count else { return false }
      for i in 0..<count {
        resources.append(
          .interrupt(
            AcpiInterruptResource(
              number: UInt32(little(at + 2 + 4 * i, 4)), levelTriggered: flags & 0x02 == 0,
              activeLow: flags & 0x04 != 0, shared: flags & 0x08 != 0,
              wakeCapable: flags & 0x10 != 0)))
      }
    default:
      resources.append(.other(large: true, type: tag & 0x7f))
    }
    return true
  }
  return end == nil ? nil : resources
}

/// The setting that selects one interrupt of a possible-resources template
/// (`_PRS`): `choice` counts the template's interrupts in the order
/// `acpiResources` lists them. The result is the chosen interrupt's own
/// descriptor, narrowed to that interrupt with its signalling unchanged,
/// and an end tag: the form firmware's `_SRS` reads, since it decodes the
/// same descriptor kind its `_PRS` offers. Nil when the template is
/// malformed or has no such interrupt.
func acpiInterruptSetting(_ bytes: [UInt8], choice: Int) -> [UInt8]? {
  var seen = 0
  var setting: [UInt8]? = nil
  let end = acpiResourceWalk(bytes) { tag, body in
    guard setting == nil else { return true }
    let at = body.lowerBound
    if tag & 0x80 == 0, tag >> 3 == 0x04 {
      guard body.count == 2 || body.count == 3 else { return false }
      let mask = UInt16(bytes[at]) | UInt16(bytes[at + 1]) << 8
      for line in 0..<16 where mask >> UInt16(line) & 1 != 0 {
        if seen == choice {
          let one = UInt16(1) << UInt16(line)
          var out = [tag, UInt8(truncatingIfNeeded: one), UInt8(truncatingIfNeeded: one >> 8)]
          if body.count == 3 { out.append(bytes[at + 2]) }
          setting = out + [0x79, 0x00]
        }
        seen += 1
      }
    } else if tag == 0x89 {
      guard body.count >= 2 else { return false }
      let count = Int(bytes[at + 1])
      guard count > 0, body.count >= 2 + 4 * count else { return false }
      if choice >= seen, choice - seen < count {
        let number = at + 2 + 4 * (choice - seen)
        setting = [0x89, 0x06, 0x00, bytes[at], 0x01] + bytes[number..<(number + 4)] + [0x79, 0x00]
      }
      seen += count
    }
    return true
  }
  return end == nil ? nil : setting
}
