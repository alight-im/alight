import TarwinGPUMemory
import XCTest

final class SharedVirtualProcessSpacesTests: XCTestCase {
  private func makeSpaces(
    capacity: Int = 8, indexCount: Int = 16
  ) -> GpuSharedVirtualProcessSpaces? {
    let entries = UnsafeMutableBufferPointer<GpuSharedVirtualProcessSpaceEntry>.allocate(
      capacity: capacity)
    let index = UnsafeMutableBufferPointer<Int32>.allocate(capacity: indexCount)
    let memoryIndex = UnsafeMutableBufferPointer<Int32>.allocate(capacity: indexCount)
    let state = UnsafeMutablePointer<GpuSharedVirtualProcessSpaceState>.allocate(capacity: 1)
    return GpuSharedVirtualProcessSpaces(
      entries: entries, index: index, memoryIndex: memoryIndex, state: state)
  }

  /// Registration is the exact trusted edge between object-process identity
  /// and memory-space identity; lookup is the protocol witness the fault
  /// service consumes.
  func testExactPairRegistrationAndLookup() {
    guard let spaces = makeSpaces() else { return XCTFail("registry") }
    XCTAssertEqual(spaces.liveCount, 0)
    XCTAssertTrue(spaces.register(process: 91, memorySpace: 1 << 40))
    XCTAssertTrue(spaces.register(process: 92, memorySpace: (1 << 40) + 4096))
    XCTAssertEqual(spaces.liveCount, 2)
    XCTAssertEqual(spaces.memorySpace(ofObjectProcess: 91), 1 << 40)
    XCTAssertEqual(spaces.gpuSharedMemorySpace(ofObjectProcess: 92), (1 << 40) + 4096)
    XCTAssertNil(spaces.memorySpace(ofObjectProcess: 93))
    XCTAssertTrue(spaces.withdraw(process: 91, memorySpace: 1 << 40))
    XCTAssertNil(spaces.memorySpace(ofObjectProcess: 91))
    XCTAssertEqual(spaces.liveCount, 1)
  }

  /// Neither zero is an identity; repeating a live pair is idempotent, but a
  /// conflicting memory-space name for the same object process is corruption
  /// evidence and changes nothing.
  func testZeroDuplicateAndConflictingRegistrationsFailExactly() {
    guard let spaces = makeSpaces() else { return XCTFail("registry") }
    XCTAssertFalse(spaces.register(process: 0, memorySpace: 1))
    XCTAssertFalse(spaces.register(process: 1, memorySpace: 0))
    XCTAssertTrue(spaces.register(process: 77, memorySpace: 7000))
    XCTAssertTrue(spaces.register(process: 77, memorySpace: 7000))
    XCTAssertEqual(spaces.liveCount, 1)
    XCTAssertFalse(spaces.register(process: 77, memorySpace: 7001))
    XCTAssertFalse(spaces.register(process: 78, memorySpace: 7000))
    XCTAssertEqual(spaces.memorySpace(ofObjectProcess: 77), 7000)
    XCTAssertNil(spaces.memorySpace(ofObjectProcess: 78))
    XCTAssertEqual(spaces.liveCount, 1)
    XCTAssertTrue(spaces.withdraw(process: 77, memorySpace: 7000))
    XCTAssertTrue(spaces.register(process: 78, memorySpace: 7000))
    XCTAssertEqual(spaces.memorySpace(ofObjectProcess: 78), 7000)
  }

  /// Withdrawal is exact-pair evidence. A wrong memory-space name does not
  /// remove the live process, while the right one is immediately invisible.
  func testWithdrawalRequiresTheLivePair() {
    guard let spaces = makeSpaces() else { return XCTFail("registry") }
    XCTAssertTrue(spaces.register(process: 78, memorySpace: 8000))
    XCTAssertFalse(spaces.withdraw(process: 78, memorySpace: 8001))
    XCTAssertEqual(spaces.memorySpace(ofObjectProcess: 78), 8000)
    XCTAssertFalse(spaces.withdraw(process: 79, memorySpace: 8000))
    XCTAssertTrue(spaces.withdraw(process: 78, memorySpace: 8000))
    XCTAssertNil(spaces.memorySpace(ofObjectProcess: 78))
    XCTAssertFalse(spaces.withdraw(process: 78, memorySpace: 8000))
  }

  /// Capacity refusal changes nothing, and deleting through the open
  /// address index keeps every surviving registration reachable. The exact
  /// process values are fixed so repeated runs exercise the same probe
  /// sequences rather than depending on randomness.
  func testCapacityAndProbeDeletionKeepEntriesReachable() {
    guard let spaces = makeSpaces(capacity: 4, indexCount: 8) else {
      return XCTFail("registry")
    }
    for process in 10..<14 {
      XCTAssertTrue(spaces.register(process: UInt64(process), memorySpace: UInt64(process) << 20))
    }
    XCTAssertEqual(spaces.liveCount, 4)
    XCTAssertFalse(spaces.register(process: 99, memorySpace: 99 << 20))
    XCTAssertTrue(spaces.withdraw(process: 11, memorySpace: 11 << 20))
    XCTAssertEqual(spaces.memorySpace(ofObjectProcess: 10), 10 << 20)
    XCTAssertNil(spaces.memorySpace(ofObjectProcess: 11))
    XCTAssertEqual(spaces.memorySpace(ofObjectProcess: 12), 12 << 20)
    XCTAssertEqual(spaces.memorySpace(ofObjectProcess: 13), 13 << 20)
    XCTAssertTrue(spaces.register(process: 99, memorySpace: 99 << 20))
    XCTAssertEqual(spaces.memorySpace(ofObjectProcess: 99), 99 << 20)

    // Repeatedly withdraw and re-register the live pairs in a deterministic
    // rotating order. This exercises backward-shift deletion after collisions
    // without depending on randomness.
    let processes: [UInt64] = [10, 12, 13, 99]
    for round in 0..<24 {
      let process = processes[round % processes.count]
      XCTAssertTrue(spaces.withdraw(process: process, memorySpace: process << 20))
      XCTAssertNil(spaces.memorySpace(ofObjectProcess: process))
      for other in processes where other != process {
        XCTAssertEqual(spaces.memorySpace(ofObjectProcess: other), other << 20)
      }
      XCTAssertTrue(spaces.register(process: process, memorySpace: process << 20))
      XCTAssertEqual(spaces.memorySpace(ofObjectProcess: process), process << 20)
    }
  }
}
