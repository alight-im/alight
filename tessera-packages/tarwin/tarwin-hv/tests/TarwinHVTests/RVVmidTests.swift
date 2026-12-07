import KCore
import Testing

@testable import TarwinHV

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

/// Pinned storage for the non-copying rv64 VMID allocator and leases under
/// test. The allocator and leases model machine-owned objects, so storage is
/// stable for the fixture's whole life rather than moved with test values.
final class RVVmidMachine {
  let bits: UnsafeMutableBufferPointer<UInt64>
  let processors: UnsafeMutablePointer<ContextIDProcessorState>
  let leases: UnsafeMutablePointer<RVVmidLease>
  let allocator: UnsafeMutablePointer<RVVmidAllocator>
  let leaseCount: Int
  private var initialized = false

  init?(cpus: Int, vmidBits: UInt8, leases leaseCount: Int) {
    guard let words = RVVmidAllocator.bitmapWords(vmidBits: vmidBits) else { return nil }
    bits = .allocate(capacity: words)
    processors = .allocate(capacity: max(cpus, 1))
    for cpu in 0..<max(cpus, 1) { (processors + cpu).initialize(to: ContextIDProcessorState()) }
    leases = .allocate(capacity: max(leaseCount, 1))
    for index in 0..<max(leaseCount, 1) { (leases + index).initialize(to: RVVmidLease()) }
    allocator = .allocate(capacity: 1)
    self.leaseCount = leaseCount
    guard
      let allocator = RVVmidAllocator(
        bits: bits, processors: processors, processorCount: cpus, vmidBits: vmidBits)
    else { return nil }
    self.allocator.initialize(to: allocator)
    initialized = true
  }

  deinit {
    if initialized { allocator.deinitialize(count: 1) }
    allocator.deallocate()
    leases.deallocate()
    processors.deallocate()
    bits.deallocate()
  }

  func assign(_ lease: Int, on cpu: Int) -> RVVmidAssignment {
    allocator.pointee.assign(leases[lease], cpu: cpu, pause: {})
  }
}

@Test func rvVmidAllocatorUsesUniformEvidenceWidthAndNeverHandsOutZero() throws {
  #expect(RVVmidAllocator.capacity(vmidBits: 0) == nil)
  #expect(RVVmidAllocator.capacity(vmidBits: 15) == nil)
  #expect(RVVmidMachine(cpus: 2, vmidBits: 1, leases: 1) == nil)
  let machine = try #require(RVVmidMachine(cpus: 2, vmidBits: 4, leases: 2))
  #expect(machine.leaseCount == 2)
  #expect(machine.allocator.pointee.currentGeneration() == 1)
  #expect(machine.leases[0].assigned() == nil)
  let first = machine.assign(0, on: 0)
  let second = machine.assign(1, on: 1)
  #expect(first.vmid != 0 && second.vmid != 0 && first.vmid != second.vmid)
  #expect(first.generation == 1 && second.generation == 1)
  #expect(machine.leases[0].assigned()?.vmid == first.vmid)
  #expect(machine.leases[1].assigned()?.vmid == second.vmid)
}

@Test func rvVmidMachineWidthIsTheIntersectionAndAdmissionNeedsWrapHeadroom() {
  #expect(RVVmidAllocator.machineWidth(widths: [UInt8]()) == nil)
  #expect(RVVmidAllocator.machineWidth(widths: [0, 4]) == nil)
  #expect(RVVmidAllocator.machineWidth(widths: [4, 15]) == nil)
  #expect(RVVmidAllocator.machineWidth(widths: [7, 4, 6]) == 4)

  // One-bit hardware has only identifier one after zero is reserved. Two
  // harts can therefore never satisfy the generation-reservation proof even
  // though every individual width value is architecturally valid.
  #expect(RVVmidAllocator.admittedWidth(widths: [1, 1], hartCount: 1) == 1)
  #expect(RVVmidAllocator.admittedWidth(widths: [1, 1], hartCount: 2) == nil)
  #expect(RVVmidAllocator.admittedWidth(widths: [7, 4], hartCount: 0) == nil)
  #expect(RVVmidAllocator.admittedWidth(widths: [7, 4], hartCount: 14) == 4)
  #expect(RVVmidAllocator.admittedWidth(widths: [7, 4], hartCount: 15) == nil)
}

@Test func rvVmidSurvivesMigrationWithinItsGeneration() throws {
  let machine = try #require(RVVmidMachine(cpus: 3, vmidBits: 4, leases: 1))
  let first = machine.assign(0, on: 0)
  for cpu in [1, 2, 0, 1] {
    let again = machine.assign(0, on: cpu)
    #expect(again.vmid == first.vmid)
    #expect(again.generation == first.generation)
    #expect(!again.flushLocal)
  }
}

@Test func rvVmidGenerationWrapFlushesBeforeReuseAndNeverDisplacesActiveVmids() throws {
  // Identifiers 1...15, two harts. Make lease 0 active on hart 0 and lease 1
  // active on hart 1 after the rest of the space has been handed out.
  let machine = try #require(RVVmidMachine(cpus: 2, vmidBits: 4, leases: 18))
  _ = machine.assign(0, on: 0)
  _ = machine.assign(1, on: 1)
  for lease in 2..<15 { _ = machine.assign(lease, on: 0) }
  let active0 = machine.assign(0, on: 0)
  let active1 = machine.assign(1, on: 1)
  #expect(active0.vmid != active1.vmid)

  let wrapped = machine.assign(15, on: 0)
  #expect(wrapped.generation == 2)
  #expect(wrapped.flushLocal)
  #expect(wrapped.vmid != active0.vmid && wrapped.vmid != active1.vmid)

  // Hart 1 kept lease 1's running identifier across the generation boundary;
  // its first new-generation install owes exactly one local invalidation.
  let kept = machine.assign(1, on: 1)
  #expect(kept.vmid == active1.vmid && kept.generation == 2 && kept.flushLocal)
  machine.allocator.pointee.localFlushDone(cpu: 1)
  let afterFlush = machine.assign(1, on: 1)
  #expect(afterFlush.vmid == kept.vmid && !afterFlush.flushLocal)

  // A sleeping VM whose old identifier was reissued receives a different
  // identifier in the new generation rather than sharing the new owner's tag.
  let renewed = machine.assign(2, on: 0)
  #expect(renewed.generation == 2)
  #expect(renewed.vmid != wrapped.vmid && renewed.vmid != active0.vmid && renewed.vmid != active1.vmid)
}

private func rvVmidNanoseconds() -> UInt64 {
  var time = timespec()
  clock_gettime(CLOCK_THREAD_CPUTIME_ID, &time)
  return UInt64(time.tv_sec) &* 1_000_000_000 &+ UInt64(time.tv_nsec)
}

/// A VMID install in a live generation must remain a fixed compare/publish
/// operation: its cost may not grow with the number of migrations or entries
/// already performed. Generation transitions are deliberately outside this
/// loop because they are the rare bounded scan the allocator documents.
@Test func rvVmidMigrationCostDoesNotGrowWithinAGeneration() throws {
  let machine = try #require(RVVmidMachine(cpus: 2, vmidBits: 4, leases: 1))
  let iterations = 5_000
  let batch = 500
  var batchTimes: [UInt64] = []
  var checksum: UInt64 = 0
  var start = rvVmidNanoseconds()

  for iteration in 0..<iterations {
    let assignment = machine.assign(0, on: iteration & 1)
    checksum &+= UInt64(assignment.vmid) &+ assignment.generation
    if assignment.flushLocal { checksum &+= 0x100 }
    if (iteration + 1) % batch == 0 {
      let end = rvVmidNanoseconds()
      batchTimes.append(end - start)
      start = end
    }
  }

  #expect(checksum != 0)
  let halves = batchTimes.count / 2
  let early = batchTimes[..<halves].sorted()[halves / 2]
  let late = batchTimes[halves...].sorted()[halves / 2]
  print("rv64 VMID migration batch times (ns per \(batch)): \(batchTimes)")
  #expect(late <= max(early * 3, 250_000))
}
