import KCore

// Section 5.2: an IOMMU "covering all DMA-capable devices" is mandatory. On
// UEFI platforms the only description tarboot has is ACPI: DMAR (Intel
// VT-d), IVRS (AMD-Vi) or IORT (Arm SMMU). These readers answer one
// question, conservatively (decision BO-056): does the table place every
// device it or MCFG names behind a remapping unit? Anything malformed,
// truncated or partial is "no".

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
/// its stream to an SMMU; every PCI root complex maps the whole requester-ID
/// space, contiguously from zero, to SMMUs. A mapping that goes straight to
/// an ITS group bypasses translation and makes the answer no.
public func iortCoversAllDevices<I: ByteSource>(iort: I) -> Bool {
  guard let length = acpiTable(iort, signature: 0x5452_4f49, minimum: 48) else { return false }
  let count = little(iort, at: 36, bytes: 4)
  var at = little(iort, at: 40, bytes: 4)
  guard at >= 48 else { return false }
  func isSMMU(_ offset: UInt64) -> Bool {
    guard offset >= 48, offset < length, length - offset >= 16 else { return false }
    let type = iort.byteAt(offset)
    return type == 3 || type == 4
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
      var next: UInt64 = 0  // lowest requester ID not yet covered
      for index in 0..<mappings {
        let map = at + first + index * 20
        guard isSMMU(little(iort, at: map + 12, bytes: 4)) else { return false }
        if type == 2 {
          let base = little(iort, at: map, bytes: 4)
          let last = base + little(iort, at: map + 4, bytes: 4)
          guard little(iort, at: map + 16, bytes: 4) & 1 == 0, base <= next else { return false }
          if last + 1 > next { next = last + 1 }
        }
      }
      if type == 2 { guard next > 0xffff else { return false } }
    }
    at += size
  }
  return devices > 0
}
