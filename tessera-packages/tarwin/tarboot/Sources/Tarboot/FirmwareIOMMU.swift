import KCore

// Section 5.2: an IOMMU "covering all DMA-capable devices" is mandatory. On
// UEFI platforms the only description tarboot has is ACPI: DMAR (Intel
// VT-d), IVRS (AMD-Vi), IORT (Arm SMMU) or RIMT (the RISC-V IOMMU). These
// readers answer one question, conservatively (decisions BO-056, BO-071): does the table place every
// device it or MCFG names behind a remapping unit? Anything malformed,
// truncated or partial is "no".


/// Mark the intersection of the half-open ID range `start..<end` with the
/// 16-bit PCI requester space. The fixed space makes exact unordered coverage
/// constant-memory: 1,024 words, never an allocation or a quadratic rescan.
private func markRequesterIDs(
  start: UInt64, end: UInt64, into covered: inout InlineArray<1024, UInt64>
) {
  guard start < end, start < 0x1_0000 else { return }
  let clippedEnd = min(end, 0x1_0000)
  var word = Int(start >> 6)
  let lastWord = Int((clippedEnd - 1) >> 6)
  while word <= lastWord {
    let wordBase = UInt64(word) << 6
    let first = max(start, wordBase)
    let last = min(clippedEnd - 1, wordBase + 63)
    let shift = first - wordBase
    let bits = last - first + 1
    let mask = bits == 64 ? UInt64.max : ((UInt64(1) << bits) - 1) << shift
    covered[word] = covered[word] | mask
    word += 1
  }
}

private func requesterIDIsCovered(
  _ id: UInt64, within covered: borrowing InlineArray<1024, UInt64>
) -> Bool {
  covered[Int(id >> 6)] & (UInt64(1) << (id & 63)) != 0
}

private func acpiTable<S: ByteSource>(_ table: S, signature: UInt32, minimum: UInt64) -> UInt64? {
  guard table.byteCount() >= 36, little(table, at: 0, bytes: 4) == UInt64(signature) else {
    return nil
  }
  let length = little(table, at: 4, bytes: 4)
  guard length >= minimum, length <= table.byteCount() else { return nil }
  var sum: UInt8 = 0
  for index in 0..<length { sum &+= table.byteAt(index) }
  return sum == 0 ? length : nil
}

/// Calls `body` with each PCI segment group MCFG describes; nil when MCFG is
/// malformed or describes none.
private func everyPCISegment<M: ByteSource>(_ mcfg: M, _ body: (UInt16) -> Bool) -> Bool? {
  guard let length = acpiTable(mcfg, signature: 0x4746_434d, minimum: 60),
    (length - 44) % 16 == 0
  else { return nil }
  var at: UInt64 = 44
  while at < length {
    guard body(UInt16(little(mcfg, at: at + 8, bytes: 2))) else { return false }
    at += 16
  }
  return true
}

/// Intel VT-d: every PCI segment group has a remapping unit that includes
/// all PCI devices of the segment (DRHD with INCLUDE_PCI_ALL).
public func dmarCoversAllDevices<D: ByteSource, M: ByteSource>(dmar: D, mcfg: M) -> Bool {
  guard let length = acpiTable(dmar, signature: 0x5241_4d44, minimum: 48) else { return false }
  // Walk once to prove the structure list is well formed.
  var at: UInt64 = 48
  while at < length {
    guard length - at >= 4 else { return false }
    let size = little(dmar, at: at + 2, bytes: 2)
    guard size >= 4, size <= length - at else { return false }
    if little(dmar, at: at, bytes: 2) == 0 { guard size >= 16 else { return false } }
    at += size
  }
  return everyPCISegment(mcfg) { segment in
    var at: UInt64 = 48
    while at < length {
      let size = little(dmar, at: at + 2, bytes: 2)
      if little(dmar, at: at, bytes: 2) == 0, dmar.byteAt(at + 4) & 1 == 1,
        little(dmar, at: at + 6, bytes: 2) == UInt64(segment),
        little(dmar, at: at + 8, bytes: 8) != 0
      {
        return true
      }
      at += size
    }
    return false
  } ?? false
}

/// AMD-Vi: every PCI segment group has an IVHD whose device entries select
/// all devices, or one range from device 0 to device 0xffff.
public func ivrsCoversAllDevices<I: ByteSource, M: ByteSource>(ivrs: I, mcfg: M) -> Bool {
  guard let length = acpiTable(ivrs, signature: 0x5352_5649, minimum: 48) else { return false }
  func block(_ at: UInt64) -> (type: UInt8, size: UInt64)? {
    guard length - at >= 4 else { return nil }
    let size = little(ivrs, at: at + 2, bytes: 2)
    guard size >= 4, size <= length - at else { return nil }
    return (ivrs.byteAt(at), size)
  }
  func covers(_ at: UInt64, size: UInt64, header: UInt64) -> Bool {
    var entry = at + header
    let end = at + size
    var rangeFromZero = false
    while entry < end {
      let type = ivrs.byteAt(entry)
      let bytes: UInt64
      if type < 64 {
        bytes = 4
      } else if type < 128 {
        bytes = 8
      } else if type == 0xf0 {
        guard end - entry >= 22 else { return false }
        bytes = 22 + UInt64(ivrs.byteAt(entry + 21))
      } else {
        return false
      }
      guard end - entry >= bytes else { return false }
      let device = little(ivrs, at: entry + 1, bytes: 2)
      if type == 1 { return true }
      if type == 3 || type == 67 || type == 71 {
        rangeFromZero = device == 0
      } else if type == 4 {
        if rangeFromZero, device == 0xffff { return true }
        rangeFromZero = false
      }
      entry += bytes
    }
    return false
  }
  var at: UInt64 = 48
  while at < length {
    guard let (type, size) = block(at) else { return false }
    if type == 0x10 { guard size >= 24 else { return false } }
    if type == 0x11 || type == 0x40 { guard size >= 40 else { return false } }
    at += size
  }
  return everyPCISegment(mcfg) { segment in
    var at: UInt64 = 48
    while at < length {
      guard let (type, size) = block(at) else { return false }
      let header: UInt64 = type == 0x10 ? 24 : 40
      if type == 0x10 || type == 0x11 || type == 0x40,
        little(ivrs, at: at + 16, bytes: 2) == UInt64(segment),
        little(ivrs, at: at + 8, bytes: 8) != 0, covers(at, size: size, header: header)
      {
        return true
      }
      at += size
    }
    return false
  } ?? false
}

/// Arm IORT: there is at least one device node; every named component maps
/// its stream to an SMMUv3; every PCI root complex maps the whole requester-ID
/// space, contiguously from zero, to SMMUv3 nodes. SMMUv1/v2 nodes are not
/// evidence because section 5.2 mandates SMMUv3. A mapping that goes straight
/// to an ITS group bypasses translation and makes the answer no.
public func iortCoversAllDevices<I: ByteSource>(iort: I) -> Bool {
  guard let length = acpiTable(iort, signature: 0x5452_4f49, minimum: 48) else { return false }
  let count = little(iort, at: 36, bytes: 4)
  var at = little(iort, at: 40, bytes: 4)
  guard at >= 48 else { return false }
  func isSMMU(_ offset: UInt64) -> Bool {
    guard offset >= 48, offset < length, length - offset >= 16 else { return false }
    // IORT node type 3 is SMMUv1/v2. Section 5.2 makes SMMUv3 the only
    // admissible Arm system MMU, so those nodes are never translation
    // evidence even when their mappings cover every requester.
    return iort.byteAt(offset) == 4
  }
  var devices = 0
  for _ in 0..<count {
    guard at < length, length - at >= 16 else { return false }
    let type = iort.byteAt(at)
    let size = little(iort, at: at + 1, bytes: 2)
    guard size >= 16, size <= length - at else { return false }
    if type == 1 || type == 2 {
      devices += 1
      let mappings = little(iort, at: at + 8, bytes: 4)
      let first = little(iort, at: at + 12, bytes: 4)
      guard mappings > 0, first >= 16, first <= size, (size - first) / 20 >= mappings else {
        return false
      }
      // Coverage is a property of the requester-ID set, not of the order in
      // which firmware chose to serialize mappings. Keep the common ordered
      // table streaming, but do not reject an unordered table whose mappings
      // cover the same contiguous space.
      var ordered = true
      var previousBase: UInt64 = 0
      for index in 0..<mappings {
        let map = at + first + index * 20
        guard isSMMU(little(iort, at: map + 12, bytes: 4)) else { return false }
        if type == 2 {
          let base = little(iort, at: map, bytes: 4)
          // Despite its name, IORT's Number of IDs is the number of IDs in
          // the range minus one: the range is input base through base+count
          // inclusive. A whole PCI requester space is therefore base zero,
          // count 0xffff, exactly as firmware publishes it.
          guard little(iort, at: map + 16, bytes: 4) & 1 == 0 else { return false }
          if index != 0, base < previousBase { ordered = false }
          previousBase = base
        }
      }
      if type == 2 {
        if ordered {
          var next: UInt64 = 0  // lowest requester ID not yet covered
          for index in 0..<mappings {
            let map = at + first + index * 20
            let base = little(iort, at: map, bytes: 4)
            let last = base + little(iort, at: map + 4, bytes: 4)
            guard base <= next else { return false }
            if last + 1 > next { next = last + 1 }
          }
          guard next > 0xffff else { return false }
        } else {
          // The PCI requester space is fixed at 65,536 IDs, so unordered
          // coverage can be evaluated exactly in a constant 8-KiB bit map.
          // This remains linear in the mapping records firmware publishes:
          // ordering mistakes never turn table size into quadratic sweeps.
          var covered = InlineArray<1024, UInt64>(repeating: 0)
          for index in 0..<mappings {
            let map = at + first + index * 20
            let base = little(iort, at: map, bytes: 4)
            let last = base + little(iort, at: map + 4, bytes: 4)
            markRequesterIDs(start: base, end: last + 1, into: &covered)
          }
          for word in 0..<1024 {
            guard covered[word] == UInt64.max else { return false }
          }
        }
      }
    }
    at += size
  }
  return devices > 0
}

/// RISC-V RIMT (decision BO-071): there is at least one device node; every
/// platform device node maps its IDs to an IOMMU node; every PCIe root
/// complex node maps the whole requester-ID space of its segment,
/// contiguously from zero, to IOMMU nodes; and every PCI segment group MCFG
/// describes has such a root complex node. `Number of IDs` is a count, so a
/// mapping covers `base ..< base + count`. The one requester ID a mapping may
/// leave out is that of an IOMMU which is itself a PCIe function of the
/// segment: it issues no DMA of its own to translate.
public func rimtCoversAllDevices<R: ByteSource, M: ByteSource>(rimt: R, mcfg: M) -> Bool {
  guard let length = acpiTable(rimt, signature: 0x544d_4952, minimum: 48) else { return false }
  let count = little(rimt, at: 36, bytes: 4)
  let first = little(rimt, at: 40, bytes: 4)
  guard first >= 48 else { return false }
  /// Calls `body` with each node's offset, type and size; false when the
  /// node array is malformed or `body` refuses a node.
  func everyNode(_ body: (UInt64, UInt8, UInt64) -> Bool) -> Bool {
    var at = first
    for _ in 0..<count {
      guard at < length, length - at >= 8 else { return false }
      let size = little(rimt, at: at + 2, bytes: 2)
      guard size >= 8, size <= length - at, body(at, rimt.byteAt(at), size) else { return false }
      at += size
    }
    return true
  }
  func isIOMMU(_ offset: UInt64) -> Bool {
    var found = false
    return everyNode { at, type, size in
      if at == offset { found = type == 0 && size >= 40 }
      return true
    } && found
  }
  /// Whether `id` in `segment` is the requester ID of a PCIe IOMMU node.
  func isIOMMUFunction(_ id: UInt64, segment: UInt64) -> Bool {
    var found = false
    return everyNode { at, type, size in
      if type == 0, size >= 40, little(rimt, at: at + 24, bytes: 4) & 1 != 0,
        little(rimt, at: at + 32, bytes: 2) == segment, little(rimt, at: at + 34, bytes: 2) == id
      {
        found = true
      }
      return true
    } && found
  }
  /// The node's ID mappings all reach IOMMU nodes; for a root complex they
  /// also leave no requester ID of `segment` out. Coverage is a set property:
  /// the serialization order of mapping records is not evidence.
  func mapped(_ at: UInt64, size: UInt64, array: UInt64, segment: UInt64?) -> Bool {
    let offset = little(rimt, at: at + array, bytes: 2)
    let mappings = little(rimt, at: at + array + 2, bytes: 2)
    guard mappings > 0, offset >= array + 4, offset <= size, (size - offset) / 20 >= mappings
    else { return false }
    var known: UInt64?  // the IOMMU node the last mapping was checked against
    guard let segment else {
      for index in 0..<mappings {
        let map = at + offset + index * 20
        let ids = little(rimt, at: map + 4, bytes: 4)
        let target = little(rimt, at: map + 12, bytes: 4)
        guard ids > 0, known == target || isIOMMU(target) else { return false }
        known = target
      }
      return true
    }

    var covered = InlineArray<1024, UInt64>(repeating: 0)
    for index in 0..<mappings {
      let map = at + offset + index * 20
      let base = little(rimt, at: map, bytes: 4)
      let ids = little(rimt, at: map + 4, bytes: 4)
      let target = little(rimt, at: map + 12, bytes: 4)
      guard ids > 0, known == target || isIOMMU(target) else { return false }
      known = target
      markRequesterIDs(start: base, end: base + ids, into: &covered)
    }

    // Whole words pass without inspecting their bits. Only a word containing
    // a hole is walked, and every uncovered ID must be the requester of an
    // IOMMU PCIe function: that function is not DMA the IOMMU translates.
    for word in 0..<1024 where covered[word] != UInt64.max {
      for bit in 0..<64 {
        let id = UInt64(word * 64 + bit)
        guard !requesterIDIsCovered(id, within: covered) else { continue }
        guard isIOMMUFunction(id, segment: segment) else { return false }
      }
    }
    return true
  }
  var devices = 0
  let wellFormed = everyNode { at, type, size in
    switch type {
    case 0: return size >= 40
    case 1:
      devices += 1
      guard size >= 20 else { return false }
      return mapped(at, size: size, array: 16, segment: little(rimt, at: at + 14, bytes: 2))
    case 2:
      devices += 1
      guard size >= 12 else { return false }
      return mapped(at, size: size, array: 8, segment: nil)
    default: return false
    }
  }
  guard wellFormed, devices > 0 else { return false }
  let segments = everyPCISegment(mcfg) { segment in
    var found = false
    return everyNode { at, type, _ in
      if type == 1, little(rimt, at: at + 14, bytes: 2) == UInt64(segment) { found = true }
      return true
    } && found
  }
  return segments == true
}
