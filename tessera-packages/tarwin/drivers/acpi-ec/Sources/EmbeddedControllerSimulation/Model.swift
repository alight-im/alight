// A Swift model of an ACPI embedded controller at the level of its two
// ports (DeviceKit.md section 20.3): the status bits, the five commands, a
// 256-byte address space and an event queue, with the time the controller
// takes to pick a byte up. It is also the oracle: `findings` records what a
// real controller would have answered with silence or with a wrong byte (a
// byte written while the last one was still waiting, an answer read that
// was never given, a command it does not have).

import EmbeddedController
import Synchronization
import TarwinDeviceKit

public final class SimulatedEmbeddedController: ECPortBackend, ECDelay {
  /// Ways the model can stop telling the truth.
  public enum Tamper: Equatable, Sendable {
    /// Nothing answers at the ports: they read as all ones.
    case absent
    /// The input buffer never empties.
    case inputStuck
    /// Commands are taken and never answered.
    case mute
    /// Burst mode is not acknowledged.
    case noBurst
    /// An event is claimed for ever and none is ever named.
    case phantomEvent
    /// Every port access fails as on a revoked slot.
    case removed
  }

  enum Expecting { case nothing, readAddress, writeAddress, writeData(UInt8) }

  struct State {
    var memory = [UInt8](repeating: 0, count: 256)
    var output: UInt8?
    /// The byte the host wrote and the controller has not picked up yet.
    var input: (command: Bool, byte: UInt8)?
    var readyAt: UInt64 = 0
    var expecting = Expecting.nothing
    var burst = false
    var events: [UInt8] = []
    var now: UInt64 = 0
    var latency: UInt64 = 0
    var tamper: Tamper?
    var findings: [String] = []
    var accesses = 0
    var edges = 0
    var writes: [(offset: UInt8, value: UInt8)] = []
    /// Every byte the controller's answers were given garbage for.
    var garbage: UInt64?

    /// Events claimed that will have gone by the time they are asked for.
    var withdrawn = 0

    var eventClaimed: Bool { tamper == .phantomEvent || !events.isEmpty || withdrawn > 0 }

    /// Lets the controller pick up what waits, when its time has come.
    mutating func settle() {
      guard let waiting = input, now >= readyAt, tamper != .inputStuck else { return }
      input = nil
      if waiting.command { command(waiting.byte) } else { data(waiting.byte) }
    }

    mutating func give(_ byte: UInt8) {
      guard tamper != .mute else { return }
      if output != nil { findings.append("an answer was overwritten before it was read") }
      if let seed = garbage {
        let next = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        garbage = next
        output = UInt8(truncatingIfNeeded: next >> 33)
      } else {
        output = byte
      }
    }

    mutating func command(_ code: UInt8) {
      if case .nothing = expecting {} else {
        findings.append("command \(code) sent in the middle of another")
      }
      expecting = .nothing
      switch code {
      case 0x80: expecting = .readAddress
      case 0x81: expecting = .writeAddress
      case 0x82:
        if tamper != .noBurst {
          burst = true
          give(0x90)
        }
      case 0x83:
        if !burst { findings.append("burst mode left without being entered") }
        burst = false
      case 0x84:
        if events.isEmpty, withdrawn > 0 { withdrawn -= 1 }
        give(events.isEmpty ? 0 : events.removeFirst())
      default: findings.append("command \(code) does not exist")
      }
    }

    mutating func data(_ byte: UInt8) {
      switch expecting {
      case .nothing: findings.append("data byte \(byte) sent with no command to take it")
      case .readAddress:
        expecting = .nothing
        give(memory[Int(byte)])
      case .writeAddress: expecting = .writeData(byte)
      case .writeData(let address):
        expecting = .nothing
        memory[Int(address)] = byte
        writes.append((address, byte))
      }
    }
  }
  private let state: Mutex<State>

  public init(latencyMicroseconds: UInt64 = 0) {
    var initial = State()
    initial.latency = latencyMicroseconds
    state = Mutex(initial)
  }

  // MARK: The test's side

  /// What a real controller would not have forgiven, oldest first.
  public var findings: [String] { state.withLock { $0.findings } }
  /// Port accesses so far.
  public var accesses: Int { state.withLock { $0.accesses } }
  /// Virtual microseconds waited so far.
  public var now: UInt64 { state.withLock { $0.now } }
  /// Times the event line was pulled.
  public var edges: Int { state.withLock { $0.edges } }
  /// Whether the controller claims an event: the level of its line.
  public var lineAsserted: Bool { state.withLock { $0.eventClaimed } }
  public var inBurst: Bool { state.withLock { $0.burst } }
  /// Events raised and not yet asked for.
  public var pendingEvents: [UInt8] { state.withLock { $0.events } }
  /// Every byte the host stored, in order.
  public var writes: [(offset: UInt8, value: UInt8)] { state.withLock { $0.writes } }

  public subscript(offset: UInt8) -> UInt8 {
    get { state.withLock { $0.memory[Int(offset)] } }
    set { state.withLock { $0.memory[Int(offset)] = newValue } }
  }

  /// The controller raises event `number` (1 to 255) and pulls its line.
  public func raise(_ number: UInt8) {
    precondition(number != 0)
    state.withLock {
      $0.events.append(number)
      $0.edges += 1
    }
  }

  /// The controller pulls its line for an event that will have gone by the
  /// time it is asked which.
  public func raiseAndWithdraw() {
    state.withLock {
      $0.withdrawn += 1
      $0.edges += 1
    }
  }

  public func tamper(_ tamper: Tamper?) { state.withLock { $0.tamper = tamper } }
  /// From now on every answer is an arbitrary byte.
  public func answerGarbage(seed: UInt64?) { state.withLock { $0.garbage = seed } }
  public func setLatency(microseconds: UInt64) { state.withLock { $0.latency = microseconds } }

  /// Firmware's doing before the driver: burst mode left on, an answer left
  /// unread.
  public func leave(burst: Bool, unread: UInt8?) {
    state.withLock {
      $0.burst = burst
      $0.output = unread
    }
  }

  // MARK: The driver's side

  public func wait(microseconds: UInt64) { state.withLock { $0.now += microseconds } }

  public func load8(port: UInt16) -> Result<UInt8, DriverError> {
    state.withLock { state in
      state.accesses += 1
      switch state.tamper {
      case .removed: return .failure(.deviceRemoved)
      case .absent: return .success(0xff)
      default: break
      }
      state.settle()
      switch port {
      case 0x66:
        var status: UInt8 = 0
        if state.output != nil { status |= 0x01 }
        if state.input != nil { status |= 0x02 }
        if state.burst { status |= 0x10 }
        if state.eventClaimed { status |= 0x20 }
        return .success(status)
      case 0x62:
        guard let byte = state.output else {
          state.findings.append("an answer was read that was never given")
          return .success(0)
        }
        state.output = nil
        return .success(byte)
      default:
        state.findings.append("port \(port) is not the controller's")
        return .success(0xff)
      }
    }
  }

  public func store8(port: UInt16, value: UInt8) -> Result<Void, DriverError> {
    state.withLock { state in
      state.accesses += 1
      switch state.tamper {
      case .removed: return .failure(.deviceRemoved)
      case .absent: return .success(())
      default: break
      }
      state.settle()
      guard port == 0x62 || port == 0x66 else {
        state.findings.append("port \(port) is not the controller's")
        return .success(())
      }
      if state.input != nil {
        state.findings.append("byte \(value) written while the last one was still waiting")
        return .success(())
      }
      state.input = (port == 0x66, value)
      state.readyAt = state.now + state.latency
      state.settle()
      return .success(())
    }
  }
}
