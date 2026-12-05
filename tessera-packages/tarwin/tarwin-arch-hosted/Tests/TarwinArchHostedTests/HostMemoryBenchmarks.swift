#if os(macOS)
import Darwin
import TarwinArchHosted
import XCTest

/// Benchmarks the central memory-entry path with unrelated entries and
/// mappings already present. Mach maintains indexed VM state, so this cost
/// must stay flat rather than scan the task's existing memory.
final class HostMemoryBenchmarks: XCTestCase {
  private var page: UInt64 {
    let value = sysconf(Int32(_SC_PAGESIZE))
    XCTAssertGreaterThan(value, 0)
    return UInt64(value)
  }

  private func nanosPerOperation(_ iterations: Int, _ body: () throws -> Void) rethrows -> Double {
    let clock = HostClock()
    var best = Double.infinity
    for _ in 0..<5 {
      let start = clock.monotonicNanos()
      for _ in 0..<iterations { try body() }
      best = min(best, Double(clock.monotonicNanos() - start) / Double(iterations))
    }
    return best
  }

  private func makeExistingMappings(_ count: Int) throws -> (entries: [mach_port_t], addresses: [mach_vm_address_t]) {
    var entries: [mach_port_t] = []
    var addresses: [mach_vm_address_t] = []
    for _ in 0..<count {
      var size = mach_vm_size_t(page)
      var entry: mach_port_t = 0
      guard mach_make_memory_entry_64(mach_task_self_, &size, 0,
        MAP_MEM_NAMED_CREATE | VM_PROT_READ | VM_PROT_WRITE, &entry, 0) == KERN_SUCCESS else {
        throw HostError("benchmark memory entry", code: KERN_FAILURE)
      }
      var address: mach_vm_address_t = 0
      guard mach_vm_map(mach_task_self_, &address, mach_vm_size_t(page), 0, VM_FLAGS_ANYWHERE,
        entry, 0, 0, VM_PROT_READ | VM_PROT_WRITE, VM_PROT_READ | VM_PROT_WRITE, VM_INHERIT_NONE)
        == KERN_SUCCESS else {
        _ = mach_port_deallocate(mach_task_self_, entry)
        throw HostError("benchmark memory map", code: KERN_FAILURE)
      }
      entries.append(entry)
      addresses.append(address)
    }
    return (entries, addresses)
  }

  private func releaseExistingMappings(_ existing: (entries: [mach_port_t], addresses: [mach_vm_address_t])) {
    for address in existing.addresses {
      _ = mach_vm_deallocate(mach_task_self_, address, mach_vm_size_t(page))
    }
    for entry in existing.entries {
      _ = mach_port_deallocate(mach_task_self_, entry)
    }
  }

  func testMemoryEntryLifecycleDoesNotGrowWithExistingMappings() throws {
    func measure(existingCount: Int) throws -> Double {
      let existing = try makeExistingMappings(existingCount)
      defer { releaseExistingMappings(existing) }
      return try nanosPerOperation(100) {
        let memory = try HostMemory.anonymous(bytes: page)
        let subentry = try memory.subentry(maximumAccess: [.read, .write])
        let clone = try subentry.clone()
        let mapping = try clone.map()
        try mapping.protect([.read])
        try mapping.protect([.read, .write])
      }
    }
    let small = try measure(existingCount: 8)
    let large = try measure(existingCount: 256)
    print("benchmark memory entry subentry+clone+map+protect+unmap: small \(Int(small)) ns/op, large \(Int(large)) ns/op")
    XCTAssertLessThan(large, small * 8 + 10_000, "memory entry lifecycle grows with existing mappings")
  }

  #if arch(arm64)
  func testSealedImageCreationDoesNotGrowWithExistingMappings() throws {
    let input = UnsafeMutableRawBufferPointer.allocate(byteCount: 8, alignment: 16)
    defer { input.deallocate() }
    for (index, byte) in [UInt8(0x40), 0x05, 0x80, 0xd2, 0xc0, 0x03, 0x5f, 0xd6].enumerated() {
      input[index] = byte
    }
    func measure(existingCount: Int) throws -> Double {
      let existing = try makeExistingMappings(existingCount)
      defer { releaseExistingMappings(existing) }
      return try nanosPerOperation(50) {
        let image = try HostMemory.sealedImage(contents: UnsafeRawBufferPointer(input))
        _ = try image.map(access: [.read, .execute])
      }
    }
    let small = try measure(existingCount: 8)
    let large = try measure(existingCount: 256)
    print("benchmark sealed image create+map+unmap: small \(Int(small)) ns/op, large \(Int(large)) ns/op")
    XCTAssertLessThan(large, small * 8 + 20_000, "sealed image creation grows with existing mappings")
  }
  #endif
}
#endif
