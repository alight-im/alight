import KCore

/// The processor architectures Tarwin boots on. The family selects which
/// hardware-identity encoding, startup transport and mandatory security
/// features apply to every processor in one inventory.
public enum ProcessorFamily: Equatable, Sendable { case arm64, x64, rv64 }

/// One enabled physical processor in the immutable firmware inventory.
/// Instances are staged by the architecture discovery parsers into
/// caller-owned scratch and never re-read from firmware bytes afterwards.
public struct FirmwareProcessor {
  /// The architecture hardware identity: MPIDR affinity bits on arm64,
  /// x2APIC identifier on x64, hart ID on rv64.
  public let hardwareID: UInt64
  /// The ACPI processor UID when firmware supplied one; absent on pure
  /// device-tree machines.
  public let acpiUID: UInt32?
  /// Frequency only when firmware describes both time and Sstc on this hart.
  /// M-mode must still have delegated timer access and the STIP interrupt.
  public internal(set) var sstcFrequency: UInt32? = nil
  /// Whether discovery proved this processor starts through PSCI CPU_ON.
  public internal(set) var usesPSCI = false
  /// Whether the platform description proves supervisor-level AIA (Ssaia
  /// with IMSIC interrupt file and APLIC wired domain) for this hart.
  public internal(set) var supervisorAIA = false
  /// The normative Tarwin physical-processor limit (section 32). Firmware
  /// inventories larger than this are malformed for Tarwin even when the
  /// caller supplied enough scratch to hold them.
  public static let maximumCount = 4096
  /// A zeroed placeholder used to pre-fill scratch before parsing; never
  /// valid inventory evidence because hardware ID zero can be a real CPU.
  public static var empty: Self { .init(hardwareID: 0, acpiUID: nil) }

  /// One inventory entry carrying only its firmware identities. Discovery
  /// annotations (`sstcFrequency`, `usesPSCI`, `supervisorAIA`) are added
  /// by the parser that proves them.
  public init(hardwareID: UInt64, acpiUID: UInt32?) {
    self.hardwareID = hardwareID
    self.acpiUID = acpiUID
  }
}

/// Validate caller-owned scratch before a parser looks at firmware bytes.
/// A wrapped or misaligned unsafe buffer must fail locally: it is never valid
/// evidence, and validation must not dereference it or read the firmware source.
private func validFirmwareProcessorScratch(
  _ storage: UnsafeMutableBufferPointer<FirmwareProcessor>
) -> Bool {
  guard storage.count > 0, storage.count <= FirmwareProcessor.maximumCount,
    let base = storage.baseAddress
  else { return false }
  let start = UInt(bitPattern: base)
  guard start % UInt(MemoryLayout<FirmwareProcessor>.alignment) == 0 else { return false }
  let (bytes, multiplicationOverflow) =
    storage.count.multipliedReportingOverflow(by: MemoryLayout<FirmwareProcessor>.stride)
  guard !multiplicationOverflow else { return false }
  let (_, additionOverflow) = start.addingReportingOverflow(UInt(bytes))
  return !additionOverflow
}

private struct StagedCPUs {
  let family: ProcessorFamily
  let storage: UnsafeMutableBufferPointer<FirmwareProcessor>
  var count = 0

  mutating func append(_ id: UInt64, uid: UInt32?) -> Bool {
    guard count < storage.count else { return false }
    switch family {
    case .arm64: guard id & ~UInt64(0xff00_ffffff) == 0 else { return false }
    case .x64: guard id < UInt32.max else { return false }
    case .rv64: guard id != .max else { return false }
    }
    for i in 0..<count
    where storage[i].hardwareID == id || (uid != nil && uid == storage[i].acpiUID) {
      return false
    }
    storage[count] = .init(hardwareID: id, acpiUID: uid)
    count += 1
    return true
  }
}

/// The exact reason an ACPI MADT cannot produce the machine's firmware
/// processor inventory. Record offsets are byte offsets from the start of
/// the table, so the evidence survives translation through whichever pinned
/// physical window carried it.
public enum MADTProcessorInventoryFailure: Error, Equatable {
  case invalidProcessorScratch
  case processorScratchExceedsMaximumCount(provided: Int, maximum: Int)
  case tableWindowTooSmall(requiredBytes: UInt64, providedBytes: UInt64)
  case invalidSignature(UInt32)
  case headerTooSmall(length: UInt64)
  case tableTruncated(length: UInt64, availableBytes: UInt64)
  case checksumMismatch
  case recordTruncated(offset: UInt64, remainingBytes: UInt64)
  case invalidRecordLength(offset: UInt64, length: UInt8)
  case processorRecordFamilyMismatch(recordType: UInt8, offset: UInt64)
  case invalidProcessorRecordLength(recordType: UInt8, offset: UInt64, length: UInt8)
  case nonzeroProcessorRecordReserved(recordType: UInt8, offset: UInt64)
  case invalidRISCVRintcVersion(offset: UInt64, version: UInt8)
  case invalidProcessorHardwareID(recordType: UInt8, offset: UInt64, hardwareID: UInt64)
  case duplicateProcessorHardwareID(hardwareID: UInt64)
  case duplicateProcessorACPIUID(acpiUID: UInt32)
  case processorScratchTooSmall(processorIndex: Int, provided: Int)
  case emptyInventory
}

private func stageFirmwareProcessor(
  _ cpus: inout StagedCPUs, id: UInt64, uid: UInt32,
  recordType: UInt8, offset: UInt64
) -> MADTProcessorInventoryFailure? {
  let validID: Bool
  switch cpus.family {
  case .arm64: validID = id & ~UInt64(0xff00_ffffff) == 0
  case .x64: validID = id < UInt32.max
  case .rv64: validID = id != .max
  }
  guard validID else {
    return .invalidProcessorHardwareID(recordType: recordType, offset: offset, hardwareID: id)
  }
  for index in 0..<cpus.count {
    let existing = cpus.storage[index]
    if existing.hardwareID == id { return .duplicateProcessorHardwareID(hardwareID: id) }
    if existing.acpiUID == uid { return .duplicateProcessorACPIUID(acpiUID: uid) }
  }
  guard cpus.count < cpus.storage.count else {
    return .processorScratchTooSmall(processorIndex: cpus.count, provided: cpus.storage.count)
  }
  cpus.storage[cpus.count] = FirmwareProcessor(hardwareID: id, acpiUID: uid)
  cpus.count += 1
  return nil
}

/// Checked form of the MADT inventory parser. The table bytes are exact ACPI
/// evidence: the checksum covers the length in the header, malformed or
/// conflicting processor records refuse the whole inventory, and caller
/// scratch is written only below the count returned.
public func admitMADTProcessors<S: ByteSource>(
  _ s: S, family: ProcessorFamily,
  into storage: UnsafeMutableBufferPointer<FirmwareProcessor>
) -> Result<Int, MADTProcessorInventoryFailure> {
  guard storage.count <= FirmwareProcessor.maximumCount else {
    return .failure(.processorScratchExceedsMaximumCount(
      provided: storage.count, maximum: FirmwareProcessor.maximumCount))
  }
  guard validFirmwareProcessorScratch(storage) else {
    return .failure(.invalidProcessorScratch)
  }
  guard s.byteCount() >= 44 else {
    return .failure(.tableWindowTooSmall(requiredBytes: 44, providedBytes: s.byteCount()))
  }
  let signature = UInt32(truncatingIfNeeded: little(s, at: 0, bytes: 4))
  guard signature == 0x4349_5041 else { return .failure(.invalidSignature(signature)) }
  let end = little(s, at: 4, bytes: 4)
  guard end >= 44 else { return .failure(.headerTooSmall(length: end)) }
  guard end <= s.byteCount() else {
    return .failure(.tableTruncated(length: end, availableBytes: s.byteCount()))
  }
  var sum: UInt8 = 0
  for i in 0..<end { sum &+= s.byteAt(i) }
  guard sum == 0 else { return .failure(.checksumMismatch) }

  var cpus = StagedCPUs(family: family, storage: storage)
  var pos: UInt64 = 44
  while pos < end {
    guard end - pos >= 2 else {
      return .failure(.recordTruncated(offset: pos, remainingBytes: end - pos))
    }
    let n = UInt64(s.byteAt(pos + 1))
    guard n >= 2 else {
      return .failure(.invalidRecordLength(offset: pos, length: s.byteAt(pos + 1)))
    }
    guard n <= end - pos else {
      return .failure(.recordTruncated(offset: pos, remainingBytes: end - pos))
    }
    let recordType = s.byteAt(pos)
    let flags: UInt64
    let id: UInt64
    let uid: UInt32
    switch recordType {
    case 0:  // Local APIC
      guard family == .x64 else {
        return .failure(.processorRecordFamilyMismatch(recordType: recordType, offset: pos))
      }
      guard n == 8 else {
        return .failure(.invalidProcessorRecordLength(
          recordType: recordType, offset: pos, length: s.byteAt(pos + 1)))
      }
      flags = little(s, at: pos + 4, bytes: 4)
      uid = UInt32(s.byteAt(pos + 2))
      id = UInt64(s.byteAt(pos + 3))
      if flags & 1 != 0 && id == 255 {
        return .failure(.invalidProcessorHardwareID(
          recordType: recordType, offset: pos, hardwareID: id))
      }
    case 9:  // Local x2APIC
      guard family == .x64 else {
        return .failure(.processorRecordFamilyMismatch(recordType: recordType, offset: pos))
      }
      guard n == 16 else {
        return .failure(.invalidProcessorRecordLength(
          recordType: recordType, offset: pos, length: s.byteAt(pos + 1)))
      }
      guard little(s, at: pos + 2, bytes: 2) == 0 else {
        return .failure(.nonzeroProcessorRecordReserved(recordType: recordType, offset: pos))
      }
      flags = little(s, at: pos + 8, bytes: 4)
      uid = UInt32(little(s, at: pos + 12, bytes: 4))
      id = little(s, at: pos + 4, bytes: 4)
    case 11:  // GICC: ACPI 5.1+ form with MPIDR
      guard family == .arm64 else {
        return .failure(.processorRecordFamilyMismatch(recordType: recordType, offset: pos))
      }
      guard n >= 76 else {
        return .failure(.invalidProcessorRecordLength(
          recordType: recordType, offset: pos, length: s.byteAt(pos + 1)))
      }
      flags = little(s, at: pos + 12, bytes: 4)
      uid = UInt32(little(s, at: pos + 8, bytes: 4))
      id = little(s, at: pos + 68, bytes: 8)
    case 24:  // RISC-V hart interrupt controller, version 1
      guard family == .rv64 else {
        return .failure(.processorRecordFamilyMismatch(recordType: recordType, offset: pos))
      }
      guard n >= 36 else {
        return .failure(.invalidProcessorRecordLength(
          recordType: recordType, offset: pos, length: s.byteAt(pos + 1)))
      }
      guard s.byteAt(pos + 2) == 1 else {
        return .failure(.invalidRISCVRintcVersion(offset: pos, version: s.byteAt(pos + 2)))
      }
      flags = little(s, at: pos + 4, bytes: 4)
      uid = UInt32(little(s, at: pos + 16, bytes: 4))
      id = little(s, at: pos + 8, bytes: 8)
    default:
      pos += n
      continue
    }
    if flags & 1 != 0,
      let failure = stageFirmwareProcessor(
        &cpus, id: id, uid: uid, recordType: recordType, offset: pos)
    {
      return .failure(failure)
    }
    pos += n
  }
  guard cpus.count != 0 else { return .failure(.emptyInventory) }
  return .success(cpus.count)
}

/// ACPI MADT (signature APIC). Counts firmware-enabled processors only; an
/// online-capable but disabled processor is not an already usable CPU.
/// The caller provides private scratch and discards all records on failure.
/// This optional compatibility form collapses the checked parser's exact
/// evidence; new composition code uses `admitMADTProcessors`.
public func madtProcessors<S: ByteSource>(
  _ s: S, family: ProcessorFamily,
  into storage: UnsafeMutableBufferPointer<FirmwareProcessor>
) -> Int? {
  guard case .success(let count) = admitMADTProcessors(s, family: family, into: storage)
  else { return nil }
  return count
}

func matches<S: ByteSource>(
  _ s: S, at: UInt64, length: UInt64,
  _ name: StaticString, cstring: Bool = false
) -> Bool {
  let n = name.utf8CodeUnitCount
  guard length == UInt64(n + (cstring ? 1 : 0)) else { return false }
  for i in 0..<n where s.byteAt(at + UInt64(i)) != name.utf8Start[i] { return false }
  return !cstring || s.byteAt(at + UInt64(n)) == 0
}

/// The exact reason a flattened device tree cannot produce the machine's
/// firmware processor inventory. Scratch is validated before any tree byte is
/// read. Property failures name the binding whose evidence is malformed;
/// `malformedTree` is reserved for the flattened format itself.
public enum DeviceTreeProcessorInventoryFailure: Error, Equatable {
  case invalidProcessorScratch
  case processorScratchExceedsMaximumCount(provided: Int, maximum: Int)
  case unsupportedProcessorFamily
  case malformedTree
  case duplicateCPUsNode
  case missingCPUsNode
  case missingCPUsAddressCells
  case malformedCPUsAddressCells
  case missingCPUsSizeCells
  case malformedCPUsSizeCells
  case malformedCPUsStatus
  case malformedTimebaseFrequency
  case malformedCPUReg
  case missingCPUReg
  case malformedCPUDeviceType
  case missingCPUDeviceType
  case malformedCPUStatus
  case malformedCPUEnableMethod
  case malformedCPUISAExtensions
  case misnamedCPUNode
  case malformedHardwareID(hardwareID: UInt64)
  case duplicateProcessorHardwareID(hardwareID: UInt64)
  case processorScratchTooSmall(processorIndex: Int, provided: Int)
  case emptyInventory
}

private func stageDeviceTreeProcessor(
  _ cpus: inout StagedCPUs, id: UInt64
) -> DeviceTreeProcessorInventoryFailure? {
  let validID: Bool
  switch cpus.family {
  case .arm64: validID = id & ~UInt64(0xff00_ffffff) == 0
  case .x64: validID = false
  case .rv64: validID = id != .max
  }
  guard validID else { return .malformedHardwareID(hardwareID: id) }
  for index in 0..<cpus.count where cpus.storage[index].hardwareID == id {
    return .duplicateProcessorHardwareID(hardwareID: id)
  }
  guard cpus.count < cpus.storage.count else {
    return .processorScratchTooSmall(processorIndex: cpus.count, provided: cpus.storage.count)
  }
  cpus.storage[cpus.count] = FirmwareProcessor(hardwareID: id, acpiUID: nil)
  cpus.count += 1
  return nil
}

/// The processor inventory and exact flattened-tree byte extent proven in
/// one pass over the immutable handed-off tree. The byte count is physical
/// ownership evidence: re-reading the header after mutation would be a
/// second opinion, not the extent the parser just consumed.
public struct DeviceTreeProcessorInventory: Equatable, Sendable {
  /// Number of enabled processors the parser admitted into scratch.
  public let processorCount: Int
  /// Exact byte length of the flattened tree consumed by the parse, as
  /// proven in the same pass; physical ownership evidence for the tree.
  public let treeBytes: UInt64

  init(processorCount: Int, treeBytes: UInt64) {
    self.processorCount = processorCount
    self.treeBytes = treeBytes
  }
}

/// Checked DTSpec `/cpus` inventory parser. One complete `reg` tuple produces
/// each enabled CPU; non-CPU children (`cpu-map`, idle states and caches) and
/// subnodes of a CPU never create one. The whole flattened tree is consumed
/// before the inventory answers, so malformed trailing structure cannot be
/// hidden behind an already complete processor list.
public func admitTreeProcessors<S: ByteSource>(
  _ s: S, family: ProcessorFamily,
  into storage: UnsafeMutableBufferPointer<FirmwareProcessor>
) -> Result<DeviceTreeProcessorInventory, DeviceTreeProcessorInventoryFailure> {
  guard storage.count <= FirmwareProcessor.maximumCount else {
    return .failure(.processorScratchExceedsMaximumCount(
      provided: storage.count, maximum: FirmwareProcessor.maximumCount))
  }
  guard validFirmwareProcessorScratch(storage) else {
    return .failure(.invalidProcessorScratch)
  }
  guard family != .x64 else { return .failure(.unsupportedProcessorFamily) }
  var cpus = StagedCPUs(family: family, storage: storage)
  var c = openTree(s)
  var parent = false
  var found = false
  var cpu = false
  var enabled = true
  var addressCells: UInt64 = 0
  var sizeCells = false
  var id: UInt64?
  var status = false
  var deviceType = false
  var parentStatus = false
  var timebase: UInt32?
  var timerExtensions: Bool?
  var ssaia = false
  var psci: Bool?
  while !c.ended {
    let x = nextItem(s, c: &c)
    guard !c.failed else { return .failure(.malformedTree) }
    if x.token == 1 && c.depth == 2 {
      parent = matches(s, at: x.nameAt, length: x.nameLength, "cpus")
      if parent {
        guard !found else { return .failure(.duplicateCPUsNode) }
        found = true
      }
    }
    guard parent else { continue }
    if x.token == 1 && c.depth == 3 {
      cpu = x.nameLength > 4 && big(s, p: x.nameAt, n: 4) == 0x6370_7540
      if cpu {
        guard addressCells != 0 else { return .failure(.missingCPUsAddressCells) }
        guard sizeCells else { return .failure(.missingCPUsSizeCells) }
        id = nil
        status = false
        deviceType = false
        enabled = true
        timerExtensions = nil
        ssaia = false
        psci = nil
      }
    }
    if x.token == 3 {
      func prop(_ name: StaticString) -> Bool {
        matches(s, at: x.nameAt, length: x.nameLength, name)
      }
      if c.depth == 2 {
        if family == .rv64 && prop("timebase-frequency") {
          guard timebase == nil, x.valueLength == 4 else {
            return .failure(.malformedTimebaseFrequency)
          }
          let hz = UInt32(big(s, p: x.valueAt, n: 4))
          guard hz != 0 else { return .failure(.malformedTimebaseFrequency) }
          timebase = hz
        } else if prop("#address-cells") {
          guard x.valueLength == 4, addressCells == 0 else {
            return .failure(.malformedCPUsAddressCells)
          }
          addressCells = big(s, p: x.valueAt, n: 4)
          guard addressCells == 1 || addressCells == 2 else {
            return .failure(.malformedCPUsAddressCells)
          }
        } else if prop("#size-cells") {
          guard !sizeCells, x.valueLength == 4, big(s, p: x.valueAt, n: 4) == 0 else {
            return .failure(.malformedCPUsSizeCells)
          }
          sizeCells = true
        } else if prop("status") {
          guard !parentStatus,
            matches(s, at: x.valueAt, length: x.valueLength, "okay", cstring: true)
          else { return .failure(.malformedCPUsStatus) }
          parentStatus = true
        }
      } else if c.depth == 3 && cpu {
        if family == .arm64 && prop("enable-method") {
          guard psci == nil else { return .failure(.malformedCPUEnableMethod) }
          psci = matches(s, at: x.valueAt, length: x.valueLength, "psci", cstring: true)
        } else if family == .rv64 && prop("riscv,isa-extensions") {
          guard timerExtensions == nil, x.valueLength != 0 else {
            return .failure(.malformedCPUISAExtensions)
          }
          let end = x.valueAt + x.valueLength
          var at = x.valueAt, sstc = false, counter = false
          while at < end {
            let stop = nul(s, p: at, limit: end)
            guard stop < end, stop > at else { return .failure(.malformedCPUISAExtensions) }
            if matches(s, at: at, length: stop - at, "sstc") {
              guard !sstc else { return .failure(.malformedCPUISAExtensions) }
              sstc = true
            } else if matches(s, at: at, length: stop - at, "zicntr") {
              guard !counter else { return .failure(.malformedCPUISAExtensions) }
              counter = true
            } else if matches(s, at: at, length: stop - at, "ssaia") {
              guard !ssaia else { return .failure(.malformedCPUISAExtensions) }
              ssaia = true
            }
            at = stop + 1
          }
          timerExtensions = sstc && counter
        } else if prop("reg") {
          guard id == nil, x.valueLength == addressCells * 4 else {
            return .failure(.malformedCPUReg)
          }
          id = big(s, p: x.valueAt, n: x.valueLength)
        } else if prop("device_type") {
          guard !deviceType, matches(s, at: x.valueAt, length: x.valueLength, "cpu", cstring: true)
          else { return .failure(.malformedCPUDeviceType) }
          deviceType = true
        } else if prop("status") {
          guard !status, x.valueLength >= 2,
            nul(s, p: x.valueAt, limit: x.valueAt + x.valueLength) == x.valueAt + x.valueLength - 1
          else { return .failure(.malformedCPUStatus) }
          status = true
          enabled = matches(s, at: x.valueAt, length: x.valueLength, "okay", cstring: true)
          if !enabled {
            guard
              matches(s, at: x.valueAt, length: x.valueLength, "disabled", cstring: true)
                || matches(s, at: x.valueAt, length: x.valueLength, "reserved", cstring: true)
                || matches(s, at: x.valueAt, length: x.valueLength, "fail", cstring: true)
                || (x.valueLength >= 7 && big(s, p: x.valueAt, n: 5) == 0x66_6169_6c2d)
            else { return .failure(.malformedCPUStatus) }
          }
        }
      } else if c.depth == 3 && prop("device_type")
        && matches(s, at: x.valueAt, length: x.valueLength, "cpu", cstring: true)
      {
        return .failure(.misnamedCPUNode)
      }
    }
    if x.token == 2 {
      if c.depth == 2 && cpu {
        guard let id else { return .failure(.missingCPUReg) }
        guard deviceType else { return .failure(.missingCPUDeviceType) }
        if enabled {
          if let failure = stageDeviceTreeProcessor(&cpus, id: id) { return .failure(failure) }
          if timerExtensions == true { cpus.storage[cpus.count - 1].sstcFrequency = timebase }
          cpus.storage[cpus.count - 1].usesPSCI = psci == true
          cpus.storage[cpus.count - 1].supervisorAIA = ssaia
        }
        cpu = false
      } else if c.depth == 1 {
        parent = false
      }
    }
  }
  guard found else { return .failure(.missingCPUsNode) }
  guard cpus.count != 0 else { return .failure(.emptyInventory) }
  return .success(DeviceTreeProcessorInventory(processorCount: cpus.count, treeBytes: c.total))
}

/// DTSpec /cpus compatibility form for callers already on the terminal
/// bad-boot path. Composition code uses `admitTreeProcessors` so malformed
/// firmware evidence remains distinguishable.
public func treeProcessors<S: ByteSource>(
  _ s: S, family: ProcessorFamily,
  into storage: UnsafeMutableBufferPointer<FirmwareProcessor>
) -> Int? {
  guard case .success(let inventory) = admitTreeProcessors(s, family: family, into: storage)
  else { return nil }
  return inventory.processorCount
}
