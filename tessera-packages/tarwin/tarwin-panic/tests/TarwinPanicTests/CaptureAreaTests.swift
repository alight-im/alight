import Foundation
import XCTest

@testable import TarwinPanic

final class CaptureAreaTests: XCTestCase {
  private func withArea(
    cpus: UInt32 = 4, registers: UInt32 = 16, frames: UInt32 = 4,
    _ body: (borrowing PanicCaptureArea) -> Void
  ) {
    let bytes = PanicCaptureArea.bytesRequired(
      cpuCount: cpus, registerCapacity: registers, frameCapacity: frames)!
    let storage = UnsafeMutableRawBufferPointer.allocate(byteCount: bytes, alignment: 8)
    defer { storage.deallocate() }
    // Stale contents must not leak into a record.
    storage.initializeMemory(as: UInt8.self, repeating: 0xa5)
    let area = PanicCaptureArea(
      storage: storage, cpuCount: cpus, registerCapacity: registers, frameCapacity: frames)!
    body(area)
  }

  func testACaptureIsReadableOnlyOncePublished() {
    withArea { area in
      XCTAssertTrue(area.begin(cpu: 1))
      XCTAssertTrue(area.putRegisterByte(cpu: 1, offset: 0, 0x11))
      XCTAssertTrue(area.putRegisterByte(cpu: 1, offset: 5, 0x55))
      XCTAssertTrue(area.appendFrame(cpu: 1, 0xaaaa))
      XCTAssertTrue(area.appendFrame(cpu: 1, 0xbbbb))
      XCTAssertFalse(area.isCaptured(cpu: 1))
      XCTAssertEqual(area.registerByteCount(cpu: 1), 0)
      XCTAssertEqual(area.frameCount(cpu: 1), 0)
      XCTAssertEqual(area.status(cpu: 1), .unresponsive)

      XCTAssertTrue(area.finish(cpu: 1, source: .nonMaskable))
      XCTAssertEqual(area.status(cpu: 1), .captured(.nonMaskable))
      XCTAssertEqual(area.registerByteCount(cpu: 1), 6)
      XCTAssertEqual(area.registerByte(cpu: 1, offset: 0), 0x11)
      XCTAssertEqual(area.registerByte(cpu: 1, offset: 3), 0, "unwritten bytes read as zero")
      XCTAssertEqual(area.registerByte(cpu: 1, offset: 5), 0x55)
      XCTAssertEqual(area.frameCount(cpu: 1), 2)
      XCTAssertEqual(area.frame(cpu: 1, index: 0), 0xaaaa)
      XCTAssertEqual(area.frame(cpu: 1, index: 1), 0xbbbb)
      XCTAssertEqual(area.frame(cpu: 1, index: 2), 0)
    }
  }

  func testASlotIsWrittenOnce() {
    withArea { area in
      XCTAssertTrue(area.begin(cpu: 0))
      XCTAssertFalse(area.begin(cpu: 0), "a second stop on the same CPU")
      XCTAssertTrue(area.finish(cpu: 0, source: .interrupt))
      XCTAssertFalse(area.begin(cpu: 0))
      XCTAssertFalse(area.finish(cpu: 0, source: .nonMaskable))
      XCTAssertEqual(area.status(cpu: 0), .captured(.interrupt))
    }
  }

  func testCapacitiesBoundWhatACPUCanWrite() {
    withArea(registers: 4, frames: 2) { area in
      XCTAssertTrue(area.begin(cpu: 2))
      XCTAssertTrue(area.putRegisterByte(cpu: 2, offset: 3, 1))
      XCTAssertFalse(area.putRegisterByte(cpu: 2, offset: 4, 1))
      XCTAssertTrue(area.appendFrame(cpu: 2, 1))
      XCTAssertTrue(area.appendFrame(cpu: 2, 2))
      XCTAssertFalse(area.appendFrame(cpu: 2, 3))
      XCTAssertTrue(area.finish(cpu: 2, source: .interrupt))
      XCTAssertEqual(area.frameCount(cpu: 2), 2)
      // The neighbouring slots are untouched.
      XCTAssertEqual(area.status(cpu: 1), .unresponsive)
      XCTAssertEqual(area.status(cpu: 3), .unresponsive)
      XCTAssertFalse(area.begin(cpu: 4))
      XCTAssertFalse(area.putRegisterByte(cpu: 4, offset: 0, 1))
      XCTAssertFalse(area.appendFrame(cpu: 4, 1))
    }
  }

  func testSealingFixesWhatTheRecordSays() {
    withArea { area in
      // Never answered.
      XCTAssertEqual(area.seal(cpu: 0, online: true), .unresponsive)
      XCTAssertFalse(area.begin(cpu: 0), "a late answer is refused")
      // Answered but had not finished.
      XCTAssertTrue(area.begin(cpu: 1))
      XCTAssertTrue(area.putRegisterByte(cpu: 1, offset: 0, 9))
      XCTAssertEqual(area.seal(cpu: 1, online: true), .unresponsive)
      XCTAssertFalse(area.finish(cpu: 1, source: .interrupt))
      XCTAssertEqual(area.registerByteCount(cpu: 1), 0)
      // Offline.
      XCTAssertEqual(area.seal(cpu: 2, online: false), .offline)
      // Published before the seal: the capture stands.
      XCTAssertTrue(area.begin(cpu: 3))
      XCTAssertTrue(area.finish(cpu: 3, source: .interrupt))
      XCTAssertEqual(area.seal(cpu: 3, online: true), .captured(.interrupt))
    }
  }

  func testEveryCPUHasARecordPayloadWhateverBecameOfIt() {
    withArea { area in
      XCTAssertTrue(area.begin(cpu: 0))
      XCTAssertTrue(area.putRegisterByte(cpu: 0, offset: 0, 0x42))
      XCTAssertTrue(area.finish(cpu: 0, source: .panicking))
      _ = area.seal(cpu: 1, online: true)
      _ = area.seal(cpu: 2, online: false)
      var statusBytes = Set<UInt8>()
      for cpu in 0..<3 as Range<UInt32> {
        XCTAssertGreaterThan(area.recordRegisterByteCount(cpu: cpu), 0)
        statusBytes.insert(area.recordRegisterByte(cpu: cpu, offset: 0))
      }
      XCTAssertEqual(statusBytes.count, 3, "captured, unresponsive and offline are distinguishable")
      XCTAssertEqual(area.recordRegisterByteCount(cpu: 0), 2)
      XCTAssertEqual(area.recordRegisterByte(cpu: 0, offset: 1), 0x42)
      XCTAssertEqual(area.recordRegisterByteCount(cpu: 1), 1)
    }
  }

  func testGeometryIsValidated() {
    XCTAssertNil(PanicCaptureArea.bytesRequired(cpuCount: 0, registerCapacity: 8, frameCapacity: 1))
    XCTAssertNil(PanicCaptureArea.bytesRequired(cpuCount: 1, registerCapacity: 0, frameCapacity: 1))
    XCTAssertNotNil(
      PanicCaptureArea.bytesRequired(cpuCount: 4096, registerCapacity: 8, frameCapacity: 1))
    XCTAssertNil(
      PanicCaptureArea.bytesRequired(cpuCount: 4097, registerCapacity: 8, frameCapacity: 1))
    let bytes = PanicCaptureArea.bytesRequired(cpuCount: 2, registerCapacity: 8, frameCapacity: 1)!
    let storage = UnsafeMutableRawBufferPointer.allocate(byteCount: bytes + 8, alignment: 8)
    defer { storage.deallocate() }
    let short = UnsafeMutableRawBufferPointer(rebasing: storage[0..<(bytes - 1)])
    XCTAssertTrue(
      PanicCaptureArea(storage: short, cpuCount: 2, registerCapacity: 8, frameCapacity: 1) == nil)
    let skewed = UnsafeMutableRawBufferPointer(rebasing: storage[1..<(bytes + 1)])
    XCTAssertTrue(
      PanicCaptureArea(storage: skewed, cpuCount: 2, registerCapacity: 8, frameCapacity: 1) == nil)
  }

  /// CPUs answering while the panicking CPU seals: every slot ends either
  /// whole or unresponsive, and what the sealer saw is what a later reader
  /// sees.
  func testCapturesRacingTheSealAreWholeOrAbsent() {
    let cpus: UInt32 = 64
    let bytes = PanicCaptureArea.bytesRequired(
      cpuCount: cpus, registerCapacity: 64, frameCapacity: 16)!
    let storage = UnsafeMutableRawBufferPointer.allocate(byteCount: bytes, alignment: 8)
    let holder = UnsafeMutablePointer<PanicCaptureArea>.allocate(capacity: 1)
    defer {
      holder.deinitialize(count: 1)
      holder.deallocate()
      storage.deallocate()
    }
    struct Shared: @unchecked Sendable { let area: UnsafeMutablePointer<PanicCaptureArea> }
    for round in 0..<50 {
      holder.initialize(
        to: PanicCaptureArea(
          storage: storage, cpuCount: cpus, registerCapacity: 64, frameCapacity: 16)!)
      let shared = Shared(area: holder)
      let sealed = UnsafeMutablePointer<PanicCaptureStatus>.allocate(capacity: Int(cpus))
      sealed.initialize(repeating: .offline, count: Int(cpus))
      defer { sealed.deallocate() }
      struct Statuses: @unchecked Sendable { let base: UnsafeMutablePointer<PanicCaptureStatus> }
      let statuses = Statuses(base: sealed)
      DispatchQueue.concurrentPerform(iterations: 9) { worker in
        if worker == 8 {
          for cpu in 0..<cpus {
            statuses.base[Int(cpu)] = shared.area.pointee.seal(cpu: cpu, online: true)
          }
          return
        }
        for cpu in stride(from: UInt32(worker), to: cpus, by: 8) {
          guard shared.area.pointee.begin(cpu: cpu) else { continue }
          for offset in 0..<64 as Range<UInt32> {
            _ = shared.area.pointee.putRegisterByte(
              cpu: cpu, offset: offset, UInt8(truncatingIfNeeded: cpu ^ offset))
          }
          for frame in 0..<16 as Range<UInt64> {
            _ = shared.area.pointee.appendFrame(cpu: cpu, UInt64(cpu) << 16 | frame)
          }
          _ = shared.area.pointee.finish(cpu: cpu, source: .interrupt)
        }
      }
      for cpu in 0..<cpus {
        let status = holder.pointee.status(cpu: cpu)
        XCTAssertEqual(status, sealed[Int(cpu)], "round \(round) cpu \(cpu)")
        guard status == .captured(.interrupt) else {
          XCTAssertEqual(status, .unresponsive)
          XCTAssertEqual(holder.pointee.registerByteCount(cpu: cpu), 0)
          continue
        }
        XCTAssertEqual(holder.pointee.registerByteCount(cpu: cpu), 64)
        XCTAssertEqual(holder.pointee.frameCount(cpu: cpu), 16)
        for offset in 0..<64 as Range<UInt32> {
          XCTAssertEqual(
            holder.pointee.registerByte(cpu: cpu, offset: offset),
            UInt8(truncatingIfNeeded: cpu ^ offset))
        }
        for frame in 0..<16 as Range<UInt32> {
          XCTAssertEqual(
            holder.pointee.frame(cpu: cpu, index: frame), UInt64(cpu) << 16 | UInt64(frame))
        }
      }
      holder.deinitialize(count: 1)
    }
    holder.initialize(
      to: PanicCaptureArea(
        storage: storage, cpuCount: cpus, registerCapacity: 64, frameCapacity: 16)!)
  }
}
