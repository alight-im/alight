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
    let headerBytes = MemoryLayout<mach_msg_header_t>.size
    let bodyBytes = MemoryLayout<mach_msg_body_t>.size
    let descriptorBytes = MemoryLayout<mach_msg_port_descriptor_t>.size
    let messageBytes = headerBytes + bodyBytes + descriptorBytes
    var outgoing = [UInt64](repeating: 0, count: 16)
    let sent = outgoing.withUnsafeMutableBytes { packet -> kern_return_t in
      packet.storeBytes(of: UInt32(1), toByteOffset: headerBytes, as: UInt32.self)
      let descriptor = mach_msg_port_descriptor_t(
        name: memory.rawName, pad1: 0, pad2: 0,
        disposition: UInt32(MACH_MSG_TYPE_COPY_SEND), type: UInt32(MACH_MSG_PORT_DESCRIPTOR))
      packet.storeBytes(of: descriptor, toByteOffset: headerBytes + bodyBytes,
        as: mach_msg_port_descriptor_t.self)
      let header = packet.baseAddress!.assumingMemoryBound(to: mach_msg_header_t.self)
      header.pointee = mach_msg_header_t(
        msgh_bits: UInt32(MACH_MSG_TYPE_COPY_SEND) | MACH_MSGH_BITS_COMPLEX,
        msgh_size: UInt32(messageBytes), msgh_remote_port: send.rawName,
        msgh_local_port: 0, msgh_voucher_port: 0, msgh_id: 0x4d45)
      return mach_msg(header, MACH_SEND_MSG, header.pointee.msgh_size, 0, 0, 0, 0)
    }
    XCTAssertEqual(sent, KERN_SUCCESS)

    var incoming = [UInt64](repeating: 0, count: 16)
    let receivedName = incoming.withUnsafeMutableBytes { packet -> mach_port_t in
      let header = packet.baseAddress!.assumingMemoryBound(to: mach_msg_header_t.self)
      let result = mach_msg(header, MACH_RCV_MSG | MACH_RCV_TIMEOUT,
        0, UInt32(packet.count), receive.rawName, 1_000, 0)
      XCTAssertEqual(result, KERN_SUCCESS)
      XCTAssertEqual(header.pointee.msgh_id, 0x4d45)
      let descriptor = UnsafeRawBufferPointer(packet).loadUnaligned(
        fromByteOffset: headerBytes + bodyBytes, as: mach_msg_port_descriptor_t.self)
      XCTAssertEqual(UInt32(descriptor.type), UInt32(MACH_MSG_PORT_DESCRIPTOR))
      XCTAssertEqual(UInt32(descriptor.disposition), UInt32(MACH_MSG_TYPE_PORT_SEND))
      XCTAssertNotEqual(descriptor.name, 0)
      return descriptor.name
    }
    let transferred = try HostMemory(adoptingEntry: receivedName,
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
    XCTAssertThrowsError(try { _ = try HostMemory.anonymous(bytes: page + 1) }())
    let memory = try HostMemory.anonymous(bytes: page)
    XCTAssertThrowsError(try { _ = try memory.map(offset: page, bytes: page) }())
    XCTAssertThrowsError(try { _ = try memory.map(offset: 1, bytes: page - 1) }())
    XCTAssertThrowsError(try { _ = try HostMemory.capture(address: 1, bytes: page,
      access: [.read, .write], mode: .shared) }())
    XCTAssertThrowsError(try { _ = try HostMemory.anonymous(bytes: page,
      maximumAccess: [.read, .write, .execute]) }())
    XCTAssertThrowsError(try { _ = try memory.map(access: HostMemoryAccess(rawValue: 8)) }())
    XCTAssertThrowsError(try { _ = try HostMemory(adoptingEntry: 0, bytes: page,
      maximumAccess: [.read, .write]) }())
  }
}
#endif
