// rv64 counter-frequency evidence of section 17.1. The architectural
// counter's firmware report is the `/cpus` node's `timebase-frequency`
// property of the flattened device tree handed to the kernel. This file is
// deliberately a bounded structural reader of exactly that evidence: it is
// not a general device-tree inventory, and it never promotes a malformed or
// ambiguous tree into frequency evidence.

/// Why a flattened device tree could not supply rv64 timebase-frequency
/// evidence.
public enum Rv64DeviceTreeFrequencyFailure: Error, Equatable, Sendable {
  /// A byte that the structural proof needed could not be read.
  case unreadable
  /// The bytes do not form a valid flattened device tree, the `/cpus`
  /// node or property-name string is structurally ambiguous, or the same
  /// direct frequency property is published twice.
  case malformed
  /// The direct `/cpus/timebase-frequency` property exists but is neither
  /// a 32-bit nor a 64-bit big-endian cell sequence, or its value is zero.
  case invalidFrequencyProperty
}

@_semantics("tarwin.context.any")
private func rv64FDTByte<Memory: FirmwareTableMemory & ~Copyable>(
  _ memory: inout Memory, at address: UInt64
) -> (value: UInt8, error: Rv64DeviceTreeFrequencyFailure?) {
  guard let byte = memory.byte(at: address) else { return (0, .unreadable) }
  return (byte, nil)
}

@_semantics("tarwin.context.any")
private func rv64FDTBE32<Memory: FirmwareTableMemory & ~Copyable>(
  _ memory: inout Memory, at address: UInt64
) -> (value: UInt32, error: Rv64DeviceTreeFrequencyFailure?) {
  guard address <= UInt64.max - 3 else { return (0, .malformed) }
  var value: UInt32 = 0
  var index: UInt64 = 0
  while index < 4 {
    let byte = rv64FDTByte(&memory, at: address + index)
    if let error = byte.error { return (0, error) }
    value |= UInt32(byte.value) << UInt32((3 - index) * 8)
    index += 1
  }
  return (value, nil)
}

@_semantics("tarwin.context.any")
private func rv64FDTBE<Memory: FirmwareTableMemory & ~Copyable>(
  _ memory: inout Memory, at address: UInt64, bytes: UInt64
) -> (value: UInt64, error: Rv64DeviceTreeFrequencyFailure?) {
  guard bytes == 4 || bytes == 8, address <= UInt64.max - (bytes - 1)
  else { return (0, .malformed) }
  var value: UInt64 = 0
  var index: UInt64 = 0
  while index < bytes {
    let byte = rv64FDTByte(&memory, at: address + index)
    if let error = byte.error { return (0, error) }
    value |= UInt64(byte.value) << ((bytes - 1 - index) * 8)
    index += 1
  }
  return (value, nil)
}

@_semantics("tarwin.context.any")
private func rv64FDTAlign4(_ value: UInt64) -> UInt64? {
  guard value <= UInt64.max - 3 else { return nil }
  return (value + 3) & ~UInt64(3)
}

/// Byte `index` of the exact string `timebase-frequency`; invalid outside it.
@_semantics("tarwin.context.any")
private func rv64TimebaseFrequencyByte(_ index: UInt64) -> (valid: Bool, value: UInt8) {
  switch index {
  case 0: return (true, 116)  // t
  case 1: return (true, 105)  // i
  case 2: return (true, 109)  // m
  case 3: return (true, 101)  // e
  case 4: return (true, 98)  // b
  case 5: return (true, 97)  // a
  case 6: return (true, 115)  // s
  case 7: return (true, 101)  // e
  case 8: return (true, 45)  // -
  case 9: return (true, 102)  // f
  case 10: return (true, 114)  // r
  case 11: return (true, 101)  // e
  case 12: return (true, 113)  // q
  case 13: return (true, 117)  // u
  case 14: return (true, 101)  // e
  case 15: return (true, 110)  // n
  case 16: return (true, 99)  // c
  case 17: return (true, 121)  // y
  default: return (false, 0)
  }
}

/// Whether the NUL-terminated string starting at `start` is exactly
/// `timebase-frequency`. `end` is one past the firmware-declared strings
/// block, so a missing terminator is malformed input rather than an
/// unbounded read.
@_semantics("tarwin.context.any")
private func rv64FDTIsTimebaseFrequency<Memory: FirmwareTableMemory & ~Copyable>(
  _ memory: inout Memory, start: UInt64, end: UInt64
) -> (matches: Bool, error: Rv64DeviceTreeFrequencyFailure?) {
  guard start < end else { return (false, .malformed) }
  var cursor = start
  var length: UInt64 = 0
  var matches = true
  while cursor < end {
    let byte = rv64FDTByte(&memory, at: cursor)
    if let error = byte.error { return (false, error) }
    if byte.value == 0 {
      return (matches && length == 18, nil)
    }
    let expected = rv64TimebaseFrequencyByte(length)
    if !expected.valid || byte.value != expected.value { matches = false }
    length += 1
    cursor += 1
  }
  return (false, .malformed)
}

/// Read the rv64 counter-frequency report from the flattened device tree at
/// physical address `deviceTree`. A zero address is architectural absence:
/// the machine has no device-tree report here and calibration may still
/// measure the counter where a second reference exists. A nonzero tree that
/// cannot be read, is malformed or publishes an invalid direct frequency
/// property fails closed instead of silently becoming absence.
///
/// Only the direct property of the root child named exactly `cpus` is
/// evidence. A property on a CPU leaf, a timer node or any other node is
/// ignored. Four-byte and eight-byte big-endian property encodings are both
/// accepted because the binding carries the frequency as one cell sequence
/// whose width depends on the machine. Duplicate direct frequency properties
/// are ambiguous firmware evidence and are malformed, never first-wins input.
///
/// The reader validates the fixed header, declared block extents,
/// memory-reserve terminator and alignment, structure token stream, node
/// nesting, property-before-child lexical order, zeroed token padding, exact
/// END placement and NUL termination of every property-name string it
/// consults. Structure, strings and memory-reserve blocks may not overlap.
/// It reads no memory outside the firmware-declared total size. Work is
/// bounded by the tree's own declared size and performs no allocation.
@_semantics("tarwin.context.any")
public func rv64TimebaseFrequencyReport<Memory: FirmwareTableMemory & ~Copyable>(
  deviceTree: UInt64, memory: inout Memory
) -> Result<CounterFrequencyReport, Rv64DeviceTreeFrequencyFailure> {
  guard deviceTree != 0 else { return .success(.none) }
  guard deviceTree & 7 == 0, deviceTree <= UInt64.max - 40
  else { return .failure(.malformed) }

  let magic = rv64FDTBE32(&memory, at: deviceTree)
  if let error = magic.error { return .failure(error) }
  let totalSizeWord = rv64FDTBE32(&memory, at: deviceTree + 4)
  if let error = totalSizeWord.error { return .failure(error) }
  let structureOffsetWord = rv64FDTBE32(&memory, at: deviceTree + 8)
  if let error = structureOffsetWord.error { return .failure(error) }
  let stringsOffsetWord = rv64FDTBE32(&memory, at: deviceTree + 12)
  if let error = stringsOffsetWord.error { return .failure(error) }
  let reserveOffsetWord = rv64FDTBE32(&memory, at: deviceTree + 16)
  if let error = reserveOffsetWord.error { return .failure(error) }
  let version = rv64FDTBE32(&memory, at: deviceTree + 20)
  if let error = version.error { return .failure(error) }
  let lastCompatible = rv64FDTBE32(&memory, at: deviceTree + 24)
  if let error = lastCompatible.error { return .failure(error) }
  let stringsSizeWord = rv64FDTBE32(&memory, at: deviceTree + 32)
  if let error = stringsSizeWord.error { return .failure(error) }
  let structureSizeWord = rv64FDTBE32(&memory, at: deviceTree + 36)
  if let error = structureSizeWord.error { return .failure(error) }

  guard magic.value == 0xd00d_feed else { return .failure(.malformed) }
  guard version.value >= lastCompatible.value, lastCompatible.value <= 17
  else { return .failure(.malformed) }

  let totalSize = UInt64(totalSizeWord.value)
  let structureOffset = UInt64(structureOffsetWord.value)
  let stringsOffset = UInt64(stringsOffsetWord.value)
  let reserveOffset = UInt64(reserveOffsetWord.value)
  let structureSize = UInt64(structureSizeWord.value)
  let stringsSize = UInt64(stringsSizeWord.value)
  guard totalSize >= 40, structureSize != 0,
    structureOffset & 3 == 0, reserveOffset & 7 == 0,
    structureOffset <= totalSize, structureSize <= totalSize - structureOffset,
    stringsOffset <= totalSize, stringsSize <= totalSize - stringsOffset,
    reserveOffset <= totalSize
  else { return .failure(.malformed) }

  guard deviceTree <= UInt64.max - totalSize else { return .failure(.malformed) }

  var reserveCursor = reserveOffset
  var reserveEnd: UInt64? = nil
  while reserveEnd == nil {
    guard reserveCursor <= totalSize, totalSize - reserveCursor >= 16
    else { return .failure(.malformed) }
    let address = rv64FDTBE(&memory, at: deviceTree + reserveCursor, bytes: 8)
    if let error = address.error { return .failure(error) }
    let size = rv64FDTBE(&memory, at: deviceTree + reserveCursor + 8, bytes: 8)
    if let error = size.error { return .failure(error) }
    reserveCursor += 16
    if address.value == 0, size.value == 0 { reserveEnd = reserveCursor }
  }
  guard let reserveBlockEnd = reserveEnd else { return .failure(.malformed) }

  let structureBlockEnd = structureOffset + structureSize
  let stringsBlockEnd = stringsOffset + stringsSize
  guard stringsSize == 0 || structureOffset >= stringsBlockEnd
    || stringsOffset >= structureBlockEnd
  else { return .failure(.malformed) }
  guard structureOffset >= reserveBlockEnd || reserveOffset >= structureBlockEnd
  else { return .failure(.malformed) }
  guard stringsSize == 0 || stringsOffset >= reserveBlockEnd
    || reserveOffset >= stringsBlockEnd
  else { return .failure(.malformed) }
  let structureBase = deviceTree + structureOffset
  let structureEnd = structureBase + structureSize
  let stringsBase = deviceTree + stringsOffset
  let stringsEnd = stringsBase + stringsSize

  var cursor = structureBase
  var depth: UInt64 = 0
  var cpusDepth: UInt64? = nil
  var cpusSeen = false
  var finished = false
  var rootSeen = false
  var rootClosed = false
  var childPhaseDepth: UInt64? = nil
  var frequency: UInt64? = nil

  while cursor < structureEnd {
    guard structureEnd - cursor >= 4 else { return .failure(.malformed) }
    let token = rv64FDTBE32(&memory, at: cursor)
    if let error = token.error { return .failure(error) }
    cursor += 4

    switch token.value {
    case 4:  // FDT_NOP
      continue

    case 1:  // FDT_BEGIN_NODE
      guard !rootClosed else { return .failure(.malformed) }
      guard depth != 0 || !rootSeen else { return .failure(.malformed) }
      var nameCursor = cursor
      var nameLength: UInt64 = 0
      var cpusName = true
      var terminated = false
      while nameCursor < structureEnd {
        let byte = rv64FDTByte(&memory, at: nameCursor)
        if let error = byte.error { return .failure(error) }
        if byte.value == 0 {
          terminated = true
          break
        }
        let expected: UInt8
        switch nameLength {
        case 0: expected = 99   // c
        case 1: expected = 112  // p
        case 2: expected = 117  // u
        case 3: expected = 115  // s
        default: expected = 0
        }
        if byte.value != expected { cpusName = false }
        nameLength += 1
        nameCursor += 1
      }
      guard terminated else { return .failure(.malformed) }
      guard let afterName = rv64FDTAlign4(nameCursor + 1), afterName <= structureEnd
      else { return .failure(.malformed) }
      var paddingCursor = nameCursor + 1
      while paddingCursor < afterName {
        let padding = rv64FDTByte(&memory, at: paddingCursor)
        if let error = padding.error { return .failure(error) }
        guard padding.value == 0 else { return .failure(.malformed) }
        paddingCursor += 1
      }
      cursor = afterName

      if depth == 0 { rootSeen = true } else { childPhaseDepth = depth }
      let nodeDepth = depth + 1
      if nodeDepth == 1, nameLength != 0 { return .failure(.malformed) }
      if nodeDepth == 2, nameLength == 4, cpusName {
        guard !cpusSeen else { return .failure(.malformed) }
        cpusSeen = true
        cpusDepth = nodeDepth
      }
      depth = nodeDepth

    case 2:  // FDT_END_NODE
      guard depth != 0 else { return .failure(.malformed) }
      if cpusDepth == depth { cpusDepth = nil }
      depth -= 1
      if depth == 0 { rootClosed = true } else { childPhaseDepth = depth }

    case 3:  // FDT_PROP
      guard depth != 0, !rootClosed, childPhaseDepth != depth
      else { return .failure(.malformed) }
      guard cursor <= structureEnd, structureEnd - cursor >= 8
      else { return .failure(.malformed) }
      let lengthWord = rv64FDTBE32(&memory, at: cursor)
      if let error = lengthWord.error { return .failure(error) }
      let nameOffsetWord = rv64FDTBE32(&memory, at: cursor + 4)
      if let error = nameOffsetWord.error { return .failure(error) }
      cursor += 8

      let valueCursor = cursor
      let length = UInt64(lengthWord.value)
      guard length <= structureEnd - valueCursor,
        let alignedEnd = rv64FDTAlign4(valueCursor + length), alignedEnd <= structureEnd
      else { return .failure(.malformed) }
      var paddingCursor = valueCursor + length
      while paddingCursor < alignedEnd {
        let padding = rv64FDTByte(&memory, at: paddingCursor)
        if let error = padding.error { return .failure(error) }
        guard padding.value == 0 else { return .failure(.malformed) }
        paddingCursor += 1
      }

      if cpusDepth == 2, depth == 2 {
        let nameOffset = UInt64(nameOffsetWord.value)
        guard nameOffset < stringsSize else { return .failure(.malformed) }
        let isFrequency = rv64FDTIsTimebaseFrequency(
          &memory, start: stringsBase + nameOffset, end: stringsEnd)
        if let error = isFrequency.error { return .failure(error) }
        if isFrequency.matches {
          guard frequency == nil else { return .failure(.malformed) }
          guard length == 4 || length == 8
          else { return .failure(.invalidFrequencyProperty) }
          let value = rv64FDTBE(&memory, at: valueCursor, bytes: length)
          if let error = value.error { return .failure(error) }
          guard value.value != 0 else { return .failure(.invalidFrequencyProperty) }
          frequency = value.value
        }
      }
      cursor = alignedEnd

    case 9:  // FDT_END
      guard depth == 0, rootClosed, cursor == structureEnd
      else { return .failure(.malformed) }
      finished = true
      cursor = structureEnd

    default:
      return .failure(.malformed)
    }
  }

  guard finished else { return .failure(.malformed) }
  if let frequency { return .success(.exact(frequency)) }
  return .success(.none)
}

/// Why rv64 device-tree frequency evidence and counter calibration did not
/// produce a calibrated counter.
public enum Rv64CounterCalibrationFailure: Error, Equatable, Sendable {
  /// The nonzero device tree could not be trusted as firmware evidence.
  case deviceTree(Rv64DeviceTreeFrequencyFailure)
  /// The frequency report and optional second reference did not calibrate.
  case calibration(CalibrationFailure)
}

/// The complete rv64 boot frequency composition of section 17.1: read the
/// machine's `/cpus/timebase-frequency` report from firmware's flattened
/// device tree, then corroborate it against `reference` where the platform
/// has a second reference or measure the counter when firmware states no
/// exact frequency.
///
/// A zero device-tree address is absence of this firmware report, not damage;
/// it becomes `CounterFrequencyReport.none` and can still be measured through
/// a reference. A nonzero malformed tree fails closed because interpreting it
/// as absence would let corrupt firmware discard contradictory evidence. The
/// composition owns this ordering so kernel boot code cannot accidentally
/// measure first and consult the tree only when the measurement is convenient.
///
/// `hardware` reads the architectural counter on the boot CPU and implements
/// the calibration wait/reference port. Execute before publishing the clock;
/// cross-CPU synchronization and Sstc comparator capability remain separate
/// machine proofs.
@_semantics("tarwin.context.any")
public func calibrateRv64Counter<Memory: FirmwareTableMemory & ~Copyable, Hardware: CalibrationHardware & ~Copyable>(
  deviceTree: UInt64,
  memory: inout Memory,
  reference: ReferenceTimerDescription?,
  policy: CalibrationPolicy = CalibrationPolicy(),
  hardware: inout Hardware
) -> Result<CalibratedCounter, Rv64CounterCalibrationFailure> {
  let report = rv64TimebaseFrequencyReport(deviceTree: deviceTree, memory: &memory)
  let frequencyReport: CounterFrequencyReport
  switch report {
  case .failure(let failure): return .failure(.deviceTree(failure))
  case .success(let found): frequencyReport = found
  }
  switch calibrateCounter(
    report: frequencyReport, reference: reference, policy: policy, hardware: &hardware)
  {
  case .failure(let failure): return .failure(.calibration(failure))
  case .success(let counter): return .success(counter)
  }
}
