import XCTest

@testable import TarwinObject

private let exceptionPerformanceCeiling = JobLimits(
  processes: 4, threadsPerProcess: 4, handlesPerProcess: 32,
  footprint: .max, cpuShare: 100, maxQos: 4, jetsamBand: 4, ioRank: 3,
  entitlements: .max, denials: 0, killOnClose: false)

final class ExceptionDeliveryPerformanceTests: XCTestCase {
  func testDeepAncestryEscalationBenchmarkWithUnrelatedJobs() {
    let jobDepth = 256
    let unrelatedJobs = 256
    let jobs = UnsafeMutableBufferPointer<JobNode>.allocate(capacity: jobDepth + unrelatedJobs + 2)
    let members = UnsafeMutableBufferPointer<JobMember>.allocate(capacity: 1)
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
    let tree = JobTree(
      jobs: jobs, members: members, root: root, limits: exceptionPerformanceCeiling)!

    func jobHeader(owner: JobKey) -> ObjectHeader {
      ObjectHeader(source: source, ownerJob: owner.id, kind: TarwinKind.job, maximumRights: 0)!
    }

    var parent = tree.root
    for _ in 0..<jobDepth {
      parent = tree.create(jobHeader(owner: parent), under: parent, policy: exceptionPerformanceCeiling)!
    }
    // Population outside the ancestry must not be scanned: escalation follows
    // parent links only. These jobs are created before measurement, never in it.
    for _ in 0..<unrelatedJobs {
      XCTAssertNotNil(
        tree.create(jobHeader(owner: tree.root), under: tree.root, policy: exceptionPerformanceCeiling))
    }
    let processHeader = ObjectHeader(
      source: source, ownerJob: parent.id, kind: TarwinKind.process, maximumRights: 0)!
    let process = tree.attach(processHeader, to: parent)!

    let registerStorage: [UInt64] = [1, 2, 3, 4]
    let frameStorage: [UInt64] = [0x1000, 0x2000, 0x3000]
    registerStorage.withUnsafeBufferPointer { registers in
      frameStorage.withUnsafeBufferPointer { frames in
        let message = ExceptionMessage(
          cause: .permission, threadKoid: 91, processKoid: processHeader.koid,
          faultingAddress: 0x8000, registers: registers, backtrace: frames)!
        var completed = 0
        measureKernelOperations {
          for _ in 0..<20 {
            let outcome = deliverException(
              message, process: process, tree: tree,
              offer: { _, _ in .unhandled }, recordCrash: { _ in })
            if case .processTerminatedUnhandled = outcome { completed += 1 }
          }
        }
        XCTAssertGreaterThan(completed, 0)
      }
    }
  }
}
