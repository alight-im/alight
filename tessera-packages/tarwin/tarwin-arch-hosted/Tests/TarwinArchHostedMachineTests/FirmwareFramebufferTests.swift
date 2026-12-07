import KCore
import XCTest

@testable import TarwinArchHostedMachine

/// The firmware framebuffer behind the early console and the boot splash
/// (sections 4.2 and 6.6, Appendix A.1).
final class FirmwareFramebufferTests: XCTestCase {
  /// What an early console does with the boot information block's
  /// framebuffer fields: it knows only them and the mapping.
  private struct Painter {
    let machine: HostedMachine
    let base: UInt64
    let description: HostedFramebufferDescription

    func value(red: UInt8, green: UInt8, blue: UInt8) -> UInt64 {
      description.format == 0
        ? UInt64(red) | UInt64(green) << 8 | UInt64(blue) << 16
        : UInt64(blue) | UInt64(green) << 8 | UInt64(red) << 16
    }

    func address(x: UInt32, y: UInt32) -> UInt64 {
      base + (UInt64(y) * UInt64(description.stride) + UInt64(x)) * 4
    }

    func fill(x: UInt32, y: UInt32, width: UInt32, height: UInt32, _ value: UInt64) {
      for row in y..<(y + height) {
        for column in x..<(x + width) {
          XCTAssertTrue(machine.mmioStore(value, to: address(x: column, y: row), width: 4))
        }
      }
    }
  }

  private func makePlatform(
    width: UInt32 = 64, height: UInt32 = 48, stride: UInt32? = nil,
    format: HostedPixelFormat = .blueGreenRed
  ) throws -> (HostedResetDomain, HostedFramebuffer) {
    let domain = try XCTUnwrap(HostedResetDomain(reservedBytes: 0))
    let mode = try XCTUnwrap(
      HostedFramebufferMode(width: width, height: height, stride: stride, format: format))
    let framebuffer = try XCTUnwrap(domain.installFramebuffer(mode: mode))
    return (domain, framebuffer)
  }

  private func boot(_ domain: HostedResetDomain) throws -> (HostedMachine, Painter) {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1, resetDomain: domain))
    let mapping = try XCTUnwrap(machine.mapFramebuffer())
    return (
      machine,
      Painter(machine: machine, base: mapping.base, description: domain.framebufferDescription)
    )
  }

  func testWhatTheKernelDrawsFromTheDescriptionIsWhatTheDisplayShows() throws {
    for format in [HostedPixelFormat.redGreenBlue, .blueGreenRed] {
      let (domain, framebuffer) = try makePlatform(stride: 80, format: format)
      let (machine, painter) = try boot(domain)
      let amber = HostedPixel(red: 0xF0, green: 0xA0, blue: 0x10)
      machine.run(cpu: 0) {
        painter.fill(
          x: 8, y: 4, width: 16, height: 10, painter.value(red: 0xF0, green: 0xA0, blue: 0x10))
        machine.mmioOrder()
      }
      XCTAssertEqual(framebuffer.pixel(x: 8, y: 4), amber)
      XCTAssertEqual(framebuffer.pixel(x: 23, y: 13), amber)
      XCTAssertEqual(framebuffer.pixel(x: 7, y: 4), .black)
      XCTAssertEqual(framebuffer.pixel(x: 24, y: 13), .black)
      XCTAssertEqual(framebuffer.pixel(x: 8, y: 14), .black)
      XCTAssertEqual(
        framebuffer.countPixels(in: framebuffer.displayArea, otherThan: .black), 160,
        "exactly the rectangle, in a mode whose rows are longer than the display")
      XCTAssertEqual(
        framebuffer.countPixels(
          in: HostedDisplayArea(x: 8, y: 4, width: 16, height: 10), otherThan: amber), 0)
    }
  }

  func testTheModeRoundTripsEveryColourAndTheUnusedByteShowsNothing() throws {
    for format in [HostedPixelFormat.redGreenBlue, .blueGreenRed] {
      let mode = try XCTUnwrap(HostedFramebufferMode(width: 4, height: 4, format: format))
      for sample in [
        HostedPixel(red: 1, green: 2, blue: 3), HostedPixel(red: 255, green: 0, blue: 128),
        HostedPixel.black,
      ] {
        XCTAssertEqual(mode.decode(mode.encode(sample)), sample)
        XCTAssertEqual(mode.decode(mode.encode(sample) | 0xFF00_0000), sample)
      }
    }
    let red = HostedPixel(red: 255, green: 0, blue: 0)
    let one = try XCTUnwrap(HostedFramebufferMode(width: 1, height: 1, format: .redGreenBlue))
    let other = try XCTUnwrap(HostedFramebufferMode(width: 1, height: 1, format: .blueGreenRed))
    XCTAssertNotEqual(one.encode(red), other.encode(red), "the formats differ in where red is")
  }

  func testPaddingPastTheWidthIsMemoryTheDisplayNeverShows() throws {
    let (domain, framebuffer) = try makePlatform(width: 16, height: 8, stride: 24)
    let (machine, painter) = try boot(domain)
    machine.run(cpu: 0) {
      let padding = painter.base + 16 * 4
      XCTAssertTrue(machine.mmioStore(0x00FF_FFFF, to: padding, width: 4))
      XCTAssertEqual(machine.mmioLoad(padding, width: 4), 0x00FF_FFFF, "it is memory")
    }
    XCTAssertEqual(framebuffer.countPixels(in: framebuffer.displayArea, otherThan: .black), 0)
    XCTAssertNil(framebuffer.pixel(x: 16, y: 0))
    XCTAssertNil(framebuffer.pixel(x: 0, y: 8))
    XCTAssertNil(
      framebuffer.countPixels(
        in: HostedDisplayArea(x: 10, y: 0, width: 7, height: 1), otherThan: .black))
    XCTAssertNil(
      framebuffer.countPixels(
        in: HostedDisplayArea(x: 0, y: 0, width: 0, height: 1), otherThan: .black))
  }

  func testStoresAreHeldUntilTheBarrierAndSubwordStoresChangeOneChannel() throws {
    let (domain, framebuffer) = try makePlatform(format: .blueGreenRed)
    let (machine, painter) = try boot(domain)
    machine.run(cpu: 0) {
      let at = painter.address(x: 3, y: 2)
      XCTAssertTrue(machine.mmioStore(0x0011_2233, to: at, width: 4))
      XCTAssertEqual(framebuffer.pixel(x: 3, y: 2), .black, "write-combined: not there yet")
      machine.mmioOrder()
      XCTAssertEqual(framebuffer.pixel(x: 3, y: 2), HostedPixel(red: 0x11, green: 0x22, blue: 0x33))
      // The second byte of a pixel is green in either format.
      XCTAssertTrue(machine.mmioStore(0xEE, to: at + 1, width: 1))
      XCTAssertEqual(
        machine.mmioLoad(at, width: 4), 0x0011_EE33, "a load sees what was stored before it")
      XCTAssertEqual(framebuffer.pixel(x: 3, y: 2), HostedPixel(red: 0x11, green: 0xEE, blue: 0x33))
      // Two pixels in one eight-byte store.
      XCTAssertTrue(machine.mmioStore(0x00AA_0000_0000_00BB, to: painter.address(x: 4, y: 0), width: 8))
      machine.mmioOrder()
      XCTAssertEqual(framebuffer.pixel(x: 4, y: 0), HostedPixel(red: 0, green: 0, blue: 0xBB))
      XCTAssertEqual(framebuffer.pixel(x: 5, y: 0), HostedPixel(red: 0xAA, green: 0, blue: 0))
    }
  }

  func testAccessOutsideTheApertureDoesNotReachIt() throws {
    let (domain, framebuffer) = try makePlatform(width: 8, height: 8)
    let (machine, painter) = try boot(domain)
    machine.run(cpu: 0) {
      let end = painter.base + framebuffer.apertureBytes
      XCTAssertFalse(machine.mmioStore(1, to: end, width: 4))
      XCTAssertNil(machine.mmioLoad(end, width: 4))
      XCTAssertFalse(machine.mmioStore(1, to: end - 4, width: 8), "runs past the end")
      XCTAssertFalse(machine.mmioStore(1, to: painter.base + 2, width: 4), "not aligned")
    }
    // A mapping longer than the aperture reads all ones past it and loses stores.
    let long = try XCTUnwrap(
      machine.mapDeviceMemory(framebuffer, byteCount: framebuffer.apertureBytes + 64))
    machine.run(cpu: 0) {
      XCTAssertTrue(machine.mmioStore(7, to: long.base + framebuffer.apertureBytes, width: 4))
      XCTAssertEqual(machine.mmioLoad(long.base + framebuffer.apertureBytes, width: 4), 0xFFFF_FFFF)
      XCTAssertEqual(machine.mmioLoad(long.base + framebuffer.apertureBytes + 8, width: 8), .max)
    }
    XCTAssertEqual(framebuffer.countPixels(in: framebuffer.displayArea, otherThan: .black), 0)
  }

  func testTheDirectKernelApertureIsExactMemoryAndItsSlotIsReleased() throws {
    let (domain, framebuffer) = try makePlatform(width: 16, height: 8, stride: 24)
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1, resetDomain: domain))
    do {
      let aperture = try XCTUnwrap(machine.mapFramebufferAperture())
      XCTAssertEqual(aperture.physicalBase, framebuffer.physicalBase)
      XCTAssertEqual(aperture.mode, framebuffer.mode)
      XCTAssertEqual(UInt64(aperture.bytes.count), framebuffer.apertureBytes)
      aperture.bytes.storeBytes(of: UInt32(0x00ff_ffff), toByteOffset: 0, as: UInt32.self)
      XCTAssertEqual(
        framebuffer.pixel(x: 0, y: 0), HostedPixel(red: 255, green: 255, blue: 255),
        "immediate visibility is a valid write-combining drain")
      aperture.orderingBarrier()
      XCTAssertEqual(aperture.bytes.loadUnaligned(fromByteOffset: 0, as: UInt32.self), 0x00ff_ffff)
    }

    // The direct object consumes the same fixed device-mapping slot as the
    // explicit MMIO mapping. More live mappings than the machine has slots
    // must fail, while destruction must make every slot available again.
    var held: [HostedFramebufferPixelMapping] = []
    for _ in 0..<HostedMachine.maximumDeviceMappings {
      held.append(try XCTUnwrap(machine.mapFramebufferAperture()))
    }
    XCTAssertNil(machine.mapFramebufferAperture(), "the fixed mapping table is full")
    held.removeAll()
    for round in 0..<8 {
      do {
        let aperture = try XCTUnwrap(
          machine.mapFramebufferAperture(), "round \(round): teardown did not release the slot")
        XCTAssertEqual(UInt64(aperture.bytes.count), framebuffer.apertureBytes)
      }
    }
  }

  func testAHeadlessPlatformDescribesNoFramebufferAndAPlatformHasOneDisplay() throws {
    let headless = try XCTUnwrap(HostedResetDomain(reservedBytes: 0))
    XCTAssertNil(headless.framebuffer)
    XCTAssertEqual(headless.framebufferDescription, .none)
    XCTAssertEqual(headless.framebufferDescription.base, 0)
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1, resetDomain: headless))
    XCTAssertNil(machine.mapFramebuffer())

    let (domain, framebuffer) = try makePlatform()
    let mode = try XCTUnwrap(HostedFramebufferMode(width: 8, height: 8))
    XCTAssertNil(domain.installFramebuffer(mode: mode), "it already has one")
    XCTAssertTrue(domain.framebuffer === framebuffer)
    let description = domain.framebufferDescription
    XCTAssertEqual(description.base, framebuffer.physicalBase)
    XCTAssertEqual(description.width, framebuffer.mode.width)
    XCTAssertEqual(description.height, framebuffer.mode.height)
    XCTAssertEqual(description.stride, framebuffer.mode.stride)
    XCTAssertEqual(description.format, framebuffer.mode.format.rawValue)
  }

  func testModesAndAperturesAPlatformCannotHaveAreRefused() throws {
    XCTAssertNil(HostedFramebufferMode(width: 0, height: 8))
    XCTAssertNil(HostedFramebufferMode(width: 8, height: 0))
    XCTAssertNil(HostedFramebufferMode(width: 8, height: 8, stride: 7))
    XCTAssertNil(HostedFramebufferMode(width: .max, height: .max))
    let mode = try XCTUnwrap(HostedFramebufferMode(width: 8, height: 8))
    XCTAssertNil(HostedFramebuffer(mode: mode, physicalBase: 0), "zero means none in the block")
    XCTAssertNil(HostedFramebuffer(mode: mode, physicalBase: HostedFramebuffer.baseAlignment + 1))
    let top = UInt64.max - HostedFramebuffer.baseAlignment + 1
    let tall = try XCTUnwrap(HostedFramebufferMode(width: 64, height: 64))
    XCTAssertNil(HostedFramebuffer(mode: tall, physicalBase: top), "runs past the address space")
    XCTAssertNotNil(HostedFramebuffer(mode: mode, physicalBase: top), "ends with it")
    XCTAssertNotNil(HostedFramebuffer(mode: mode, physicalBase: HostedFramebuffer.baseAlignment))
  }

  func testTheDisplayOutlivesASoftRebootAndAResetBlanksIt() throws {
    let (domain, framebuffer) = try makePlatform()
    let (first, painter) = try boot(domain)
    let splash = HostedPixel(red: 0x20, green: 0x40, blue: 0x80)
    first.run(cpu: 0) {
      painter.fill(x: 0, y: 0, width: 4, height: 4, painter.value(red: 0x20, green: 0x40, blue: 0x80))
      first.mmioOrder()
      XCTAssertNil(first.enterKernel(blockAddress: 0x1000, quiesceStarted: first.counter()))
    }
    XCTAssertNotNil(domain.takeKernelEntry())
    XCTAssertEqual(framebuffer.pixel(x: 3, y: 3), splash, "no firmware ran")
    XCTAssertEqual(domain.framebufferDescription.base, framebuffer.physicalBase)
    XCTAssertEqual(framebuffer.modeSetCount, 1)
    XCTAssertTrue(first.powerOff())

    // The next kernel draws on what the previous one left.
    let (second, next) = try boot(domain)
    second.run(cpu: 0) {
      XCTAssertEqual(
        second.mmioLoad(next.address(x: 3, y: 3), width: 4),
        next.value(red: 0x20, green: 0x40, blue: 0x80))
      XCTAssertTrue(second.reset(.warm))
    }
    XCTAssertEqual(framebuffer.countPixels(in: framebuffer.displayArea, otherThan: .black), 0)
    XCTAssertEqual(framebuffer.modeSetCount, 2)
    XCTAssertTrue(second.powerOff())

    let (third, last) = try boot(domain)
    third.run(cpu: 0) {
      last.fill(x: 0, y: 0, width: 1, height: 1, last.value(red: 1, green: 1, blue: 1))
      third.mmioOrder()
      XCTAssertTrue(third.reset(.cold))
    }
    XCTAssertEqual(framebuffer.pixel(x: 0, y: 0), .black)
    XCTAssertEqual(framebuffer.modeSetCount, 3)
    XCTAssertTrue(third.powerOff())
  }

  func testOnceADriverTakesTheDisplayTheApertureIsNeitherShownNorDescribedUntilAReset() throws {
    let (domain, framebuffer) = try makePlatform()
    let (machine, painter) = try boot(domain)
    machine.run(cpu: 0) {
      painter.fill(x: 0, y: 0, width: 2, height: 2, painter.value(red: 9, green: 9, blue: 9))
      machine.mmioOrder()
      XCTAssertTrue(framebuffer.takeDisplay())
      XCTAssertFalse(framebuffer.takeDisplay(), "taken once")
      XCTAssertFalse(framebuffer.isDisplayed)
      XCTAssertNil(framebuffer.pixel(x: 0, y: 0))
      XCTAssertNil(framebuffer.countPixels(in: framebuffer.displayArea, otherThan: .black))
      XCTAssertEqual(domain.framebufferDescription, .none)
      XCTAssertNil(machine.mapFramebuffer(), "nothing to draw an early console on")
      // The mapping made before is still memory; nothing of it shows.
      XCTAssertTrue(machine.mmioStore(5, to: painter.base, width: 4))
      XCTAssertEqual(machine.mmioLoad(painter.base, width: 4), 5)
      // A soft reboot hands the next kernel a block with no framebuffer.
      XCTAssertNil(machine.enterKernel(blockAddress: 0x1000, quiesceStarted: machine.counter()))
    }
    XCTAssertEqual(domain.framebufferDescription, .none)
    XCTAssertTrue(machine.powerOff())

    let next = try XCTUnwrap(HostedMachine(cpuCount: 1, resetDomain: domain))
    XCTAssertNil(next.mapFramebuffer())
    next.run(cpu: 0) { XCTAssertTrue(next.reset(.warm)) }
    XCTAssertTrue(framebuffer.isDisplayed, "the firmware set its mode again")
    XCTAssertEqual(domain.framebufferDescription.base, framebuffer.physicalBase)
    XCTAssertEqual(framebuffer.pixel(x: 0, y: 0), .black)
    XCTAssertTrue(next.powerOff())
  }

  func testCPUsDrawingDifferentRowsAtOnceLoseNothing() throws {
    let (domain, framebuffer) = try makePlatform(width: 128, height: 8)
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 4, resetDomain: domain))
    let mapping = try XCTUnwrap(machine.mapFramebuffer())
    let painter = Painter(
      machine: machine, base: mapping.base, description: domain.framebufferDescription)
    let threads = try (0..<4).map { cpu in
      try XCTUnwrap(machine.start(cpu: cpu) {
        for round in 0..<50 {
          let shade = UInt8(round + 1)
          for row in [UInt32(cpu), UInt32(cpu + 4)] {
            painter.fill(
              x: 0, y: row, width: 128, height: 1,
              painter.value(red: shade, green: UInt8(cpu), blue: 0))
          }
        }
        machine.mmioOrder()
      })
    }
    threads.forEach { $0.join() }
    for row in UInt32(0)..<8 {
      let expected = HostedPixel(red: 50, green: UInt8(row % 4), blue: 0)
      XCTAssertEqual(
        framebuffer.countPixels(
          in: HostedDisplayArea(x: 0, y: row, width: 128, height: 1), otherThan: expected), 0)
    }
  }
}
