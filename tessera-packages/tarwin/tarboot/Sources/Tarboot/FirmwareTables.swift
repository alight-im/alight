import KCore
import TarwinBoot

/// Physical addresses only. Consumers must preserve their backing in the boot
/// map until they finish using it; ACPI consumers must still validate each SDT.
public struct FirmwareTableLocations {
  public let rsdp: UInt64
  public let deviceTree: UInt64
  let finalEvents: UInt64
  /// The SMBIOS 3 (64-bit) and SMBIOS 2 (32-bit) entry points, or 0
  /// (decision BO-083).
  let smbios3: UInt64
  let smbios: UInt64

  init(
    rsdp: UInt64, deviceTree: UInt64, finalEvents: UInt64, smbios3: UInt64 = 0, smbios: UInt64 = 0
  ) {
    self.rsdp = rsdp
    self.deviceTree = deviceTree
    self.finalEvents = finalEvents
    self.smbios3 = smbios3
    self.smbios = smbios
  }
}

public struct InspectedFirmwareTables {
  public let rsdp: UInt64
  public let deviceTree: UInt64
  public let treeBytes: UInt64
}

struct TableBytes: ByteSource {
  let data: UnsafeRawPointer
  let length: UInt64
  func byteCount() -> UInt64 { length }
  func byteAt(_ i: UInt64) -> UInt8 {
    // Bounded reads from firmware data in the boot CPU's physical identity map.
    precondition(i < length)
    return data.load(fromByteOffset: Int(i), as: UInt8.self)
  }
}

private func checksum<S: ByteSource>(_ bytes: S, count: UInt64) -> Bool {
  var sum: UInt8 = 0
  for i in 0..<count { sum &+= bytes.byteAt(i) }
  return sum == 0
}

func xsdtAddress<S: ByteSource>(_ bytes: S) -> UInt64? {
  guard bytes.byteCount() >= 36, little(bytes, at: 0, bytes: 8) == 0x2052_5450_2044_5352,
    bytes.byteAt(15) == 2, checksum(bytes, count: 20), little(bytes, at: 20, bytes: 4) == 36,
    checksum(bytes, count: 36), little(bytes, at: 33, bytes: 3) == 0
  else { return nil }
  let address = little(bytes, at: 24, bytes: 8)
  return address == 0 ? nil : address
}

func validXSDT<S: ByteSource>(_ bytes: S) -> Bool {
  guard bytes.byteCount() >= 36, little(bytes, at: 0, bytes: 4) == 0x5444_5358 else { return false }
  let n = little(bytes, at: 4, bytes: 4)
  guard n >= 44, n <= bytes.byteCount(), (n - 36) % 8 == 0, checksum(bytes, count: n)
  else { return false }
  var i: UInt64 = 36
  while i < n {
    guard little(bytes, at: i, bytes: 8) != 0 else { return false }
    i += 8
  }
  return true
}

// Only firmware data covered by validated, identity-mapped memory is
// readable, never an address from the ESP. Coverage may continue across
// adjacent descriptors because their physical bytes are contiguous. Call
// before reclaiming any pages. Backing admission is the published-memory
// rule both table kinds share.
func view(_ address: UInt64, in map: UnsafeBufferPointer<FirmwareRegion>)
  -> TableBytes?
{
  guard address != 0, let p = UnsafeRawPointer(bitPattern: UInt(address)) else { return nil }
  var covered = false
  var end: UInt64 = 0
  for r in map {
    guard validExtent(r.base, length: r.length) else { return nil }
    let regionEnd = r.base + r.length
    if !covered {
      if regionEnd <= address { continue }
      // The memory inventory used by firmware discovery is sorted. A base
      // beyond the address before any containing descriptor is a hole.
      guard r.base <= address, r.firmwareTableBacking else { return nil }
      covered = true
      end = regionEnd
      continue
    }
    if r.base < end { return nil }
    if r.base > end || !r.firmwareTableBacking { break }
    end = regionEnd
  }
  guard covered else { return nil }
  let remaining = end - address
  return TableBytes(data: p, length: min(min(remaining, UInt64(Int.max)), UInt64.max - address))
}

private func rootDirectory(_ rsdp: UInt64, in map: UnsafeBufferPointer<FirmwareRegion>)
  -> TableBytes?
{
  guard let root = view(rsdp, in: map), let addr = xsdtAddress(root),
    let xsdt = view(addr, in: map), validXSDT(xsdt)
  else { return nil }
  return xsdt
}

private func processorScratchRange(_ scratch: UnsafeMutableBufferPointer<FirmwareProcessor>) -> Range<UInt>? {
  guard let base = scratch.baseAddress, scratch.count > 0,
    scratch.count <= Int.max / MemoryLayout<FirmwareProcessor>.stride else { return nil }
  let start = UInt(bitPattern: base)
  let size = UInt(scratch.count * MemoryLayout<FirmwareProcessor>.stride)
  guard size <= UInt.max - start else { return nil }
  return start..<(start + size)
}

private func disjointProcessorScratch(_ scratch: Range<UInt>, _ pointer: UnsafeRawPointer?, _ count: UInt64)
  -> Bool
{
  if count == 0 { return true }
  guard let pointer, count <= UInt64(UInt.max) else { return false }
  let start = UInt(bitPattern: pointer)
  let size = UInt(count)
  guard size <= UInt.max - start else { return false }
  return !scratch.overlaps(start..<(start + size))
}

/// Return the enabled physical IDs in private scratch only after a complete
/// walk. The map and tables remain immutable; scratch is exclusive and
/// disjoint from them. Never try the DT as a fallback for corrupt ACPI.
/// Firmware IDs alone authorize neither CPU startup nor interrupt routing.
@unsafe public func firmwareProcessors(
  _ locations: FirmwareTableLocations, family: ProcessorFamily,
  in map: UnsafeBufferPointer<FirmwareRegion>,
  into scratch: UnsafeMutableBufferPointer<FirmwareProcessor>
) -> Int? {
  guard let range = processorScratchRange(scratch),
    map.count <= Int.max / MemoryLayout<FirmwareRegion>.stride,
    disjointProcessorScratch(range, UnsafeRawPointer(map.baseAddress),
      UInt64(map.count * MemoryLayout<FirmwareRegion>.stride))
  else { return nil }
  if locations.rsdp == 0 {
    guard let tree = view(locations.deviceTree, in: map), tree.length >= 40 else { return nil }
    var size: UInt64 = 0
    for i in 4..<8 { size = (size << 8) | UInt64(tree.byteAt(UInt64(i))) }
    guard size >= 40, size <= tree.length, disjointProcessorScratch(range, tree.data, size)
    else { return nil }
    return treeProcessors(tree, family: family, into: scratch)
  }
  guard let root = rootDirectory(locations.rsdp, in: map),
    disjointProcessorScratch(range, UnsafeRawPointer(bitPattern: UInt(locations.rsdp)), 36),
    disjointProcessorScratch(range, root.data, little(root, at: 4, bytes: 4)),
    let madt = childTable(locations.rsdp, signature: 0x4349_5041, in: map),
    madt.length >= 44 else { return nil }
  let size = little(madt, at: 4, bytes: 4)
  guard size >= 44, size <= madt.length, disjointProcessorScratch(range, madt.data, size)
  else { return nil }
  return madtProcessors(madt, family: family, into: scratch)
}

private func childTable(_ rsdp: UInt64, signature: UInt64, in map: UnsafeBufferPointer<FirmwareRegion>,
  matching: (TableBytes) -> Bool = { _ in true })
  -> TableBytes? {
  guard let root = rootDirectory(rsdp, in: map) else { return nil }
  let n = little(root, at: 4, bytes: 4)
  var result: TableBytes?
  var p: UInt64 = 36
  while p < n {
    guard let child = view(little(root, at: p, bytes: 8), in: map),
      child.length >= 36
    else { return nil }
    if little(child, at: 0, bytes: 4) == signature && matching(child) {
      guard result == nil else { return nil }
      result = child
    }
    p += 8
  }
  return result
}

/// QEMU 11.1 q35 with UEFI ACPI, before any tables are reclaimed. Discovery
/// alone does not attest rotation on restore, DMA confinement or entropy.
@unsafe public func q35GenerationPage(_ locations: FirmwareTableLocations,
  in map: UnsafeBufferPointer<FirmwareRegion>) -> QEMUGenerationPage? {
  guard let table = childTable(locations.rsdp, signature: 0x5444_5353, in: map,
    matching: { little($0, at: 16, bytes: 8) == 0x0044_494e_4547_4d56 }),
    let base = q35GenerationBase(table)
  else { return nil }
  return QEMUGenerationPage.reserved(base, in: map)
}

public enum PSCIConduit: UInt8 { case smc, hvc }

/// The ACPI specification revision reported by the Fixed ACPI Description
/// Table. Byte 8 is the major FADT revision. When the ACPI 5.1-or-later
/// extended layout is present, the low nibble of byte 131 is the minor
/// revision; that byte's high nibble is specification-errata evidence, not
/// part of the numeric minor version.
public struct FirmwareACPIVersion: Equatable, Sendable {
  public let major: UInt8
  public let minor: UInt8

  public init(major: UInt8, minor: UInt8) {
    self.major = major
    self.minor = minor
  }
}

func checksumValidFADT<S: ByteSource>(_ s: S) -> UInt64? {
  guard s.byteCount() >= 36, little(s, at: 0, bytes: 4) == 0x5043_4146 else { return nil }
  let n = little(s, at: 4, bytes: 4)
  guard n >= 36, n <= s.byteCount(), checksum(s, count: n) else { return nil }
  return n
}

/// Decode the complete, checksum-valid FADT's ACPI revision. The table length
/// must cover the layout generation its major revision claims: ACPI 6 tables
/// continue through the hypervisor-id field, ACPI 5 tables through the sleep
/// status register, and older tables through the original fixed layout. A
/// pre-5.1 table has no minor-revision field; reporting zero for it is wire
/// accuracy, not a substitute for the section 5.2 admission check.
func fadtACPIVersion<S: ByteSource>(_ s: S) -> FirmwareACPIVersion? {
  guard let n = checksumValidFADT(s) else { return nil }
  let major = s.byteAt(8)
  guard major != 0 else { return nil }
  let minimumLength: UInt64
  if major >= 6 {
    minimumLength = 276
  } else if major == 5 {
    minimumLength = 268
  } else if major >= 3 {
    minimumLength = 244
  } else if major == 2 {
    minimumLength = 132
  } else {
    minimumLength = 116
  }
  guard n >= minimumLength else { return nil }
  let minor = major >= 5 ? s.byteAt(131) & 15 : 0
  return FirmwareACPIVersion(major: major, minor: minor)
}

/// Section 5.2 admits only ACPI 6.4 or later on UEFI systems. Discovery
/// supplies this version separately from the ACPI table checksum and extent
/// proofs; a malformed or absent FADT has no version and therefore no boot.
func admitsFirmwareACPIVersion(_ version: FirmwareACPIVersion) -> Bool {
  atLeast(UInt16(version.major), minor: UInt16(version.minor), needMajor: 6, needMinor: 4)
}

func fadtPSCI<S: ByteSource>(_ s: S) -> PSCIConduit? {
  guard let version = fadtACPIVersion(s),
    version.major > 5 || (version.major == 5 && version.minor >= 1)
  else { return nil }
  switch little(s, at: 129, bytes: 2) {
  case 1: return .smc
  case 3: return .hvc
  default: return nil
  }
}

/// ACPI systems only. Never guess the PSCI conduit, or call HVC from EL2.
@unsafe public func armPSCIConduit(_ locations: FirmwareTableLocations,
  in map: UnsafeBufferPointer<FirmwareRegion>) -> PSCIConduit? {
  guard let fadt = childTable(locations.rsdp, signature: 0x5043_4146, in: map) else { return nil }
  return fadtPSCI(fadt)
}

/// Discover the sole checksum-valid FADT's ACPI revision through the validated
/// RSDP/XSDT chain. The result feeds the normalized `PlatformFacts` admission
/// of section 5.2; a duplicate, malformed, unreachable or absent FADT is no
/// version evidence and fails closed as nil.
@unsafe public func firmwareACPIVersion(_ locations: FirmwareTableLocations,
  in map: UnsafeBufferPointer<FirmwareRegion>) -> FirmwareACPIVersion? {
  guard locations.rsdp != 0,
    let fadt = childTable(locations.rsdp, signature: 0x5043_4146, in: map)
  else { return nil }
  return fadtACPIVersion(fadt)
}

/// The exact number of RIMT node-index entries the caller must pin before
/// asking whether firmware covers all devices, or nil when no sole reachable
/// RIMT supplies a physically possible node-array envelope. Capacity is
/// evidence-sized rather than a machine-specific cap: a RISC-V boot loader can
/// reserve scratch before admission without heap allocation, while other
/// architectures can treat nil as zero because their witness never consumes
/// the scratch.
@unsafe public func firmwareRIMTNodeIndexCapacity(_ locations: FirmwareTableLocations,
  in map: UnsafeBufferPointer<FirmwareRegion>) -> Int? {
  guard locations.rsdp != 0,
    let rimt = childTable(locations.rsdp, signature: 0x544d_4952, in: map)
  else { return nil }
  return rimtNodeIndexCapacity(rimt)
}

/// Section 5.2 on UEFI systems: whether ACPI places every DMA-capable device
/// behind a remapping unit (decisions BO-056, BO-071). Exactly one of DMAR,
/// IVRS, IORT and RIMT must be present, reached through the validated
/// RSDP/XSDT chain; DMAR, IVRS and RIMT are judged against the sole MCFG.
/// Absent, duplicate or malformed tables are not coverage. `rimtNodeIndex` is
/// caller-pinned mutable scratch whose count is at least
/// `firmwareRIMTNodeIndexCapacity`; it is overwritten while RIMT references
/// are validated and may be reused only after being indexed again.
@unsafe public func firmwareIOMMUCoversAllDevices(_ locations: FirmwareTableLocations,
  in map: UnsafeBufferPointer<FirmwareRegion>,
  rimtNodeIndex scratch: UnsafeMutableBufferPointer<RIMTNodeIndexEntry>
) -> Bool {
  guard locations.rsdp != 0, rootDirectory(locations.rsdp, in: map) != nil else { return false }
  let dmar = childTable(locations.rsdp, signature: 0x5241_4d44, in: map)
  let ivrs = childTable(locations.rsdp, signature: 0x5352_5649, in: map)
  let iort = childTable(locations.rsdp, signature: 0x5452_4f49, in: map)
  let rimt = childTable(locations.rsdp, signature: 0x544d_4952, in: map)
  let mcfg = childTable(locations.rsdp, signature: 0x4746_434d, in: map)
  switch (dmar, ivrs, iort, rimt) {
  case (let dmar?, nil, nil, nil):
    guard let mcfg else { return false }
    return dmarCoversAllDevices(dmar: dmar, mcfg: mcfg)
  case (nil, let ivrs?, nil, nil):
    guard let mcfg else { return false }
    return ivrsCoversAllDevices(ivrs: ivrs, mcfg: mcfg)
  case (nil, nil, let iort?, nil):
    return iortCoversAllDevices(iort: iort)
  case (nil, nil, nil, let rimt?):
    guard let mcfg else { return false }
    return rimtCoversAllDevices(rimt: rimt, mcfg: mcfg, nodeIndexEntries: scratch)
  default: return false
  }
}

/// Section 5.1 on rv64: reduce what firmware says about one hart to the
/// discovery snapshot `admitRV64ProcessorEvidence` decodes (decision
/// BO-071). With ACPI the hart's capabilities are its RHCT hart info node,
/// found by the ACPI processor UID its MADT entry gave it; without ACPI they
/// are its device-tree node. `sbiVersion` and `vlenb` are the caller's own
/// readings. False, leaving `words` zero, when the description is absent,
/// duplicated, malformed or silent about the hart.
@unsafe public func firmwareRV64ProcessorEvidence(
  _ locations: FirmwareTableLocations, processor: FirmwareProcessor,
  sbiVersion: UInt64, vlenb: UInt64, in map: UnsafeBufferPointer<FirmwareRegion>,
  into words: UnsafeMutableBufferPointer<UInt64>
) -> Bool {
  for index in 0..<words.count { words[index] = 0 }
  if locations.rsdp == 0 {
    guard let tree = view(locations.deviceTree, in: map), tree.length >= 40 else {
      return false
    }
    return treeRV64ProcessorEvidence(
      tree, hardwareID: processor.hardwareID, sbiVersion: sbiVersion, vlenb: vlenb, into: words)
  }
  guard let uid = processor.acpiUID,
    let rhct = childTable(locations.rsdp, signature: 0x5443_4852, in: map)
  else { return false }
  return tableRV64ProcessorEvidence(
    rhct, processorUID: uid, sbiVersion: sbiVersion, vlenb: vlenb, into: words)
}

/// Section 5.1 on rv64, "AIA (Ssaia, IMSIC, APLIC)": what firmware says of
/// one hart's interrupt file and of a wired domain delivering to it
/// (decision BO-072). With ACPI that is the MADT; without, the device tree.
/// No evidence when the description is absent, malformed or ambiguous.
@unsafe public func firmwareRV64InterruptEvidence(
  _ locations: FirmwareTableLocations, processor: FirmwareProcessor,
  in map: UnsafeBufferPointer<FirmwareRegion>
) -> RV64InterruptEvidence {
  if locations.rsdp == 0 {
    guard let tree = view(locations.deviceTree, in: map), tree.length >= 40 else {
      return .none
    }
    return treeRV64InterruptEvidence(tree, hardwareID: processor.hardwareID)
  }
  guard let madt = childTable(locations.rsdp, signature: 0x4349_5041, in: map) else {
    return .none
  }
  return madtRV64InterruptEvidence(madt, hardwareID: processor.hardwareID)
}

/// Call before reclaiming any pages. Only firmware data in validated,
/// identity-mapped backing is readable, never an address from the ESP.
@unsafe public func inspectFirmwareTables(
  _ locations: FirmwareTableLocations,
  in map: UnsafeBufferPointer<FirmwareRegion>
) -> InspectedFirmwareTables? {
  guard locations.rsdp != 0 || locations.deviceTree != 0 else { return nil }
  if locations.rsdp != 0 {
    guard rootDirectory(locations.rsdp, in: map) != nil else { return nil }
  }
  var size: UInt64 = 0
  if locations.deviceTree != 0 {
    guard let blob = view(locations.deviceTree, in: map) else { return nil }
    var cursor = openTree(blob)
    while !cursor.failed && !cursor.ended { _ = nextItem(blob, c: &cursor) }
    guard cursor.ended && !cursor.failed else { return nil }
    for i in 4..<8 { size = (size << 8) | UInt64(blob.byteAt(UInt64(i))) }
  }
  return InspectedFirmwareTables(
    rsdp: locations.rsdp, deviceTree: locations.deviceTree, treeBytes: size)
}

#if arch(arm64) || arch(riscv64) || (arch(x86_64) && (os(Windows) || TARBOOT_EFI_PE_COFF))
  // Only for the EFI entry system table after its full header was validated.
  func tableLocations(_ system: UnsafeRawPointer) -> FirmwareTableLocations? {
    let count = system.load(fromByteOffset: 104, as: UInt.self)
    guard count > 0, count <= UInt(Int.max / 24),
      let tables = system.load(fromByteOffset: 112, as: UnsafeRawPointer?.self),
      UInt(bitPattern: tables) & 7 == 0,
      validExtent(UInt64(UInt(bitPattern: tables)), length: UInt64(count) * 24)
    else { return nil }
    var acpi: UInt64 = 0
    var fdt: UInt64 = 0
    var finalEvents: UInt64 = 0
    var smbios3: UInt64 = 0
    var smbios: UInt64 = 0
    for i in 0..<Int(count) {
      let entry = tables.advanced(by: i * 24)
      let head = entry.load(as: UInt64.self)
      let tail = entry.load(fromByteOffset: 8, as: UInt64.self)
      let addr = entry.load(fromByteOffset: 16, as: UInt64.self)
      if head == 0x11d3_e4f1_8868_e871 && tail == 0x8188_3cc7_8000_22bc {
        guard acpi == 0, addr != 0 else { return nil }
        acpi = addr
      }
      if head == 0x41a5_f19c_b1b6_21d5 && tail == 0xe0aa_692c_15d9_0b83 {
        guard fdt == 0, addr != 0 else { return nil }
        fdt = addr
      }
      if head == 0x4254_30e2_1e2e_d096 && tail == 0x2523_f8be_3b86_89bd {
        guard finalEvents == 0, addr != 0 else { return nil }
        finalEvents = addr
      }
      // SMBIOS3_TABLE_GUID f2fd1544-9794-4a2c-992e-e5bbcf20e394 and
      // SMBIOS_TABLE_GUID eb9d2d31-2d88-11d3-9a16-0090273fc14d. They only
      // inform the memory count, so a repeated one is ignored, not refused.
      if head == 0x4a2c_9794_f2fd_1544 && tail == 0x94e3_20cf_bbe5_2e99, smbios3 == 0 {
        smbios3 = addr
      }
      if head == 0x11d3_2d88_eb9d_2d31 && tail == 0x4dc1_3f27_9000_169a, smbios == 0 {
        smbios = addr
      }
    }
    return acpi == 0 && fdt == 0
      ? nil
      : FirmwareTableLocations(
        rsdp: acpi, deviceTree: fdt, finalEvents: finalEvents, smbios3: smbios3, smbios: smbios)
  }
#endif
