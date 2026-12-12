import TarwinFirmware

// Immutable dispatch indexes over copied ACPI event rows. The scans in the
// neighboring files preserve firmware order because that order is evidence;
// interrupt dispatch instead needs one exact key lookup. These indexes pay a
// deterministic radix-ordering pass while the index is built, then resolve a
// key by binary search without allocating or scanning unrelated rows. They do
// not replace the scan: composition rebuilds an index whenever it republishes
// the underlying rows or reloads the namespace generation they belong to.

/// Why an immutable ACPI event-row dispatch index could not be built.
public enum AcpiEventLookupFailure: UInt8, Equatable, Sendable, Error {
  /// The row count is outside its backing storage, a node index is negative,
  /// or a GPIO row uses ACPI's no-pin marker as if it were an event pin.
  case malformedInput = 1
  /// Two rows have the same complete dispatch key. Correct scans already
  /// reject that evidence; the index validates it again because its binary
  /// search requires one row per key.
  case duplicateKey = 2
  /// The caller-pinned order storage is smaller than the row count.
  case capacity = 3
}

/// A lexicographically ordered fixed-width event dispatch key. Node identity
/// occupies the high word: bit 63 separates a GPE block-device space from the
/// fixed space, bits 32...62 carry the validated nonnegative namespace index,
/// and bits 0...31 carry its generation. The low word carries the event,
/// interrupt or pin number.
private struct AcpiEventLookupKey: Equatable, Comparable {
  let high: UInt64
  let low: UInt64

  static func < (left: Self, right: Self) -> Bool {
    left.high < right.high || (left.high == right.high && left.low < right.low)
  }
}

/// Encode a validated nonnegative namespace node generation. `block` is set
/// only for the block-relative GPE number space; the bit is always zero for
/// device and controller keys and for the fixed GPE space.
private func acpiEventLookupNodeKey(_ node: AcpiNodeID, block: Bool) -> UInt64 {
  var key = UInt64(UInt32(bitPattern: node.index)) << 32 | UInt64(node.generation)
  if block { key |= UInt64(1) << 63 }
  return key
}

/// Byte `byte` of a key in little-endian radix-pass order: low word bytes
/// zero through seven followed by high word bytes zero through seven.
private func acpiEventLookupKeyByte(_ key: AcpiEventLookupKey, byte: Int) -> Int {
  let word = byte < 8 ? key.low : key.high
  return Int((word >> UInt64((byte & 7) * 8)) & 0xff)
}

/// Order row indices by their complete keys using stable byte-wise radix
/// passes. The input order storage is caller pinned because it is the
/// immutable lookup evidence; the counting and scratch arrays are transient
/// cold-construction storage. Returns false when two rows compare equal, in
/// which case no prefix of `order` is published as a lookup index.
private func acpiBuildEventLookupOrder(
  count: Int,
  key: (Int) -> AcpiEventLookupKey,
  order: UnsafeMutableBufferPointer<Int32>
) -> Bool {
  guard count > 0 else { return true }
  var current = [Int32](repeating: 0, count: count)
  for index in 0..<count { current[index] = Int32(index) }
  guard count > 1 else {
    order.initializeElement(at: 0, to: 0)
    return true
  }

  var scratch = [Int32](repeating: 0, count: count)
  var positions = [Int](repeating: 0, count: 256)
  for byte in 0..<16 {
    for digit in 0..<256 { positions[digit] = 0 }
    for rowIndex in current {
      positions[acpiEventLookupKeyByte(key(Int(rowIndex)), byte: byte)] += 1
    }
    var sum = 0
    for digit in 0..<256 {
      let digitCount = positions[digit]
      positions[digit] = sum
      sum += digitCount
    }
    for rowIndex in current {
      let digit = acpiEventLookupKeyByte(key(Int(rowIndex)), byte: byte)
      scratch[positions[digit]] = rowIndex
      positions[digit] += 1
    }
    swap(&current, &scratch)
  }

  for index in 1..<count {
    let left = key(Int(current[index - 1]))
    let right = key(Int(current[index]))
    guard left != right else { return false }
  }
  for index in 0..<count {
    order.initializeElement(at: index, to: current[index])
  }
  return true
}

/// Binary-search an immutable radix-ordered row index array. Nil means no
/// row carries exactly this key; similarly keyed rows never satisfy a lookup.
private func acpiFindEventLookupRow(
  count: Int,
  target: AcpiEventLookupKey,
  key: (Int) -> AcpiEventLookupKey,
  order: UnsafeBufferPointer<Int32>
) -> Int? {
  var lower = 0
  var upper = count
  while lower < upper {
    let middle = lower + (upper - lower) / 2
    let rowIndex = Int(order[middle])
    if key(rowIndex) < target {
      lower = middle + 1
    } else {
      upper = middle
    }
  }
  guard lower < count else { return nil }
  let rowIndex = Int(order[lower])
  return key(rowIndex) == target ? rowIndex : nil
}

/// An immutable binary-search index over copied GPIO event pin rows.
///
/// The rows and order storage are borrowed caller-pinned memory. `order` is
/// uninitialized output storage on construction; after a successful `make`
/// its first `count` elements are row indices ordered by complete
/// controller/pin key. Rebuild the index if either memory range is replaced.
/// Lookup itself performs no allocation and is valid in any serialized
/// dispatch context that can read the pinned rows.
public struct AcpiGPIOEventPinLookup {
  /// Number of leading rows and order entries the index covers.
  public let count: Int
  private let rows: UnsafeBufferPointer<AcpiGPIOEventPin>
  private let order: UnsafeBufferPointer<Int32>

  private init(
    rows: UnsafeBufferPointer<AcpiGPIOEventPin>, count: Int,
    order: UnsafeBufferPointer<Int32>
  ) {
    self.rows = rows
    self.count = count
    self.order = order
  }

  private static func key(controller: AcpiNodeID, pin: UInt16) -> AcpiEventLookupKey {
    AcpiEventLookupKey(
      high: acpiEventLookupNodeKey(controller, block: false), low: UInt64(pin))
  }

  private static func key(of row: AcpiGPIOEventPin) -> AcpiEventLookupKey {
    key(controller: row.controller, pin: row.pin)
  }

  /// Build the immutable dispatch index. Construction is cold boot or
  /// transition work because its radix-ordering scratch may allocate; every
  /// lookup afterwards uses only the pinned rows and order words.
  public static func make(
    rows: UnsafeBufferPointer<AcpiGPIOEventPin>, count: Int,
    order: UnsafeMutableBufferPointer<Int32>
  ) -> Result<Self, AcpiEventLookupFailure> {
    guard count >= 0, count <= rows.count else { return .failure(.malformedInput) }
    guard count <= Int(Int32.max), order.count >= count else { return .failure(.capacity) }
    for index in 0..<count {
      guard rows[index].controller.index >= 0, rows[index].pin != UInt16.max else {
        return .failure(.malformedInput)
      }
    }
    guard acpiBuildEventLookupOrder(count: count, key: { key(of: rows[$0]) }, order: order)
    else { return .failure(.duplicateKey) }
    return .success(
      Self(
        rows: rows, count: count,
        order: UnsafeBufferPointer(start: order.baseAddress, count: count)))
  }

  /// Find the pin row for the exact controller generation and pin number a
  /// GPIO interrupt dispatch reports. Controller-relative pin numbers never
  /// become system-wide keys.
  @_semantics("tarwin.context.any")
  public func pin(controller: AcpiNodeID, pin: UInt16) -> AcpiGPIOEventPin? {
    guard controller.index >= 0, pin != UInt16.max else { return nil }
    let target = Self.key(controller: controller, pin: pin)
    guard let rowIndex = acpiFindEventLookupRow(
      count: count, target: target, key: { Self.key(of: rows[$0]) }, order: order)
    else { return nil }
    return rows[rowIndex]
  }
}

/// An immutable binary-search index over copied GPIO event descriptor rows.
///
/// Package-form wake evidence and deferred runtime intake both name the
/// descriptor, while the pin rows used for interrupt dispatch deliberately
/// omit descriptor trigger, polarity and configuration repetition. This index
/// is the inverse controller/descriptor-index key into those rows; it shares
/// the pin lookup's pinned-memory and rebuild contract.
public struct AcpiGPIOEventDescriptorLookup {
  /// Number of leading rows and order entries the index covers.
  public let count: Int
  private let rows: UnsafeBufferPointer<AcpiGPIOEventDescriptor>
  private let order: UnsafeBufferPointer<Int32>

  private init(
    rows: UnsafeBufferPointer<AcpiGPIOEventDescriptor>, count: Int,
    order: UnsafeBufferPointer<Int32>
  ) {
    self.rows = rows
    self.count = count
    self.order = order
  }

  private static func key(controller: AcpiNodeID, index: UInt32) -> AcpiEventLookupKey {
    AcpiEventLookupKey(
      high: acpiEventLookupNodeKey(controller, block: false), low: UInt64(index))
  }

  private static func key(of row: AcpiGPIOEventDescriptor) -> AcpiEventLookupKey {
    key(controller: row.controller, index: row.index)
  }

  /// Build the immutable descriptor index. Construction is cold boot or
  /// transition work because its radix-ordering scratch may allocate; every
  /// lookup afterwards uses only the pinned rows and order words.
  public static func make(
    rows: UnsafeBufferPointer<AcpiGPIOEventDescriptor>, count: Int,
    order: UnsafeMutableBufferPointer<Int32>
  ) -> Result<Self, AcpiEventLookupFailure> {
    guard count >= 0, count <= rows.count else { return .failure(.malformedInput) }
    guard count <= Int(Int32.max), order.count >= count else { return .failure(.capacity) }
    for index in 0..<count where rows[index].controller.index < 0 {
      return .failure(.malformedInput)
    }
    guard acpiBuildEventLookupOrder(count: count, key: { key(of: rows[$0]) }, order: order)
    else { return .failure(.duplicateKey) }
    return .success(
      Self(
        rows: rows, count: count,
        order: UnsafeBufferPointer(start: order.baseAddress, count: count)))
  }

  /// Find one descriptor by the exact controller generation and zero-based
  /// `_AEI` descriptor index package-form `_PRW` evidence names.
  @_semantics("tarwin.context.any")
  public func descriptor(controller: AcpiNodeID, index: UInt32) -> AcpiGPIOEventDescriptor? {
    guard controller.index >= 0 else { return nil }
    let target = Self.key(controller: controller, index: index)
    guard let rowIndex = acpiFindEventLookupRow(
      count: count, target: target, key: { Self.key(of: rows[$0]) }, order: order)
    else { return nil }
    return rows[rowIndex]
  }
}

/// An immutable binary-search index over copied Generic Event Device rows.
///
/// The rows and order storage have the same pinned-memory lifetime contract
/// as `AcpiGPIOEventPinLookup`. The complete key is the ACPI0013 device
/// generation and the descriptor's GSIV number.
public struct AcpiGenericEventInterruptLookup {
  /// Number of leading rows and order entries the index covers.
  public let count: Int
  private let rows: UnsafeBufferPointer<AcpiGenericEvent>
  private let order: UnsafeBufferPointer<Int32>

  private init(
    rows: UnsafeBufferPointer<AcpiGenericEvent>, count: Int,
    order: UnsafeBufferPointer<Int32>
  ) {
    self.rows = rows
    self.count = count
    self.order = order
  }

  private static func key(device: AcpiNodeID, number: UInt32) -> AcpiEventLookupKey {
    AcpiEventLookupKey(
      high: acpiEventLookupNodeKey(device, block: false), low: UInt64(number))
  }

  private static func key(of row: AcpiGenericEvent) -> AcpiEventLookupKey {
    key(device: row.device, number: row.interrupt.number)
  }

  /// Build the immutable dispatch index. Construction is cold boot or
  /// transition work because its radix-ordering scratch may allocate; every
  /// lookup afterwards uses only the pinned rows and order words.
  public static func make(
    rows: UnsafeBufferPointer<AcpiGenericEvent>, count: Int,
    order: UnsafeMutableBufferPointer<Int32>
  ) -> Result<Self, AcpiEventLookupFailure> {
    guard count >= 0, count <= rows.count else { return .failure(.malformedInput) }
    guard count <= Int(Int32.max), order.count >= count else { return .failure(.capacity) }
    for index in 0..<count where rows[index].device.index < 0 {
      return .failure(.malformedInput)
    }
    guard acpiBuildEventLookupOrder(count: count, key: { key(of: rows[$0]) }, order: order)
    else { return .failure(.duplicateKey) }
    return .success(
      Self(
        rows: rows, count: count,
        order: UnsafeBufferPointer(start: order.baseAddress, count: count)))
  }

  /// Find the event row for the exact device generation and GSIV number an
  /// interrupt dispatch reports. Equal GSIV bytes on different ACPI0013
  /// devices remain independent keys.
  @_semantics("tarwin.context.any")
  public func interrupt(device: AcpiNodeID, number: UInt32) -> AcpiGenericEvent? {
    guard device.index >= 0 else { return nil }
    let target = Self.key(device: device, number: number)
    guard let rowIndex = acpiFindEventLookupRow(
      count: count, target: target, key: { Self.key(of: rows[$0]) }, order: order)
    else { return nil }
    return rows[rowIndex]
  }
}

/// An immutable binary-search index over copied GPE event-method rows.
///
/// The complete key is the event number in its exact number space. The fixed
/// space and every ACPI0006 block-device generation are distinct, so equal
/// two-digit method bytes never alias across spaces.
public struct AcpiGPEEventMethodLookup {
  /// Number of leading rows and order entries the index covers.
  public let count: Int
  private let rows: UnsafeBufferPointer<AcpiGPEEventMethod>
  private let order: UnsafeBufferPointer<Int32>

  private init(
    rows: UnsafeBufferPointer<AcpiGPEEventMethod>, count: Int,
    order: UnsafeBufferPointer<Int32>
  ) {
    self.rows = rows
    self.count = count
    self.order = order
  }

  private static func key(event: UInt8, space: AcpiGPEEventSpace) -> AcpiEventLookupKey {
    switch space {
    case .fixed:
      return AcpiEventLookupKey(high: 0, low: UInt64(event))
    case .blockDevice(let node):
      return AcpiEventLookupKey(
        high: acpiEventLookupNodeKey(node, block: true), low: UInt64(event))
    }
  }

  private static func key(of row: AcpiGPEEventMethod) -> AcpiEventLookupKey {
    key(event: row.event, space: row.space)
  }

  /// Build the immutable dispatch index. Construction is cold boot or
  /// transition work because its radix-ordering scratch may allocate; every
  /// lookup afterwards uses only the pinned rows and order words.
  public static func make(
    rows: UnsafeBufferPointer<AcpiGPEEventMethod>, count: Int,
    order: UnsafeMutableBufferPointer<Int32>
  ) -> Result<Self, AcpiEventLookupFailure> {
    guard count >= 0, count <= rows.count else { return .failure(.malformedInput) }
    guard count <= Int(Int32.max), order.count >= count else { return .failure(.capacity) }
    for index in 0..<count {
      if case .blockDevice(let node) = rows[index].space, node.index < 0 {
        return .failure(.malformedInput)
      }
    }
    guard acpiBuildEventLookupOrder(count: count, key: { key(of: rows[$0]) }, order: order)
    else { return .failure(.duplicateKey) }
    return .success(
      Self(
        rows: rows, count: count,
        order: UnsafeBufferPointer(start: order.baseAddress, count: count)))
  }

  /// Find the method row for one event number in one exact number space.
  @_semantics("tarwin.context.any")
  public func method(event: UInt8, space: AcpiGPEEventSpace) -> AcpiGPEEventMethod? {
    if case .blockDevice(let node) = space, node.index < 0 { return nil }
    let target = Self.key(event: event, space: space)
    guard let rowIndex = acpiFindEventLookupRow(
      count: count, target: target, key: { Self.key(of: rows[$0]) }, order: order)
    else { return nil }
    return rows[rowIndex]
  }
}

/// An immutable binary-search index over copied GPE wake-method rows.
///
/// The complete key is the `_Wxx` event number in its exact fixed or
/// block-relative number space. Resume composition uses the index after `_SWS`
/// supplies that evidence, so wake-source resolution does not scan unrelated
/// methods on a large namespace.
public struct AcpiGPEWakeMethodLookup {
  /// Number of leading rows and order entries the index covers.
  public let count: Int
  private let rows: UnsafeBufferPointer<AcpiGPEWakeMethod>
  private let order: UnsafeBufferPointer<Int32>

  private init(
    rows: UnsafeBufferPointer<AcpiGPEWakeMethod>, count: Int,
    order: UnsafeBufferPointer<Int32>
  ) {
    self.rows = rows
    self.count = count
    self.order = order
  }

  private static func key(event: UInt8, space: AcpiGPEEventSpace) -> AcpiEventLookupKey {
    switch space {
    case .fixed:
      return AcpiEventLookupKey(high: 0, low: UInt64(event))
    case .blockDevice(let node):
      return AcpiEventLookupKey(
        high: acpiEventLookupNodeKey(node, block: true), low: UInt64(event))
    }
  }

  private static func key(of row: AcpiGPEWakeMethod) -> AcpiEventLookupKey {
    key(event: row.event, space: row.space)
  }

  /// Build the immutable wake-source lookup index. Construction is cold boot
  /// or transition work because its radix-ordering scratch may allocate;
  /// every lookup afterwards uses only the pinned rows and order words.
  public static func make(
    rows: UnsafeBufferPointer<AcpiGPEWakeMethod>, count: Int,
    order: UnsafeMutableBufferPointer<Int32>
  ) -> Result<Self, AcpiEventLookupFailure> {
    guard count >= 0, count <= rows.count else { return .failure(.malformedInput) }
    guard count <= Int(Int32.max), order.count >= count else { return .failure(.capacity) }
    for index in 0..<count {
      if case .blockDevice(let node) = rows[index].space, node.index < 0 {
        return .failure(.malformedInput)
      }
    }
    guard acpiBuildEventLookupOrder(count: count, key: { key(of: rows[$0]) }, order: order)
    else { return .failure(.duplicateKey) }
    return .success(
      Self(
        rows: rows, count: count,
        order: UnsafeBufferPointer(start: order.baseAddress, count: count)))
  }

  /// Find the wake-method row for one `_Wxx` number in one exact number
  /// space. Fixed and ACPI0006 block-relative numbers never alias.
  @_semantics("tarwin.context.any")
  public func method(event: UInt8, space: AcpiGPEEventSpace) -> AcpiGPEWakeMethod? {
    if case .blockDevice(let node) = space, node.index < 0 { return nil }
    let target = Self.key(event: event, space: space)
    guard let rowIndex = acpiFindEventLookupRow(
      count: count, target: target, key: { Self.key(of: rows[$0]) }, order: order)
    else { return nil }
    return rows[rowIndex]
  }

  /// Resolve one `_SWS` answer through this exact number-space index. A fixed
  /// answer uses the root fixed space, a block-relative answer requires the
  /// exact ACPI0006 node whose `_SWS` was evaluated, a PM1-status answer has
  /// no `_Wxx` row, and an unknown or above-255 index cannot name the
  /// two-digit method vocabulary.
  @_semantics("tarwin.context.any")
  public func methodForSystemWakeSource(
    _ source: AcpiSystemWakeSource, blockDevice: AcpiNodeID? = nil
  ) -> AcpiGPEWakeMethod? {
    guard let resolved = acpiGPEWakeEventForSystemWakeSource(
      source, blockDevice: blockDevice)
    else { return nil }
    return method(event: resolved.event, space: resolved.space)
  }
}
