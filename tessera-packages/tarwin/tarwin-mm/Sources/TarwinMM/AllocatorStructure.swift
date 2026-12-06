import KCore

/// The type bucket is a collision-resistant derivation of the complete Swift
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
  private let lines: RecordTable<CacheLine>
  private let objects: RecordTable<UInt>
  public let cpuCount: Int
  public let linesPerCPU: Int
  public let capacityPerLine: Int

  // Invariant: the storage passed in is the caller's: initialized for its
  // whole count, kept allocated and reached through nothing else while this
  // structure is used (the initializer's contract). It is kept as given, and
  // anything written to it here is at positions inside its own count.
  public init?(
    lines: UnsafeMutableBufferPointer<CacheLine>, objects: UnsafeMutableBufferPointer<UInt>,
    cpuCount: Int, linesPerCPU: Int, capacityPerLine: Int
  ) {
    // §32 allows 4,096 CPUs. Lines and capacity stay small fixed fronts: a
    // line lookup walks one CPU's lines, never another CPU's.
    guard (1...4096).contains(cpuCount), (1...64).contains(linesPerCPU),
      (1...64).contains(capacityPerLine),
      lines.count == cpuCount * linesPerCPU,
      objects.count == lines.count * capacityPerLine
    else { return nil }
    for i in lines.indices { unsafe lines[i] = CacheLine() }
    for i in objects.indices { unsafe objects[i] = 0 }
    self.lines = unsafe RecordTable(lines)
    self.objects = unsafe RecordTable(objects)
    self.cpuCount = cpuCount
    self.linesPerCPU = linesPerCPU
    self.capacityPerLine = capacityPerLine
  }

  private func lineIndex(cpu: Int, typeID: UInt64, sizeClass: Int, allocateEmpty: Bool) -> Int? {
    guard cpu >= 0, cpu < cpuCount, typeID != 0, sizeClass > 0 else { return nil }
    let first = cpu * linesPerCPU
    let end = first + linesPerCPU
    var empty = -1
    for i in first..<end {
      if lines[i].typeID == typeID && lines[i].sizeClass == sizeClass { return i }
      if empty == -1 && lines[i].count == 0 { empty = i }
    }
    guard allocateEmpty, empty != -1 else { return nil }
    lines[empty].cpu = cpu
    lines[empty].typeID = typeID
    lines[empty].sizeClass = sizeClass
    return empty
  }

  private func objectIndex(line: Int, position: Int) -> Int {
    line * capacityPerLine + position
  }

  /// Cache one freed object at the front of its CPU's exact type/size line.
  /// Only a push may assign an empty line to a type; lookup operations never
  /// consume the fixed front merely by missing.
  public borrowing func push(cpu: Int, typeID: UInt64, sizeClass: Int, pointer: UInt) -> Bool {
    guard pointer != 0,
      let line = lineIndex(cpu: cpu, typeID: typeID, sizeClass: sizeClass, allocateEmpty: true),
      lines[line].count < capacityPerLine
    else { return false }
    objects[objectIndex(line: line, position: lines[line].count)] = pointer
    lines[line].count += 1
    return true
  }

  /// Remove the most recently cached object of exactly this type and size on
  /// this CPU. A miss is only a miss: it must not relabel an empty line and
  /// thereby starve a type that later has a real object to cache.
  public borrowing func pop(cpu: Int, typeID: UInt64, sizeClass: Int) -> UInt? {
    guard let line = lineIndex(cpu: cpu, typeID: typeID, sizeClass: sizeClass, allocateEmpty: false),
      lines[line].count != 0
    else { return nil }
    lines[line].count -= 1
    let index = objectIndex(line: line, position: lines[line].count)
    let pointer = objects[index]
    objects[index] = 0
    return pointer == 0 ? nil : pointer
  }

  /// Drain exactly one type/size line, returning its objects through `body`.
  public borrowing func flush(cpu: Int, typeID: UInt64, sizeClass: Int, body: (UInt) -> Void) -> Int {
    guard let line = lineIndex(cpu: cpu, typeID: typeID, sizeClass: sizeClass, allocateEmpty: false)
    else { return 0 }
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
  -> LargeAllocationLayout? {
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
  // Subtract-before-divide instead of adding the rounding bias: the bias
  // addition overflows for byte counts near UInt64.max and would wrap the
  // request back to a tiny contiguous order instead of failing closed.
  let pages = (bytes - 1) / pageSize + 1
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
/// requiring the host CPU to implement MTE. Untagging sign-extends bit 55:
/// the kernel high half must round-trip as a high-half address rather than
/// being truncated into its low-half alias merely because the sign extension
/// originally occupied the tag bits. Architecture code owns the corresponding
/// tagged-address control bits when it materializes the pointer.
public enum HeapTags {
  private static var topByteMask: UInt { 0xff00_0000_0000_0000 }
  private static var tagMask: UInt { 0x0f00_0000_0000_0000 }
  private static var signBit: UInt { UInt(1) << 55 }

  private static func canonicalUntagged(_ pointer: UInt) -> UInt {
    let low = pointer & ~topByteMask
    return low & signBit == 0 ? low : low | topByteMask
  }

  public static func tag(_ pointer: UInt, tag: UInt8, mode: HeapTagMode) -> UInt {
    guard mode == .synchronousMTE else { return pointer }
    return (canonicalUntagged(pointer) & ~tagMask) | (UInt(tag & 15) << 56)
  }

  public static func untag(_ pointer: UInt) -> UInt {
    canonicalUntagged(pointer)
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

  /// Bytes one memory tag covers.
  public static var granuleBytes: UInt { 16 }

  /// The tag for memory at `address`, from a platform draw. It is never the
  /// tag the untagged address itself carries (15 in the kernel half, 0 in
  /// the user half), because the heap's own untagged accesses are unchecked
  /// and a pointer with that tag would be unchecked too; and never
  /// `replacing`, the tag being retired. The draw is kept when it is neither;
  /// otherwise the first of its two neighbours that is neither is taken.
  public static func allocationTag(at address: UInt, random: UInt8, replacing old: UInt8?) -> UInt8 {
    let reserved = tagOf(canonicalUntagged(address))
    let drawn = random & 15
    var candidate = drawn
    if candidate == reserved || candidate == old { candidate = drawn ^ 1 }
    if candidate == reserved || candidate == old { candidate = drawn ^ 2 }
    return candidate
  }

  public static func check(_ pointer: UInt, expected: UInt8, mode: HeapTagMode) -> Bool {
    mode == .noHardwareTags || tagOf(pointer) == expected & 15
  }
}

fileprivate enum JobChargeSlotState: UInt8 {
  case empty = 0
  case occupied = 1
}

public struct JobChargeSlot {
  fileprivate var job: UInt64 = 0
  fileprivate var bytes: UInt64 = 0
  fileprivate var state = JobChargeSlotState.empty
  public init() {}
}

/// Fixed job-accounting table for kernel memory charged on a job's behalf.
/// Charges are exact: arithmetic overflow fails the charge rather than
/// saturating, because a saturated total can never be uncharged exactly.
///
/// The kernel's own job (decision MM-220) has a record of its own, the last
/// of the storage, outside the hashed part: it is there from construction
/// and never removed, so no number of other jobs can leave the kernel's own
/// allocations without a place to be charged.
public struct JobMemoryLedger: ~Copyable {
  private let slots: RecordTable<JobChargeSlot>
  /// The job charged for what is allocated on no job's behalf; zero for none.
  public let kernelJob: UInt64
  /// Slots of the hashed part: all of them, or all but the kernel job's.
  private let hashed: Int

  // Invariant: the storage passed in is the caller's: initialized for its
  // whole count, kept allocated and reached through nothing else while this
  // structure is used (the initializer's contract). It is kept as given, and
  // anything written to it here is at positions inside its own count.
  public init(slots: UnsafeMutableBufferPointer<JobChargeSlot>, kernelJob: UInt64 = 0) {
    for i in slots.indices { unsafe slots[i] = JobChargeSlot() }
    self.slots = unsafe RecordTable(slots)
    if kernelJob != 0, !slots.isEmpty {
      self.kernelJob = kernelJob
      hashed = slots.count - 1
      self.slots[hashed].job = kernelJob
      self.slots[hashed].state = .occupied
    } else {
      self.kernelJob = 0
      hashed = slots.count
    }
  }

  private func hashIndex(_ job: UInt64) -> Int? {
    guard hashed > 0 else { return nil }
    var x = job
    x ^= x >> 33
    x &*= 0xff51_afd7_ed55_8ccd
    x ^= x >> 33
    x &*= 0xc4ce_b9fe_1a85_ec53
    x ^= x >> 33
    return Int(x % UInt64(hashed))
  }

  /// Open-addressed lookup over the fixed charge table. The table holds no
  /// tombstones (removal closes the gap it leaves), so an empty slot always
  /// ends a probe run and charge and uncharge cost the table's load factor,
  /// however many jobs have come and gone.
  private func slot(
    _ job: UInt64, create: Bool
  ) -> Int? {
    var probes = 0
    return slot(job, create: create, probes: &probes)
  }

  private func slot(
    _ job: UInt64, create: Bool, probes: inout Int
  ) -> Int? {
    guard job != 0 else { return nil }
    if job == kernelJob {
      probes += 1
      return hashed
    }
    guard var probe = hashIndex(job) else { return nil }
    for _ in 0..<hashed {
      probes += 1
      switch slots[probe].state {
      case .empty:
        guard create else { return nil }
        slots[probe].job = job
        slots[probe].bytes = 0
        slots[probe].state = .occupied
        return probe
      case .occupied:
        if slots[probe].job == job { return probe }
      }
      probe = probe + 1 == hashed ? 0 : probe + 1
    }
    return nil
  }

  /// Remove one job's slot and move back every later entry of the same probe
  /// run that the gap would otherwise cut off from its home position. The
  /// work is the length of that run, which the load factor bounds.
  private func remove(_ slot: Int) {
    var gap = slot
    var probe = slot
    for _ in 1..<max(hashed, 1) {
      probe = probe + 1 == hashed ? 0 : probe + 1
      guard slots[probe].state == .occupied, let home = hashIndex(slots[probe].job) else { break }
      // The entry at `probe` may stay only if its home lies cyclically after
      // the gap and at or before `probe`; otherwise its probe run crosses
      // the gap and it has to fill it.
      let staysReachable =
        gap <= probe ? (gap < home && home <= probe) : (gap < home || home <= probe)
      if !staysReachable {
        slots[gap] = slots[probe]
        gap = probe
      }
    }
    slots[gap] = JobChargeSlot()
  }

  /// Diagnostic probe count used by conformance evidence; not part of the
  /// allocator's operation semantics.
  borrowing func lookupProbeCount(job: UInt64) -> Int {
    var probes = 0
    _ = slot(job, create: false, probes: &probes)
    return probes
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
    if slots[slot].bytes == 0, slot < hashed { remove(slot) }
    return true
  }

  public borrowing func charged(job: UInt64) -> UInt64 {
    guard let slot = slot(job, create: false) else { return 0 }
    return slots[slot].bytes
  }
}
