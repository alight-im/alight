import FirmwareUpdateDevice
import TarwinDeviceKit
import UsbDfu
import UsbDfuSimulation
import UsbHost
import XCTest

/// The class driver against a simulated DFU device on a simulated xHCI.
final class DriverTests: XCTestCase {
  private func upgradeMode(_ change: (inout SimulatedDfuDevice.Options) -> Void = { _ in })
    -> SimulatedDfuDevice.Options
  {
    var options = SimulatedDfuDevice.Options()
    options.startsInUpgradeMode = true
    change(&options)
    return options
  }

  // MARK: The whole way

  /// A running device is asked into its upgrade mode, given an image, and
  /// comes back running it.
  func testADeviceIsUpgradedFromItsRunningFirmware() throws {
    let rig = try Rig()
    XCTAssertTrue(try rig.start())
    XCTAssertEqual(rig.function.mode, .runtime)
    let runtimeProduct = rig.info.descriptor.product

    try rig.call { $0.prepare(&$1) }.get()
    XCTAssertEqual(rig.driver.phase, .entering)
    try rig.run { rig.driver.state == .removed }
    XCTAssertEqual(rig.driver.state, .removed)
    XCTAssertEqual(rig.driver.phase, .entering)
    XCTAssertEqual(rig.device.detaches, 1)
    try rig.bus.settle()
    XCTAssertEqual(rig.device.mode, .upgrade)

    // The device that answers now is another node, with a driver of its own.
    try rig.connect()
    XCTAssertNotEqual(rig.info.descriptor.product, runtimeProduct)
    XCTAssertEqual(rig.function.mode, .upgrade)
    XCTAssertTrue(try rig.start())
    let image = pattern(10_000, seed: 1)
    XCTAssertEqual(try rig.write(image), .written(restarts: true))
    XCTAssertEqual(rig.driver.bytesWritten, UInt64(image.count))
    try rig.run { rig.driver.state == .removed }
    XCTAssertEqual(rig.driver.phase, .written(restarts: true))
    try rig.bus.settle()

    XCTAssertEqual(rig.device.mode, .runtime)
    XCTAssertEqual(rig.device.images[0], image)
    XCTAssertEqual(rig.device.upgrades, 1)
    try rig.connect()
    XCTAssertEqual(rig.info.descriptor.product, runtimeProduct)
    XCTAssertTrue(try rig.start())
    rig.assertClean()
  }

  /// A device that says it detaches by itself is not reset.
  func testADeviceThatDetachesByItselfIsNotReset() throws {
    var options = SimulatedDfuDevice.Options()
    options.willDetach = true
    let rig = try Rig(options)
    XCTAssertTrue(try rig.start())
    let resets = rig.device.resets
    try rig.call { $0.prepare(&$1) }.get()
    try rig.run(turns: 200) { rig.device.detaches == 1 && !rig.driver.isBusy }
    try rig.bus.settle()
    XCTAssertEqual(rig.device.detaches, 1)
    XCTAssertEqual(rig.device.resets, resets)
    XCTAssertEqual(rig.driver.state, .ready)
    XCTAssertEqual(rig.driver.phase, .entering)
    // It leaves when it is ready.
    rig.bus.model.detach(port: 1)
    try rig.run { rig.driver.state == .removed }
    XCTAssertEqual(rig.driver.phase, .entering)
    XCTAssertTrue(rig.events.contains(.removed))
    rig.assertClean()
  }

  /// A run-time interface that answers no status request is still one.
  func testARuntimeInterfaceWithoutStatusIsReady() throws {
    var options = SimulatedDfuDevice.Options()
    options.runtimeStatus = false
    let rig = try Rig(options)
    XCTAssertTrue(try rig.start())
    try rig.call { $0.prepare(&$1) }.get()
    try rig.run { rig.driver.state == .removed }
    try rig.bus.settle()
    XCTAssertEqual(rig.device.mode, .upgrade)
    rig.assertClean()
  }

  // MARK: Writing

  func testAnImageArrivesWholeWhateverItsLength() throws {
    for count in [1, 1023, 1024, 1025, 4096, 70_001] {
      let rig = try Rig(upgradeMode { $0.manifestationTolerant = true })
      XCTAssertTrue(try rig.start(), "\(count)")
      let image = pattern(count, seed: count)
      XCTAssertEqual(try rig.write(image, piece: 777), .written(restarts: false), "\(count)")
      XCTAssertEqual(rig.device.images[0], image, "\(count)")
      XCTAssertEqual(rig.device.blocksTaken, (count + 1023) / 1024, "\(count)")
      XCTAssertEqual(rig.driver.bytesWritten, UInt64(count), "\(count)")
      XCTAssertEqual(rig.driver.state, .ready, "\(count)")
      XCTAssertEqual(rig.device.mode, .upgrade, "\(count)")
      rig.assertClean()
    }
  }

  /// A tolerant device takes one image after another, and one per memory.
  func testImagesGoToTheMemoryTheyAreFor() throws {
    let rig = try Rig(upgradeMode {
      $0.manifestationTolerant = true
      $0.targets = 3
    })
    XCTAssertTrue(try rig.start())
    XCTAssertEqual(rig.function.settings.count, 3)
    let first = pattern(3000, seed: 1)
    let second = pattern(2000, seed: 2)
    XCTAssertEqual(try rig.write(first, target: 2), .written(restarts: false))
    XCTAssertEqual(try rig.write(second, target: 1), .written(restarts: false))
    XCTAssertEqual(rig.device.images[2], first)
    XCTAssertEqual(rig.device.images[1], second)
    XCTAssertEqual(rig.device.images[0], [1, 2, 3, 4])
    guard case .failure(.invalidRequest) = rig.call({ $0.beginWrite(target: 3, bytes: 1, &$1) })
    else { return XCTFail("a memory the device does not have") }
    rig.assertClean()
  }

  /// The driver holds a bounded part of the image and takes no more than
  /// the image's length.
  func testWriteTakesWhatItHasRoomFor() throws {
    var configuration = UsbDfuConfiguration()
    configuration.bufferBytes = 4096
    let rig = try Rig(upgradeMode { $0.manifestationTolerant = true }, configuration: configuration)
    XCTAssertTrue(try rig.start())
    try rig.call { $0.beginWrite(target: 0, bytes: 6000, &$1) }.get()
    let image = pattern(9000, seed: 4)
    let taken = try rig.call { $0.write(image, &$1) }.get()
    XCTAssertEqual(taken, 4096)
    XCTAssertEqual(try rig.call { $0.write(Array(image[taken...]), &$1) }.get(), 0)
    try rig.run { rig.driver.bytesWritten >= 2048 }
    let more = try rig.call { $0.write(Array(image[taken...]), &$1) }.get()
    XCTAssertGreaterThan(more, 0)
    var at = taken + more
    try rig.run {
      if case .success(let count) = rig.call({ $0.write(Array(image[at...]), &$1) }) { at += count }
      return rig.driver.phase != .writing && rig.driver.phase != .committing
    }
    // Never past the length it was told.
    XCTAssertEqual(at, 6000)
    XCTAssertEqual(rig.driver.phase, .written(restarts: false))
    XCTAssertEqual(rig.device.images[0], Array(image[..<6000]))
    rig.assertClean()
  }

  /// The device says how long it needs, and is not asked sooner.
  func testTheDeviceIsGivenTheTimeItAsksFor() throws {
    let rig = try Rig(upgradeMode {
      $0.blockMilliseconds = 7
      $0.manifestMilliseconds = 40
    })
    XCTAssertTrue(try rig.start())
    let image = pattern(5000, seed: 9)
    // The simulated device records a request made while it is busy.
    XCTAssertEqual(try rig.write(image), .written(restarts: true))
    XCTAssertEqual(rig.waits.filter { $0 == 40 }.count, 1)
    XCTAssertEqual(rig.waits.count, 5 + 1)
    try rig.run { rig.driver.state == .removed }
    try rig.bus.settle()
    XCTAssertEqual(rig.device.images[0], image)
    XCTAssertEqual(rig.device.mode, .runtime)
    rig.assertClean()
  }

  /// A device that leaves by itself once it has the image has it.
  func testADeviceThatLeavesWhileItCommitsHasItsImage() throws {
    let rig = try Rig(upgradeMode { $0.manifestMilliseconds = 50 })
    XCTAssertTrue(try rig.start())
    let image = pattern(2000, seed: 3)
    try rig.call { $0.beginWrite(target: 0, bytes: 2000, &$1) }.get()
    XCTAssertEqual(try rig.call { $0.write(image, &$1) }.get(), 2000)
    try rig.run { rig.driver.phase == .committing && rig.deadline != nil }
    rig.bus.model.detach(port: 1)
    try rig.run { rig.driver.state == .removed }
    XCTAssertEqual(rig.driver.phase, .written(restarts: true))
  }

  /// One unplugged while blocks are still on their way does not.
  func testADeviceUnpluggedWhileWritingFails() throws {
    let rig = try Rig(upgradeMode { $0.blockMilliseconds = 3 })
    XCTAssertTrue(try rig.start())
    try rig.call { $0.beginWrite(target: 0, bytes: 50_000, &$1) }.get()
    _ = try rig.call { $0.write(pattern(50_000, seed: 1), &$1) }.get()
    try rig.run { rig.driver.bytesWritten >= 2048 }
    rig.bus.model.detach(port: 1)
    try rig.run { rig.driver.state == .removed }
    XCTAssertEqual(rig.driver.phase, .failed(.transport))
    guard case .failure(.deviceRemoved) = rig.call({ $0.write([1], &$1) }) else {
      return XCTFail("bytes taken for a device that is gone")
    }
    guard case .failure(.deviceRemoved) = rig.call({ $0.beginWrite(target: 0, bytes: 1, &$1) })
    else { return XCTFail("an image begun on a device that is gone") }
  }

  // MARK: Refusals

  /// The device's own reason reaches the client, and the device is
  /// brought back to where it takes an image again.
  func testADeviceThatRefusesABlockSaysWhy() throws {
    let rig = try Rig(upgradeMode { $0.manifestationTolerant = true })
    XCTAssertTrue(try rig.start())
    rig.device.failBlock = (block: 2, status: 3)
    XCTAssertEqual(try rig.write(pattern(8000, seed: 1)), .failed(.device(status: 3)))
    XCTAssertEqual(rig.driver.state, .ready)
    XCTAssertEqual(rig.device.state, 2)
    XCTAssertFalse(rig.driver.isOperating)
    let image = pattern(8000, seed: 2)
    XCTAssertEqual(try rig.write(image), .written(restarts: false))
    XCTAssertEqual(rig.device.images[0], image)
    rig.assertClean()
  }

  func testADeviceThatRefusesTheImageSaysWhy() throws {
    let rig = try Rig(upgradeMode { $0.manifestationTolerant = true })
    XCTAssertTrue(try rig.start())
    rig.device.failManifest = 10
    XCTAssertEqual(try rig.write(pattern(3000, seed: 1)), .failed(.device(status: 10)))
    XCTAssertEqual(rig.device.images[0], [1, 2, 3, 4])
    XCTAssertEqual(rig.device.state, 2)
    rig.device.failManifest = nil
    XCTAssertEqual(try rig.write(pattern(3000, seed: 1)), .written(restarts: false))
    rig.assertClean()
  }

  func testAStalledBlockIsAskedAbout() throws {
    let rig = try Rig(upgradeMode { $0.manifestationTolerant = true })
    XCTAssertTrue(try rig.start())
    rig.device.stallNextDownload = true
    // errSTALLEDPKT.
    XCTAssertEqual(try rig.write(pattern(3000, seed: 1)), .failed(.device(status: 0x0f)))
    XCTAssertEqual(rig.device.state, 2)
    XCTAssertEqual(try rig.write(pattern(3000, seed: 1)), .written(restarts: false))
    rig.assertClean()
  }

  func testOperationsTheDeviceCannotDoAreRefused() throws {
    let runtime = try Rig()
    XCTAssertTrue(try runtime.start())
    guard case .failure(.invalidRequest) = runtime.call({ $0.beginWrite(target: 0, bytes: 9, &$1) })
    else { return XCTFail("an image written to a running device") }
    guard case .failure(.invalidRequest) = runtime.call({ $0.beginRead(target: 0, &$1) }) else {
      return XCTFail("an image read from a running device")
    }

    let rig = try Rig(upgradeMode {
      $0.canDownload = false
      $0.canUpload = false
    })
    XCTAssertTrue(try rig.start())
    guard case .failure(.unsupported) = rig.call({ $0.beginWrite(target: 0, bytes: 9, &$1) }) else {
      return XCTFail("an image written to a device that takes none")
    }
    guard case .failure(.unsupported) = rig.call({ $0.beginRead(target: 0, &$1) }) else {
      return XCTFail("an image read from a device that gives none")
    }
    guard case .failure(.invalidRequest) = rig.call({ $0.prepare(&$1) }) else {
      return XCTFail("a device in its update mode asked to enter it")
    }
    guard case .failure(.invalidRequest) = rig.call({ $0.write([1], &$1) }) else {
      return XCTFail("bytes taken for no image")
    }
    guard case .failure(.invalidRequest) = rig.call({ $0.cancel(&$1) }) else {
      return XCTFail("nothing to give up")
    }
    try rig.bus.settle()
    rig.assertClean()
    runtime.assertClean()
  }

  func testOneOperationAtATime() throws {
    let rig = try Rig(upgradeMode { $0.manifestationTolerant = true })
    XCTAssertTrue(try rig.start())
    try rig.call { $0.beginWrite(target: 0, bytes: 5000, &$1) }.get()
    guard case .failure(.invalidRequest) = rig.call({ $0.beginWrite(target: 0, bytes: 9, &$1) })
    else { return XCTFail("a second image begun") }
    guard case .failure(.invalidRequest) = rig.call({ $0.beginRead(target: 0, &$1) }) else {
      return XCTFail("a read begun during a write")
    }
    XCTAssertFalse(rig.driver.quiesce())
  }

  // MARK: Giving up

  func testAWriteGivenUpLeavesTheDeviceReady() throws {
    let rig = try Rig(upgradeMode {
      $0.manifestationTolerant = true
      $0.blockMilliseconds = 2
    })
    XCTAssertTrue(try rig.start())
    try rig.call { $0.beginWrite(target: 0, bytes: 20_000, &$1) }.get()
    _ = try rig.call { $0.write(pattern(20_000, seed: 1), &$1) }.get()
    try rig.run { rig.driver.bytesWritten >= 3072 }
    try rig.call { $0.cancel(&$1) }.get()
    guard case .failure(.invalidRequest) = rig.call({ $0.write([1], &$1) }) else {
      return XCTFail("bytes taken for an image given up")
    }
    try rig.run { rig.driver.phase == .idle && !rig.driver.isBusy }
    XCTAssertEqual(rig.driver.phase, .idle)
    XCTAssertEqual(rig.device.state, 2)
    XCTAssertEqual(rig.device.aborts, 1)
    XCTAssertEqual(rig.device.images[0], [1, 2, 3, 4])
    let image = pattern(4000, seed: 2)
    XCTAssertEqual(try rig.write(image), .written(restarts: false))
    XCTAssertEqual(rig.device.images[0], image)
    rig.assertClean()
  }

  /// Given up while the driver waits for the client's next bytes.
  func testAWriteGivenUpWhileItWaitsForBytes() throws {
    let rig = try Rig(upgradeMode { $0.manifestationTolerant = true })
    XCTAssertTrue(try rig.start())
    try rig.call { $0.beginWrite(target: 0, bytes: 20_000, &$1) }.get()
    _ = try rig.call { $0.write(pattern(2048, seed: 1), &$1) }.get()
    try rig.run { rig.driver.bytesWritten == 2048 && !rig.driver.isBusy }
    try rig.call { $0.cancel(&$1) }.get()
    try rig.run { rig.driver.phase == .idle && !rig.driver.isBusy }
    XCTAssertEqual(rig.driver.phase, .idle)
    XCTAssertEqual(rig.device.state, 2)
    rig.assertClean()
  }

  func testACommitCannotBeGivenUp() throws {
    let rig = try Rig(upgradeMode {
      $0.manifestationTolerant = true
      $0.manifestMilliseconds = 30
    })
    XCTAssertTrue(try rig.start())
    try rig.call { $0.beginWrite(target: 0, bytes: 100, &$1) }.get()
    _ = try rig.call { $0.write(pattern(100, seed: 1), &$1) }.get()
    try rig.run { rig.driver.phase == .committing }
    guard case .failure(.invalidRequest) = rig.call({ $0.cancel(&$1) }) else {
      return XCTFail("a commit given up")
    }
    try rig.run { rig.driver.phase == .written(restarts: false) }
    XCTAssertEqual(rig.device.images[0], pattern(100, seed: 1))
    rig.assertClean()
  }

  // MARK: Reading

  func testAnImageIsReadBackWhateverItsLength() throws {
    for count in [0, 1, 1024, 2048, 2049, 150_000] {
      let image = pattern(count, seed: count)
      let rig = try Rig(upgradeMode(), firmware: image)
      XCTAssertTrue(try rig.start(), "\(count)")
      XCTAssertEqual(try rig.read(piece: 999), image, "\(count)")
      XCTAssertEqual(rig.driver.phase, .readFinished, "\(count)")
      XCTAssertEqual(rig.driver.bytesRead, UInt64(count), "\(count)")
      XCTAssertEqual(rig.device.state, 2, "\(count)")
      rig.assertClean()
    }
  }

  /// A client that does not read holds the device back, not the driver's
  /// memory.
  func testReadingWaitsForTheClient() throws {
    var configuration = UsbDfuConfiguration()
    configuration.bufferBytes = 8192
    let image = pattern(100_000, seed: 5)
    let rig = try Rig(upgradeMode(), configuration: configuration, firmware: image)
    XCTAssertTrue(try rig.start())
    try rig.call { $0.beginRead(target: 0, &$1) }.get()
    try rig.run(turns: 400) { false }
    XCTAssertEqual(rig.driver.bytesRead, 8192)
    XCTAssertEqual(rig.driver.phase, .reading)
    var read: [UInt8] = []
    try rig.run {
      if case .success(let bytes) = rig.call({ $0.read(atMost: 3000, &$1) }) { read += bytes }
      return rig.driver.phase == .readFinished
    }
    while case .success(let bytes) = rig.call({ $0.read(atMost: 3000, &$1) }), !bytes.isEmpty {
      read += bytes
    }
    XCTAssertEqual(read, image)
    rig.assertClean()
  }

  func testAReadGivenUpLeavesTheDeviceReady() throws {
    let image = pattern(50_000, seed: 5)
    let rig = try Rig(upgradeMode { $0.manifestationTolerant = true }, firmware: image)
    XCTAssertTrue(try rig.start())
    try rig.call { $0.beginRead(target: 0, &$1) }.get()
    try rig.run { rig.driver.bytesRead >= 4096 }
    try rig.call { $0.cancel(&$1) }.get()
    try rig.run { rig.driver.phase == .idle && !rig.driver.isBusy }
    XCTAssertEqual(rig.driver.phase, .idle)
    XCTAssertEqual(rig.device.state, 2)
    XCTAssertEqual(try rig.read(), image)
    rig.assertClean()
  }

  // MARK: Coming up

  /// A device left in the middle of an image, or in its error state, by
  /// whoever spoke to it before is brought to where it takes one.
  func testADeviceLeftMidImageIsBroughtToIdle() throws {
    let rig = try Rig(upgradeMode { $0.manifestationTolerant = true })
    XCTAssertTrue(try rig.start())
    try rig.call { $0.beginWrite(target: 0, bytes: 20_000, &$1) }.get()
    _ = try rig.call { $0.write(pattern(4096, seed: 1), &$1) }.get()
    try rig.run { rig.driver.bytesWritten == 4096 && !rig.driver.isBusy }
    XCTAssertEqual(rig.device.state, 5)

    // The driver's process ends there; the next one finds the device so.
    for session in rig.bus.sessions.values { rig.bus.host.close(session) }
    rig.bus.sessions = [:]
    try rig.connect()
    XCTAssertTrue(try rig.start())
    XCTAssertEqual(rig.device.state, 2)
    let image = pattern(3000, seed: 2)
    XCTAssertEqual(try rig.write(image), .written(restarts: false))
    XCTAssertEqual(rig.device.images[0], image)

    rig.device.stallNextDownload = true
    try rig.call { $0.beginWrite(target: 0, bytes: 2000, &$1) }.get()
    _ = try rig.call { $0.write(pattern(2000, seed: 1), &$1) }.get()
    try rig.run { rig.device.state == 10 }
    for session in rig.bus.sessions.values { rig.bus.host.close(session) }
    rig.bus.sessions = [:]
    try rig.bus.settle()
    XCTAssertEqual(rig.device.state, 10)
    try rig.connect()
    XCTAssertTrue(try rig.start())
    XCTAssertEqual(rig.device.state, 2)
    rig.assertClean()
  }

  /// A device that never reaches its idle state is given up, not asked
  /// for ever.
  func testADeviceThatNeverSettlesIsGivenUp() throws {
    let rig = try Rig(upgradeMode())
    rig.device.tamper = { response in
      // Every status says the error state, whatever was cleared.
      if case .data(let bytes) = response, bytes.count == 6 { return .data([14, 0, 0, 0, 10, 0]) }
      return response
    }
    XCTAssertFalse(try rig.start())
    XCTAssertEqual(rig.driver.state, .failed)
    XCTAssertEqual(rig.events, [.failed(.deviceNotResponding)])
    XCTAssertLessThan(rig.device.statusRequests, 40)
  }
}
