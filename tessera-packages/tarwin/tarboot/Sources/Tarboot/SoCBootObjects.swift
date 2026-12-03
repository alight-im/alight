import KCore
import TarwinBoot

/// One boot set as a SoC boot chain hands it to the raw payload: the archive
/// and its detached signature, each already loaded and verified-boot covered
/// by the chain, named by physical extent.
public struct SoCBootObject: Equatable, Sendable {
  /// Exact archive bytes; the base is 4 KiB aligned because the archive's
  /// whole pages are later published as the Appendix A.1 boot-set extent.
  public let archive: SoCMemorySpan
  public let signature: SoCMemorySpan

  public init(archive: SoCMemorySpan, signature: SoCMemorySpan) {
    self.archive = archive
    self.signature = signature
  }
}

/// The boot objects a device tree names. A slot the chain did not load is
/// absent; selecting it finds no object and the boot is refused.
public struct SoCBootObjects: Equatable, Sendable {
  public var a: SoCBootObject?
  public var b: SoCBootObject?
  public var recovery: SoCBootObject?

  public init(a: SoCBootObject? = nil, b: SoCBootObject? = nil, recovery: SoCBootObject? = nil) {
    self.a = a
    self.b = b
    self.recovery = recovery
  }
}

func treeName<S: ByteSource>(
  _ tree: S, at: UInt64, length: UInt64, _ key: StaticString
) -> Bool {
  guard length == UInt64(key.utf8CodeUnitCount) else { return false }
  var i: UInt64 = 0
  while i < length {
    if tree.byteAt(at + i) != key.utf8Start[Int(i)] { return false }
    i += 1
  }
  return true
}

func treeBig<S: ByteSource>(_ tree: S, at: UInt64, bytes: UInt64) -> UInt64 {
  var value: UInt64 = 0
  var i: UInt64 = 0
  while i < bytes {
    value = (value << 8) | UInt64(tree.byteAt(at + i))
    i += 1
  }
  return value
}

func spansOverlap(_ a: SoCMemorySpan, _ b: SoCMemorySpan) -> Bool {
  a.base < b.base + b.length && b.base < a.base + a.length
}

private func decodeBootObject<S: ByteSource>(_ tree: S, _ item: FdtItem) -> SoCBootObject? {
  guard item.valueLength == 32 else { return nil }
  let archive = SoCMemorySpan(
    base: treeBig(tree, at: item.valueAt, bytes: 8),
    length: treeBig(tree, at: item.valueAt + 8, bytes: 8))
  let signature = SoCMemorySpan(
    base: treeBig(tree, at: item.valueAt + 16, bytes: 8),
    length: treeBig(tree, at: item.valueAt + 24, bytes: 8))
  guard archive.length > 0, signature.length > 0, archive.base & 4095 == 0,
    validExtent(archive.base, length: archive.length),
    validExtent(signature.base, length: signature.length),
    !spansOverlap(archive, signature)
  else { return nil }
  return SoCBootObject(archive: archive, signature: signature)
}

/// Read the boot objects from the `/chosen` node of a complete, valid
/// flattened device tree.
///
/// The properties are `tarwin,boot-set-a`, `tarwin,boot-set-b` and
/// `tarwin,boot-set-recovery`; each value is exactly four big-endian 64-bit
/// words: archive physical base, archive byte count, signature physical base,
/// signature byte count. The whole tree is consumed before anything is
/// accepted. A malformed tree, a second `/chosen`, a repeated property, a
/// value of another size, an empty or wrapping extent, an unaligned archive
/// or an archive overlapping its own signature or another named object
/// refuses the whole inventory: nil is returned and no object is usable.
public func socBootObjects<S: ByteSource>(_ tree: S) -> SoCBootObjects? {
  var cursor = openTree(tree)
  var objects = SoCBootObjects()
  var seenA = false, seenB = false, seenRecovery = false
  var inChosen = false, foundChosen = false
  while !cursor.ended {
    let item = nextItem(tree, c: &cursor)
    guard !cursor.failed else { return nil }
    if item.token == 1, cursor.depth == 2 {
      inChosen = treeName(tree, at: item.nameAt, length: item.nameLength, "chosen")
      if inChosen {
        guard !foundChosen else { return nil }
        foundChosen = true
      }
    }
    if item.token == 2, cursor.depth == 1 { inChosen = false }
    guard inChosen, cursor.depth == 2, item.token == 3 else { continue }
    if treeName(tree, at: item.nameAt, length: item.nameLength, "tarwin,boot-set-a") {
      guard !seenA, let object = decodeBootObject(tree, item) else { return nil }
      seenA = true
      objects.a = object
    } else if treeName(tree, at: item.nameAt, length: item.nameLength, "tarwin,boot-set-b") {
      guard !seenB, let object = decodeBootObject(tree, item) else { return nil }
      seenB = true
      objects.b = object
    } else if treeName(
      tree, at: item.nameAt, length: item.nameLength, "tarwin,boot-set-recovery")
    {
      guard !seenRecovery, let object = decodeBootObject(tree, item) else { return nil }
      seenRecovery = true
      objects.recovery = object
    }
  }
  func disjoint(_ x: SoCBootObject?, _ y: SoCBootObject?) -> Bool {
    guard let x, let y else { return true }
    return !spansOverlap(x.archive, y.archive) && !spansOverlap(x.archive, y.signature)
      && !spansOverlap(x.signature, y.archive) && !spansOverlap(x.signature, y.signature)
  }
  guard disjoint(objects.a, objects.b), disjoint(objects.a, objects.recovery),
    disjoint(objects.b, objects.recovery)
  else { return nil }
  return objects
}

/// The one object protected selection names, or nil when the chain did not
/// supply it or selection has no bootable path.
public func socBootObject(
  _ objects: SoCBootObjects, for selection: ProtectedBootSelection
) -> SoCBootObject? {
  switch selection {
  case .slot(.a): return objects.a
  case .slot(.b): return objects.b
  case .recovery: return objects.recovery
  case .persistenceUncertain: return nil
  }
}

/// Find the register window of the single enabled platform device, a direct
/// child of the root, whose `compatible` list holds `compatible`.
///
/// The root must use two address cells and two size cells; the window is the
/// device's first `reg` entry. The whole tree is consumed first. No such
/// device, two of them, a device with `status` other than `okay`, another
/// cell geometry, or an empty or wrapping window all return nil: a payload
/// never guesses where a device is.
public func socDeviceWindow<S: ByteSource>(
  _ tree: S, compatible: StaticString
) -> SoCMemorySpan? {
  deviceWindow(tree, compatible: compatible, byteRegisters: false)
}

/// Find the register window of the single enabled 16550 serial port
/// (`ns16550a`) at the root, as `socDeviceWindow` finds any device, when its
/// registers are one byte wide at consecutive addresses: no `reg-shift`
/// other than zero and no `reg-io-width` other than one. A port laid out any
/// other way returns nil, so a console never writes where the tree did not
/// say a register is (decision BO-068).
public func socByteSerialWindow<S: ByteSource>(_ tree: S) -> SoCMemorySpan? {
  deviceWindow(tree, compatible: "ns16550a", byteRegisters: true)
}

private func deviceWindow<S: ByteSource>(
  _ tree: S, compatible: StaticString, byteRegisters: Bool
) -> SoCMemorySpan? {
  var cursor = openTree(tree)
  var addressCells: UInt64 = 0, sizeCells: UInt64 = 0
  var found: SoCMemorySpan?
  var matched = 0
  var nodeMatches = false, nodeEnabled = true
  var nodeWindow: SoCMemorySpan?
  var inNode = false
  while !cursor.ended {
    let item = nextItem(tree, c: &cursor)
    guard !cursor.failed else { return nil }
    if item.token == 1, cursor.depth == 2 {
      inNode = true
      nodeMatches = false
      nodeEnabled = true
      nodeWindow = nil
    }
    if item.token == 2, cursor.depth == 1, inNode {
      inNode = false
      if nodeMatches, nodeEnabled {
        matched += 1
        found = nodeWindow
      }
    }
    guard item.token == 3 else { continue }
    func name(_ key: StaticString) -> Bool {
      treeName(tree, at: item.nameAt, length: item.nameLength, key)
    }
    if cursor.depth == 1 {
      if name("#address-cells"), item.valueLength == 4 {
        addressCells = treeBig(tree, at: item.valueAt, bytes: 4)
      } else if name("#size-cells"), item.valueLength == 4 {
        sizeCells = treeBig(tree, at: item.valueAt, bytes: 4)
      }
    } else if cursor.depth == 2, inNode {
      if name("compatible") {
        let limit = item.valueAt + item.valueLength
        var position = item.valueAt
        while position < limit {
          var end = position
          while end < limit, tree.byteAt(end) != 0 { end += 1 }
          guard end < limit else { return nil }
          if treeName(tree, at: position, length: end - position, compatible) {
            nodeMatches = true
          }
          position = end + 1
        }
      } else if name("status") {
        nodeEnabled =
          item.valueLength == 5 && treeName(tree, at: item.valueAt, length: 4, "okay")
          && tree.byteAt(item.valueAt + 4) == 0
      } else if byteRegisters, name("reg-shift") {
        if item.valueLength != 4 || treeBig(tree, at: item.valueAt, bytes: 4) != 0 {
          nodeEnabled = false
        }
      } else if byteRegisters, name("reg-io-width") {
        if item.valueLength != 4 || treeBig(tree, at: item.valueAt, bytes: 4) != 1 {
          nodeEnabled = false
        }
      } else if name("reg"), item.valueLength >= 16 {
        nodeWindow = SoCMemorySpan(
          base: treeBig(tree, at: item.valueAt, bytes: 8),
          length: treeBig(tree, at: item.valueAt + 8, bytes: 8))
      }
    }
  }
  guard matched == 1, addressCells == 2, sizeCells == 2, let window = found,
    window.length > 0, validExtent(window.base, length: window.length)
  else { return nil }
  return window
}

/// Turn the extents a raw payload must keep (its own image, the device tree,
/// every object the chain loaded) into the pinned inventory placement and
/// map composition take: each span rounded outward to whole pages, sorted by
/// base, with overlapping or touching spans merged. The first `count`
/// elements are the input; the result is the number of normalized spans left
/// at the front. Nil when a span is empty, wraps, or `pageSize` is not a
/// power of two of at least 4 KiB.
public func normalizeSoCPinnedSpans(
  _ spans: UnsafeMutableBufferPointer<SoCMemorySpan>, count: Int, pageSize: UInt64
) -> Int? {
  guard count >= 0, count <= spans.count, pageSize >= 4096, pageSize & (pageSize - 1) == 0
  else { return nil }
  let mask = pageSize - 1
  for index in 0..<count {
    let span = spans[index]
    guard span.length > 0, validExtent(span.base, length: span.length),
      span.base + span.length <= UInt64.max - mask
    else { return nil }
    let base = span.base & ~mask
    spans[index] = SoCMemorySpan(
      base: base, length: ((span.base + span.length + mask) & ~mask) - base)
  }
  // The inventory is a handful of objects; insertion sort needs no scratch.
  var index = 1
  while index < count {
    let moving = spans[index]
    var at = index
    while at > 0, spans[at - 1].base > moving.base {
      spans[at] = spans[at - 1]
      at -= 1
    }
    spans[at] = moving
    index += 1
  }
  guard count > 0 else { return 0 }
  var kept = 0
  for next in 1..<count {
    let end = spans[kept].base + spans[kept].length
    if spans[next].base <= end {
      let nextEnd = spans[next].base + spans[next].length
      if nextEnd > end {
        spans[kept] = SoCMemorySpan(base: spans[kept].base, length: nextEnd - spans[kept].base)
      }
    } else {
      kept += 1
      spans[kept] = spans[next]
    }
  }
  return kept + 1
}
