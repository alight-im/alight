import KCore

/// Firmware evidence for the memory-mapped mailbox of a SoC secure element
/// implementing DICE (decision BO-080).
///
/// The artifact is hardware-selection evidence only. It neither maps the
/// window nor exchanges a command with the element. Architecture composition
/// must establish an ordered device-memory mapping for exactly this physical
/// aperture before constructing `SecureElementMailbox`. `baseAddress` is the
/// root physical address after every applicable devicetree `ranges`
/// translation; `windowBytes` is the complete firmware-published register
/// window, not merely the architectural register prefix.
public struct DeviceTreeSecureElementInterface: Equatable, Sendable {
  /// Physical base address of the mailbox window after bus translation.
  public let baseAddress: UInt64
  /// Byte length of the complete mailbox window published by firmware.
  public let windowBytes: UInt64

  init(baseAddress: UInt64, windowBytes: UInt64) {
    self.baseAddress = baseAddress
    self.windowBytes = windowBytes
  }
}

/// The exact reason a flattened device tree cannot produce secure-element
/// mailbox evidence. Absence of an enabled `tarwin,secure-element` node is
/// successful negative machine evidence, not one of these failures.
public enum DeviceTreeSecureElementDiscoveryFailure: Error, Equatable {
  /// The flattened tree itself is malformed.
  case malformedTree
  /// An enabled secure-element node is deeper than the fixed boot scanner's
  /// sixteen-node bound. The scanner reports exact unsupported evidence
  /// rather than allocating variable path storage during early boot.
  case unsupportedNodeDepth(depth: UInt64, maximum: UInt64)
  /// A `compatible` property is duplicated or is not a well-formed nonempty
  /// NUL-terminated string list.
  case malformedCompatible(depth: UInt64)
  /// A candidate node's `status` property is duplicated, malformed or outside
  /// the status strings the devicetree specification defines.
  case malformedStatus(depth: UInt64)
  /// An enabled candidate has no `reg` property.
  case missingRegisterWindow(depth: UInt64)
  /// The candidate's `reg` property is duplicated, empty, unrepresentable or
  /// not exactly one tuple in its parent bus geometry.
  case malformedRegisterWindow(depth: UInt64)
  /// The translated window cannot contain the architectural register block
  /// plus the minimum 256-byte message buffer of interface version one.
  case registerWindowTooSmall(requiredBytes: UInt64, windowBytes: UInt64)
  /// Two enabled nodes both name `tarwin,secure-element` in their compatible
  /// lists. One root-of-trust mailbox cannot be chosen ambiguously.
  case ambiguousSecureElement
  /// A bus ancestor's cell properties are duplicated, absent in invalid form
  /// or outside the one/two-cell geometry this kernel can translate exactly.
  case malformedBusCells(depth: UInt64)
  /// A bus ancestor's `ranges` property is duplicated or its byte length is
  /// not a whole number of translation triplets in that bus geometry.
  case malformedRanges(depth: UInt64)
  /// One bus ancestor publishes more than four translation triplets. The
  /// fixed boot scanner reports exact unsupported evidence rather than
  /// allocating variable memory during early boot.
  case unsupportedRangeCount(depth: UInt64, count: UInt64)
  /// A needed ancestor has no `ranges` property or none of its triplets
  /// contains the complete mailbox window. Devicetree absence of `ranges`
  /// means no parent mapping exists, never implicit translation.
  case unmappedRegisterWindow(depth: UInt64)
  /// Translating the window or parsing a translation triplet overflows the
  /// machine's 64-bit physical address evidence.
  case registerWindowTranslationOverflow(depth: UInt64)
}

private enum DeviceTreeSecureElementCompatible {
  case absent
  case present
  case malformed
}

private enum DeviceTreeSecureElementStatus {
  case absent
  case enabled
  case disabled
  case malformed
}

private struct DeviceTreeSecureElementRange {
  var childBase: UInt64 = 0
  var parentBase: UInt64 = 0
  var length: UInt64 = 0
}

private struct DeviceTreeSecureElementNodeFrame {
  var addressCells: UInt64 = 2
  var sizeCells: UInt64 = 1
  var malformedCells = false
  var seenAddressCells = false
  var seenSizeCells = false
  var rangesAt: UInt64 = 0
  var rangesLength: UInt64 = 0
  var malformedRanges = false
  var rangesSeen = false
  var translations = InlineArray<4, DeviceTreeSecureElementRange>(
    repeating: DeviceTreeSecureElementRange())
  var translationCount = 0
  var compatible: DeviceTreeSecureElementCompatible = .absent
  var compatibleSeen = false
  var status: DeviceTreeSecureElementStatus = .absent
  var statusSeen = false
  var regAt: UInt64 = 0
  var regLength: UInt64 = 0
  var malformedRegisterWindow = false
  var regSeen = false
}

private let deviceTreeSecureElementMaximumDepth = 16

private func secureElementCompatibleState<S: ByteSource>(
  _ tree: S, at: UInt64, length: UInt64
) -> DeviceTreeSecureElementCompatible {
  guard length != 0, tree.byteAt(at + length - 1) == 0 else { return .malformed }
  var position = at
  let end = at + length
  var found = false
  while position < end {
    let stop = nul(tree, p: position, limit: end)
    guard stop < end, stop > position else { return .malformed }
    if matches(tree, at: position, length: stop - position, "tarwin,secure-element") {
      found = true
    }
    position = stop + 1
  }
  return found ? .present : .absent
}

private func secureElementStatusState<S: ByteSource>(
  _ tree: S, at: UInt64, length: UInt64
) -> DeviceTreeSecureElementStatus {
  if matches(tree, at: at, length: length, "okay", cstring: true) { return .enabled }
  if matches(tree, at: at, length: length, "disabled", cstring: true)
    || matches(tree, at: at, length: length, "reserved", cstring: true)
    || matches(tree, at: at, length: length, "fail", cstring: true)
  { return .disabled }
  if length >= 7, big(tree, p: at, n: 5) == 0x66_6169_6c2d { return .disabled }
  return .malformed
}

/// Parse one ancestor's raw `ranges` property after the flattened format has
/// proved every property of that ancestor has been seen. Only one or two cell
/// geometries are exact boot evidence; anything wider is unsupported rather
/// than truncated.
private func finalizeSecureElementRangeFrame<S: ByteSource>(
  _ tree: S, frames: inout InlineArray<17, DeviceTreeSecureElementNodeFrame>, depth: Int
) -> DeviceTreeSecureElementDiscoveryFailure? {
  var frame = frames[depth]
  defer { frames[depth] = frame }
  guard frame.rangesSeen, frame.rangesLength != 0 else { return nil }
  guard !frame.malformedRanges else { return .malformedRanges(depth: UInt64(depth)) }
  guard !frame.malformedCells, frame.addressCells == 1 || frame.addressCells == 2,
    frame.sizeCells == 1 || frame.sizeCells == 2
  else { return .malformedBusCells(depth: UInt64(depth)) }
  let parent = frames[depth - 1]
  guard !parent.malformedCells, parent.addressCells == 1 || parent.addressCells == 2
  else { return .malformedBusCells(depth: UInt64(depth - 1)) }
  let tupleBytes = 4 * (frame.addressCells + parent.addressCells + frame.sizeCells)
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
    let parentBase = big(tree, p: at + 4 * frame.addressCells, n: 4 * parent.addressCells)
    let length = big(
      tree, p: at + 4 * (frame.addressCells + parent.addressCells),
      n: 4 * frame.sizeCells)
    guard validExtent(child, length: length), validExtent(parentBase, length: length)
    else { return .registerWindowTranslationOverflow(depth: UInt64(depth)) }
    frame.translations[Int(index)] = DeviceTreeSecureElementRange(
      childBase: child, parentBase: parentBase, length: length)
    index += 1
  }
  frame.translationCount = Int(count)
  return nil
}

/// Translate the candidate's window from its immediate parent bus address
/// space to the root physical address space. Every nonempty translation must
/// contain the complete window in one triplet; a split device window is not a
/// contiguous physical mailbox and is exact failure evidence.
private func translateSecureElementWindow<S: ByteSource>(
  _ tree: S, frames: inout InlineArray<17, DeviceTreeSecureElementNodeFrame>,
  targetDepth: Int, base: UInt64, length: UInt64
) -> Result<UInt64, DeviceTreeSecureElementDiscoveryFailure> {
  var translated = base
  var depth = targetDepth - 1
  while depth >= 2 {
    if let failure = finalizeSecureElementRangeFrame(tree, frames: &frames, depth: depth) {
      return .failure(failure)
    }
    let frame = frames[depth]
    guard frame.rangesSeen else {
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

/// Locate the unique enabled secure-element mailbox in a complete flattened
/// device tree while retaining the tree's exact byte count as ownership
/// evidence.
///
/// The scan consumes the complete flattened structure before returning any
/// positive answer, allocates nothing, copies no strings and never touches
/// the device. A node is a candidate when its compatible string list names
/// `tarwin,secure-element`; absent `status` has the devicetree's enabled
/// meaning, while `disabled`, `reserved`, `fail` and `fail-*` forms make the
/// node valid negative evidence. The candidate must carry exactly one `reg`
/// tuple, translated through exact ancestor `ranges` evidence, and its window
/// must cover the interface-version-one register block and minimum message
/// buffer. Multiple enabled candidates are exact ambiguity evidence.
@_semantics("tarwin.context.any")
func locateDeviceTreeSecureElementInterface<S: ByteSource>(
  _ tree: S
) -> Result<(interface: DeviceTreeSecureElementInterface?, treeBytes: UInt64),
  DeviceTreeSecureElementDiscoveryFailure>
{
  var cursor = openTree(tree)
  guard !cursor.failed else { return .failure(.malformedTree) }
  var frames = InlineArray<17, DeviceTreeSecureElementNodeFrame>(
    repeating: DeviceTreeSecureElementNodeFrame())
  var discovered: DeviceTreeSecureElementInterface?

  while !cursor.ended {
    let item = nextItem(tree, c: &cursor)
    guard !cursor.failed else { return .failure(.malformedTree) }

    if item.token == 1 {
      let depth = Int(cursor.depth)
      if depth <= deviceTreeSecureElementMaximumDepth {
        frames[depth] = DeviceTreeSecureElementNodeFrame()
      }
      continue
    }

    if item.token == 3 {
      let depth = Int(cursor.depth)
      if depth > deviceTreeSecureElementMaximumDepth {
        if matches(tree, at: item.nameAt, length: item.nameLength, "compatible"),
          secureElementCompatibleState(tree, at: item.valueAt, length: item.valueLength) == .present
        {
          return .failure(
            .unsupportedNodeDepth(
              depth: UInt64(depth), maximum: UInt64(deviceTreeSecureElementMaximumDepth)))
        }
        continue
      }

      if matches(tree, at: item.nameAt, length: item.nameLength, "#address-cells") {
        guard !frames[depth].seenAddressCells, item.valueLength == 4 else {
          frames[depth].malformedCells = true
          continue
        }
        frames[depth].seenAddressCells = true
        frames[depth].addressCells = big(tree, p: item.valueAt, n: 4)
      } else if matches(tree, at: item.nameAt, length: item.nameLength, "#size-cells") {
        guard !frames[depth].seenSizeCells, item.valueLength == 4 else {
          frames[depth].malformedCells = true
          continue
        }
        frames[depth].seenSizeCells = true
        frames[depth].sizeCells = big(tree, p: item.valueAt, n: 4)
      } else if matches(tree, at: item.nameAt, length: item.nameLength, "ranges") {
        guard !frames[depth].rangesSeen else {
          frames[depth].malformedRanges = true
          continue
        }
        frames[depth].rangesSeen = true
        frames[depth].rangesAt = item.valueAt
        frames[depth].rangesLength = item.valueLength
      } else if matches(tree, at: item.nameAt, length: item.nameLength, "compatible") {
        guard !frames[depth].compatibleSeen else {
          frames[depth].compatible = .malformed
          continue
        }
        frames[depth].compatibleSeen = true
        frames[depth].compatible = secureElementCompatibleState(
          tree, at: item.valueAt, length: item.valueLength)
      } else if matches(tree, at: item.nameAt, length: item.nameLength, "status") {
        guard !frames[depth].statusSeen else {
          frames[depth].status = .malformed
          continue
        }
        frames[depth].statusSeen = true
        frames[depth].status = secureElementStatusState(
          tree, at: item.valueAt, length: item.valueLength)
      } else if matches(tree, at: item.nameAt, length: item.nameLength, "reg") {
        guard !frames[depth].regSeen else {
          frames[depth].malformedRegisterWindow = true
          continue
        }
        frames[depth].regSeen = true
        frames[depth].regAt = item.valueAt
        frames[depth].regLength = item.valueLength
      }
      continue
    }

    guard item.token == 2 else { continue }
    let endedDepth = Int(cursor.depth) + 1
    guard endedDepth <= deviceTreeSecureElementMaximumDepth else { continue }
    let frame = frames[endedDepth]
    if frame.compatible == .malformed {
      return .failure(.malformedCompatible(depth: UInt64(endedDepth)))
    }
    guard frame.compatible == .present else { continue }
    if frame.status == .malformed {
      return .failure(.malformedStatus(depth: UInt64(endedDepth)))
    }
    if frame.status == .disabled { continue }

    guard frame.regSeen else {
      return .failure(.missingRegisterWindow(depth: UInt64(endedDepth)))
    }
    guard !frame.malformedRegisterWindow else {
      return .failure(.malformedRegisterWindow(depth: UInt64(endedDepth)))
    }
    let parent = frames[endedDepth - 1]
    guard !parent.malformedCells, parent.addressCells == 1 || parent.addressCells == 2,
      parent.sizeCells == 1 || parent.sizeCells == 2
    else { return .failure(.malformedBusCells(depth: UInt64(endedDepth - 1))) }
    let tupleBytes = 4 * (parent.addressCells + parent.sizeCells)
    guard frame.regLength == tupleBytes, frame.regLength != 0 else {
      return .failure(.malformedRegisterWindow(depth: UInt64(endedDepth)))
    }
    let rawBase = big(tree, p: frame.regAt, n: 4 * parent.addressCells)
    let windowBytes = big(
      tree, p: frame.regAt + 4 * parent.addressCells, n: 4 * parent.sizeCells)
    guard validExtent(rawBase, length: windowBytes) else {
      return .failure(.malformedRegisterWindow(depth: UInt64(endedDepth)))
    }
    let requiredBytes = UInt64(SecureElementRegister.buffer) + 256
    guard windowBytes >= requiredBytes else {
      return .failure(
        .registerWindowTooSmall(requiredBytes: requiredBytes, windowBytes: windowBytes))
    }
    let physicalBase: UInt64
    switch translateSecureElementWindow(
      tree, frames: &frames, targetDepth: endedDepth,
      base: rawBase, length: windowBytes)
    {
    case .failure(let failure): return .failure(failure)
    case .success(let base): physicalBase = base
    }
    guard discovered == nil else { return .failure(.ambiguousSecureElement) }
    discovered = DeviceTreeSecureElementInterface(
      baseAddress: physicalBase, windowBytes: windowBytes)
  }
  return .success((discovered, cursor.total))
}

/// Locate and admit the device tree's secure-element mailbox evidence.
/// Success nil means no enabled node names `tarwin,secure-element`. This
/// compatibility surface does not bind memory ownership; early-boot
/// composition uses the locating form and binds the complete tree and window
/// before admitting it.
@_semantics("tarwin.context.any")
public func admitDeviceTreeSecureElementInterface<S: ByteSource>(
  _ tree: S
) -> Result<DeviceTreeSecureElementInterface?, DeviceTreeSecureElementDiscoveryFailure> {
  switch locateDeviceTreeSecureElementInterface(tree) {
  case .success(let evidence): return .success(evidence.interface)
  case .failure(let failure): return .failure(failure)
  }
}
