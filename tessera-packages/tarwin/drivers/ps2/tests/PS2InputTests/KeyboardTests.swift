import HIDInput
import PS2Input
import XCTest

/// Multimedia and power keys of a PS/2 keyboard, which scan code set 2
/// carries behind the same 0xe0 prefix as the navigation keys.
final class KeyboardTests: XCTestCase {
  private func usages(_ report: [UInt8], _ descriptor: HIDReportDescriptor) throws -> Set<UInt32> {
    let report = try HIDReport(report, kind: .input, descriptor: descriptor)
    var usages: Set<UInt32> = []
    report.forEachControl(in: descriptor) { usage, value, _ in
      if value != 0 { usages.insert(usage.rawValue) }
    }
    return usages
  }

  func testSystemAndConsumerKeysAreReportedAsTheControlsTheyAre() throws {
    let chip = Chip()
    let controller = try I8042Controller(ports: chip, delay: chip)
    var listener = Listener()
    var keyboard = try PS2HIDDriver(
      controller: controller, port: .first, writer: listener.memory.writer(device: 1))
    let layout = keyboard.device.descriptor
    XCTAssertEqual(layout.applications[0], HIDUsage(page: 0x01, id: 0x06))
    XCTAssertTrue(layout.applications.contains(HIDUsage(page: 0x01, id: 0x80)))
    XCTAssertTrue(layout.applications.contains(HIDUsage(page: 0x0c, id: 0x01)))

    func feed(_ bytes: [UInt8]) throws -> [InputEvent] {
      chip.queue += bytes
      for (_, byte) in try controller.poll().get() {
        _ = try keyboard.received(byte, timestampNanoseconds: 1).get()
      }
      return listener.events()
    }
    func usage(_ page: UInt16, _ id: UInt16) -> UInt32 {
      HIDUsage(page: page, id: id).rawValue
    }

    let keys: [(UInt8, UInt32, String)] = [
      // Keyboard/Keypad's own legacy sound controls.
      (0x23, usage(0x07, 0x7f), "mute"),
      (0x32, usage(0x07, 0x80), "volume up"),
      (0x21, usage(0x07, 0x81), "volume down"),
      // Power is the Keyboard/Keypad usage it has always been; sleep and
      // wake are System controls.
      (0x37, usage(0x07, 0x66), "power"),
      (0x3f, usage(0x01, 0x82), "sleep"),
      (0x5e, usage(0x01, 0x83), "wake"),
      // Media.
      (0x4d, usage(0x0c, 0x00b5), "next track"),
      (0x15, usage(0x0c, 0x00b6), "previous track"),
      (0x3b, usage(0x0c, 0x00b7), "stop playing"),
      (0x34, usage(0x0c, 0x00cd), "play/pause"),
      // Application launch.
      (0x48, usage(0x0c, 0x018a), "mail"),
      (0x2b, usage(0x0c, 0x0192), "calculator"),
      (0x50, usage(0x0c, 0x0193), "media player"),
      (0x40, usage(0x0c, 0x0194), "local machine browser"),
      // Browser.
      (0x10, usage(0x0c, 0x0221), "search"),
      (0x3a, usage(0x0c, 0x0223), "home"),
      (0x38, usage(0x0c, 0x0224), "back"),
      (0x30, usage(0x0c, 0x0225), "forward"),
      (0x28, usage(0x0c, 0x0226), "stop"),
      (0x20, usage(0x0c, 0x0227), "refresh"),
      (0x18, usage(0x0c, 0x022a), "bookmarks"),
    ]
    for (code, control, name) in keys {
      let down = try feed([0xe0, code]).map { try usages($0.report, layout) }
      XCTAssertEqual(down, [[control]], name)
      let up = try feed([0xe0, 0xf0, code]).map { try usages($0.report, layout) }
      XCTAssertEqual(up, [[]], name)
    }
  }

  func testTypingAndConsumerKeysHeldTogetherAreIndependent() throws {
    let chip = Chip()
    let controller = try I8042Controller(ports: chip, delay: chip)
    var listener = Listener()
    var keyboard = try PS2HIDDriver(
      controller: controller, port: .first, writer: listener.memory.writer(device: 1))
    let layout = keyboard.device.descriptor
    func feed(_ bytes: [UInt8]) throws -> [InputEvent] {
      chip.queue += bytes
      for (_, byte) in try controller.poll().get() {
        _ = try keyboard.received(byte, timestampNanoseconds: 1).get()
      }
      return listener.events()
    }
    let a = HIDUsage(page: 0x07, id: 0x04).rawValue
    let next = HIDUsage(page: 0x0c, id: 0x00b5).rawValue
    let play = HIDUsage(page: 0x0c, id: 0x00cd).rawValue
    let all = try feed([0x1c, 0xe0, 0x4d, 0xe0, 0x34])
    XCTAssertEqual(try all.last.map { try usages($0.report, layout) }, [a, next, play])
    let nextUp = try feed([0xe0, 0xf0, 0x4d])
    XCTAssertEqual(try nextUp.last.map { try usages($0.report, layout) }, [a, play])
    let playUp = try feed([0xe0, 0xf0, 0x34])
    XCTAssertEqual(try playUp.last.map { try usages($0.report, layout) }, [a])
    let aUp = try feed([0xf0, 0x1c])
    XCTAssertEqual(try aUp.last.map { try usages($0.report, layout) }, [])
  }
}
