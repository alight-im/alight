// Devices on the simulated bus, at the level the wire has: a start with a
// direction, bytes each way with their acknowledgement, a stop.

import Synchronization

/// One device on the simulated bus. The controller model calls it as the
/// wire would reach it; it must not call the model back.
public protocol SimulatedI2CTarget: Sendable {
  /// The device's address was sent after a start or a repeated start.
  /// Whether the device acknowledges it.
  func start(reading: Bool) -> Bool
  /// A byte from the master. Whether the device acknowledges it.
  func write(_ byte: UInt8) -> Bool
  /// A byte to the master.
  func read() -> UInt8
  func stop()
}

/// A small memory device: the first byte written after a start is where
/// reading and writing go on from. It records what the wire did to it.
public final class SimulatedI2CMemory: SimulatedI2CTarget {
  public enum Event: Equatable, Sendable {
    case start(reading: Bool)
    case write(UInt8)
    case read(UInt8)
    case stop
  }
  struct State {
    var bytes: [UInt8]
    var pointer = 0
    var pointerNext = false
    var events: [Event] = []
    var absent = false
    var refuseAfter: Int?
    var writesSinceStart = 0
  }
  private let state: Mutex<State>

  public init(size: Int = 256) {
    state = Mutex(State(bytes: (0..<size).map { UInt8(truncatingIfNeeded: $0 &* 7 &+ 3) }))
  }

  public var events: [Event] { state.withLock { $0.events } }
  public var bytes: [UInt8] { state.withLock { $0.bytes } }
  public func forgetEvents() { state.withLock { $0.events = [] } }
  /// A device that does not answer its address.
  public func setAbsent(_ absent: Bool) { state.withLock { $0.absent = absent } }
  /// The device acknowledges only `count` bytes of each write; nil for all.
  public func refuseWrites(after count: Int?) { state.withLock { $0.refuseAfter = count } }

  public func start(reading: Bool) -> Bool {
    state.withLock { state in
      guard !state.absent else { return false }
      state.events.append(.start(reading: reading))
      state.pointerNext = !reading
      state.writesSinceStart = 0
      return true
    }
  }

  public func write(_ byte: UInt8) -> Bool {
    state.withLock { state in
      if let limit = state.refuseAfter, state.writesSinceStart >= limit { return false }
      state.writesSinceStart += 1
      state.events.append(.write(byte))
      if state.pointerNext {
        state.pointer = Int(byte) % state.bytes.count
        state.pointerNext = false
      } else {
        state.bytes[state.pointer] = byte
        state.pointer = (state.pointer + 1) % state.bytes.count
      }
      return true
    }
  }

  public func read() -> UInt8 {
    state.withLock { state in
      let byte = state.bytes[state.pointer]
      state.pointer = (state.pointer + 1) % state.bytes.count
      state.events.append(.read(byte))
      return byte
    }
  }

  public func stop() { state.withLock { $0.events.append(.stop) } }
}
