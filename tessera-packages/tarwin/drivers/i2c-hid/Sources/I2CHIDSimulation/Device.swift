// A model of a HID over I2C device at the level of bus transactions
// (DeviceKit.md section 20.3): the registers of specification 1.0, the
// requests, the interrupt line and the reset. The driver under test is the
// shipped one; this stands where its bus endpoint and its interrupt are.
//
// The model also judges the driver: `findings` lists what a real device
// would have answered with silence or garbage.

import I2CBus
import Synchronization
import TarwinDeviceKit

/// What the device is made of.
public struct SimulatedI2CHIDConfiguration: Sendable {
  public var descriptorRegister: UInt16 = 0x0001
  public var reportDescriptorRegister: UInt16 = 0x0002
  public var inputRegister: UInt16 = 0x0003
  public var outputRegister: UInt16 = 0x0004
  public var commandRegister: UInt16 = 0x0005
  public var dataRegister: UInt16 = 0x0006
  public var vendor: UInt16 = 0x06cb
  public var product: UInt16 = 0x7a13
  public var version: UInt16 = 0x0102
  public var reportDescriptor: [UInt8]
  /// Longest input, with its length field.
  public var maxInputLength: Int
  /// Longest output through the output register, with its length field;
  /// zero for a device that takes output reports by SET_REPORT only.
  public var maxOutputLength: Int
  /// Whether reports start with an ID.
  public var usesReportIDs: Bool
  /// How long a reset takes.
  public var resetMilliseconds: UInt64 = 20
  /// The feature and input reports GET_REPORT answers with after a reset,
  /// by type (1 input, 3 feature) and ID, each with its ID when IDs are
  /// used.
  public var defaults: [UInt16: [UInt8]] = [:]
  /// Whether the optional GET_IDLE and SET_IDLE requests are implemented.
  public var idleRequests = false
  /// Whether the optional GET_PROTOCOL and SET_PROTOCOL requests are
  /// implemented. A device that implements them starts in report protocol,
  /// as the specification requires.
  public var protocolRequests = false
  /// Idle durations by input report ID as firmware leaves them and after
  /// every reset. A missing entry is the specification's infinite duration.
  public var idleMilliseconds: [UInt8: UInt16] = [:]

  public init(
    reportDescriptor: [UInt8], maxInputLength: Int, maxOutputLength: Int = 0,
    usesReportIDs: Bool = false
  ) {
    self.reportDescriptor = reportDescriptor
    self.maxInputLength = maxInputLength
    self.maxOutputLength = maxOutputLength
    self.usesReportIDs = usesReportIDs
  }

  public static func key(type: UInt8, reportID: UInt8) -> UInt16 {
    UInt16(type) << 8 | UInt16(reportID)
  }
}

public final class SimulatedI2CHIDDevice: I2CDeviceEndpoint {
  /// A report the driver wrote, and how.
  public struct Written: Equatable, Sendable {
    public enum Path: Equatable, Sendable { case outputRegister, setReport }
    public let path: Path
    /// 2 output, 3 feature; an output register write is always 2.
    public let type: UInt8
    public let reportID: UInt8
    public let bytes: [UInt8]
    public init(path: Path, type: UInt8, reportID: UInt8, bytes: [UInt8]) {
      self.path = path
      self.type = type
      self.reportID = reportID
      self.bytes = bytes
    }
  }

  struct State {
    var configuration: SimulatedI2CHIDConfiguration
    var milliseconds: UInt64 = 0
    var asleep = false
    /// The device has power and has been reset at least once by the host.
    var resetSeen = false
    /// When the reset under way is over.
    var resetUntil: UInt64?
    /// The device has a length of zero for the host to read.
    var resetNotice = false
    /// That notice answers a reset the host asked for: the host is to read
    /// it before it asks for anything else. A reset of the device's own
    /// making can cross any request on the way.
    var owedToHost = false
    var queue: [[UInt8]] = []
    var reports: [UInt16: [UInt8]] = [:]
    /// The data register's current bytes, including its two-byte length.
    /// Empty is the post-reset zero register: clocking it reads zeroes.
    var dataRegister: [UInt8] = []
    var idleRates: [UInt8: UInt16] = [:]
    /// 0 boot, 1 report. Every reset selects report protocol.
    var protocolMode: UInt16 = 1
    var written: [Written] = []
    var findings: [String] = []
    var transactions = 0
    var removed = false
    var silent = false
    var tamper: (@Sendable (_ write: [UInt8], _ answer: [UInt8]) -> [UInt8])?
  }
  private let state: Mutex<State>

  public init(_ configuration: SimulatedI2CHIDConfiguration) {
    var initial = State(configuration: configuration)
    initial.reports = configuration.defaults
    initial.idleRates = configuration.idleMilliseconds
    state = Mutex(initial)
  }

  private init(state: State) { self.state = Mutex(state) }

  // MARK: The test's side

  /// A second device in the state this one is in. What it is asked does not
  /// happen to this one: a model of the wire uses it to learn what the
  /// device would put on the bus before the transaction is over.
  public func fork() -> SimulatedI2CHIDDevice {
    SimulatedI2CHIDDevice(state: state.withLock { $0 })
  }

  /// Whether the device acknowledges its address.
  public var answersAddress: Bool { state.withLock { !$0.removed && !$0.silent } }

  /// Whether the device holds its interrupt line up.
  public var interruptAsserted: Bool {
    state.withLock { state in
      Self.settle(&state)
      return !state.removed && (state.resetNotice || !state.queue.isEmpty)
    }
  }
  /// What a real device would have punished silently.
  public var findings: [String] { state.withLock { $0.findings } }
  /// Bus transactions so far.
  public var transactions: Int { state.withLock { $0.transactions } }
  /// Every report the driver wrote, oldest first.
  public var written: [Written] { state.withLock { $0.written } }
  public var asleep: Bool { state.withLock { $0.asleep } }
  public var milliseconds: UInt64 { state.withLock { $0.milliseconds } }
  /// The idle duration SET_IDLE last put on `reportID`, or the configured
  /// reset value. Nil is the infinite duration a missing entry represents.
  public func idleRate(reportID: UInt8) -> UInt16? {
    state.withLock { $0.idleRates[reportID] }
  }
  /// The protocol mode the model is in: zero boot, one report.
  public var protocolMode: UInt16 { state.withLock { $0.protocolMode } }
  /// The data register exactly as the device holds it, length included.
  public var dataRegisterBytes: [UInt8] { state.withLock { $0.dataRegister } }

  /// What GET_REPORT would answer now.
  public func stored(type: UInt8, reportID: UInt8) -> [UInt8]? {
    state.withLock { $0.reports[SimulatedI2CHIDConfiguration.key(type: type, reportID: reportID)] }
  }

  public func advance(milliseconds: UInt64) {
    state.withLock { state in
      state.milliseconds += milliseconds
      Self.settle(&state)
    }
  }

  /// The device has an input report: `bytes` with its ID when IDs are used.
  /// A device that is asleep still queues it and raises its interrupt.
  public func input(_ bytes: [UInt8]) {
    state.withLock { state in
      if state.resetUntil == nil { state.queue.append(bytes) }
    }
  }

  /// The device resets by itself (a brown-out, its own watchdog): its
  /// settings are gone and it says so.
  public func resetItself() {
    state.withLock { state in
      Self.clear(&state)
      state.resetNotice = true
    }
  }

  /// The device or its controller is gone.
  public func remove() { state.withLock { $0.removed = true } }
  /// The device stops acknowledging its address.
  public func silence(_ silent: Bool) { state.withLock { $0.silent = silent } }
  /// Makes the device lie: every answer goes through `change` first.
  public func tamper(_ change: (@Sendable (_ write: [UInt8], _ answer: [UInt8]) -> [UInt8])?) {
    state.withLock { $0.tamper = change }
  }

  // MARK: The device

  private static func clear(_ state: inout State) {
    state.queue.removeAll()
    state.reports = state.configuration.defaults
    state.dataRegister.removeAll()
    state.idleRates = state.configuration.idleMilliseconds
    state.protocolMode = 1
    state.asleep = false
    state.resetUntil = nil
    state.resetNotice = false
    state.owedToHost = false
  }

  private static func settle(_ state: inout State) {
    if let until = state.resetUntil, state.milliseconds >= until {
      state.resetUntil = nil
      state.resetNotice = true
    }
  }

  private static func bytes(_ word: UInt16) -> [UInt8] {
    [UInt8(truncatingIfNeeded: word), UInt8(truncatingIfNeeded: word >> 8)]
  }

  private static func descriptor(_ configuration: SimulatedI2CHIDConfiguration) -> [UInt8] {
    var out = bytes(30) + bytes(0x0100)
    out += bytes(UInt16(truncatingIfNeeded: configuration.reportDescriptor.count))
    out += bytes(configuration.reportDescriptorRegister)
    out += bytes(configuration.inputRegister)
    out += bytes(UInt16(truncatingIfNeeded: configuration.maxInputLength))
    out += bytes(configuration.outputRegister)
    out += bytes(UInt16(truncatingIfNeeded: configuration.maxOutputLength))
    out += bytes(configuration.commandRegister) + bytes(configuration.dataRegister)
    out += bytes(configuration.vendor) + bytes(configuration.product)
    out += bytes(configuration.version)
    return out + [0, 0, 0, 0]
  }

  /// `content` as the bus reads it: the device sends zeroes once it has
  /// nothing more, and what the host does not clock is lost.
  private static func clocked(_ content: [UInt8], _ length: Int) -> [UInt8] {
    content.count >= length
      ? Array(content.prefix(length)) : content + [UInt8](repeating: 0, count: length - content.count)
  }

  private static func prefixed(_ report: [UInt8]) -> [UInt8] {
    bytes(UInt16(truncatingIfNeeded: report.count + 2)) + report
  }

  private static func input(_ state: inout State, _ length: Int) -> [UInt8] {
    if state.resetNotice {
      state.resetNotice = false
      state.owedToHost = false
      return clocked([], length)
    }
    guard !state.queue.isEmpty else {
      state.findings.append("input read while the device had nothing")
      return clocked([], length)
    }
    let report = prefixed(state.queue.removeFirst())
    if report.count > length {
      state.findings.append("input read of \(length) bytes cut a report of \(report.count)")
    }
    return clocked(report, length)
  }

  public func transfer(write: [UInt8], readLength: Int) -> Result<[UInt8], DriverError> {
    state.withLock { state in
      state.transactions += 1
      if state.removed { return .failure(.deviceRemoved) }
      guard !write.isEmpty || readLength > 0, write.count <= I2CLimits.writeBytes,
        readLength >= 0, readLength <= I2CLimits.readBytes
      else { return .failure(.invalidRequest("transaction is empty or too long")) }
      if state.silent { return .failure(.deviceNotResponding) }
      Self.settle(&state)
      let answer = Self.answer(&state, write, readLength)
      guard let tamper = state.tamper else { return .success(answer) }
      return .success(Self.clocked(tamper(write, answer), readLength))
    }
  }

  private static func answer(_ state: inout State, _ write: [UInt8], _ readLength: Int) -> [UInt8] {
    let configuration = state.configuration
    if write.isEmpty { return input(&state, readLength) }
    guard write.count >= 2 else {
      state.findings.append("write of one byte names no register")
      return clocked([], readLength)
    }
    let register = UInt16(write[0]) | UInt16(write[1]) << 8
    if write.count == 2, readLength > 0 {
      switch register {
      case configuration.descriptorRegister: return clocked(descriptor(configuration), readLength)
      case configuration.reportDescriptorRegister:
        if !state.resetSeen {
          state.findings.append("report descriptor read before the device was reset")
        }
        if readLength != configuration.reportDescriptor.count {
          state.findings.append("report descriptor read at another length than declared")
        }
        return clocked(configuration.reportDescriptor, readLength)
      case configuration.inputRegister: return input(&state, readLength)
      case configuration.dataRegister: return clocked(state.dataRegister, readLength)
      default:
        state.findings.append("read of register \(register), which the device does not have")
        return clocked([], readLength)
      }
    }
    if register == configuration.outputRegister, configuration.maxOutputLength > 0 {
      output(&state, Array(write.dropFirst(2)), readLength)
      return clocked([], readLength)
    }
    if register == configuration.dataRegister {
      writeData(&state, Array(write.dropFirst(2)), readLength)
      return clocked([], readLength)
    }
    guard register == configuration.commandRegister else {
      state.findings.append("write to register \(register), which the device does not take")
      return clocked([], readLength)
    }
    return command(&state, Array(write.dropFirst(2)), readLength)
  }

  /// Whether the device is in a state to take a request other than a reset
  /// or a power change.
  private static func ready(_ state: inout State, _ what: String) -> Bool {
    if state.resetUntil != nil || state.resetNotice && state.owedToHost {
      state.findings.append("\(what) before the reset was acknowledged")
      return false
    }
    if !state.resetSeen {
      state.findings.append("\(what) before the device was reset")
      return false
    }
    if state.asleep {
      state.findings.append("\(what) while the device was asleep")
      return false
    }
    return true
  }

  /// A direct data-register write. SET_IDLE and SET_PROTOCOL are the only
  /// commands of specification 1.0 that use this path. The bytes are held
  /// exactly, even malformed ones, so the later command judges what the
  /// host actually left rather than what it meant to leave.
  private static func writeData(_ state: inout State, _ body: [UInt8], _ readLength: Int) {
    guard ready(&state, "data-register write") else { return }
    guard readLength == 0 else {
      state.findings.append("data-register write that also reads")
      return
    }
    state.dataRegister = body
    guard body.count == 4, Int(body[0]) | Int(body[1]) << 8 == 4 else {
      state.findings.append("data-register write is not a length-four control value")
      return
    }
  }

  private static func output(_ state: inout State, _ body: [UInt8], _ readLength: Int) {
    guard ready(&state, "output report") else { return }
    guard readLength == 0, body.count >= 2,
      Int(body[0]) | Int(body[1]) << 8 == body.count, body.count <= state.configuration.maxOutputLength
    else {
      state.findings.append("output register write with a wrong length")
      return
    }
    let report = Array(body.dropFirst(2))
    let reportID = state.configuration.usesReportIDs ? report.first ?? 0 : 0
    state.written.append(Written(path: .outputRegister, type: 2, reportID: reportID, bytes: report))
  }

  /// The two-byte value a host most recently wrote to the data register.
  /// Both SET_IDLE and SET_PROTOCOL consume that register only when their
  /// command arrives; this helper is where the model applies the exact
  /// four-byte length-prefixed shape section 7.2 defines.
  private static func controlValue(_ state: inout State, _ what: String) -> UInt16? {
    guard state.dataRegister.count == 4,
      Int(state.dataRegister[0]) | Int(state.dataRegister[1]) << 8 == 4
    else {
      state.findings.append("\(what) without a length-four data-register value")
      return nil
    }
    return UInt16(state.dataRegister[2]) | UInt16(state.dataRegister[3]) << 8
  }

  private static func command(_ state: inout State, _ body: [UInt8], _ readLength: Int) -> [UInt8] {
    let configuration = state.configuration
    let silence = clocked([], readLength)
    guard body.count >= 2 else {
      state.findings.append("command of fewer than two bytes")
      return silence
    }
    guard body[1] & 0xf0 == 0, body[0] & 0xc0 == 0 else {
      state.findings.append("command with a reserved bit set")
      return silence
    }
    let opcode = body[1] & 0x0f
    let type = body[0] >> 4 & 3
    var reportID = body[0] & 0x0f
    var at = 2
    if opcode == 2 || opcode == 3 || opcode == 4 || opcode == 5, reportID == 15 {
      guard body.count > at else {
        state.findings.append("command names report 15 or above without its third byte")
        return silence
      }
      reportID = body[at]
      at += 1
      if reportID < 15 { state.findings.append("third command byte for a report ID below 15") }
    }
    switch opcode {
    case 1:
      guard body.count == 2, readLength == 0, body[0] == 0 else {
        state.findings.append("reset with trailing bytes")
        return silence
      }
      clear(&state)
      state.resetSeen = true
      state.resetUntil = state.milliseconds + configuration.resetMilliseconds
      state.owedToHost = true
      settle(&state)
      return silence
    case 8:
      guard body.count == 2, readLength == 0, body[0] & 0xfc == 0, body[0] & 3 <= 1 else {
        state.findings.append("power request the specification does not define")
        return silence
      }
      state.asleep = body[0] & 3 == 1
      return silence
    case 2:
      guard ready(&state, "GET_REPORT") else { return silence }
      guard body.count == at + 2,
        UInt16(body[at]) | UInt16(body[at + 1]) << 8 == configuration.dataRegister,
        readLength >= 2, type == 1 || type == 3
      else {
        state.findings.append("GET_REPORT that is not formed as the specification says")
        return silence
      }
      guard
        let report = state.reports[
          SimulatedI2CHIDConfiguration.key(type: type, reportID: reportID)]
      else {
        state.findings.append("GET_REPORT of report \(reportID) type \(type), which is not declared")
        return silence
      }
      return clocked(prefixed(report), readLength)
    case 3:
      guard ready(&state, "SET_REPORT") else { return silence }
      guard body.count >= at + 4, readLength == 0,
        UInt16(body[at]) | UInt16(body[at + 1]) << 8 == configuration.dataRegister,
        Int(body[at + 2]) | Int(body[at + 3]) << 8 == body.count - at - 2, type == 2 || type == 3
      else {
        state.findings.append("SET_REPORT that is not formed as the specification says")
        return silence
      }
      let report = Array(body.dropFirst(at + 4))
      if configuration.usesReportIDs, report.first != reportID {
        state.findings.append("SET_REPORT whose data starts with another report's ID")
      }
      if type == 3 {
        let key = SimulatedI2CHIDConfiguration.key(type: 3, reportID: reportID)
        guard let held = state.reports[key], held.count == report.count else {
          state.findings.append("SET_REPORT of a feature report the device does not have")
          return silence
        }
        state.reports[key] = report
      }
      state.written.append(Written(path: .setReport, type: type, reportID: reportID, bytes: report))
      return silence
    case 4:
      guard ready(&state, "GET_IDLE") else { return silence }
      guard configuration.idleRequests else {
        state.findings.append("GET_IDLE, which the device does not implement")
        return silence
      }
      guard body.count == at + 2,
        UInt16(body[at]) | UInt16(body[at + 1]) << 8 == configuration.dataRegister,
        readLength >= 2, type == 0
      else {
        state.findings.append("GET_IDLE that is not formed as the specification says")
        return silence
      }
      let rate = state.idleRates[reportID] ?? 0
      let answer = prefixed([
        UInt8(truncatingIfNeeded: rate), UInt8(truncatingIfNeeded: rate >> 8),
      ])
      state.dataRegister = answer
      return clocked(answer, readLength)
    case 5:
      guard ready(&state, "SET_IDLE") else { return silence }
      guard configuration.idleRequests else {
        state.findings.append("SET_IDLE, which the device does not implement")
        return silence
      }
      guard body.count == at, readLength == 0, type == 0 else {
        state.findings.append("SET_IDLE that is not formed as the specification says")
        return silence
      }
      guard let rate = controlValue(&state, "SET_IDLE") else { return silence }
      state.idleRates[reportID] = rate
      return silence
    case 6:
      guard ready(&state, "GET_PROTOCOL") else { return silence }
      guard configuration.protocolRequests else {
        state.findings.append("GET_PROTOCOL, which the device does not implement")
        return silence
      }
      guard body.count == 4, body[0] == 0, readLength >= 2,
        UInt16(body[2]) | UInt16(body[3]) << 8 == configuration.dataRegister
      else {
        state.findings.append("GET_PROTOCOL that is not formed as the specification says")
        return silence
      }
      let mode = state.protocolMode
      let answer = prefixed([
        UInt8(truncatingIfNeeded: mode), UInt8(truncatingIfNeeded: mode >> 8),
      ])
      state.dataRegister = answer
      return clocked(answer, readLength)
    case 7:
      guard ready(&state, "SET_PROTOCOL") else { return silence }
      guard configuration.protocolRequests else {
        state.findings.append("SET_PROTOCOL, which the device does not implement")
        return silence
      }
      guard body.count == 2, body[0] == 0, readLength == 0 else {
        state.findings.append("SET_PROTOCOL that is not formed as the specification says")
        return silence
      }
      guard let mode = controlValue(&state, "SET_PROTOCOL") else { return silence }
      guard mode <= 1 else {
        state.findings.append("SET_PROTOCOL to a reserved protocol")
        return silence
      }
      state.protocolMode = mode
      return silence
    default:
      state.findings.append("request \(opcode), which the device does not implement")
      return silence
    }
  }
}
