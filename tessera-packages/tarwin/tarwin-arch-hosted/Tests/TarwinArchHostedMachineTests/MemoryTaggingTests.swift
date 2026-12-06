import KCore
import XCTest

@testable import TarwinArchHostedMachine

/// Memory tagging (sections 13.11 and 14.3) on the hosted machine.
final class MemoryTaggingTests: XCTestCase {
  private let userBase: UInt = 0x4000_0000

  private func tagged(_ address: UInt64, _ tag: UInt8) -> UInt64 {
    HostedMemoryTag.pointer(address, tag: tag)!
  }

  /// A machine with `pages` tagged pages mapped read-write at `userBase`.
  private func fixture(
    pages: Int = 2, access: HostedUserAccess = [.read, .write, .tagged]
  ) throws -> (HostedMachine, HostedTaggedMemory, HostedAddressSpace) {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 2))
    let memory = try XCTUnwrap(HostedTaggedMemory(machine: machine, pageCount: pages))
    let space = HostedAddressSpace(machine: machine)
    XCTAssertTrue(space.map(userBase, host: memory.base, pageCount: pages, access: access))
    return (machine, memory, space)
  }

  func testSynchronousModeFaultsBeforeAMismatchingUserAccess() throws {
    let (machine, memory, space) = try fixture()
    defer { _ = space.unmap(userBase, pageCount: 2) }
    XCTAssertTrue(memory.setTags(5, at: 32, byteCount: 32))
    machine.run(cpu: 0) {
      machine.activate(space)
      machine.setUserTagChecking(.synchronous)
      let address = UInt64(userBase) + 32
      guard case .allowed(let target) = machine.userAccess(tagged(address, 5), byteCount: 8, .write)
      else { return XCTFail("matching tag refused") }
      target.storeBytes(of: 0x1234, as: UInt64.self)
      XCTAssertEqual(memory.base.load(fromByteOffset: 32, as: UInt64.self), 0x1234)

      let wrong = tagged(address, 6)
      XCTAssertEqual(machine.userAccess(wrong, byteCount: 8, .write), .fault(.tagCheck(address: wrong)))
      XCTAssertEqual(machine.userAccess(wrong, byteCount: 1, .read), .fault(.tagCheck(address: wrong)))
      XCTAssertEqual(
        machine.takeTagFault(),
        HostedTagFault(
          address: wrong, access: .read, pointerTag: 6, memoryTag: 5, origin: .user,
          synchronous: true))
      XCTAssertNil(machine.takeTagFault())
      XCTAssertFalse(machine.takeAsynchronousTagFault())
      XCTAssertEqual(machine.tagFaultCount, 2)
      // The exception a user tag fault raises goes to the process (section 11.4).
      XCTAssertEqual(
        hostedExceptionDisposition(origin: .user, cause: .tagCheck(address: wrong)),
        .userFault(.tagCheck))
    }
  }

  func testAnAccessIsCheckedAgainstEveryGranuleItTouches() throws {
    let (machine, memory, space) = try fixture()
    defer { _ = space.unmap(userBase, pageCount: 2) }
    XCTAssertTrue(memory.setTags(3, at: 0, byteCount: 16))
    XCTAssertTrue(memory.setTags(4, at: 16, byteCount: 16))
    machine.run(cpu: 0) {
      machine.activate(space)
      machine.setUserTagChecking(.synchronous)
      let base = UInt64(userBase)
      // Eight bytes ending in the first granule.
      if case .fault = machine.userAccess(tagged(base + 8, 3), byteCount: 8, .read) {
        XCTFail("access inside one granule refused")
      }
      // Eight bytes running into the next granule, which has another tag.
      XCTAssertEqual(
        machine.userAccess(tagged(base + 12, 3), byteCount: 8, .read),
        .fault(.tagCheck(address: tagged(base + 12, 3))))
      XCTAssertEqual(machine.takeTagFault()?.memoryTag, 4)
    }
  }

  func testAsymmetricModeFaultsReadsAndReportsWritesLater() throws {
    let (machine, memory, space) = try fixture()
    defer { _ = space.unmap(userBase, pageCount: 2) }
    XCTAssertTrue(memory.setTags(9, at: 0, byteCount: 16))
    machine.run(cpu: 0) {
      machine.activate(space)
      machine.setUserTagChecking(.asymmetric)
      let wrong = tagged(UInt64(userBase), 1)
      XCTAssertEqual(machine.userAccess(wrong, byteCount: 4, .read), .fault(.tagCheck(address: wrong)))
      XCTAssertFalse(machine.takeAsynchronousTagFault())
      guard case .allowed(let target) = machine.userAccess(wrong, byteCount: 4, .write) else {
        return XCTFail("an asymmetric write must go ahead")
      }
      target.storeBytes(of: 7, as: UInt32.self)
      XCTAssertEqual(memory.base.load(as: UInt32.self), 7)
      XCTAssertEqual(machine.takeTagFault()?.synchronous, false)
      XCTAssertTrue(machine.takeAsynchronousTagFault())
      XCTAssertFalse(machine.takeAsynchronousTagFault())
    }
  }

  func testDisabledCheckingTreatsTheTopByteAsAddress() throws {
    let (machine, memory, space) = try fixture()
    defer { _ = space.unmap(userBase, pageCount: 2) }
    XCTAssertTrue(memory.setTags(2, at: 0, byteCount: 16))
    machine.run(cpu: 0) {
      machine.activate(space)
      let copy = HostedUserCopy(machine: machine)
      // Untagged pointers reach tagged pages unchecked.
      XCTAssertTrue(copy.storeUserByte(0x5a, to: UInt64(userBase)))
      if case .fault = machine.userAccess(UInt64(userBase), byteCount: 1, .read) {
        XCTFail("unchecked access refused")
      }
      // A pointer with a top byte is not a user address at all.
      let pointer = tagged(UInt64(userBase), 2)
      XCTAssertNil(copy.loadUserByte(from: pointer))
      XCTAssertEqual(
        machine.userAccess(pointer, byteCount: 1, .read),
        .fault(.pageFault(address: pointer, access: .read)))
      XCTAssertNil(machine.takeTagFault())
    }
  }

  func testUserCopiesCheckTags() throws {
    let (machine, memory, space) = try fixture()
    defer { _ = space.unmap(userBase, pageCount: 2) }
    let page = memory.pageBytes
    // An allocation of 64 bytes straddling the two pages, tag 7.
    XCTAssertTrue(memory.setTags(7, at: page - 32, byteCount: 64))
    machine.run(cpu: 0) {
      machine.activate(space)
      machine.setUserTagChecking(.asymmetric)
      let copy = HostedUserCopy(machine: machine)
      let start = UInt64(userBase) + UInt64(page - 32)
      let source = [UInt8](0..<64)
      XCTAssertTrue(source.withUnsafeBytes { copy.copyOut($0, to: tagged(start, 7)) })
      var back = [UInt8](repeating: 0, count: 64)
      XCTAssertTrue(back.withUnsafeMutableBytes { copy.copyIn(from: tagged(start, 7), to: $0) })
      XCTAssertEqual(back, source)
      XCTAssertEqual(copy.loadUserWord(from: tagged(start + 8, 7)), 0x0f0e_0d0c_0b0a_0908)
      XCTAssertEqual(copy.loadUserWord(from: tagged(start + 3, 7)), 0x0a09_0807_0605_0403)

      // One byte past the allocation: nothing is written, even though the
      // user's own writes are only reported later in this mode.
      let longer = [UInt8](repeating: 0xee, count: 65)
      XCTAssertFalse(longer.withUnsafeBytes { copy.copyOut($0, to: tagged(start, 7)) })
      XCTAssertEqual(memory.base.load(fromByteOffset: page - 32, as: UInt8.self), 0)
      let fault = machine.takeTagFault()
      XCTAssertEqual(fault?.origin, .kernel)
      XCTAssertEqual(fault?.access, .write)
      XCTAssertEqual(fault?.memoryTag, 0)
      XCTAssertFalse(machine.takeAsynchronousTagFault())

      // The wrong tag, and a stale pointer after the memory is retagged.
      XCTAssertNil(copy.loadUserByte(from: tagged(start, 8)))
      XCTAssertFalse(copy.storeUserWord(1, to: tagged(start, 8)))
      XCTAssertFalse(copy.storeUserWord(1, to: tagged(start + 60, 7)))
      XCTAssertTrue(memory.setTags(11, at: page - 32, byteCount: 64))
      XCTAssertFalse(back.withUnsafeMutableBytes { copy.copyIn(from: tagged(start, 7), to: $0) })
      XCTAssertTrue(back.withUnsafeMutableBytes { copy.copyIn(from: tagged(start, 11), to: $0) })
    }
  }

  func testPagesNotMappedTaggedAreNotChecked() throws {
    let (machine, memory, space) = try fixture(access: [.read, .write])
    defer { _ = space.unmap(userBase, pageCount: 2) }
    XCTAssertTrue(memory.setTags(5, at: 0, byteCount: 16))
    machine.run(cpu: 0) {
      machine.activate(space)
      machine.setUserTagChecking(.synchronous)
      let pointer = tagged(UInt64(userBase), 9)
      XCTAssertTrue(HostedUserCopy(machine: machine).storeUserByte(1, to: pointer))
      if case .fault = machine.userAccess(pointer, byteCount: 1, .write) { XCTFail("checked") }
      // Tag instructions on such a page store nothing and read zero.
      XCTAssertNil(machine.userStoreTags(pointer, byteCount: 16))
      XCTAssertEqual(memory.tag(at: 0), 5)
      XCTAssertEqual(machine.userLoadTag(pointer), 0)

      // Making the page tagged starts the checks, on every CPU's cache.
      XCTAssertTrue(space.protect(userBase, pageCount: 1, access: [.read, .write, .tagged]))
      XCTAssertFalse(HostedUserCopy(machine: machine).storeUserByte(1, to: pointer))
      XCTAssertEqual(machine.userLoadTag(pointer), 5)
      XCTAssertTrue(space.protect(userBase, pageCount: 1, access: [.read, .write]))
      XCTAssertTrue(HostedUserCopy(machine: machine).storeUserByte(1, to: pointer))
    }
  }

  func testTaggedMappingsNeedTaggedMemory() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1))
    let other = try XCTUnwrap(HostedMachine(cpuCount: 1))
    let memory = try XCTUnwrap(HostedTaggedMemory(machine: machine, pageCount: 2))
    let foreign = try XCTUnwrap(HostedTaggedMemory(machine: other, pageCount: 1))
    let plain = try XCTUnwrap(hostAllocatePages(bytes: memory.pageBytes))
    defer { hostReleasePages(plain, bytes: memory.pageBytes) }
    let space = HostedAddressSpace(machine: machine)
    let page = UInt(memory.pageBytes)
    XCTAssertFalse(space.map(userBase, host: plain, pageCount: 1, access: [.read, .tagged]))
    XCTAssertFalse(space.map(userBase, host: foreign.base, pageCount: 1, access: [.read, .tagged]))
    // Running past the end of the tagged memory.
    XCTAssertFalse(
      space.map(userBase, host: memory.base + Int(page), pageCount: 2, access: [.read, .tagged]))
    XCTAssertFalse(
      space.map(userBase, host: memory.base, pageCount: 1, access: [.shadowStack, .tagged]))
    XCTAssertTrue(space.map(userBase, host: plain, pageCount: 1, access: [.read]))
    XCTAssertFalse(space.protect(userBase, pageCount: 1, access: [.read, .tagged]))
    XCTAssertTrue(
      space.map(userBase + page, host: memory.base + Int(page), pageCount: 1, access: [.read, .tagged]))
    XCTAssertEqual(space.unmap(userBase, pageCount: 2), 2)
  }

  /// Caller-owned memory can carry allocation tags without being owned by
  /// `HostedTaggedMemory`; overlapping registration is refused because a
  /// granule must have exactly one tag byte.
  func testCallerOwnedTaggedMemoryRegistersOnce() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1))
    let page = hostPageBytes()
    let memory = try XCTUnwrap(hostAllocatePages(bytes: page))
    defer { hostReleasePages(memory, bytes: page) }
    let adopted = try XCTUnwrap(
      HostedTaggedMemory(machine: machine, memory: memory, byteCount: page))
    XCTAssertNil(HostedTaggedMemory(machine: machine, memory: memory, byteCount: page))
    XCTAssertNil(
      HostedTaggedMemory(machine: machine, memory: memory + 16, byteCount: page - 16))
    XCTAssertTrue(adopted.setTags(4, at: 0, byteCount: 16))
    XCTAssertEqual(adopted.tag(at: 0), 4)
  }

  /// The kernel-managed translation cache uses the same tag evidence as
  /// the machine-managed address space: tagged copies translate without
  /// their top byte, matching tags copy, synchronous mismatches refuse the
  /// access and an asymmetric write happens but is reported later.
  func testKernelManagedCopiesCheckCallerOwnedTags() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1))
    let unit = try XCTUnwrap(HostedTranslationUnit(machine: machine))
    let table = unit.makeTable()
    let page = unit.pageBytes
    let memory = try XCTUnwrap(hostAllocatePages(bytes: page))
    defer { hostReleasePages(memory, bytes: page) }
    let user = UInt64(userBase)
    XCTAssertFalse(table.map(user, host: memory, pageCount: 1, access: [.read, .write, .tagged]))
    let taggedMemory = try XCTUnwrap(
      HostedTaggedMemory(machine: machine, memory: memory, byteCount: page))
    XCTAssertTrue(table.map(user, host: memory, pageCount: 1, access: [.read, .write, .tagged]))
    XCTAssertTrue(taggedMemory.setTags(6, at: 0, byteCount: page))

    machine.run(cpu: 0) {
      XCTAssertTrue(unit.install(table, identifier: 1))
      machine.setUserTagChecking(.synchronous)
      let correct = tagged(user, 6)
      var written: UInt8 = 0x5c
      XCTAssertTrue(withUnsafeBytes(of: &written) { unit.copyOut($0, to: correct) })
      var read: UInt8 = 0
      XCTAssertTrue(withUnsafeMutableBytes(of: &read) { unit.copyIn(from: correct, to: $0) })
      XCTAssertEqual(read, 0x5c)

      let wrong = tagged(user, 7)
      read = 0
      XCTAssertFalse(withUnsafeMutableBytes(of: &read) { unit.copyIn(from: wrong, to: $0) })
      XCTAssertEqual(
        machine.takeTagFault(),
        HostedTagFault(
          address: wrong, access: .read, pointerTag: 7, memoryTag: 6, origin: .kernel,
          synchronous: true))
      written = 0x71
      XCTAssertFalse(withUnsafeBytes(of: &written) { unit.copyOut($0, to: wrong) })
      XCTAssertEqual(memory.load(as: UInt8.self), 0x5c)
      let writeFault = machine.takeTagFault()
      XCTAssertEqual(writeFault?.access, .write)
      XCTAssertEqual(writeFault?.synchronous, true)

      machine.setUserTagChecking(.asymmetric)
      XCTAssertTrue(withUnsafeBytes(of: &written) { unit.copyOut($0, to: wrong) })
      XCTAssertEqual(memory.load(as: UInt8.self), 0x71)
      XCTAssertEqual(machine.takeTagFault()?.synchronous, false)
      XCTAssertTrue(machine.takeAsynchronousTagFault())
    }
    XCTAssertEqual(table.unmap(user, pageCount: 1), 1)
    XCTAssertEqual(taggedMemory.tag(at: 0), 6)
  }

  func testUserTagInstructions() throws {
    let (machine, memory, space) = try fixture(pages: 3)
    defer { _ = space.unmap(userBase, pageCount: 3) }
    let page = memory.pageBytes
    XCTAssertTrue(space.protect(userBase + UInt(2 * page), pageCount: 1, access: [.read, .tagged]))
    machine.run(cpu: 0) {
      machine.activate(space)
      machine.setUserTagChecking(.synchronous)
      let start = UInt64(userBase) + UInt64(page - 16)
      // Storing tags needs no matching tag: it is how memory gets one.
      XCTAssertNil(machine.userStoreTags(tagged(start, 12), byteCount: 48))
      XCTAssertEqual(memory.tag(at: page - 32), 0)
      XCTAssertEqual(memory.tag(at: page - 16), 12)
      XCTAssertEqual(memory.tag(at: page + 31), 12)
      XCTAssertEqual(memory.tag(at: page + 32), 0)
      XCTAssertEqual(machine.userLoadTag(start + 40), 12)
      XCTAssertEqual(machine.userLoadTag(start + 48), 0)

      XCTAssertEqual(
        machine.userStoreTags(tagged(start + 8, 1), byteCount: 16),
        .alignment(address: tagged(start + 8, 1)))
      XCTAssertEqual(
        machine.userStoreTags(tagged(start, 1), byteCount: 24), .alignment(address: tagged(start, 1)))
      // A range that reaches the read-only page stores nothing at all.
      let last = UInt64(userBase) + UInt64(2 * page - 16)
      XCTAssertEqual(
        machine.userStoreTags(tagged(last, 4), byteCount: 32),
        .pageFault(address: tagged(last + 16, 4), access: .write))
      XCTAssertEqual(memory.tag(at: 2 * page - 16), 0)
      XCTAssertNil(machine.userLoadTag(UInt64(userBase) + UInt64(3 * page)))
    }
  }

  func testTagsSurviveBeingSavedAndRestoredWithAPage() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1))
    let memory = try XCTUnwrap(HostedTaggedMemory(machine: machine, pageCount: 3))
    let page = memory.pageBytes
    let granules = page / HostedMemoryTag.granuleBytes
    for granule in 0..<granules {
      XCTAssertTrue(memory.setTags(UInt8((granule * 7 + 3) % 16), at: page + granule * 16, byteCount: 16))
    }
    let packed = HostedMemoryTag.packedBytes(pageBytes: page)
    XCTAssertEqual(packed * 2, granules)
    var saved = [UInt8](repeating: 0xff, count: packed)
    XCTAssertTrue(saved.withUnsafeMutableBytes { memory.saveTags(page: 1, into: $0) })
    // The layout tarwin-mm keeps: even granule low, odd granule high.
    XCTAssertEqual(saved[0], 3 | 10 << 4)

    // The page goes out and its frame is reused; it comes back elsewhere.
    XCTAssertTrue(memory.setTags(0, at: page, byteCount: page))
    XCTAssertTrue(saved.withUnsafeBytes { memory.restoreTags(page: 2, from: $0) })
    for granule in 0..<granules {
      XCTAssertEqual(memory.tag(at: 2 * page + granule * 16), UInt8((granule * 7 + 3) % 16))
      XCTAssertEqual(memory.tag(at: page + granule * 16), 0)
    }
    XCTAssertEqual(memory.tag(at: page - 1), 0)

    var short = [UInt8](repeating: 0, count: packed - 1)
    XCTAssertFalse(short.withUnsafeMutableBytes { memory.saveTags(page: 0, into: $0) })
    XCTAssertFalse(short.withUnsafeBytes { memory.restoreTags(page: 0, from: $0) })
    XCTAssertFalse(saved.withUnsafeBytes { memory.restoreTags(page: 3, from: $0) })
    XCTAssertFalse(memory.setTags(16, at: 0, byteCount: 16))
    XCTAssertFalse(memory.setTags(1, at: 8, byteCount: 16))
    XCTAssertFalse(memory.setTags(1, at: 3 * page - 16, byteCount: 32))
    XCTAssertNil(memory.tag(at: 3 * page))
  }

  /// Section 14.3: a tagged heap, retagged on free, checked synchronously.
  func testKernelAccessThroughAStalePointerIsCaught() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1))
    let heap = try XCTUnwrap(HostedTaggedMemory(machine: machine, pageCount: 4))
    var plain: UInt64 = 0x77
    machine.run(cpu: 0) {
      XCTAssertTrue(machine.setKernelTagChecking(true))
      let first = machine.randomTag(excluding: 1)!
      XCTAssertTrue(heap.setTags(first, at: 256, byteCount: 64))
      let object = heap.pointer(at: 256)!
      XCTAssertEqual(HostedMemoryTag.tag(of: object), first)
      let target = machine.kernelAccess(object, byteCount: 64, .write)
      XCTAssertEqual(target, heap.base + 256)
      // One byte over the allocation's end reaches a granule tagged zero.
      XCTAssertNil(machine.kernelAccess(object, byteCount: 65, .write))
      XCTAssertEqual(machine.takeTagFault()?.origin, .kernel)

      // Freed: the memory gets another tag, so the old pointer is dead.
      let second = machine.randomTag(excluding: 1 | 1 << UInt16(first))!
      XCTAssertNotEqual(second, first)
      XCTAssertTrue(heap.setTags(second, at: 256, byteCount: 64))
      XCTAssertNil(machine.kernelAccess(object, byteCount: 8, .read))
      XCTAssertEqual(
        machine.takeTagFault(),
        HostedTagFault(
          address: object, access: .read, pointerTag: first, memoryTag: second, origin: .kernel,
          synchronous: true))
      XCTAssertEqual(
        hostedExceptionDisposition(origin: .kernel, cause: .tagCheck(address: object)), .kernelPanic)
      XCTAssertNotNil(machine.kernelAccess(heap.pointer(at: 256)!, byteCount: 64, .read))

      // Memory without tags is not checked, and neither is anything while
      // the CPU has checking off.
      let untagged = withUnsafeMutablePointer(to: &plain) { UInt64(UInt(bitPattern: $0)) }
      XCTAssertNotNil(machine.kernelAccess(untagged, byteCount: 8, .read))
      machine.setKernelTagChecking(false)
      XCTAssertNotNil(machine.kernelAccess(object, byteCount: 8, .read))
    }
    XCTAssertNil(machine.kernelAccess(heap.pointer(at: 0)!, byteCount: 8, .read))
  }

  func testRandomTagsHonourTheExclusionMask() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1))
    XCTAssertNil(machine.randomTag())
    machine.run(cpu: 0) {
      XCTAssertNil(machine.randomTag(excluding: .max))
      XCTAssertEqual(machine.randomTag(excluding: ~(1 << 9)), 9)
      var seen: UInt16 = 0
      let excluded: UInt16 = 0b1000_0000_0000_0101
      for _ in 0..<2_000 {
        let tag = machine.randomTag(excluding: excluded)!
        XCTAssertEqual(excluded & 1 << UInt16(tag), 0)
        seen |= 1 << UInt16(tag)
      }
      // Every tag that is allowed comes up.
      XCTAssertEqual(seen, ~excluded)
    }
  }

  func testCheckingIsPerCPUAndStartsOff() throws {
    let (machine, memory, space) = try fixture()
    defer { _ = space.unmap(userBase, pageCount: 2) }
    XCTAssertTrue(memory.setTags(5, at: 0, byteCount: 16))
    XCTAssertFalse(machine.setUserTagChecking(.synchronous))
    machine.run(cpu: 0) {
      machine.setUserTagChecking(.synchronous)
      machine.setKernelTagChecking(true)
    }
    machine.run(cpu: 1) {
      XCTAssertEqual(machine.userTagChecking, .disabled)
      XCTAssertFalse(machine.kernelTagChecking)
    }
    // A CPU that comes back online starts with checking off again (section 6.7).
    machine.run(cpu: 0) {
      XCTAssertEqual(machine.userTagChecking, .disabled)
      XCTAssertFalse(machine.kernelTagChecking)
      XCTAssertEqual(machine.tagFaultCount, 0)
    }
  }

  func testReleasedTaggedMemoryIsNoLongerChecked() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1))
    machine.run(cpu: 0) {
      machine.setKernelTagChecking(true)
      var address: UInt64 = 0
      do {
        let heap = HostedTaggedMemory(machine: machine, pageCount: 1)!
        XCTAssertTrue(heap.setTags(3, at: 0, byteCount: 16))
        address = UInt64(UInt(bitPattern: heap.base))
        XCTAssertNil(machine.kernelAccess(address, byteCount: 1, .read))
      }
      // The CPU's cached region went with the memory.
      XCTAssertNotNil(machine.kernelAccess(address, byteCount: 1, .read))
      let other = HostedTaggedMemory(machine: machine, pageCount: 1)!
      XCTAssertNotNil(machine.kernelAccess(other.pointer(at: 0)!, byteCount: 1, .read))
    }
  }
}
