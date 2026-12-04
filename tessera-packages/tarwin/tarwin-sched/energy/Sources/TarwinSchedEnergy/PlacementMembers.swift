import TarwinSched

/// Rebind the members of one placement class in the grouped member storage
/// written by `buildEnergyPlacementClasses`. `classCount` is the count the
/// build returned, not necessarily the length of the caller's backing arrays
/// (those are commonly sized by the machine's CPU capacity).
// Invariant: The class index and both halves of its range are checked against
// the input buffers before the returned buffer is formed, so every element it
// can read is an element of `members`.
@_semantics("tarwin.context.any")
public func energyPlacementClassMembers(
  class classIndex: Int,
  members: UnsafeBufferPointer<UInt16>,
  memberOffsets: UnsafeBufferPointer<UInt32>,
  memberCounts: UnsafeBufferPointer<UInt32>,
  classCount: Int
) -> UnsafeBufferPointer<UInt16>? {
  guard classCount > 0, classIndex >= 0, classIndex < classCount,
    memberOffsets.count >= classCount, memberCounts.count >= classCount
  else { return nil }
  let offset = unsafe memberOffsets[classIndex]
  let count = unsafe memberCounts[classIndex]
  guard count != 0, offset <= UInt32(members.count), count <= UInt32(members.count),
    UInt64(offset) + UInt64(count) <= UInt64(members.count),
    let base = members.baseAddress
  else { return nil }
  return unsafe UnsafeBufferPointer(start: base.advanced(by: Int(offset)), count: Int(count))
}

/// Build the inverse of the grouped member ordering. When a composition lays
/// its placement-board slots in exactly that order, slot `position` belongs to
/// `members[position]`; this map is then how the CPU's own run queue finds the
/// slot it must attach to. The function proves the first `cpuCount` member
/// entries are a permutation of the machine's CPUs rather than trusting the
/// boot class builder's success alone.
// Invariant: Output is initialized for every CPU before it is used as the
// duplicate witness. Member values are checked against `cpuCount` before they
// become output indexes; no input storage outside the first `cpuCount`
// entries is read.
@_semantics("tarwin.context.any")
public func buildEnergyPlacementSlotMap(
  members: UnsafeBufferPointer<UInt16>, cpuCount: Int,
  into slotOfCPU: UnsafeMutableBufferPointer<UInt16>
) -> Bool {
  guard cpuCount > 0, cpuCount <= 4_096, members.count >= cpuCount,
    slotOfCPU.count >= cpuCount
  else { return false }
  for cpu in 0..<cpuCount { unsafe slotOfCPU[cpu] = UInt16.max }
  for position in 0..<cpuCount {
    let cpu = unsafe Int(members[position])
    guard cpu >= 0, cpu < cpuCount, unsafe slotOfCPU[cpu] == UInt16.max else { return false }
    unsafe slotOfCPU[cpu] = UInt16(position)
  }
  return true
}

public enum EnergyClassMemberSelection: Equatable, Sendable {
  case selected(cpu: Int, unloaded: Bool)
  case noEligibleCPU
  case invalidConfiguration
}

/// Pick a member of one placement class through the placement board in work
/// bounded by the caller's probe and sample limits, not by the class's size.
/// This is the scalable form of `selectEnergyClassMember` for a large machine.
///
/// `memberCPUs` is exactly one class's member slice in board-slot order, and
/// `boardSlotStart` is the slot of its first member. A composition that lays
/// board slots in the grouped order written by `buildEnergyPlacementClasses`
/// satisfies that contract directly: the class's offset in `members` is its
/// first board slot and the slice positions are its slots. The board supplies
/// the unloaded index; `offers`, indexed by machine CPU and produced under the
/// same scheduler serialization, remains the authority for the hard dynamic
/// rules (online, isolation sibling, idle and thermal headroom).
///
/// The selection first probes at most `unloadedProbeLimit` board-indexed
/// unloaded online members. An eligible unloaded member wins immediately: no
/// loaded member can have a lower load. If none is usable, at most
/// `loadedSampleLimit` members are compared, starting at a position derived
/// from `probeSalt` so repeated wakes spread over a large class. As in
/// tarwin-sched's own scalable wake selection, idle pull and periodic balance
/// repair what a bounded sample cannot see; the work of one wake never grows
/// with the CPUs of a big class.
// Invariant: The slice length plus `boardSlotStart` is checked against the
// board before any board query. Every member value is checked against
// `offers` before its offer is read. Loops are bounded by the two caller
// limits or by the class slice when the limit is larger.
@_semantics("tarwin.context.any")
public func selectEnergyClassMemberOnBoard(
  memberCPUs: UnsafeBufferPointer<UInt16>, boardSlotStart: Int,
  board: SchedulerPlacementBoard,
  offers: UnsafeBufferPointer<CpuOffer>,
  requiredFeatures: UInt64, job: UInt64, qos: UInt8, demandPpb: UInt32,
  haveEfficiencyCores: Bool,
  unloadedProbeLimit: Int, loadedSampleLimit: Int, probeSalt: UInt64
) -> EnergyClassMemberSelection {
  let count = memberCPUs.count
  guard job != 0, demandPpb <= 1_000_000_000,
    (SchedClass.background...SchedClass.deadline).contains(qos),
    count != 0, boardSlotStart >= 0, boardSlotStart < board.cpuCount,
    count <= board.cpuCount - boardSlotStart,
    unloadedProbeLimit > 0, loadedSampleLimit > 0
  else { return .invalidConfiguration }

  let end = boardSlotStart + count
  var malformed = false
  var probes = 0
  var from = boardSlotStart
  while probes < unloadedProbeLimit,
    let slot = board.firstUnloadedOnline(from: from, below: end)
  {
    let memberIndex = slot - boardSlotStart
    guard memberIndex >= 0, memberIndex < count else { break }
    let cpu = unsafe Int(memberCPUs[memberIndex])
    guard cpu >= 0, cpu < offers.count else {
      malformed = true
      probes += 1
      from = slot + 1
      continue
    }
    let offer = unsafe offers[cpu]
    // Demand remains class-level: the exact class evaluation has already
    // ranked this class's shared operating states, and the dynamic member
    // filter must not turn the over-demand greatest-capacity fallback into
    // a machine with no CPU.
    if cpuEligible(offer, requiredFeatures, job, qos, 0, haveEfficiencyCores) {
      return .selected(cpu: cpu, unloaded: true)
    }
    probes += 1
    from = slot + 1
  }

  let samples = min(count, loadedSampleLimit)
  let offset = count <= loadedSampleLimit
    ? 0
    : Int((probeSalt &* 0x9E37_79B9_7F4A_7C15) % UInt64(count))
  var best: Int?
  var scanned = 0
  while scanned < samples {
    let memberIndex = (offset + scanned) % count
    scanned += 1
    let cpu = unsafe Int(memberCPUs[memberIndex])
    guard cpu >= 0, cpu < offers.count else {
      malformed = true
      continue
    }
    let offer = unsafe offers[cpu]
    guard cpuEligible(offer, requiredFeatures, job, qos, 0, haveEfficiencyCores)
    else { continue }
    if let old = best {
      let oldOffer = unsafe offers[old]
      if offer.load < oldOffer.load || (offer.load == oldOffer.load && cpu < old) {
        best = cpu
      }
    } else {
      best = cpu
    }
  }
  if let best { return .selected(cpu: best, unloaded: false) }
  return malformed ? .invalidConfiguration : .noEligibleCPU
}
