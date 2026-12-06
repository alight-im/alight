import KCore

/// Firmware evidence for one memory-mapped 16550-compatible serial-console
/// register window selected by a flattened device tree.
///
/// The artifact is hardware-selection evidence only. It neither maps the
/// window nor authorizes the console: architecture code must establish the
/// device-memory mapping and consume the separate composition-issued
/// debug-image token before starting `UART16550`. `baseAddress` is the
/// physical root-bus address after every applicable `ranges` translation.
/// `registerStride` is the byte spacing between adjacent architectural
/// register numbers derived from `reg-shift`; `windowBytes` is the complete
/// first `reg` window firmware published, not merely the eight architectural
/// register bytes.
public struct DeviceTreeSerial16550Console: Equatable, Sendable {
  /// Physical base address of the register window after bus translation.
  public let baseAddress: UInt64
  /// Bytes between adjacent architectural register numbers.
  public let registerStride: UInt64
  /// Byte length of the complete published register window.
  public let windowBytes: UInt64
  /// Firmware's current baud rate when the node publishes a nonzero
  /// `current-speed`. The early transport preserves the firmware divisor
  /// rather than reprogramming it.
  public let baudRate: UInt32?
  /// Firmware's baud-clock frequency when the node publishes a nonzero
  /// `clock-frequency`. This is evidence for later full drivers; the bounded
  /// early transport does not perform divisor calibration.
  public let uartClockFrequency: UInt32?

  init(
    baseAddress: UInt64, registerStride: UInt64, windowBytes: UInt64,
    baudRate: UInt32?, uartClockFrequency: UInt32?
  ) {
    self.baseAddress = baseAddress
    self.registerStride = registerStride
    self.windowBytes = windowBytes
    self.baudRate = baudRate
    self.uartClockFrequency = uartClockFrequency
  }
}

/// The exact reason a flattened device tree cannot produce serial-console
/// evidence. Structural cases concern the flattened format or the path that
/// selects the device; binding cases concern the selected 16550 node and the
/// bus translations needed to turn its `reg` tuple into a physical address.
public enum DeviceTreeSerial16550DiscoveryFailure: Error, Equatable {
  /// The flattened tree itself is malformed.
  case malformedTree
  /// Console scanning supports node paths through depth 16. A deeper tree is
  /// exact unsupported evidence rather than unbounded boot-time scratch.
  case unsupportedNodeDepth(depth: UInt64, maximum: UInt64)
  /// Two direct root children are named `chosen`; the specification permits
  /// one.
  case duplicateChosenNode
  /// `stdout-path` (or the legacy fallback when it is used) is not one
  /// NUL-terminated string, has an empty path portion or is duplicated.
  case malformedStdoutPath
  /// The selected path is neither an alias nor a canonical absolute node
  /// path. Canonical paths start at the root, have no empty component and use
  /// only devicetree node-name characters.
  case malformedConsolePath
  /// The alias value that resolves the selected name is not one
  /// NUL-terminated canonical absolute path string.
  case malformedAliasPath
  /// The selected alias is absent, or the absolute path names no node.
  case unresolvedConsolePath
  /// The absolute path matches more than one node because firmware duplicated
  /// a sibling path. One console cannot be chosen ambiguously.
  case ambiguousConsolePath
  /// The selected node has no `compatible` string list, so it cannot be
  /// identified as either a 16550 or validly another device.
  case missingCompatible
  /// The selected node's `compatible` value is duplicated or is not a
  /// well-formed nonempty NUL-terminated string list.
  case malformedCompatible
  /// The selected node's `status` value is duplicated, malformed or outside
  /// the status strings the devicetree specification defines.
  case malformedStatus
  /// The selected 16550 node has no `reg` property.
  case missingRegisterWindow
  /// The selected node's `reg` property is duplicated, not exactly one tuple
  /// in its parent bus geometry, empty or unrepresentable.
  case malformedRegisterWindow
  /// `reg-shift` is duplicated, not one cell or too large to form a byte
  /// stride in the machine's 64-bit physical address evidence.
  case unsupportedRegisterShift
  /// `reg-io-width` is duplicated, not one cell or not one. The early driver
  /// implements byte register access; wider architectural registers are not
  /// the same machine interface.
  case unsupportedRegisterIOWidth
  /// The selected 16550 node has no `clock-frequency` property even though
  /// the devicetree 16550 binding requires it.
  case missingClockFrequency
  /// `clock-frequency` is duplicated or not one cell. A zero value is valid
  /// encoding for an indeterminate clock and produces nil clock evidence.
  case malformedClockFrequency
  /// `current-speed` is duplicated, not one cell or zero. A present zero
  /// speed is not a baud rate and cannot be evidence of firmware's divisor.
  case malformedCurrentSpeed
  /// A bus ancestor's cell properties are duplicated, not single cells or
  /// outside the one/two-cell geometry this kernel can translate exactly.
  case malformedBusCells(depth: UInt64)
  /// A bus ancestor's `ranges` property is duplicated or its byte length is
  /// not a whole number of translation triplets in that bus geometry.
  case malformedRanges(depth: UInt64)
  /// One bus ancestor publishes more than four translation triplets. The
  /// fixed boot scanner reports exact unsupported evidence rather than
  /// allocating variable memory for a debug-console convenience.
  case unsupportedRangeCount(depth: UInt64, count: UInt64)
  /// A needed ancestor has no `ranges` property or none of its triplets
  /// contains the complete register window. Devicetree absence of `ranges`
  /// means no parent mapping exists, never implicit translation.
  case unmappedRegisterWindow(depth: UInt64)
  /// Translating the window or parsing a translation triplet overflows the
  /// machine's 64-bit physical address evidence.
  case registerWindowTranslationOverflow(depth: UInt64)
  /// The translated window is shorter than the last architectural register
  /// at its firmware-published stride.
  case registerWindowTooSmall(requiredBytes: UInt64, windowBytes: UInt64)
}

/// One raw path reference into the immutable tree. The path length excludes
/// both the NUL terminator and any option suffix after `:`.
private struct DeviceTreeConsolePathReference: Equatable {
  var at: UInt64
  var length: UInt64
}

private func deviceTreeBytesEqual<S: ByteSource>(
  _ tree: S, _ firstAt: UInt64, _ firstLength: UInt64,
  _ secondAt: UInt64, _ secondLength: UInt64
) -> Bool {
  guard firstLength == secondLength else { return false }
  for index in 0..<firstLength where tree.byteAt(firstAt + index) != tree.byteAt(secondAt + index) {
    return false
  }
  return true
}

private func validDeviceTreeString<S: ByteSource>(_ tree: S, at: UInt64, length: UInt64) -> Bool {
  guard length >= 2, tree.byteAt(at + length - 1) == 0 else { return false }
  var index: UInt64 = 0
  while index + 1 < length {
    if tree.byteAt(at + index) == 0 { return false }
    index += 1
  }
  return true
}

/// Return the path portion of one `stdout-path` string. The devicetree
/// specification terminates the path at the first colon; the suffix is
/// device-specific and deliberately not interpreted as baud evidence here.
private func stdoutPathReference<S: ByteSource>(
  _ tree: S, at: UInt64, length: UInt64
) -> DeviceTreeConsolePathReference? {
  guard validDeviceTreeString(tree, at: at, length: length) else { return nil }
  var end = at
  let stringEnd = at + length - 1
  while end < stringEnd && tree.byteAt(end) != 0x3a { end += 1 }  // ':'
  guard end > at else { return nil }
  return DeviceTreeConsolePathReference(at: at, length: end - at)
}

private func validDeviceTreePathCharacter(_ byte: UInt8) -> Bool {
  (byte >= 0x30 && byte <= 0x39) || (byte >= 0x41 && byte <= 0x5a)
    || (byte >= 0x61 && byte <= 0x7a) || byte == 0x2c || byte == 0x2e
    || byte == 0x5f || byte == 0x2b || byte == 0x2d || byte == 0x40
}

/// Validate a canonical absolute node path and return its component count.
/// The root itself cannot be a console, so a valid path has at least one
/// nonempty component after the leading slash.
private func deviceTreePathComponents<S: ByteSource>(
  _ tree: S, path: DeviceTreeConsolePathReference
) -> Int? {
  guard path.length > 1, tree.byteAt(path.at) == 0x2f else { return nil }
  var components = 0
  var index: UInt64 = 1
  while index < path.length {
    let start = index
    while index < path.length && tree.byteAt(path.at + index) != 0x2f {
      guard validDeviceTreePathCharacter(tree.byteAt(path.at + index)) else { return nil }
      index += 1
    }
    guard index > start else { return nil }
    components += 1
    if index < path.length { index += 1 }
  }
  return components
}

private func validDeviceTreeAliasCharacter(_ byte: UInt8) -> Bool {
  validDeviceTreePathCharacter(byte) && byte != 0x40
}

/// The selected path after alias resolution, still referenced in-place in
/// the immutable tree rather than copied into variable storage.
private struct DeviceTreeResolvedConsolePath: Equatable {
  var reference: DeviceTreeConsolePathReference
  var components: Int
  var targetDepth: Int { components + 1 }
}

/// Scan the complete tree once for `/chosen/stdout-path`. The legacy
/// `linux,stdout-path` spelling is used only when the standard property is
/// absent. Even a negative answer consumes the whole flattened structure, so
/// malformed trailing bytes cannot hide behind an early absence result.
private func scanDeviceTreeStdoutPath<S: ByteSource>(
  _ tree: S
) -> Result<(path: DeviceTreeConsolePathReference?, treeBytes: UInt64),
  DeviceTreeSerial16550DiscoveryFailure>
{
  var cursor = openTree(tree)
  guard !cursor.failed else { return .failure(.malformedTree) }
  var sawChosen = false
  var inChosen = false
  var standard: DeviceTreeConsolePathReference?
  var legacy: DeviceTreeConsolePathReference?
  while !cursor.ended {
    let item = nextItem(tree, c: &cursor)
    guard !cursor.failed else { return .failure(.malformedTree) }
    if item.token == 1 && cursor.depth == 2 {
      let chosen = matches(tree, at: item.nameAt, length: item.nameLength, "chosen")
      if chosen {
        guard !sawChosen else { return .failure(.duplicateChosenNode) }
        sawChosen = true
        inChosen = true
      }
    }
    if item.token == 3 && cursor.depth == 2 && inChosen {
      if matches(tree, at: item.nameAt, length: item.nameLength, "stdout-path") {
        guard standard == nil,
          let path = stdoutPathReference(tree, at: item.valueAt, length: item.valueLength)
        else { return .failure(.malformedStdoutPath) }
        standard = path
      } else if matches(tree, at: item.nameAt, length: item.nameLength, "linux,stdout-path") {
        guard legacy == nil,
          let path = stdoutPathReference(tree, at: item.valueAt, length: item.valueLength)
        else { return .failure(.malformedStdoutPath) }
        legacy = path
      }
    }
    if item.token == 2 && cursor.depth == 1 && inChosen { inChosen = false }
  }
  return .success((standard ?? legacy, cursor.total))
}

/// Resolve an alias-only `stdout-path` through `/aliases`, or validate a
/// direct absolute path. This second linear scan is over the immutable pinned
/// tree whose complete structure `scanDeviceTreeStdoutPath` has just proved;
/// it allocates nothing and copies no path bytes.
private func resolveDeviceTreeConsolePath<S: ByteSource>(
  _ tree: S, selected: DeviceTreeConsolePathReference
) -> Result<DeviceTreeResolvedConsolePath, DeviceTreeSerial16550DiscoveryFailure> {
  if tree.byteAt(selected.at) == 0x2f {
    guard let components = deviceTreePathComponents(tree, path: selected) else {
      return .failure(.malformedConsolePath)
    }
    return .success(DeviceTreeResolvedConsolePath(reference: selected, components: components))
  }
  for index in 0..<selected.length {
    guard validDeviceTreeAliasCharacter(tree.byteAt(selected.at + index)) else {
      return .failure(.malformedConsolePath)
    }
  }

  var cursor = openTree(tree)
  guard !cursor.failed else { return .failure(.malformedTree) }
  var sawAliases = false
  var inAliases = false
  var resolved: DeviceTreeResolvedConsolePath?
  while !cursor.ended {
    let item = nextItem(tree, c: &cursor)
    guard !cursor.failed else { return .failure(.malformedTree) }
    if item.token == 1 && cursor.depth == 2 {
      let aliases = matches(tree, at: item.nameAt, length: item.nameLength, "aliases")
      if aliases {
        guard !sawAliases else { return .failure(.malformedAliasPath) }
        sawAliases = true
        inAliases = true
      }
    }
    if item.token == 3 && cursor.depth == 2 && inAliases
      && deviceTreeBytesEqual(
        tree, item.nameAt, item.nameLength, selected.at, selected.length)
    {
      guard resolved == nil else { return .failure(.malformedAliasPath) }
      guard validDeviceTreeString(tree, at: item.valueAt, length: item.valueLength) else {
        return .failure(.malformedAliasPath)
      }
      let reference = DeviceTreeConsolePathReference(
        at: item.valueAt, length: item.valueLength - 1)
      guard let components = deviceTreePathComponents(tree, path: reference) else {
        return .failure(.malformedAliasPath)
      }
      resolved = DeviceTreeResolvedConsolePath(reference: reference, components: components)
    }
    if item.token == 2 && cursor.depth == 1 && inAliases { inAliases = false }
  }
  guard let resolved else { return .failure(.unresolvedConsolePath) }
  return .success(resolved)
}

/// One translation triplet of a bus `ranges` property.
private struct DeviceTreeRangeTranslation {
  var childBase: UInt64 = 0
  var parentBase: UInt64 = 0
  var length: UInt64 = 0
}

/// Fixed bus state for one depth of the selected node path. Only exact
/// ancestors of the selected console are interpreted; unrelated buses and
/// their malformation are outside the evidence this scanner consumes.
private struct DeviceTreeSerialBusFrame {
  var active = false
  var addressCells: UInt64 = 2
  var sizeCells: UInt64 = 1
  var seenAddressCells = false
  var seenSizeCells = false
  var rangesAt: UInt64 = 0
  var rangesLength: UInt64 = 0
  var rangesSeen = false
  var rangesFinalized = false
  var translations = InlineArray<4, DeviceTreeRangeTranslation>(repeating: DeviceTreeRangeTranslation())
  var translationCount = 0
}

private let deviceTreeSerialMaximumDepth = 16

/// Finish the raw `ranges` property of an active ancestor when its first
/// child begins. At that point the flattened format has proved that every
/// property of the parent is present, so unordered cell properties have their
/// final values without recursion or dynamic storage.
private func finalizeDeviceTreeSerialBusFrame<S: ByteSource>(
  _ tree: S, frames: inout InlineArray<17, DeviceTreeSerialBusFrame>, depth: Int
) -> DeviceTreeSerial16550DiscoveryFailure? {
  var frame = frames[depth]
  guard frame.active, !frame.rangesFinalized else { return nil }
  frame.rangesFinalized = true
  defer { frames[depth] = frame }
  guard depth != 1, frame.rangesSeen, frame.rangesLength != 0 else { return nil }
  guard frame.addressCells == 1 || frame.addressCells == 2,
    frame.sizeCells == 1 || frame.sizeCells == 2
  else { return .malformedBusCells(depth: UInt64(depth)) }
  let parentCells = frames[depth - 1].addressCells
  guard parentCells == 1 || parentCells == 2 else {
    return .malformedBusCells(depth: UInt64(depth - 1))
  }
  let tupleBytes = 4 * (frame.addressCells + parentCells + frame.sizeCells)
  guard frame.rangesLength % tupleBytes == 0 else {
    return .malformedRanges(depth: UInt64(depth))
  }
  let count = frame.rangesLength / tupleBytes
  guard count <= 4 else {
    return .unsupportedRangeCount(depth: UInt64(depth), count: count)
  }
  var index: UInt64 = 0
  while index < count {
    let at = frame.rangesAt + index * tupleBytes
    let child = big(tree, p: at, n: 4 * frame.addressCells)
    let parent = big(tree, p: at + 4 * frame.addressCells, n: 4 * parentCells)
    let length = big(
      tree, p: at + 4 * (frame.addressCells + parentCells), n: 4 * frame.sizeCells)
    guard validExtent(child, length: length), validExtent(parent, length: length) else {
      return .registerWindowTranslationOverflow(depth: UInt64(depth))
    }
    frame.translations[Int(index)] = DeviceTreeRangeTranslation(
      childBase: child, parentBase: parent, length: length)
    index += 1
  }
  frame.translationCount = Int(count)
  return nil
}

/// Compare the target path component for a flattened-tree node whose depth
/// is `depth` (the root is depth one). Component lookup rescans the small
/// immutable path string; this is bounded by the fixed console path depth and
/// avoids variable path-copy storage entirely.
private func selectedPathComponentMatches<S: ByteSource>(
  _ tree: S, path: DeviceTreeResolvedConsolePath, componentIndex: Int,
  nameAt: UInt64, nameLength: UInt64
) -> Bool {
  var component = 0
  var index: UInt64 = 1
  while index < path.reference.length {
    let start = index
    while index < path.reference.length && tree.byteAt(path.reference.at + index) != 0x2f {
      index += 1
    }
    component += 1
    if component == componentIndex {
      return deviceTreeBytesEqual(
        tree, path.reference.at + start, index - start, nameAt, nameLength)
    }
    if index < path.reference.length { index += 1 }
  }
  return false
}

private func validSerialStatus<S: ByteSource>(
  _ tree: S, at: UInt64, length: UInt64
) -> Bool? {
  if matches(tree, at: at, length: length, "okay", cstring: true) { return true }
  if matches(tree, at: at, length: length, "disabled", cstring: true)
    || matches(tree, at: at, length: length, "reserved", cstring: true)
    || matches(tree, at: at, length: length, "fail", cstring: true)
  { return false }
  if length >= 7, big(tree, p: at, n: 5) == 0x66_6169_6c2d {
    return false
  }
  return nil
}

private func compatibleSelects16550<S: ByteSource>(
  _ tree: S, at: UInt64, length: UInt64
) -> Bool? {
  guard length != 0, tree.byteAt(at + length - 1) == 0 else { return nil }
  var selected = false
  var position = at
  let end = at + length
  while position < end {
    let stop = nul(tree, p: position, limit: end)
    guard stop < end, stop > position else { return nil }
    if matches(tree, at: position, length: stop - position, "ns16550")
      || matches(tree, at: position, length: stop - position, "ns16550a")
    { selected = true }
    position = stop + 1
  }
  return selected
}

/// Translate the selected window from its parent bus address space to the
/// root physical address space. Every nonempty range must contain the entire
/// window in one triplet; splitting a contiguous device window across two
/// translations is not a contiguous physical window and is exact failure.
private func translateDeviceTreeSerialWindow(
  frames: borrowing InlineArray<17, DeviceTreeSerialBusFrame>, targetDepth: Int,
  base: UInt64, length: UInt64
) -> Result<UInt64, DeviceTreeSerial16550DiscoveryFailure> {
  var translated = base
  var depth = targetDepth - 1
  while depth >= 2 {
    let frame = frames[depth]
    if !frame.rangesSeen {
      return .failure(.unmappedRegisterWindow(depth: UInt64(depth)))
    }
    if frame.rangesLength != 0 {
      var mapped: UInt64?
      for index in 0..<frame.translationCount {
        let translation = frame.translations[index]
        guard translated >= translation.childBase else { continue }
        let offset = translated - translation.childBase
        guard offset < translation.length, length <= translation.length - offset else { continue }
        mapped = translation.parentBase + offset
        break
      }
      guard let parent = mapped else {
        return .failure(.unmappedRegisterWindow(depth: UInt64(depth)))
      }
      translated = parent
    }
    depth -= 1
  }
  guard validExtent(translated, length: length) else {
    return .failure(.registerWindowTranslationOverflow(depth: UInt64(targetDepth)))
  }
  return .success(translated)
}

/// Locate the device-tree selected 16550 console while retaining the exact
/// flattened-tree byte count as ownership evidence. Absence of `stdout-path`,
/// a valid selection of another UART interface and a selected node whose
/// status is not enabled are successful negative machine evidence. The scan
/// performs address translation through exact `ranges` evidence and never
/// touches the device.
@_semantics("tarwin.context.any")
func locateDeviceTreeSerial16550Console<S: ByteSource>(
  _ tree: S
) -> Result<(console: DeviceTreeSerial16550Console?, treeBytes: UInt64),
  DeviceTreeSerial16550DiscoveryFailure>
{
  let selected: DeviceTreeConsolePathReference?
  let treeBytes: UInt64
  switch scanDeviceTreeStdoutPath(tree) {
  case .failure(let failure): return .failure(failure)
  case .success(let scan):
    selected = scan.path
    treeBytes = scan.treeBytes
  }
  guard let selected else { return .success((nil, treeBytes)) }
  let path: DeviceTreeResolvedConsolePath
  switch resolveDeviceTreeConsolePath(tree, selected: selected) {
  case .failure(let failure): return .failure(failure)
  case .success(let resolved): path = resolved
  }
  guard path.targetDepth <= deviceTreeSerialMaximumDepth else {
    return .failure(.unsupportedNodeDepth(
      depth: UInt64(path.targetDepth), maximum: UInt64(deviceTreeSerialMaximumDepth)))
  }

  var frames = InlineArray<17, DeviceTreeSerialBusFrame>(repeating: DeviceTreeSerialBusFrame())
  var cursor = openTree(tree)
  guard !cursor.failed else { return .failure(.malformedTree) }
  let targetDepth = path.targetDepth
  var divergenceDepth: Int?
  var candidateOpen = false
  var candidateFound = false
  var compatibleSeen = false
  var selects16550 = false
  var statusSeen = false
  var statusEnabled = true
  var regSeen = false
  var regAt: UInt64 = 0
  var regLength: UInt64 = 0
  var regShiftSeen = false
  var regShift: UInt32 = 0
  var ioWidthSeen = false
  var ioWidth: UInt32 = 1
  var clockSeen = false
  var clockFrequency: UInt32 = 0
  var speedSeen = false
  var currentSpeed: UInt32 = 0
  var console: DeviceTreeSerial16550Console?

  func resetCandidate() {
    compatibleSeen = false
    selects16550 = false
    statusSeen = false
    statusEnabled = true
    regSeen = false
    regAt = 0
    regLength = 0
    regShiftSeen = false
    regShift = 0
    ioWidthSeen = false
    ioWidth = 1
    clockSeen = false
    clockFrequency = 0
    speedSeen = false
    currentSpeed = 0
  }

  while !cursor.ended {
    let item = nextItem(tree, c: &cursor)
    guard !cursor.failed else { return .failure(.malformedTree) }
    if item.token == 1 {
      let depth = Int(cursor.depth)
      guard depth <= deviceTreeSerialMaximumDepth else {
        return .failure(.unsupportedNodeDepth(
          depth: cursor.depth, maximum: UInt64(deviceTreeSerialMaximumDepth)))
      }
      if depth >= 2,
        let failure = finalizeDeviceTreeSerialBusFrame(tree, frames: &frames, depth: depth - 1)
      { return .failure(failure) }

      var exactPrefix = false
      if divergenceDepth == nil {
        if depth == 1 {
          exactPrefix = true
        } else if depth <= targetDepth {
          exactPrefix = selectedPathComponentMatches(
            tree, path: path, componentIndex: depth - 1,
            nameAt: item.nameAt, nameLength: item.nameLength)
          if !exactPrefix { divergenceDepth = depth }
        }
      }
      frames[depth] = DeviceTreeSerialBusFrame(active: exactPrefix && depth <= targetDepth)
      if exactPrefix && depth == targetDepth {
        guard !candidateFound && !candidateOpen else { return .failure(.ambiguousConsolePath) }
        resetCandidate()
        candidateOpen = true
      }
    }

    if item.token == 3 {
      let depth = Int(cursor.depth)
      if depth <= deviceTreeSerialMaximumDepth, frames[depth].active {
        if matches(tree, at: item.nameAt, length: item.nameLength, "#address-cells") {
          guard !frames[depth].seenAddressCells, item.valueLength == 4 else {
            return .failure(.malformedBusCells(depth: UInt64(depth)))
          }
          frames[depth].seenAddressCells = true
          frames[depth].addressCells = big(tree, p: item.valueAt, n: 4)
        } else if matches(tree, at: item.nameAt, length: item.nameLength, "#size-cells") {
          guard !frames[depth].seenSizeCells, item.valueLength == 4 else {
            return .failure(.malformedBusCells(depth: UInt64(depth)))
          }
          frames[depth].seenSizeCells = true
          frames[depth].sizeCells = big(tree, p: item.valueAt, n: 4)
        } else if matches(tree, at: item.nameAt, length: item.nameLength, "ranges") {
          guard !frames[depth].rangesSeen else {
            return .failure(.malformedRanges(depth: UInt64(depth)))
          }
          frames[depth].rangesSeen = true
          frames[depth].rangesAt = item.valueAt
          frames[depth].rangesLength = item.valueLength
        }
      }

      if candidateOpen && depth == targetDepth {
        if matches(tree, at: item.nameAt, length: item.nameLength, "compatible") {
          guard !compatibleSeen,
            let selected = compatibleSelects16550(tree, at: item.valueAt, length: item.valueLength)
          else { return .failure(.malformedCompatible) }
          compatibleSeen = true
          selects16550 = selected
        } else if matches(tree, at: item.nameAt, length: item.nameLength, "status") {
          guard !statusSeen,
            let enabled = validSerialStatus(tree, at: item.valueAt, length: item.valueLength)
          else { return .failure(.malformedStatus) }
          statusSeen = true
          statusEnabled = enabled
        } else if matches(tree, at: item.nameAt, length: item.nameLength, "reg") {
          guard !regSeen else { return .failure(.malformedRegisterWindow) }
          regSeen = true
          regAt = item.valueAt
          regLength = item.valueLength
        } else if matches(tree, at: item.nameAt, length: item.nameLength, "reg-shift") {
          guard !regShiftSeen, item.valueLength == 4 else {
            return .failure(.unsupportedRegisterShift)
          }
          regShiftSeen = true
          regShift = UInt32(big(tree, p: item.valueAt, n: 4))
        } else if matches(tree, at: item.nameAt, length: item.nameLength, "reg-io-width") {
          guard !ioWidthSeen, item.valueLength == 4 else {
            return .failure(.unsupportedRegisterIOWidth)
          }
          ioWidthSeen = true
          ioWidth = UInt32(big(tree, p: item.valueAt, n: 4))
        } else if matches(tree, at: item.nameAt, length: item.nameLength, "clock-frequency") {
          guard !clockSeen, item.valueLength == 4 else {
            return .failure(.malformedClockFrequency)
          }
          clockSeen = true
          clockFrequency = UInt32(big(tree, p: item.valueAt, n: 4))
        } else if matches(tree, at: item.nameAt, length: item.nameLength, "current-speed") {
          guard !speedSeen, item.valueLength == 4 else {
            return .failure(.malformedCurrentSpeed)
          }
          speedSeen = true
          currentSpeed = UInt32(big(tree, p: item.valueAt, n: 4))
        }
      }
    }

    if item.token == 2 {
      let endedDepth = Int(cursor.depth) + 1
      if candidateOpen && endedDepth == targetDepth {
        candidateOpen = false
        candidateFound = true
        guard compatibleSeen else { return .failure(.missingCompatible) }
        if selects16550 && statusEnabled {
          guard regSeen else { return .failure(.missingRegisterWindow) }
          let parent = frames[targetDepth - 1]
          guard parent.addressCells == 1 || parent.addressCells == 2,
            parent.sizeCells == 1 || parent.sizeCells == 2
          else { return .failure(.malformedBusCells(depth: UInt64(targetDepth - 1))) }
          let tupleBytes = 4 * (parent.addressCells + parent.sizeCells)
          guard regLength == tupleBytes, regLength != 0 else {
            return .failure(.malformedRegisterWindow)
          }
          let rawBase = big(tree, p: regAt, n: 4 * parent.addressCells)
          let windowBytes = big(
            tree, p: regAt + 4 * parent.addressCells, n: 4 * parent.sizeCells)
          guard validExtent(rawBase, length: windowBytes) else {
            return .failure(.malformedRegisterWindow)
          }
          guard ioWidth == 1 else { return .failure(.unsupportedRegisterIOWidth) }
          guard regShift < 63 else { return .failure(.unsupportedRegisterShift) }
          let stride = UInt64(1) << UInt64(regShift)
          let (lastRegister, strideOverflow) = stride.multipliedReportingOverflow(by: 7)
          guard !strideOverflow, lastRegister < windowBytes else {
            return .failure(.registerWindowTooSmall(
              requiredBytes: strideOverflow ? UInt64.max : lastRegister + 1,
              windowBytes: windowBytes))
          }
          guard clockSeen else { return .failure(.missingClockFrequency) }
          guard !speedSeen || currentSpeed != 0 else {
            return .failure(.malformedCurrentSpeed)
          }
          let physicalBase: UInt64
          switch translateDeviceTreeSerialWindow(
            frames: frames, targetDepth: targetDepth, base: rawBase, length: windowBytes)
          {
          case .failure(let failure): return .failure(failure)
          case .success(let base): physicalBase = base
          }
          console = DeviceTreeSerial16550Console(
            baseAddress: physicalBase,
            registerStride: stride,
            windowBytes: windowBytes,
            baudRate: speedSeen ? currentSpeed : nil,
            uartClockFrequency: clockFrequency == 0 ? nil : clockFrequency)
        }
      }
      if divergenceDepth == endedDepth { divergenceDepth = nil }
    }
  }
  guard candidateFound else { return .failure(.unresolvedConsolePath) }
  return .success((console, treeBytes))
}

/// Locate and admit the device tree's 16550 serial-console evidence. Success
/// nil means the tree selects no console, validly selects another UART
/// interface or disables the selected device. This compatibility surface does
/// not bind memory ownership; early-boot composition uses the locating form
/// and binds the complete tree and register window before admitting it.
@_semantics("tarwin.context.any")
public func admitDeviceTreeSerial16550Console<S: ByteSource>(
  _ tree: S
) -> Result<DeviceTreeSerial16550Console?, DeviceTreeSerial16550DiscoveryFailure> {
  switch locateDeviceTreeSerial16550Console(tree) {
  case .success(let evidence): return .success(evidence.console)
  case .failure(let failure): return .failure(failure)
  }
}
