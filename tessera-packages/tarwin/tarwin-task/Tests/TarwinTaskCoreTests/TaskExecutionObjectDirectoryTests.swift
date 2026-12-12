import XCTest

@testable import TarwinTaskCore

final class TaskExecutionObjectDirectoryTests: XCTestCase {
  private func withDirectory<R>(
    capacity: Int,
    _ body: (inout TaskExecutionObjectDirectory) -> R
  ) -> R {
    let storage = UnsafeMutableBufferPointer<TaskExecutionObjectAssociationSlot>
      .allocate(capacity: capacity)
    storage.initialize(repeating: TaskExecutionObjectAssociationSlot())
    defer {
      storage.deinitialize()
      storage.deallocate()
    }
    var directory = TaskExecutionObjectDirectory(storage: storage)
    return body(&directory)
  }

  func testProcessAndThreadAssociationsUseExactOwnerEvidence() {
    withDirectory(capacity: 8) { directory in
      XCTAssertEqual(directory.capacity, 8)
      XCTAssertNil(directory.owner(forProcessObjectKoid: 101))
      XCTAssertNil(directory.owner(forThreadObjectKoid: 201))

      XCTAssertEqual(
        directory.associateThread(objectKoid: 201, ownerProcessKoid: 101),
        .unknownProcessOwner)
      XCTAssertEqual(directory.associateProcess(objectKoid: 0, owner: 7), .invalidObject)
      XCTAssertEqual(directory.associateProcess(objectKoid: 101, owner: 7), .associated)
      XCTAssertEqual(directory.owner(forProcessObjectKoid: 101), 7)
      XCTAssertNil(directory.owner(forThreadObjectKoid: 101))

      XCTAssertEqual(directory.associateProcess(objectKoid: 101, owner: 8), .duplicateObject)
      XCTAssertEqual(directory.associateProcess(objectKoid: 102, owner: 7), .duplicateOwner)

      XCTAssertEqual(
        directory.associateThread(objectKoid: 201, ownerProcessKoid: 101), .associated)
      XCTAssertEqual(directory.owner(forThreadObjectKoid: 201), 7)
      XCTAssertEqual(directory.ownerEvidence(forThreadObjectKoid: 201)?.owner, 7)
      XCTAssertEqual(directory.ownerEvidence(forThreadObjectKoid: 201)?.processObjectKoid, 101)
      XCTAssertNil(directory.owner(forProcessObjectKoid: 201))
      XCTAssertEqual(directory.occupiedCount, 2)
      XCTAssertEqual(directory.processCount, 1)
      XCTAssertEqual(directory.threadCount, 1)

      XCTAssertEqual(directory.dissociateProcess(objectKoid: 101, owner: 7), .threadsRemain)
      XCTAssertEqual(
        directory.dissociateThread(objectKoid: 201, ownerProcessKoid: 103), .ownerMismatch)
      XCTAssertEqual(
        directory.dissociateThread(objectKoid: 101, ownerProcessKoid: 101), .kindMismatch)
      XCTAssertEqual(
        directory.dissociateThread(objectKoid: 201, ownerProcessKoid: 101), .removed)
      XCTAssertNil(directory.owner(forThreadObjectKoid: 201))
      XCTAssertEqual(directory.threadCount, 0)

      XCTAssertEqual(directory.dissociateProcess(objectKoid: 101, owner: 8), .ownerMismatch)
      XCTAssertEqual(directory.dissociateProcess(objectKoid: 201, owner: 7), .unknownObject)
      XCTAssertEqual(directory.dissociateProcess(objectKoid: 101, owner: 7), .removed)
      XCTAssertNil(directory.owner(forProcessObjectKoid: 101))
      XCTAssertEqual(directory.occupiedCount, 0)
      XCTAssertEqual(directory.processCount, 0)

      XCTAssertEqual(directory.associateProcess(objectKoid: 101, owner: 7), .associated)
      XCTAssertEqual(directory.owner(forProcessObjectKoid: 101), 7)
    }
  }

  func testCapacityExhaustionRecyclesOnlyExactWithdrawnSlots() {
    withDirectory(capacity: 1) { directory in
      XCTAssertEqual(directory.associateProcess(objectKoid: 0x1_0000, owner: 0), .associated)
      XCTAssertEqual(
        directory.associateProcess(objectKoid: 0x2_0000, owner: 1), .capacityExhausted)
      XCTAssertEqual(directory.dissociateProcess(objectKoid: 0x1_0000, owner: 0), .removed)
      XCTAssertEqual(directory.associateProcess(objectKoid: 0x2_0000, owner: 1), .associated)
      XCTAssertEqual(directory.owner(forProcessObjectKoid: 0x2_0000), 1)
    }
  }

  func testZeroCapacityNeverAdmitsAssociations() {
    withDirectory(capacity: 0) { directory in
      XCTAssertEqual(directory.capacity, 0)
      XCTAssertEqual(directory.associateProcess(objectKoid: 1, owner: 0), .capacityExhausted)
      XCTAssertEqual(
        directory.associateThread(objectKoid: 2, ownerProcessKoid: 1), .unknownProcessOwner)
    }
  }

  func testIndexedObjectLookupAtKernelScale() {
    let processCount = 4096
    let threadsPerProcess = 8
    let total = processCount * (threadsPerProcess + 1)
    withDirectory(capacity: total) { directory in
      var processObjects: [UInt64] = []
      var threadObjects: [UInt64] = []
      processObjects.reserveCapacity(processCount)
      threadObjects.reserveCapacity(processCount * threadsPerProcess)

      measureKernelOperations {
        processObjects.removeAll(keepingCapacity: true)
        threadObjects.removeAll(keepingCapacity: true)

        for process in 0..<processCount {
          let processObject = UInt64(process * 64 + 1)
          processObjects.append(processObject)
          XCTAssertEqual(
            directory.associateProcess(objectKoid: processObject, owner: UInt32(process)),
            .associated)
          for thread in 0..<threadsPerProcess {
            let threadObject = processObject + UInt64((thread + 1) * 2)
            threadObjects.append(threadObject)
            XCTAssertEqual(
              directory.associateThread(
                objectKoid: threadObject, ownerProcessKoid: processObject),
              .associated)
          }
        }

        var lookupSum: UInt64 = 0
        for index in threadObjects.indices {
          let threadObject = threadObjects[index]
          let processIndex = index / threadsPerProcess
          let expectedOwner = UInt32(processIndex)
          if directory.owner(forThreadObjectKoid: threadObject) == expectedOwner {
            lookupSum &+= 1
          }
          if directory.owner(forProcessObjectKoid: processObjects[processIndex]) == expectedOwner {
            lookupSum &+= 1
          }
        }
        XCTAssertEqual(lookupSum, UInt64(threadObjects.count * 2))

        var seed: UInt64 = 0xC1D5_A7E3_91F4_2B68
        func nextIndex(below limit: Int) -> Int {
          seed ^= seed << 13
          seed ^= seed >> 7
          seed ^= seed << 17
          return Int(seed % UInt64(limit))
        }

        var threadRemoval = Array(threadObjects.indices)
        if threadRemoval.count > 1 {
          for upper in stride(from: threadRemoval.count - 1, through: 1, by: -1) {
            let selected = nextIndex(below: upper + 1)
            threadRemoval.swapAt(upper, selected)
          }
        }
        for threadIndex in threadRemoval {
          let processIndex = threadIndex / threadsPerProcess
          XCTAssertEqual(
            directory.dissociateThread(
              objectKoid: threadObjects[threadIndex],
              ownerProcessKoid: processObjects[processIndex]),
            .removed)
        }

        var processRemoval = Array(processObjects.indices)
        if processRemoval.count > 1 {
          for upper in stride(from: processRemoval.count - 1, through: 1, by: -1) {
            let selected = nextIndex(below: upper + 1)
            processRemoval.swapAt(upper, selected)
          }
        }
        for processIndex in processRemoval {
          XCTAssertEqual(
            directory.dissociateProcess(
              objectKoid: processObjects[processIndex], owner: UInt32(processIndex)),
            .removed)
        }
      }

      XCTAssertEqual(directory.occupiedCount, 0)
      XCTAssertEqual(directory.processCount, 0)
      XCTAssertEqual(directory.threadCount, 0)
    }
  }
}
