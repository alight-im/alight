import XCTest

@testable import TarwinObject

private let exceptionCeiling = JobLimits(
  processes: 4, threadsPerProcess: 4, handlesPerProcess: 32,
  footprint: .max, cpuShare: 100, maxQos: 4, jetsamBand: 4, ioRank: 3,
  entitlements: .max, denials: 0, killOnClose: false)

private func exceptionGraph(_ body: (borrowing JobTree, borrowing KoidSource) -> Void) {
  let jobs = UnsafeMutableBufferPointer<JobNode>.allocate(capacity: 8)
  let members = UnsafeMutableBufferPointer<JobMember>.allocate(capacity: 8)
  jobs.initialize(repeating: JobNode())
  members.initialize(repeating: JobMember())
  defer {
    jobs.deinitialize()
    members.deinitialize()
    jobs.deallocate()
    members.deallocate()
  }
  let source = KoidSource()
  let root = ObjectHeader(source: source, ownerJob: 0, kind: TarwinKind.job, maximumRights: 0)!
  let tree = JobTree(jobs: jobs, members: members, root: root, limits: exceptionCeiling)!
  body(tree, source)
}

private func object(
  _ source: borrowing KoidSource, owner: JobKey, kind: UInt32
) -> ObjectHeader {
  ObjectHeader(source: source, ownerJob: owner.id, kind: kind, maximumRights: 0)!
}

final class ExceptionDeliveryTests: XCTestCase {
  func testRuntimeCodesAndRequiredMessageContent() {
    XCTAssertEqual(ExceptionCause.forwardEdgeIntegrity.tirRuntimeCode, 12)
    XCTAssertEqual(ExceptionCause.returnAddressIntegrity.tirRuntimeCode, 13)
    XCTAssertEqual(ExceptionCause.stackProtector.tirRuntimeCode, 14)
    XCTAssertEqual(ExceptionCause.stackOverflowGuard.tirRuntimeCode, 21)
    XCTAssertEqual(ExceptionCause.tagCheck.tirRuntimeCode, 32)
    XCTAssertEqual(ExceptionCause.shadowStack.tirRuntimeCode, 13)
    XCTAssertEqual(ExceptionCause.tirTrap(code: 777).tirRuntimeCode, 777)
    for cause in [
      ExceptionCause.pageNotMapped, .permission, .alignment, .undefinedInstruction, .breakpoint,
      .pointerAuthentication, .controlFlow,
    ] {
      XCTAssertNil(cause.tirRuntimeCode)
    }

    let registerStorage: [UInt64] = [1, 2, 3]
    let frameStorage: [UInt64] = [0x1000, 0x2000]
    registerStorage.withUnsafeBufferPointer { registers in
      frameStorage.withUnsafeBufferPointer { frames in
        XCTAssertNil(
          ExceptionMessage(
            cause: .permission, threadKoid: 0, processKoid: 2, faultingAddress: 0,
            registers: registers, backtrace: frames))
        XCTAssertNil(
          ExceptionMessage(
            cause: .permission, threadKoid: 1, processKoid: 0, faultingAddress: 0,
            registers: registers, backtrace: frames))
        XCTAssertNil(
          ExceptionMessage(
            cause: .permission, threadKoid: 1, processKoid: 2, faultingAddress: 0,
            registers: UnsafeBufferPointer(start: nil, count: 0), backtrace: frames))
        let message = ExceptionMessage(
          cause: .tirTrap(code: 44), threadKoid: 1, processKoid: 2, faultingAddress: 0xfeed,
          registers: registers, backtrace: frames)
        XCTAssertEqual(message?.tirRuntimeCode, 44)
        XCTAssertEqual(message?.faultingAddress, 0xfeed)
        XCTAssertEqual(message?.registers.count, 3)
        XCTAssertEqual(message?.backtrace.count, 2)
      }
    }
  }

  func testUnhandledFaultEscalatesThreadProcessNearestJobAncestorsAndCrashHandler() {
    exceptionGraph { tree, ids in
      let child = tree.create(object(ids, owner: tree.root, kind: TarwinKind.job), under: tree.root, policy: exceptionCeiling)!
      let grandchild = tree.create(object(ids, owner: child, kind: TarwinKind.job), under: child, policy: exceptionCeiling)!
      let processHeader = object(ids, owner: grandchild, kind: TarwinKind.process)
      let process = tree.attach(processHeader, to: grandchild)!
      let registerStorage: [UInt64] = [10, 11]
      let frameStorage: [UInt64] = [0xaaaa]
      registerStorage.withUnsafeBufferPointer { registers in
        frameStorage.withUnsafeBufferPointer { frames in
          let message = ExceptionMessage(
            cause: .pageNotMapped, threadKoid: 77, processKoid: processHeader.koid,
            faultingAddress: 0xdead, registers: registers, backtrace: frames)!
          var order: [ExceptionDestination] = []
          var crashes = 0
          let outcome = deliverException(
            message, process: process, tree: tree,
            offer: { destination, offered in
              order.append(destination)
              XCTAssertEqual(offered.threadKoid, 77)
              XCTAssertEqual(offered.processKoid, processHeader.koid)
              XCTAssertEqual(offered.faultingAddress, 0xdead)
              return .unhandled
            },
            recordCrash: { offered in
              crashes += 1
              XCTAssertEqual(offered.threadKoid, 77)
            })
          XCTAssertEqual(outcome, .processTerminatedUnhandled)
          XCTAssertEqual(crashes, 1)
          XCTAssertEqual(
            order,
            [
              .thread(threadKoid: 77), .process(processKoid: processHeader.koid),
              .job(jobKoid: grandchild.id), .job(jobKoid: child.id), .job(jobKoid: tree.root.id),
              .systemCrashHandler,
            ])
        }
      }
    }
  }

  func testFirstHandlingLaneStopsEscalationWithoutACrashRecord() {
    exceptionGraph { tree, ids in
      let child = tree.create(object(ids, owner: tree.root, kind: TarwinKind.job), under: tree.root, policy: exceptionCeiling)!
      let processHeader = object(ids, owner: child, kind: TarwinKind.process)
      let process = tree.attach(processHeader, to: child)!
      let registerStorage: [UInt64] = [1]
      registerStorage.withUnsafeBufferPointer { registers in
        let message = ExceptionMessage(
          cause: .tagCheck, threadKoid: 9, processKoid: processHeader.koid,
          faultingAddress: 0x40, registers: registers,
          backtrace: UnsafeBufferPointer(start: nil, count: 0))!
        var order: [ExceptionDestination] = []
        var crashes = 0
        let outcome = deliverException(
          message, process: process, tree: tree,
          offer: { destination, _ in
            order.append(destination)
            return destination == .job(jobKoid: child.id) ? .resumeThread : .unhandled
          },
          recordCrash: { _ in crashes += 1 })
        XCTAssertEqual(outcome, .resumed(.job(jobKoid: child.id)))
        XCTAssertEqual(
          order,
          [
            .thread(threadKoid: 9), .process(processKoid: processHeader.koid),
            .job(jobKoid: child.id),
          ])
        XCTAssertEqual(crashes, 0)
      }
    }
  }

  func testThreadTerminationResponseStopsAtItsLane() {
    exceptionGraph { tree, ids in
      let processHeader = object(ids, owner: tree.root, kind: TarwinKind.process)
      let process = tree.attach(processHeader, to: tree.root)!
      let registerStorage: [UInt64] = [1]
      registerStorage.withUnsafeBufferPointer { registers in
        let message = ExceptionMessage(
          cause: .shadowStack, threadKoid: 5, processKoid: processHeader.koid,
          faultingAddress: 0x50, registers: registers,
          backtrace: UnsafeBufferPointer(start: nil, count: 0))!
        var order: [ExceptionDestination] = []
        let outcome = deliverException(
          message, process: process, tree: tree,
          offer: { destination, _ in
            order.append(destination)
            return destination == .process(processKoid: processHeader.koid)
              ? .terminateThread : .unhandled
          },
          recordCrash: { _ in XCTFail("unhandled crash record") })
        XCTAssertEqual(outcome, .threadTerminated(.process(processKoid: processHeader.koid)))
        XCTAssertEqual(order, [.thread(threadKoid: 5), .process(processKoid: processHeader.koid)])
      }
    }
  }
  func testRouteCursorEndsAfterCrashHandlerAndCanBeDrivenAcrossLockBoundaries() {
    exceptionGraph { tree, ids in
      let child = tree.create(object(ids, owner: tree.root, kind: TarwinKind.job), under: tree.root, policy: exceptionCeiling)!
      let processHeader = object(ids, owner: child, kind: TarwinKind.process)
      let process = tree.attach(processHeader, to: child)!
      var cursor = ExceptionRouteCursor(
        process: process, threadKoid: 31, processKoid: processHeader.koid)
      var order: [ExceptionDestination] = []
      // The composition can perform arbitrary channel work between these two
      // locked next calls; the cursor itself carries no user-controlled state.
      while let destination = cursor.next(tree: tree) { order.append(destination) }
      XCTAssertNil(cursor.next(tree: tree))
      XCTAssertEqual(
        order,
        [
          .thread(threadKoid: 31), .process(processKoid: processHeader.koid),
          .job(jobKoid: child.id), .job(jobKoid: tree.root.id), .systemCrashHandler,
        ])
    }
  }

}
