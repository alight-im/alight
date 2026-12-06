import XCTest
@testable import TarwinObject

final class ObjectSignalModelTests: XCTestCase {
  func testDefinedMasksMatchTheLibTesseraSignalTable() {
    XCTAssertEqual(TarwinObjectSignals.definedMask(kind: TarwinKind.port), TarwinSignal.readable)
    XCTAssertEqual(
      TarwinObjectSignals.definedMask(kind: TarwinKind.channel),
      TarwinSignal.readable | TarwinSignal.writable | TarwinSignal.peerClosed)
    XCTAssertEqual(
      TarwinObjectSignals.definedMask(kind: TarwinKind.endpoint),
      TarwinSignal.readable | TarwinSignal.writable | TarwinSignal.peerClosed
        | TarwinSignal.error)
    XCTAssertEqual(
      TarwinObjectSignals.definedMask(kind: TarwinKind.thread), TarwinSignal.terminated)
    XCTAssertEqual(
      TarwinObjectSignals.definedMask(kind: TarwinKind.process), TarwinSignal.terminated)
    XCTAssertEqual(
      TarwinObjectSignals.definedMask(kind: TarwinKind.job), TarwinSignal.terminated)
    XCTAssertEqual(
      TarwinObjectSignals.definedMask(kind: TarwinKind.event),
      TarwinSignal.signaled | TarwinSignal.peerClosed | TarwinSignal.userMask)
    XCTAssertEqual(
      TarwinObjectSignals.definedMask(kind: TarwinKind.eventPair),
      TarwinSignal.signaled | TarwinSignal.peerClosed | TarwinSignal.userMask)
    XCTAssertEqual(TarwinObjectSignals.definedMask(kind: TarwinKind.timer), TarwinSignal.signaled)
    XCTAssertEqual(TarwinObjectSignals.definedMask(kind: TarwinKind.fence), TarwinSignal.signaled)
    XCTAssertEqual(TarwinObjectSignals.definedMask(kind: TarwinKind.interrupt), TarwinSignal.signaled)
    XCTAssertEqual(
      TarwinObjectSignals.definedMask(kind: TarwinKind.watch),
      TarwinSignal.readable | TarwinSignal.peerClosed | TarwinSignal.overrun)
    XCTAssertEqual(
      TarwinObjectSignals.definedMask(kind: TarwinKind.wakeLock), TarwinSignal.peerClosed)
    XCTAssertEqual(
      TarwinObjectSignals.definedMask(kind: TarwinKind.stream),
      TarwinSignal.readable | TarwinSignal.writable | TarwinSignal.error
        | TarwinSignal.overrun)
  }

  func testKindsWithoutATableEntryHaveNoDefinedSignalVocabulary() {
    for kind in [
      TarwinKind.none, TarwinKind.memory, TarwinKind.node, TarwinKind.file,
      TarwinKind.presence,
      TarwinKind.mmioRange, TarwinKind.dmaBuffer, TarwinKind.iommuDomain,
      TarwinKind.deviceSlot, TarwinKind.virtualMachine, TarwinKind.virtualCpu,
      TarwinKind.probe, TarwinKind.resource, TarwinKind.service, TarwinKind.ring,
      TarwinKind.workInterval, TarwinKind.performanceSession, 17, 18, 999,
    ] {
      XCTAssertEqual(TarwinObjectSignals.definedMask(kind: kind), 0, "kind \(kind)")
      XCTAssertTrue(TarwinObjectSignals.waitMaskValid(kind: kind, signals: 0))
      XCTAssertFalse(TarwinObjectSignals.waitMaskValid(kind: kind, signals: TarwinSignal.readable))
    }
  }

  func testWaitMaskValidationRejectsReservedAndForeignBitsExactly() {
    XCTAssertTrue(
      TarwinObjectSignals.waitMaskValid(
        kind: TarwinKind.stream,
        signals: TarwinSignal.readable | TarwinSignal.overrun))
    XCTAssertFalse(
      TarwinObjectSignals.waitMaskValid(kind: TarwinKind.stream, signals: TarwinSignal.peerClosed))
    XCTAssertFalse(
      TarwinObjectSignals.waitMaskValid(kind: TarwinKind.event, signals: 1 << 16))
    XCTAssertFalse(
      TarwinObjectSignals.waitMaskValid(kind: TarwinKind.channel, signals: TarwinSignal.user0))
  }

  func testManualSignalUpdatesAreLimitedToEventVocabulary() {
    let manual = TarwinSignal.signaled | TarwinSignal.userMask
    XCTAssertEqual(TarwinObjectSignals.manuallySignalableMask(kind: TarwinKind.event), manual)
    XCTAssertEqual(TarwinObjectSignals.manuallySignalableMask(kind: TarwinKind.eventPair), manual)
    XCTAssertTrue(
      TarwinObjectSignals.signalUpdateValid(
        kind: TarwinKind.event, set: TarwinSignal.signaled | TarwinSignal.user0,
        clear: TarwinSignal.userMask))
    XCTAssertFalse(
      TarwinObjectSignals.signalUpdateValid(
        kind: TarwinKind.eventPair, set: TarwinSignal.peerClosed, clear: 0))
    XCTAssertFalse(
      TarwinObjectSignals.signalUpdateValid(
        kind: TarwinKind.timer, set: TarwinSignal.signaled, clear: 0))
    XCTAssertFalse(
      TarwinObjectSignals.signalUpdateValid(
        kind: TarwinKind.timer, set: 0, clear: 0))
    XCTAssertFalse(
      TarwinObjectSignals.signalUpdateValid(
        kind: TarwinKind.channel, set: TarwinSignal.user0, clear: 0))
  }

  func testEventEndpointWritableMaskIsTheSharedModel() {
    XCTAssertEqual(
      EventEndpoints.writableSignals,
      TarwinObjectSignals.manuallySignalableMask(kind: TarwinKind.eventPair))
  }

  func testSignalMaskValidationBenchmarkAtScale() {
    measureKernelOperations {
      var accepted = 0
      for iteration in 0..<4096 {
        let kind = UInt32(iteration % 64)
        let signals = UInt32(iteration & 0xff)
        if TarwinObjectSignals.waitMaskValid(kind: kind, signals: signals) { accepted += 1 }
        if TarwinObjectSignals.signalUpdateValid(
          kind: kind, set: signals, clear: UInt32(iteration >> 8))
        { accepted += 1 }
      }
      XCTAssertGreaterThan(accepted, 0)
    }
  }
}
