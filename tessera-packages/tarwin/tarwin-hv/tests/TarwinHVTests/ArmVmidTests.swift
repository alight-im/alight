import KCore
import Testing

@testable import TarwinHV

/// Pinned storage for the non-copying allocator and leases under test.
final class VmidMachine {
  let bits: UnsafeMutableBufferPointer<UInt64>
  let processors: UnsafeMutablePointer<ContextIDProcessorState>
  let leases: UnsafeMutablePointer<ArmVmidLease>
  let allocator: UnsafeMutablePointer<ArmVmidAllocator>
  let leaseCount: Int
  private var initialized = false

  init?(cpus: Int, wideVMIDs: Bool, leases leaseCount: Int) {
    bits = .allocate(capacity: ArmVmidAllocator.bitmapWords(wideVMIDs: wideVMIDs))
    processors = .allocate(capacity: max(cpus, 1))
    for cpu in 0..<max(cpus, 1) { (processors + cpu).initialize(to: ContextIDProcessorState()) }
    leases = .allocate(capacity: max(leaseCount, 1))
    for index in 0..<max(leaseCount, 1) { (leases + index).initialize(to: ArmVmidLease()) }
    allocator = .allocate(capacity: 1)
    self.leaseCount = leaseCount
    guard
      let allocator = ArmVmidAllocator(
        bits: bits, processors: processors, processorCount: cpus, wideVMIDs: wideVMIDs)
    else { return nil }
    self.allocator.initialize(to: allocator)
    initialized = true
  }

  deinit {
    // Like the kcore allocator test storage, the lease/processor elements are
    // destructor-free pinned state; only the allocator value itself is ended.
    if initialized { allocator.deinitialize(count: 1) }
    allocator.deallocate()
    leases.deallocate()
    processors.deallocate()
    bits.deallocate()
  }

  func assign(_ lease: Int, on cpu: Int) -> ArmVmidAssignment {
    allocator.pointee.assign(leases[lease], cpu: cpu, pause: {})
  }
}

@Test func armVmidAllocatorUsesEvidenceWidthAndNeverHandsOutZero() throws {
  #expect(VmidMachine(cpus: 255, wideVMIDs: false, leases: 1) == nil)
  let machine = try #require(VmidMachine(cpus: 2, wideVMIDs: false, leases: 2))
  #expect(machine.leaseCount == 2)
  #expect(machine.allocator.pointee.currentGeneration() == 1)
  #expect(machine.leases[0].assigned() == nil)
  let first = machine.assign(0, on: 0)
  let second = machine.assign(1, on: 1)
  #expect(first.vmid != 0 && second.vmid != 0 && first.vmid != second.vmid)
  #expect(first.generation == 1 && second.generation == 1)
  #expect(machine.leases[0].assigned()?.vmid == first.vmid)
  #expect(ArmVmidAllocator.bitmapWords(wideVMIDs: true) > ArmVmidAllocator.bitmapWords(wideVMIDs: false))
}

@Test func armVmidSurvivesMigrationWithinItsGeneration() throws {
  let machine = try #require(VmidMachine(cpus: 3, wideVMIDs: false, leases: 1))
  let first = machine.assign(0, on: 0)
  for cpu in [1, 2, 0, 1] {
    let again = machine.assign(0, on: cpu)
    #expect(again.vmid == first.vmid)
    #expect(again.generation == first.generation)
    #expect(!again.flushLocal)
  }
}

@Test func armVmidGenerationWrapFlushesBeforeReuseAndNeverDisplacesActiveVmids() throws {
  // Identifiers 1...255, two CPUs. Make lease 0 active on CPU 0 and lease 1
  // active on CPU 1 after the rest of the space has been handed out.
  let machine = try #require(VmidMachine(cpus: 2, wideVMIDs: false, leases: 258))
  _ = machine.assign(0, on: 0)
  _ = machine.assign(1, on: 1)
  for lease in 2..<255 { _ = machine.assign(lease, on: 0) }
  let active0 = machine.assign(0, on: 0)
  let active1 = machine.assign(1, on: 1)
  #expect(active0.vmid == 1 && active1.vmid == 2)

  let wrapped = machine.assign(255, on: 0)
  #expect(wrapped.generation == 2)
  #expect(wrapped.flushLocal)
  #expect(wrapped.vmid != active0.vmid && wrapped.vmid != active1.vmid)
  #expect(wrapped.vmid == 3)

  // CPU 1 kept lease 1's running identifier across the generation boundary;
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
