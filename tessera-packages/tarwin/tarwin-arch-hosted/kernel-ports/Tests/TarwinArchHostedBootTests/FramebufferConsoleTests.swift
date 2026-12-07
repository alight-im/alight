import Darwin
import TarwinArchHostedMachine
import TarwinBoot
import XCTest

@testable import TarwinArchHostedBoot

/// tarwin-boot's production framebuffer console admission and renderer over
/// the hosted machine's real firmware framebuffer aperture.
final class HostedFramebufferConsoleTests: XCTestCase {
  private struct HandoffFixture {
    var block: [UInt8]
    var map: [UInt8]
    var blockAddress: UInt64
    var mapAddress: UInt64
  }

  private func makeMachine(
    width: UInt32 = 72, height: UInt32 = 32, stride: UInt32 = 80,
    format: HostedPixelFormat = .blueGreenRed,
    physicalBase: UInt64 = 0x7000_0000
  ) throws -> (HostedMachine, HostedFramebuffer) {
    let domain = try XCTUnwrap(HostedResetDomain(reservedBytes: 0))
    let mode = try XCTUnwrap(
      HostedFramebufferMode(width: width, height: height, stride: stride, format: format))
    let framebuffer = try XCTUnwrap(
      domain.installFramebuffer(mode: mode, physicalBase: physicalBase))
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1, resetDomain: domain))
    return (machine, framebuffer)
  }

  private func handoff(
    width: UInt32, height: UInt32, stride: UInt32, format: HostedPixelFormat,
    physicalBase: UInt64, security: UInt8
  ) -> HandoffFixture {
    let regions = [
      PhysicalRegion(base: 0x10000, length: 0x1000, kind: 8, attributes: 0),
      PhysicalRegion(base: 0x12000, length: 0x1000, kind: 8, attributes: 0),
      PhysicalRegion(base: 0x20000, length: 0x1000, kind: 7, attributes: 0),
      PhysicalRegion(base: 0x40000, length: 0x1000, kind: 1, attributes: 0),
      PhysicalRegion(base: 0x50000, length: 0x1000, kind: 1, attributes: 0),
    ]
    var info = emptyBootInfo()
    info.year = 26
    info.month = 11
    info.week = 1
    info.mapAddress = 0x12000
    info.mapCount = UInt64(regions.count)
    info.deviceTree = 0x50000
    info.framebuffer = physicalBase
    info.width = width
    info.height = height
    info.stride = stride
    info.format = format.rawValue
    info.bootSet = 0x20000
    info.bootSetSize = 0x800
    info.kernelVirtual = 0xffff_8000_0000_4000
    info.kernelPhysical = 0x40000
    info.slot = 1
    info.security = security
    info.entropy0 = 0x9e37_79b9_7f4a_7c15
    var map: [UInt8] = []
    for region in regions {
      for offset in 0..<32 { map.append(regionByte(region, offset: UInt64(offset))) }
    }
    return HandoffFixture(
      block: (0..<4096).map { bootInfoByte(info, offset: UInt64($0)) },
      map: map, blockAddress: 0x10000, mapAddress: 0x12000)
  }

  private func admitHandoff(
    _ fixture: HandoffFixture, into composition: inout EarlyBootComposition
  ) -> EarlyBootCompositionFailure? {
    let history = [TarwinTrainVersion.current]
    return fixture.block.withUnsafeBytes { block in
      fixture.map.withUnsafeBytes { map in
        history.withUnsafeBufferPointer { trains in
          if case .failure(let failure) = composition.admitHandoff(
            block: block, at: fixture.blockAddress,
            map: map, at: fixture.mapAddress,
            currentTrain: .current, trainHistory: trains)
          { return failure }
          return nil
        }
      }
    }
  }

  private func admittedConsole(
    machine: HostedMachine, fixture: HandoffFixture, file: StaticString = #filePath, line: UInt = #line
  ) -> HostedFramebufferConsole? {
    var composition = EarlyBootComposition()
    if let failure = admitHandoff(fixture, into: &composition) {
      XCTFail("the hosted framebuffer handoff was not admitted: \(failure)", file: file, line: line)
      return nil
    }
    switch admitHostedFramebufferConsole(machine: machine, composition: &composition) {
    case .success(.some(let console)):
      return console
    case .success(nil):
      XCTFail("a debug handoff with a linear aperture produced no console", file: file, line: line)
      return nil
    case .failure(let failure):
      XCTFail("the hosted framebuffer console did not open: \(failure)", file: file, line: line)
      return nil
    }
  }

  func testProductionAdmissionAndRendererDrawIntoTheHostedDisplay() throws {
    let (machine, framebuffer) = try makeMachine()
    let fixture = handoff(
      width: 72, height: 32, stride: 80, format: .blueGreenRed,
      physicalBase: 0x7000_0000, security: 2)
    guard var console = admittedConsole(machine: machine, fixture: fixture) else { return }

    XCTAssertTrue(console.write("A"))
    console.orderingBarrier()

    let glyph = HostedDisplayArea(x: 0, y: 0, width: 6, height: 8)
    XCTAssertEqual(framebuffer.countPixels(in: glyph, otherThan: .black), 48)
    XCTAssertEqual(
      framebuffer.countPixels(in: framebuffer.displayArea, otherThan: .black), 48,
      "the renderer fills exactly the glyph cell it drew and no padding or neighbour")
    XCTAssertEqual(framebuffer.pixel(x: 6, y: 0), .black)
    XCTAssertEqual(framebuffer.pixel(x: 0, y: 8), .black)

    XCTAssertTrue(console.write("B"))
    console.orderingBarrier()
    XCTAssertEqual(
      framebuffer.countPixels(in: framebuffer.displayArea, otherThan: .black), 96,
      "the second production write advances to the next glyph cell")
  }

  func testTheApertureMustBeExactlyTheAdmittedPhysicalOne() throws {
    let (machine, framebuffer) = try makeMachine(physicalBase: 0x7000_1000)
    let fixture = handoff(
      width: 72, height: 32, stride: 80, format: .blueGreenRed,
      physicalBase: 0x7000_0000, security: 2)
    var composition = EarlyBootComposition()
    XCTAssertNil(admitHandoff(fixture, into: &composition))

    switch admitHostedFramebufferConsole(machine: machine, composition: &composition) {
    case .failure(.describedApertureUnavailable):
      break
    case .failure(let failure):
      XCTFail("unexpected console admission failure: \(failure)")
    case .success(.some):
      XCTFail("a different physical aperture accepted the handoff's console authority")
    case .success(nil):
      XCTFail("a positive framebuffer admission became a negative display answer")
    }
    XCTAssertEqual(
      framebuffer.countPixels(in: framebuffer.displayArea, otherThan: .black), 0,
      "the consumed admission leaves the foreign aperture untouched")
  }

  func testANonDebugImageHasOneNegativeAnswerAndNoWriter() throws {
    let (machine, framebuffer) = try makeMachine()
    let fixture = handoff(
      width: 72, height: 32, stride: 80, format: .blueGreenRed,
      physicalBase: 0x7000_0000, security: 1)
    var composition = EarlyBootComposition()
    XCTAssertNil(admitHandoff(fixture, into: &composition))

    switch admitHostedFramebufferConsole(machine: machine, composition: &composition) {
    case .success(nil):
      break
    case .success(.some):
      XCTFail("a release image received framebuffer console authority")
    case .failure(let failure):
      XCTFail("release-image console admission failed: \(failure)")
    }
    switch admitHostedFramebufferConsole(machine: machine, composition: &composition) {
    case .failure(.admission(.debugConsoleAlreadyAdmitted)):
      break
    default:
      XCTFail("the machine's negative console answer was issued twice")
    }
    XCTAssertEqual(framebuffer.countPixels(in: framebuffer.displayArea, otherThan: .black), 0)
  }

  func testSoftRebootKeepsWhatTheProductionConsoleDrew() throws {
    let (machine, framebuffer) = try makeMachine()
    let fixture = handoff(
      width: 72, height: 32, stride: 80, format: .blueGreenRed,
      physicalBase: 0x7000_0000, security: 2)
    guard var console = admittedConsole(machine: machine, fixture: fixture) else { return }
    XCTAssertTrue(console.write("A"))
    console.orderingBarrier()
    let drawn = framebuffer.countPixels(in: framebuffer.displayArea, otherThan: .black)

    machine.run(cpu: 0) {
      XCTAssertNil(machine.enterKernel(blockAddress: 0x1000, quiesceStarted: machine.counter()))
    }
    XCTAssertEqual(
      framebuffer.countPixels(in: framebuffer.displayArea, otherThan: .black), drawn,
      "no firmware ran on a soft reboot, so the console's pixels remain")
    XCTAssertTrue(machine.powerOff())
  }
}

final class HostedFramebufferConsoleBenchmarks: XCTestCase {
  private func now() -> UInt64 { clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW) }

  func testTextWriteCostDoesNotGrowWithOutputHistory() throws {
    let domain = try XCTUnwrap(HostedResetDomain(reservedBytes: 0))
    let mode = try XCTUnwrap(HostedFramebufferMode(width: 120, height: 2048))
    _ = try XCTUnwrap(domain.installFramebuffer(mode: mode, physicalBase: 0x7000_0000))
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1, resetDomain: domain))
    let fixture = handoffForBenchmark()
    var composition = EarlyBootComposition()
    let history = [TarwinTrainVersion.current]
    fixture.block.withUnsafeBytes { block in
      fixture.map.withUnsafeBytes { map in
        history.withUnsafeBufferPointer { trains in
          if case .failure(let failure) = composition.admitHandoff(
            block: block, at: 0x10000, map: map, at: 0x12000,
            currentTrain: .current, trainHistory: trains)
          { XCTFail("benchmark handoff was not admitted: \(failure)") }
        }
      }
    }
    switch admitHostedFramebufferConsole(machine: machine, composition: &composition) {
    case .success(.some(var console)):
      let smallStart = now()
      for _ in 0..<128 { XCTAssertTrue(console.write("abcdefgh")) }
      let small = (now() - smallStart) / 128
      let largeStart = now()
      for _ in 0..<384 { XCTAssertTrue(console.write("abcdefgh")) }
      let large = (now() - largeStart) / 384
      print("benchmark hosted framebuffer write: \(small) ns/write at 128, \(large) ns/write at 512")
      XCTAssertLessThan(
        large, small * 8 + 1_000,
        "output history must not make the direct aperture or renderer scan prior output")
    case .success(nil):
      XCTFail("the benchmark debug aperture produced no console")
    case .failure(let failure):
      XCTFail("the benchmark console did not open: \(failure)")
    }
  }

  private func handoffForBenchmark() -> (block: [UInt8], map: [UInt8]) {
    let regions = [
      PhysicalRegion(base: 0x10000, length: 0x1000, kind: 8, attributes: 0),
      PhysicalRegion(base: 0x12000, length: 0x1000, kind: 8, attributes: 0),
      PhysicalRegion(base: 0x20000, length: 0x1000, kind: 7, attributes: 0),
      PhysicalRegion(base: 0x40000, length: 0x1000, kind: 1, attributes: 0),
      PhysicalRegion(base: 0x50000, length: 0x1000, kind: 1, attributes: 0),
    ]
    var info = emptyBootInfo()
    info.year = 26
    info.month = 11
    info.week = 1
    info.mapAddress = 0x12000
    info.mapCount = UInt64(regions.count)
    info.deviceTree = 0x50000
    info.framebuffer = 0x7000_0000
    info.width = 120
    info.height = 2048
    info.stride = 120
    info.format = 1
    info.bootSet = 0x20000
    info.bootSetSize = 0x800
    info.kernelVirtual = 0xffff_8000_0000_4000
    info.kernelPhysical = 0x40000
    info.slot = 1
    info.security = 2
    var map: [UInt8] = []
    for region in regions {
      for offset in 0..<32 { map.append(regionByte(region, offset: UInt64(offset))) }
    }
    return ((0..<4096).map { bootInfoByte(info, offset: UInt64($0)) }, map)
  }
}
