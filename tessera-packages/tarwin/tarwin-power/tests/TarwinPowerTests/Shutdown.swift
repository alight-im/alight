import XCTest

@testable import TarwinPower

private func withSystemShutdown<Result>(
  nodes: Int, dependencies: [PowerEdge], orderCapacity: Int? = nil,
  _ body: (inout SystemShutdown) throws -> Result
) rethrows -> Result {
  let edgeCopy = dependencies
  var scratch = [Int](
    repeating: 0, count: suspendScratchCount(nodes: nodes, edges: dependencies.count)!)
  var order = [Int](repeating: 99, count: orderCapacity ?? nodes)
  return try edgeCopy.withUnsafeBufferPointer { edgeBuffer in
    try scratch.withUnsafeMutableBufferPointer { scratchBuffer in
      try order.withUnsafeMutableBufferPointer { orderBuffer in
        guard var shutdown = SystemShutdown(
          nodes: nodes, dependencies: edgeBuffer, scratch: scratchBuffer, order: orderBuffer)
        else { fatalError("test shutdown power plane must validate") }
        return try body(&shutdown)
      }
    }
  }
}

final class ShutdownTests: XCTestCase {
  func testDependencyOrderAndPlatformPointOfNoReturn() {
    withSystemShutdown(
      nodes: 3,
      dependencies: [
        .init(dependent: 0, provider: 1),
        .init(dependent: 1, provider: 2),
      ]
    ) { shutdown in
      var trace: [String] = []
      XCTAssertEqual(
        shutdown.shutdown(
          .powerOff,
          sleep: {
            trace.append("down\($0)")
            return true
          },
          platform: {
            XCTAssertEqual($0, .powerOff)
            trace.append("platform")
            return true
          },
          resume: { _ in
            XCTFail("an accepted power-off never resumes the old device plane")
            return false
          }),
        .finished(.accepted(.powerOff)))
      XCTAssertEqual(trace, ["down0", "down1", "down2", "platform"])
      XCTAssertEqual(
        shutdown.shutdown(.restart, sleep: { _ in true }, platform: { _ in true }, resume: { _ in true }),
        .busy)
    }
  }

  func testDeviceRefusalRollsBackWithoutPlatform() {
    withSystemShutdown(nodes: 2, dependencies: [.init(dependent: 0, provider: 1)]) { shutdown in
      var trace: [String] = []
      XCTAssertEqual(
        shutdown.shutdown(
          .powerOff,
          sleep: {
            trace.append("down\($0)")
            return $0 != 1
          },
          platform: { _ in
            XCTFail()
            return false
          },
          resume: {
            trace.append("up\($0)")
            return true
          }),
        .finished(.deviceRefused))
      XCTAssertEqual(trace, ["down0", "down1", "up0"])
    }
  }

  func testPlatformRefusalRollsBackAndShutdownCanBeRetried() {
    withSystemShutdown(nodes: 2, dependencies: [.init(dependent: 0, provider: 1)]) { shutdown in
      var trace: [String] = []
      XCTAssertEqual(
        shutdown.shutdown(
          .restart,
          sleep: {
            trace.append("down\($0)")
            return true
          },
          platform: {
            XCTAssertEqual($0, .restart)
            trace.append("refuse")
            return false
          },
          resume: {
            trace.append("up\($0)")
            return true
          }),
        .finished(.platformRefused))
      XCTAssertEqual(trace, ["down0", "down1", "refuse", "up1", "up0"])

      trace.removeAll()
      XCTAssertEqual(
        shutdown.shutdown(
          .restart,
          sleep: {
            trace.append("down\($0)")
            return true
          },
          platform: { _ in
            trace.append("platform")
            return true
          },
          resume: { _ in
            XCTFail()
            return false
          }),
        .finished(.accepted(.restart)))
      XCTAssertEqual(trace, ["down0", "down1", "platform"])
    }
  }

  func testResumeFailureRecoversFromFirstUnavailableProviderOnly() {
    withSystemShutdown(nodes: 2, dependencies: [.init(dependent: 0, provider: 1)]) { shutdown in
      var resumes: [Int] = []
      var failProviderOne = true
      XCTAssertEqual(
        shutdown.shutdown(
          .powerOff,
          sleep: { _ in true },
          platform: { _ in false },
          resume: {
            resumes.append($0)
            if $0 == 1 && failProviderOne {
              failProviderOne = false
              return false
            }
            return true
          }),
        .recovering)
      XCTAssertEqual(resumes, [1])
      XCTAssertEqual(
        shutdown.shutdown(.powerOff, sleep: { _ in true }, platform: { _ in true }, resume: { _ in true }),
        .busy)
      XCTAssertEqual(
        shutdown.recover(resume: {
          resumes.append($0)
          return true
        }),
        .finished(.platformRefused))
      XCTAssertEqual(resumes, [1, 1, 0])
      XCTAssertEqual(shutdown.recover(resume: { _ in true }), .busy)
    }
  }

  func testDeviceFailureDoesNotImmediatelyRetryFailedRollback() {
    withSystemShutdown(nodes: 2, dependencies: [.init(dependent: 0, provider: 1)]) { shutdown in
      var resumes: [Int] = []
      XCTAssertEqual(
        shutdown.shutdown(
          .powerOff,
          sleep: { $0 != 1 },
          platform: { _ in
            XCTFail()
            return false
          },
          resume: {
            resumes.append($0)
            return false
          }),
        .recovering)
      XCTAssertEqual(resumes, [0])
      XCTAssertEqual(
        shutdown.recover(resume: {
          resumes.append($0)
          return true
        }),
        .finished(.deviceRefused))
      XCTAssertEqual(resumes, [0, 0])
    }
  }

  func testOversizedPinnedOrderBackingDoesNotShutDownSpareWords() {
    withSystemShutdown(nodes: 1, dependencies: [], orderCapacity: 3) { shutdown in
      var slept: [Int] = []
      XCTAssertEqual(
        shutdown.shutdown(
          .powerOff,
          sleep: {
            slept.append($0)
            return true
          },
          platform: { _ in true },
          resume: { _ in
            XCTFail()
            return false
          }),
        .finished(.accepted(.powerOff)))
      XCTAssertEqual(slept, [0])
    }
  }
}
