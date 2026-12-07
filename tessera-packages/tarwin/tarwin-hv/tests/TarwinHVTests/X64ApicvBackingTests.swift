import Testing

@testable import TarwinHV

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

private func apicvTestNanoseconds() -> UInt64 {
  var time = timespec()
  clock_gettime(CLOCK_THREAD_CPUTIME_ID, &time)
  return UInt64(time.tv_sec) &* 1_000_000_000 &+ UInt64(time.tv_nsec)
}

private func readMachine32(_ memory: UnsafeMutableRawPointer, page: UInt64) -> (UInt64, Int) -> UInt64? {
  { physical, width in
    guard width == 4, physical >= page, physical + 4 <= page + 4096 else { return nil }
    var value: UInt64 = 0
    for index in 0..<4 {
      value |= UInt64(memory.load(fromByteOffset: Int(physical - page) + index, as: UInt8.self))
        << UInt64(8 * index)
    }
    return value
  }
}

private func writeMachine32(_ memory: UnsafeMutableRawPointer, page: UInt64) -> (UInt64, Int, UInt64) -> Bool {
  { physical, width, value in
    guard width == 4, physical >= page, physical + 4 <= page + 4096, value >> 32 == 0
    else { return false }
    for index in 0..<4 {
      memory.storeBytes(
        of: UInt8(truncatingIfNeeded: value >> UInt64(8 * index)),
        toByteOffset: Int(physical - page) + index, as: UInt8.self)
    }
    return true
  }
}

@Test func apicvBackingMapRejectsAliasingAndAcceptsDistinctMachineMemory() throws {
  let pages: [UInt64] = [0x10000, 0x11000]
  var descriptors: [UInt64] = [0x1f000, 0x1f040]
  let accepted = pages.withUnsafeBufferPointer { pageBuffer in
    descriptors.withUnsafeBufferPointer { descriptorBuffer in
      X64ApicvBackingMap(
        pages: pageBuffer, descriptors: descriptorBuffer, apicAccessPage: 0x1e000)
    }
  }
  let map = try #require(accepted)
  #expect(map.page(1) == 0x11000 && map.descriptor(0) == 0x1f000)

  descriptors[0] = 0x10040  // inside CPU 0's virtual-APIC page
  let rejected = pages.withUnsafeBufferPointer { pageBuffer in
    descriptors.withUnsafeBufferPointer { descriptorBuffer in
      X64ApicvBackingMap(
        pages: pageBuffer, descriptors: descriptorBuffer, apicAccessPage: 0x1e000)
    }
  }
  #expect(rejected == nil)
}

@Test func apicvBackingPublishesAndImportsArchitecturalBitmaps() throws {
  let page: UInt64 = 0x20000
  let memory = UnsafeMutableRawPointer.allocate(byteCount: 4096, alignment: 4096)
  memory.initializeMemory(as: UInt8.self, repeating: 0, count: 4096)
  defer { memory.deallocate() }

  var state = X64ApicState()
  state.words[4] = 0x1ff
  state.words[20] = UInt64(1) << 0x24
  state.words[24] = UInt64(1) << 0x30
  let write = writeMachine32(memory, page: page)
  #expect(X64ApicvBacking.publish(state: state, page: page, apicIdentifier: 0, write))

  let read = readMachine32(memory, page: page)
  let requested = try #require(X64ApicvBacking.interruptRequests(page: page, read))
  let inService = try #require(X64ApicvBacking.interruptsInService(page: page, read))
  #expect(requested.a & (UInt64(1) << 0x24) != 0)
  #expect(inService.a & (UInt64(1) << 0x30) != 0)

  var apic = try #require(X64LocalApicRegisters(identifier: 0, bootProcessor: true))
  let enabled = apic.writePage(offset: 0xf0, value: 0x1ff)
  #expect(enabled != nil)
  let acceptedInterrupt = apic.accept(vector: 0x24, levelTriggered: false)
  #expect(acceptedInterrupt)
  // Hardware consumed the request and put it in service; synchronization
  // moves the software bit exactly once rather than raising a second edge.
  var hardwareRequested = VectorSet()
  var hardwareService = VectorSet()
  hardwareService.change(0x24, true)
  let synchronized = apic.synchronizeBackedDelivery(
    requested: hardwareRequested, inService: hardwareService)
  #expect(synchronized)
  #expect(apic.pending.a & (UInt64(1) << 0x24) == 0)
  #expect(apic.inService.a & (UInt64(1) << 0x24) != 0)
  // A backing bitmap with exception vectors is corruption, not something to
  // trim silently into a software interrupt.
  hardwareRequested.change(3, true)
  let before = apic.capture()
  let corruptSynchronization = apic.synchronizeBackedDelivery(
    requested: hardwareRequested, inService: hardwareService)
  #expect(!corruptSynchronization)
  #expect(apic.capture() == before)
}

/// Publishing or importing APICv state is a fixed transfer of the
/// architectural register page and three 256-bit bitmaps. It must not cost
/// more as interrupt history grows: there is no log or scan of prior edges.
@Test func apicvBackingSynchronizationCostDoesNotGrowWithInterruptHistory() throws {
  let page: UInt64 = 0x20000
  let memory = UnsafeMutableRawPointer.allocate(byteCount: 4096, alignment: 4096)
  memory.initializeMemory(as: UInt8.self, repeating: 0, count: 4096)
  defer { memory.deallocate() }
  let read = readMachine32(memory, page: page)
  let write = writeMachine32(memory, page: page)

  var state = X64ApicState()
  state.words[4] = 0x1ff
  let iterations = 4_000
  let batch = 500
  var times: [UInt64] = []
  var failures = 0
  var checksum: UInt64 = 0
  var start = apicvTestNanoseconds()
  for iteration in 0..<iterations {
    // Rewrite a bounded but different interrupt history each time. The work
    // being measured remains the fixed architectural bitmap transfer, never
    // the number of iterations already performed.
    state.words[20] = UInt64(1) << UInt64(16 + iteration % 32)
    state.words[24] = UInt64(1) << UInt64(48 + iteration % 32)
    if !X64ApicvBacking.publish(state: state, page: page, apicIdentifier: 0, write) { failures += 1 }
    if X64ApicvBacking.interruptRequests(page: page, read) == nil { failures += 1 }
    if X64ApicvBacking.interruptsInService(page: page, read) == nil { failures += 1 }
    checksum &+= state.words[20] ^ state.words[24]
    if (iteration + 1) % batch == 0 {
      let end = apicvTestNanoseconds()
      times.append(end - start)
      start = end
    }
  }
  #expect(failures == 0 && checksum != 0)
  let halves = times.count / 2
  let early = times[..<halves].sorted()[halves / 2]
  let late = times[halves...].sorted()[halves / 2]
  print("APICv backing synchronization batch times (ns per \(batch)): \(times)")
  #expect(late <= max(early * 3, 250_000))
}
