import KCore

/// The type bucket is a collision-resistant derivation of the complete TIR
/// typeid. Zones still compare the complete typeid, so a bucket collision can
/// only shard a zone, never mix two types.
public func allocatorTypeBucket(_ typeID: UInt64) -> UInt64 {
  var x = typeID
  x = (x ^ (x >> 30)) &* 0xBF58_476D_1CE4_E5B9
  x = (x ^ (x >> 27)) &* 0x94D0_49BB_1331_11EB
  return x ^ (x >> 31)
}

public struct CacheLine {
  fileprivate var cpu = 0
  fileprivate var typeID: UInt64 = 0
  fileprivate var sizeClass = 0
  fileprivate var count = 0
  public init() {}
}

/// Fixed per-CPU cache fronts. Objects enter a line only after the type
/// zone's quarantine owner releases them, so a cached object can never be a
/// dangling-reference reuse before the grace interval. Flushing returns a
/// whole line to its owning zone; there is no cross-CPU stealing.
public struct PerCPUCaches: ~Copyable {
  private let lines: UnsafeMutableBufferPointer<CacheLine>
  private let objects: UnsafeMutableBufferPointer<UInt>
  public let cpuCount: Int
  public let linesPerCPU: Int
  public let capacityPerLine: Int

  public init?(
    lines: UnsafeMutableBufferPointer<CacheLine>, objects: UnsafeMutableBufferPointer<UInt>,
    cpuCount: Int, linesPerCPU: Int, capacityPerLine: Int
  ) {
    guard (1...64).contains(cpuCount), (1...64).contains(linesPerCPU),
      (1...64).contains(capacityPerLine),
      lines.count == cpuCount * linesPerCPU,
      objects.count == lines.count * capacityPerLine
    else { return nil }
    for i in lines.indices { lines[i] = CacheLine() }
    for i in objects.indices { objects[i] = 0 }
    self.lines = lines
    self.objects = objects
    self.cpuCount = cpuCount
    self.linesPerCPU = linesPerCPU
    self.capacityPerLine = capacityPerLine
  }

  private func lineIndex(cpu: Int, typeID: UInt64, sizeClass: Int) -> Int? {
    guard cpu >= 0, cpu < cpuCount, typeID != 0, sizeClass > 0 else { return nil }
    let first = cpu * linesPerCPU
    let end = first + linesPerCPU
    var empty = -1
    for i in first..<end {
      if lines[i].typeID == typeID && lines[i].sizeClass == sizeClass { return i }
      if empty == -1 && lines[i].count == 0 { empty = i }
    }
    guard empty != -1 else { return nil }
    lines[empty].cpu = cpu
    lines[empty].typeID = typeID
    lines[empty].sizeClass = sizeClass
    return empty
  }

  private func objectIndex(line: Int, position: Int) -> Int {
    line * capacityPerLine + position
  }

  public borrowing func push(cpu: Int, typeID: UInt64, sizeClass: Int, pointer: UInt) -> Bool {
    guard pointer != 0, let line = lineIndex(cpu: cpu, typeID: typeID, sizeClass: sizeClass),
      lines[line].count < capacityPerLine
    else { return false }
    objects[objectIndex(line: line, position: lines[line].count)] = pointer
    lines[line].count += 1
    return true
  }

  public borrowing func pop(cpu: Int, typeID: UInt64, sizeClass: Int) -> UInt? {
    guard let line = lineIndex(cpu: cpu, typeID: typeID, sizeClass: sizeClass),
      lines[line].count != 0
    else { return nil }
    lines[line].count -= 1
    let index = objectIndex(line: line, position: lines[line].count)
    let pointer = objects[index]
    objects[index] = 0
    return pointer == 0 ? nil : pointer
  }

  public borrowing func flush(cpu: Int, typeID: UInt64, sizeClass: Int, body: (UInt) -> Void) -> Int {
    guard let line = lineIndex(cpu: cpu, typeID: typeID, sizeClass: sizeClass) else { return 0 }
    let count = lines[line].count
    for position in stride(from: count - 1, through: 0, by: -1) {
      let index = objectIndex(line: line, position: position)
      if objects[index] != 0 { body(objects[index]) }
      objects[index] = 0
    }
    lines[line].count = 0
    return count
  }
}

public struct LargeAllocationLayout: Equatable, Sendable {
  public let payloadBytes: UInt64
  public let alignedBytes: UInt64
  public let totalBytes: UInt64
  public let alignment: UInt64
  public let guardBytes: UInt64
}

/// Layout for one individually mapped large allocation: one guard region on
/// each side, page-rounded payload, no sharing with any other allocation.
/// Alignments beyond the base-page size reserve their worst-case alignment
/// slack in the same private extent. The slack is never part of the payload or
/// either guard, so an over-page-aligned request has a deterministic charge
/// independent of where the reservation happens to start.
public func largeAllocationLayout(size: UInt64, alignment: UInt64, pageSize: UInt64)
  -> LargeAllocationLayout?
{
  guard size != 0, alignment != 0, isPowerOfTwo(alignment),
    pageSize == 4096 || pageSize == 16384,
    size > 65536 || alignment > 65536
  else { return nil }
  let (sizeBias, sizeOverflow) = size.addingReportingOverflow(pageSize - 1)
  guard !sizeOverflow else { return nil }
  let rounded = sizeBias & ~(pageSize - 1)
  let unit = max(alignment, pageSize)
  // The first possible payload position is one guard page into the extent.
  // Its misalignment modulo `unit` is a multiple of pageSize, so this is the
  // exact worst-case padding needed before the leading guard.
  let slack = unit == pageSize ? 0 : unit - pageSize
  let (withGuards, guardOverflow) = rounded.addingReportingOverflow(2 * pageSize)
  let (total, slackOverflow) = withGuards.addingReportingOverflow(slack)
  guard !guardOverflow, !slackOverflow, total <= UInt64(Int.max) else { return nil }
  return LargeAllocationLayout(
    payloadBytes: size, alignedBytes: rounded, totalBytes: total,
    alignment: alignment, guardBytes: pageSize)
}

/// Smallest buddy order covering a physically contiguous DMA allocation.
public func contiguousOrder(bytes: UInt64, pageSize: UInt64) -> UInt8? {
  guard bytes != 0, pageSize == 4096 || pageSize == 16384 else { return nil }
  let pages = (bytes + pageSize - 1) / pageSize
  guard pages <= 64 else { return nil }
  var order: UInt8 = 0
  var covered: UInt64 = 1
  while covered < pages {
    covered <<= 1
    order += 1
  }
  return order
}

public enum HeapTagMode: Equatable, Sendable {
  case noHardwareTags
  case synchronousMTE
}

/// Logical form of the hardware memory-tag operations. Bits 56...59 carry the
/// tag in this model, matching the architecturally tagged top byte without
/// requiring the host CPU to implement MTE.
public enum HeapTags {
  public static func tag(_ pointer: UInt, tag: UInt8, mode: HeapTagMode) -> UInt {
    guard mode == .synchronousMTE else { return pointer & 0x00ff_ffff_ffff_ffff }
    return (pointer & 0x00ff_ffff_ffff_ffff) | (UInt(tag & 15) << 56)
  }

  public static func untag(_ pointer: UInt) -> UInt {
    pointer & 0x00ff_ffff_ffff_ffff
  }

  public static func tagOf(_ pointer: UInt) -> UInt8 {
    UInt8((pointer >> 56) & 15)
  }

  /// Random tags are supplied by the platform RNG. If the draw repeats on
  /// free, bit zero is flipped: reuse never keeps the old tag, while the caller
  /// remains responsible for the entropy of the draw.
  public static func retagged(_ old: UInt8, random: UInt8) -> UInt8 {
    let drawn = random & 15
    return drawn == old & 15 ? drawn ^ 1 : drawn
  }

  public static func check(_ pointer: UInt, expected: UInt8, mode: HeapTagMode) -> Bool {
    mode == .noHardwareTags || tagOf(pointer) == expected & 15
  }
}

public struct AllocatorFlags: OptionSet, Equatable, Sendable {
  public let rawValue: UInt8
  public init(rawValue: UInt8) { self.rawValue = rawValue }
  public static let sleepable = AllocatorFlags(rawValue: 1)
  public static let anyContext = AllocatorFlags(rawValue: 2)
}

/// Exactly one context bit must be selected. Any other combination is invalid
/// rather than silently becoming sleepable.
public func allocatorContext(_ flags: AllocatorFlags) -> AllocatorContext? {
  if flags == .sleepable { return .sleepable }
  if flags == .anyContext { return .anyContext }
  return nil
}

public struct JobChargeSlot {
  fileprivate var job: UInt64 = 0
  fileprivate var bytes: UInt64 = 0
  public init() {}
}

/// Fixed job-accounting table for kernel memory charged on a job's behalf.
/// Charges are exact: arithmetic overflow fails the charge rather than
/// saturating, because a saturated total can never be uncharged exactly.
public struct JobMemoryLedger: ~Copyable {
  private let slots: UnsafeMutableBufferPointer<JobChargeSlot>

  public init(slots: UnsafeMutableBufferPointer<JobChargeSlot>) {
    for i in slots.indices { slots[i] = JobChargeSlot() }
    self.slots = slots
  }

  private func slot(_ job: UInt64, create: Bool) -> Int? {
    guard job != 0 else { return nil }
    if let existing = slots.indices.first(where: { slots[$0].job == job }) { return existing }
    guard create, let empty = slots.indices.first(where: { slots[$0].job == 0 }) else { return nil }
    slots[empty].job = job
    return empty
  }

  public borrowing func charge(job: UInt64, bytes: UInt64) -> Bool {
    guard bytes != 0, let slot = slot(job, create: true),
      slots[slot].bytes <= UInt64.max - bytes
    else { return false }
    slots[slot].bytes += bytes
    return true
  }

  public borrowing func uncharge(job: UInt64, bytes: UInt64) -> Bool {
    guard bytes != 0, let slot = slot(job, create: false), slots[slot].bytes >= bytes else {
      return false
    }
    slots[slot].bytes -= bytes
    if slots[slot].bytes == 0 { slots[slot].job = 0 }
    return true
  }

  public borrowing func charged(job: UInt64) -> UInt64 {
    guard let slot = slot(job, create: false) else { return 0 }
    return slots[slot].bytes
  }
}
