#if os(macOS)
import Darwin
import TarwinArchHosted
import XCTest

final class HostMemoryTests: XCTestCase {
  private var page: UInt64 {
    let value = sysconf(Int32(_SC_PAGESIZE))
    XCTAssertGreaterThan(value, 0)
    return UInt64(value)
  }

  func testAnonymousMemoryRoundsAPartialPageUp() throws {
    let memory = try HostMemory.anonymous(bytes: page - 1)
    XCTAssertEqual(memory.bytes, page)
  }

  func testAnonymousMemoryPaddingIsZeroedAndMapped() throws {
    let memory = try HostMemory.anonymous(bytes: page + 1)
    let padding = try memory.map(offset: page, access: [.read])
    XCTAssertEqual(padding.buffer[0], 0)
  }

  func testAnonymousMemoryIsSharedBetweenMappings() throws {
    let memory = try HostMemory.anonymous(bytes: page * 2)
    let writable = try memory.map()
    let readable = try memory.map(access: [.read])
    writable.buffer[0] = 42
    writable.buffer[Int(page)] = 43
    XCTAssertEqual(readable.buffer[0], 42)
    XCTAssertEqual(readable.buffer[Int(page)], 43)
  }

  func testCopyMappingDoesNotWriteThroughToTheSharedObject() throws {
    let memory = try HostMemory.anonymous(bytes: page)
    let shared = try memory.map()
    let copy = try memory.map(copy: true)
    shared.buffer[0] = 10
    copy.buffer[0] = 20
    XCTAssertEqual(shared.buffer[0], 10)
    copy.buffer[0] = 30
    XCTAssertEqual(shared.buffer[0], 10)
  }

  func testPurgeableMemoryDiscardsItsContentsWhenEmptied() throws {
    let memory = try HostMemory.anonymous(bytes: page, purgeable: true)
    let mapping = try memory.map()
    let observer = try memory.map(access: [.read])
    mapping.buffer[0] = 0x5a
    XCTAssertEqual(try mapping.purgeState(), .nonvolatile)
    XCTAssertEqual(try mapping.setPurgeState(.volatile), .nonvolatile)
    XCTAssertEqual(try observer.purgeState(), .volatile)
    XCTAssertThrowsError(try observer.setPurgeState(.empty))
    XCTAssertEqual(try mapping.purgeState(), .volatile)
    XCTAssertEqual(try mapping.setPurgeState(.empty), .volatile)
    XCTAssertEqual(mapping.buffer[0], 0)
    XCTAssertEqual(try mapping.purgeState(), .empty)
    XCTAssertEqual(try mapping.setPurgeState(.nonvolatile), .empty)
  }

  func testNonPurgeableMemoryRefusesPurgeControl() throws {
    let memory = try HostMemory.anonymous(bytes: page)
    let mapping = try memory.map()
    XCTAssertThrowsError(try mapping.purgeState())
  }

  func testMaximumAccessRefusesAWritableMappingOfReadOnlyMemory() throws {
    let memory = try HostMemory.anonymous(bytes: page, maximumAccess: [.read])
    _ = try memory.map(access: [.read])
    XCTAssertThrowsError(try { _ = try memory.map(access: [.read, .write]) }()) { error in
      XCTAssertTrue(error is HostError)
    }
  }

  func testProtectionCanBeRemovedAndRestoredWithinTheMaximum() throws {
    let memory = try HostMemory.anonymous(bytes: page)
    let mapping = try memory.map()
    mapping.buffer[0] = 61
    try mapping.protect([])
    try mapping.protect([.read, .write])
    mapping.buffer[0] = 62
    XCTAssertEqual(mapping.buffer[0], 62)
  }

  func testSubentrySharesOnlyItsRangeAndRestrictsAccess() throws {
    let memory = try HostMemory.anonymous(bytes: page * 2)
    let subentry = try memory.subentry(offset: page, bytes: page, maximumAccess: [.read])
    let parent = try memory.map()
    let child = try subentry.map(access: [.read])
    parent.buffer[0] = 20
    parent.buffer[Int(page) + 1] = 21
    XCTAssertEqual(child.buffer[1], 21)
    XCTAssertThrowsError(try { _ = try subentry.map(access: [.read, .write]) }())
    XCTAssertThrowsError(try { _ = try memory.subentry(offset: page,
      bytes: page, maximumAccess: [.read, .write, .execute]) }())
  }


  func testMemoryEntryTransfersThroughAMachMessage() throws {
    let memory = try HostMemory.anonymous(bytes: page)
    let local = try memory.map()
    local.buffer[0] = 88
    let receive = try HostPort.receive()
    let send = try receive.makeSend()
    try [UInt8]().withUnsafeBytes {
      try HostMachTransport.sendComplex(payload: $0, id: 0x4d45, to: send,
        portDescriptors: [HostMachPortDescriptor.copyingSend(memory: memory)])
    }

    let message = try HostMachTransport.receiveComplex(on: receive,
      maximumPayloadBytes: 0, maximumPortDescriptors: 1, timeoutMilliseconds: 1_000)
    XCTAssertEqual(message.id, 0x4d45)
    XCTAssertEqual(message.ports.count, 1)
    let transferred = try message.ports[0].adoptMemoryEntry(
      bytes: page, maximumAccess: [.read, .write])
    let remote = try transferred.map(access: [.read])
    XCTAssertEqual(remote.buffer[0], 88)
  }

  func testCloneIndependentlyOwnsTheSameMemoryObject() throws {
    let memory = try HostMemory.anonymous(bytes: page)
    let clone = try memory.clone()
    let first = try memory.map()
    let second = try clone.map()
    first.buffer[0] = 77
    XCTAssertEqual(second.buffer[0], 77)
  }

  func testCapturedSharedMemoryOutlivesTheSourceMapping() throws {
    var source: mach_vm_address_t = 0
    XCTAssertEqual(mach_vm_allocate(mach_task_self_, &source, mach_vm_size_t(page), VM_FLAGS_ANYWHERE), KERN_SUCCESS)
    let bytes = UnsafeMutableRawBufferPointer(
      start: UnsafeMutableRawPointer(bitPattern: UInt(source)), count: Int(page))
    bytes[0] = 99
    let memory = try HostMemory.capture(address: source, bytes: page,
      access: [.read, .write], mode: .shared)
    XCTAssertEqual(mach_vm_deallocate(mach_task_self_, source, mach_vm_size_t(page)), KERN_SUCCESS)
    let mapped = try memory.map(access: [.read])
    XCTAssertEqual(mapped.buffer[0], 99)
  }

  func testCopyCaptureIsASnapshotWhenTheSourceIsWritten() throws {
    var source: mach_vm_address_t = 0
    XCTAssertEqual(mach_vm_allocate(mach_task_self_, &source, mach_vm_size_t(page), VM_FLAGS_ANYWHERE), KERN_SUCCESS)
    defer { _ = mach_vm_deallocate(mach_task_self_, source, mach_vm_size_t(page)) }
    let bytes = UnsafeMutableRawBufferPointer(
      start: UnsafeMutableRawPointer(bitPattern: UInt(source)), count: Int(page))
    bytes[0] = 11
    let memory = try HostMemory.capture(address: source, bytes: page,
      access: [.read, .write], mode: .copy)
    bytes[0] = 12
    let mapped = try memory.map(access: [.read])
    XCTAssertEqual(mapped.buffer[0], 11)
  }

  func testUnmapCanPreserveAReservationForAFixedReplacement() throws {
    var base: mach_vm_address_t = 0
    XCTAssertEqual(mach_vm_allocate(mach_task_self_, &base, mach_vm_size_t(page), VM_FLAGS_ANYWHERE), KERN_SUCCESS)
    XCTAssertEqual(mach_vm_deallocate(mach_task_self_, base, mach_vm_size_t(page)), KERN_SUCCESS)

    let memory = try HostMemory.anonymous(bytes: page)
    var first = try memory.map(placement: .fixed(address: base, overwrite: false))
    first.buffer[0] = 55
    try first.unmapPreservingReservation()

    XCTAssertThrowsError(try { _ = try memory.map(placement: .fixed(address: base, overwrite: false)) }())
    let replacement = try memory.map(placement: .fixed(address: base, overwrite: true))
    XCTAssertEqual(replacement.address, base)
    XCTAssertEqual(replacement.buffer[0], 55)
  }

  func testInvalidRangesAreRefusedBeforeTheKernelCall() throws {
    XCTAssertThrowsError(try { _ = try HostMemory.anonymous(bytes: 0) }())
    XCTAssertThrowsError(try { _ = try HostMemory.anonymous(bytes: UInt64.max) }())
    let memory = try HostMemory.anonymous(bytes: page)
    XCTAssertThrowsError(try { _ = try memory.map(offset: page, bytes: page) }())
    XCTAssertThrowsError(try { _ = try memory.map(offset: 1, bytes: page - 1) }())
    XCTAssertThrowsError(try { _ = try HostMemory.capture(address: 1, bytes: page,
      access: [.read, .write], mode: .shared) }())
    let endWrappingAddress = UInt64.max - page + 1
    XCTAssertThrowsError(try { _ = try HostMemory.capture(address: endWrappingAddress,
      bytes: page, access: [.read, .write], mode: .shared) }())
    XCTAssertThrowsError(try { _ = try memory.map(
      placement: .fixed(address: endWrappingAddress, overwrite: true)) }())
    XCTAssertThrowsError(try { _ = try HostMemory.anonymous(bytes: page,
      maximumAccess: [.read, .write, .execute]) }())
    XCTAssertThrowsError(try { _ = try memory.map(access: HostMemoryAccess(rawValue: 8)) }())
    XCTAssertThrowsError(try { _ = try HostMemory(adoptingEntry: 0, bytes: page,
      maximumAccess: [.read, .write]) }())
  }
}
#endif
