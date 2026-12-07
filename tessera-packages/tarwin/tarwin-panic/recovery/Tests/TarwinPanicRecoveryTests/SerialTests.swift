import Foundation
import TarwinBoot
import TarwinPanic
import TarwinPanicRecovery
import Testing

@testable import TarwinRecoveryHost

// Tarwin §30.3: the host's end of the recovery cable when the cable is a
// terminal (decision PN-054). A pseudoterminal has the kernel's real line
// discipline between its two ends: until the host puts its end in raw mode,
// the terminal echoes, rewrites carriage returns and line feeds, holds input
// back for a line's end and acts on control characters, each of which would
// corrupt a frame.

/// A pseudoterminal: the device holds `device`, the host opens `path`.
/// `held` keeps the host's side open so that the device's end does not see
/// the cable unplugged between two programs that open and close `path`.
private final class SerialCable {
  let device: Int32
  let path: String
  private var held: Int32

  init() throws {
    #if os(Linux)
      // The C library's `posix_openpt`, `unlockpt` and `ptsname` are not in
      // the Swift view of it; these are the requests they make (Linux's
      // `TIOCSPTLCK` and `TIOCGPTN`).
      device = open("/dev/ptmx", O_RDWR | O_NOCTTY)
      try #require(device >= 0)
      var unlocked: Int32 = 0
      var number: UInt32 = 0
      try #require(ioctl(device, 0x4004_5431, &unlocked) == 0)
      try #require(ioctl(device, 0x8004_5430, &number) == 0)
      path = "/dev/pts/\(number)"
    #else
      device = posix_openpt(O_RDWR | O_NOCTTY)
      try #require(device >= 0)
      try #require(grantpt(device) == 0 && unlockpt(device) == 0)
      path = String(cString: try #require(ptsname(device)))
    #endif
    held = open(path, O_RDWR | O_NOCTTY)
    try #require(held >= 0)
  }

  /// The terminal's settings as any program opening it now would find them.
  var settings: termios {
    var settings = termios()
    precondition(tcgetattr(held, &settings) == 0)
    return settings
  }

  /// Unplug the host's side: the device's end reads the end of the stream.
  func unplug() {
    if held >= 0 { close(held) }
    held = -1
  }

  deinit { unplug() }
}

/// Every byte value many times over, the ones a terminal acts on included.
private func everyByte(_ count: Int) -> [UInt8] {
  (0..<count).map { UInt8(truncatingIfNeeded: $0 &* 17 &+ 3) }
}

@Suite struct RecoverySerialTests {
  @Test func aTerminalCarriesEveryByteOfAnExportUnchanged() throws {
    let cable = try SerialCable()
    // The terminal starts as terminals do: cooked, echoing.
    #expect(cable.settings.c_lflag & tcflag_t(ICANON | ECHO) != 0)
    let device = WiredDevice(image: .debug, frameBytes: 400, cable: cable.device)
    var held: [UInt8: [UInt8]] = [:]
    held[DiagnosticArtifact.panicRecord.rawValue] = everyByte(40_000)
    held[DiagnosticArtifact.recoveryLog.rawValue] = everyByte(300)
    device.program.machine.diagnostics.held = held
    let before = device.recovery.contents
    _ = device.start()

    let stream = try openRecoveryDevice(cable.path, waitMilliseconds: 20_000)
    defer { close(stream.descriptor) }
    var host = RecoveryHost(stream: stream)
    let scratch = try Scratch()
    var store = try #require(ExportDirectory(scratch.path))
    let report = try host.export(into: &store)
    let status = try host.readStatus()
    cable.unplug()
    close(stream.descriptor)
    device.stop()

    for (raw, content) in held {
      let artifact = try #require(DiagnosticArtifact(rawValue: raw))
      #expect(scratch.file(diagnosticFileName(artifact)) == content)
    }
    #expect(report.kept == report.exported && report.failed == 0)
    var slots = device.program.machine.slots
    #expect(status.slotState.slots == slots.read())
    // Nothing the host sent came back to it as an echo, and nothing the
    // device received was other than a request: it answered the export, the
    // two questions about its status (the host asks once before it exports)
    // and rejected nothing.
    #expect(device.served == [.answered(.status), .answered(.export), .answered(.status)])
    #expect(device.recovery.contentsUnchanged(since: before))
  }

  @Test func theSpeedAskedForIsTheSpeedTheTerminalIsSetTo() throws {
    let cable = try SerialCable()
    var before = cable.settings
    let stream = try openRecoveryDevice(cable.path, speed: 115_200, waitMilliseconds: 100)
    defer { close(stream.descriptor) }
    var after = cable.settings
    var reference = termios()
    #if canImport(Darwin)
      let baud = speed_t(115_200)
    #else
      let baud = speed_t(B115200)
    #endif
    #expect(cfsetspeed(&reference, baud) == 0)
    #expect(cfgetospeed(&after) == cfgetospeed(&reference))
    #expect(cfgetispeed(&after) == cfgetispeed(&reference))
    #expect(cfgetospeed(&before) != cfgetospeed(&reference))
  }

  @Test func platformBaudTranslationCooperatesWithTheOperatingSystem() throws {
    // Darwin's termios representation is the numeric rate; Linux and musl
    // use encoded constants. Check the translation against the platform's
    // own serial API rather than baking one platform's spelling into the
    // portable recovery host.
    #if canImport(Darwin)
      #expect(termiosBaudValue(921_600) == speed_t(921_600))
      #expect(termiosBaudValue(4_000_000) == speed_t(4_000_000))
      // Any nonzero rate is representable in Darwin's numeric encoding;
      // whether a piece of serial hardware accepts it remains a tcsetattr
      // result, not a translation failure.
      #expect(termiosBaudValue(12_345) == speed_t(12_345))
    #else
      #expect(termiosBaudValue(921_600) == speed_t(B921600))
      #expect(termiosBaudValue(4_000_000) == speed_t(B4000000))
      #expect(termiosBaudValue(12_345) == nil)
    #endif
  }

  @Test func aSpeedNoTerminalRunsAtIsRefusedAndTheTerminalIsLeftAsItWas() throws {
    let cable = try SerialCable()
    let before = cable.settings
    #expect(throws: RecoveryDeviceOpenFailure.self) {
      _ = try openRecoveryDevice(cable.path, speed: 12_345, waitMilliseconds: 100)
    }
    let after = cable.settings
    #expect(after.c_lflag == before.c_lflag && after.c_iflag == before.c_iflag)
    #expect(after.c_oflag == before.c_oflag && after.c_cflag == before.c_cflag)
  }

  /// The tool itself over a terminal: a damaged slot restored from its
  /// train, megabytes of binary through the line discipline both ways.
  @Test func theToolRecoversADeviceOnATerminal() throws {
    let cable = try SerialCable()
    let scratch = try Scratch()
    let tool = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent()
      .appendingPathComponent("tarwin-recover")
    try #require(FileManager.default.isExecutableFile(atPath: tool.path))
    let device = WiredDevice(cable: cable.device)
    try device.damageAFile(.a)
    _ = device.start()
    let train = try scratch.train("a", RecoveryWorld().forA)

    let process = Process()
    process.executableURL = tool
    process.arguments = [
      cable.path, "--speed", "115200", "--wait", "20", "recover", "--train-a", train,
    ]
    process.standardOutput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    process.standardInput = FileHandle.nullDevice
    try process.run()
    process.waitUntilExit()
    cable.unplug()
    device.stop()

    #expect(process.terminationStatus == 0)
    #expect(device.served.contains(.answered(.recover)))
    #expect(device.recovery.scrub(.a) == .intact)
  }
}
