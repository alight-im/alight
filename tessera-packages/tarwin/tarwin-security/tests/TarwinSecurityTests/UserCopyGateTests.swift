import XCTest

@testable import TarwinSecurity

final class UserCopyGateTests: XCTestCase {
  private let user = UInt64(0x1000)..<UInt64(0x8000)
  private let kernel = UInt64(0x1_0000_0000)..<UInt64(0x1_0000_8000)

  private func withGate(_ body: (UserCopyGate) -> Void) {
    let busy = UnsafeMutablePointer<Bool>.allocate(capacity: 1)
    defer { busy.deallocate() }
    body(UserCopyGate(busyState: busy))
  }

  func testSuccessfulCopyOpensOnlyAroundCopyAndRestoresExactPriorState() {
    withGate { gate in
      var accessOpen = false
      var events: [String] = []
      let outcome = gate.copy(
        userRange: user, userAddress: 0x2000,
        kernelRange: kernel, kernelAddress: 0x1_0000_0100,
        byteCount: 32,
        openAccess: {
          events.append("open")
          let prior = accessOpen
          accessOpen = true
          return prior
        },
        copyBytes: {
          events.append(accessOpen ? "copy-inside" : "copy-outside")
          return true
        },
        closeAccess: { prior in
          events.append("close")
          accessOpen = prior
        })
      XCTAssertEqual(outcome, .copied)
      XCTAssertEqual(events, ["open", "copy-inside", "close"])
      XCTAssertFalse(accessOpen)

      accessOpen = true
      events = []
      let nestedPrior = gate.copy(
        userRange: user, userAddress: 0x2000,
        kernelRange: kernel, kernelAddress: 0x1_0000_0100,
        byteCount: 1,
        openAccess: {
          events.append("open")
          let prior = accessOpen
          accessOpen = true
          return prior
        },
        copyBytes: { true },
        closeAccess: { prior in
          events.append("close")
          accessOpen = prior
        })
      XCTAssertEqual(nestedPrior, .copied)
      XCTAssertEqual(events, ["open", "close"])
      XCTAssertTrue(accessOpen, "closing must restore an already-open outer state")
    }
  }

  func testCopyFailureStillClosesAndOpenFailureLeavesGateReusable() {
    withGate { gate in
      var accessOpen = false
      var closeCount = 0
      let failedCopy = gate.copy(
        userRange: user, userAddress: 0x1000,
        kernelRange: kernel, kernelAddress: 0x1_0000_0000,
        byteCount: 8,
        openAccess: {
          accessOpen = true
          return false
        },
        copyBytes: { false },
        closeAccess: { prior in
          closeCount += 1
          accessOpen = prior
        })
      XCTAssertEqual(failedCopy, .copyFailed)
      XCTAssertEqual(closeCount, 1)
      XCTAssertFalse(accessOpen)

      var copyRan = false
      let failedOpen = gate.copy(
        userRange: user, userAddress: 0x1000,
        kernelRange: kernel, kernelAddress: 0x1_0000_0000,
        byteCount: 8,
        openAccess: { nil as Bool? },
        copyBytes: {
          copyRan = true
          return true
        },
        closeAccess: { (_: Bool) in
          XCTFail("no access token exists after a refused open")
        })
      XCTAssertEqual(failedOpen, .openFailed)
      XCTAssertFalse(copyRan)

      let reusable = gate.copy(
        userRange: user, userAddress: 0x1000,
        kernelRange: kernel, kernelAddress: 0x1_0000_0000,
        byteCount: 8,
        openAccess: { false },
        copyBytes: { true },
        closeAccess: { _ in })
      XCTAssertEqual(reusable, .copied)
    }
  }

  func testCompleteIntervalsAreValidatedBeforeOpening() {
    withGate { gate in
      func rejection(
        userAddress: UInt64, kernelAddress: UInt64, byteCount: UInt64,
        userRange: Range<UInt64>? = nil, kernelRange: Range<UInt64>? = nil
      ) -> UserCopyOutcome {
        gate.copy(
          userRange: userRange ?? user, userAddress: userAddress,
          kernelRange: kernelRange ?? kernel, kernelAddress: kernelAddress,
          byteCount: byteCount,
          openAccess: {
            XCTFail("invalid copy opened user access")
            return false
          },
          copyBytes: {
            XCTFail("invalid copy ran")
            return true
          },
          closeAccess: { _ in
            XCTFail("invalid copy closed access")
          })
      }

      XCTAssertEqual(
        rejection(userAddress: 0x7000, kernelAddress: 0x1_0000_0000, byteCount: 0x1001),
        .invalidRange)
      XCTAssertEqual(
        rejection(userAddress: 0x1000, kernelAddress: 0x1_0000_7000, byteCount: 0x1001),
        .invalidRange)
      XCTAssertEqual(
        rejection(userAddress: 0xfff, kernelAddress: 0x1_0000_0000, byteCount: 1),
        .invalidRange)
      XCTAssertEqual(
        rejection(userAddress: UInt64.max - 1, kernelAddress: 0x1_0000_0000, byteCount: 2),
        .invalidRange)
      XCTAssertEqual(
        rejection(
          userAddress: 0x1000, kernelAddress: 0x1000, byteCount: 1,
          userRange: 0x1000..<0x2000, kernelRange: 0x1800..<0x2800),
        .invalidRange,
        "overlapping user and kernel layout descriptions are not a valid split address space")

      var opened = false
      let exactEnd = gate.copy(
        userRange: user, userAddress: 0x7000,
        kernelRange: kernel, kernelAddress: 0x1_0000_7000,
        byteCount: 0x1000,
        openAccess: {
          opened = true
          return false
        },
        copyBytes: { true },
        closeAccess: { _ in })
      XCTAssertEqual(exactEnd, .copied)
      XCTAssertTrue(opened)
    }
  }

  func testZeroLengthCopyNeverOpensAccess() {
    withGate { gate in
      let outcome = gate.copy(
        userRange: user, userAddress: UInt64.max,
        kernelRange: kernel, kernelAddress: UInt64.max,
        byteCount: 0,
        openAccess: {
          XCTFail("zero-length copy opened user access")
          return false
        },
        copyBytes: {
          XCTFail("zero-length copy invoked the copy primitive")
          return false
        },
        closeAccess: { _ in
          XCTFail("zero-length copy closed access")
        })
      XCTAssertEqual(outcome, .copied)
    }
  }

  func testNestedCopyIsRejectedWithoutDisturbingOuterWindow() {
    withGate { gate in
      var events: [String] = []
      var innerOutcome: UserCopyOutcome?
      let outerOutcome = gate.copy(
        userRange: user, userAddress: 0x2000,
        kernelRange: kernel, kernelAddress: 0x1_0000_0100,
        byteCount: 16,
        openAccess: {
          events.append("open-outer")
          return true
        },
        copyBytes: {
          events.append("copy-outer")
          innerOutcome = gate.copy(
            userRange: user, userAddress: 0x2000,
            kernelRange: kernel, kernelAddress: 0x1_0000_0100,
            byteCount: 1,
            openAccess: {
              events.append("open-inner")
              return true
            },
            copyBytes: {
              events.append("copy-inner")
              return true
            },
            closeAccess: { _ in
              events.append("close-inner")
            })
          return true
        },
        closeAccess: { _ in
          events.append("close-outer")
        })
      XCTAssertEqual(outerOutcome, .copied)
      XCTAssertEqual(innerOutcome, .busy)
      XCTAssertEqual(events, ["open-outer", "copy-outer", "close-outer"])

      let reusable = gate.copy(
        userRange: user, userAddress: 0x2000,
        kernelRange: kernel, kernelAddress: 0x1_0000_0100,
        byteCount: 1,
        openAccess: { true },
        copyBytes: { true },
        closeAccess: { _ in })
      XCTAssertEqual(reusable, .copied)
    }
  }
}
