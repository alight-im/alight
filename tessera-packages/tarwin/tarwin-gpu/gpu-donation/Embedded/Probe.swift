import TarwinGPUDonation
import TarwinSched
import TarwinSync
import TarwinWaitDonation

// Uses every entry of the fence donation table with a concrete scheduler,
// so the freestanding compile specializes them and checks the specialized
// code for allocation. `check-embedded.sh` compiles this; it is not part of
// the package.

struct ProbeScheduler: DonationScheduler {
  let classes: UnsafeMutablePointer<UInt8>
  let lent: UnsafeMutablePointer<UInt8>
  // Invariant: Both cells are the caller's pinned storage.
  func baseClass(of thread: UInt64) -> UInt8? { thread == 0 ? nil : unsafe classes.pointee }
  // Invariant: As above.
  func lend(_ thread: UInt64, class inherited: UInt8?) { unsafe lent.pointee = inherited ?? 0 }
}

// Invariant: Every pointer is the caller's pinned, initialized storage.
public func probe(
  state: UnsafeMutablePointer<FenceDonationState>,
  entries: UnsafeMutablePointer<FenceDonationEntry>,
  groups: UnsafeMutablePointer<FenceDonationGroup>,
  workers: UnsafeMutablePointer<FenceDonationWorker>,
  indexes: UnsafeMutablePointer<Int>,
  graphState: UnsafeMutablePointer<WaitDonationState>,
  edges: UnsafeMutablePointer<WaitPropagationSlot>,
  threads: UnsafeMutablePointer<UInt64>,
  cells: UnsafeMutablePointer<UInt8>
) -> UInt8 {
  guard
    let fences = unsafe FenceDonation(
      state: state,
      entries: UnsafeMutableBufferPointer(start: entries, count: 8),
      groups: UnsafeMutableBufferPointer(start: groups, count: 8),
      workers: UnsafeMutableBufferPointer(start: workers, count: 8),
      entryIndex: UnsafeMutableBufferPointer(start: indexes, count: 8),
      groupIndex: UnsafeMutableBufferPointer(start: indexes + 8, count: 8),
      workerIndex: UnsafeMutableBufferPointer(start: indexes + 16, count: 8)),
    let graph = unsafe WaitDonation(
      state: graphState,
      edges: UnsafeMutableBufferPointer(start: edges, count: 8),
      waiterIndex: UnsafeMutableBufferPointer(start: indexes + 24, count: 8),
      ownerIndex: UnsafeMutableBufferPointer(start: indexes + 32, count: 8),
      threads: UnsafeMutableBufferPointer(start: threads, count: 8))
  else { return 0 }
  let scheduler = unsafe ProbeScheduler(classes: cells, lent: cells + 1)
  _ = fences.addWorker(thread: 1, group: 7, graph: graph, scheduler: scheduler)
  fences.donate(fence: 9, group: 7, priority: 5, graph: graph, scheduler: scheduler)
  let floor = fences.floor(of: 1)
  fences.lending(scheduler).lend(1, class: nil)
  fences.donate(fence: 9, group: 7, priority: 0, graph: graph, scheduler: scheduler)
  fences.removeWorker(thread: 1, graph: graph, scheduler: scheduler)
  fences.removeGroup(7, graph: graph, scheduler: scheduler)
  return floor &+ UInt8(truncatingIfNeeded: fences.dropped)
}
