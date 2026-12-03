import DesignWareI2C
import DesignWareI2CSimulation
import I2CBus
import I2CHIDSimulation
import Synchronization
import TarwinDeviceKit

/// The master's waits against the model: time passes on the model's clock,
/// and the interrupt is the model's line.
final class Clock: DesignWareI2CWaiter, @unchecked Sendable {
  let model: SimulatedDesignWareI2C
  var deliveries = 0
  var handled = 0
  var pauses = 0
  /// How many times longer than asked a pause takes: a driver that is late.
  var lateness: UInt64 = 1
  init(_ model: SimulatedDesignWareI2C) { self.model = model }

  func awaitInterrupt(microseconds: UInt32) -> Bool {
    var left = UInt64(microseconds) * 1000
    while !model.interruptAsserted {
      guard left > 0 else { return false }
      let step = min(left, 2000)
      model.advance(nanoseconds: step)
      left -= step
    }
    deliveries += 1
    return true
  }
  func interruptHandled() { handled += 1 }
  func pause(microseconds: UInt32) {
    pauses += 1
    model.advance(nanoseconds: UInt64(microseconds) * 1000 * lateness)
  }
  func nanoseconds() -> UInt64 { model.nanoseconds }
}

/// A controller model, a memory device on its bus, and the master.
struct Rig {
  let model: SimulatedDesignWareI2C
  let memory = SimulatedI2CMemory()
  let clock: Clock
  var master: DesignWareI2CMaster
  let target: I2CTarget

  init(
    _ change: (inout SimulatedDesignWareI2CConfiguration) -> Void = { _ in },
    interruptDriven: Bool = true, timing: DesignWareI2CTiming? = nil,
    target: I2CTarget = I2CTarget(address: 0x2c, hertz: 400_000)!, lpssWrapper: Bool = false
  ) throws(DriverError) {
    var configuration = SimulatedDesignWareI2CConfiguration()
    configuration.lpssWrapper = lpssWrapper
    change(&configuration)
    model = SimulatedDesignWareI2C(configuration)
    model.attach(memory, address: target.address, tenBit: target.tenBit, hertz: target.hertz)
    clock = Clock(model)
    self.target = target
    master = try DesignWareI2CMaster(
      backend: model, waiter: clock,
      configuration: DesignWareI2CConfiguration(
        timing: timing ?? DesignWareI2CTiming(inputClockHertz: configuration.inputClockHertz),
        interruptDriven: interruptDriven, lpssWrapper: lpssWrapper))
  }

  mutating func transfer(_ write: [UInt8], _ readLength: Int) -> Result<[UInt8], DriverError> {
    master.transfer(to: target, write: write, readLength: readLength)
  }
}

/// What a memory device should have seen of one transaction.
func expectedEvents(write: [UInt8], read: [UInt8]) -> [SimulatedI2CMemory.Event] {
  var events: [SimulatedI2CMemory.Event] = []
  if !write.isEmpty { events += [.start(reading: false)] + write.map { .write($0) } }
  if !read.isEmpty { events += [.start(reading: true)] + read.map { .read($0) } }
  return events + [.stop]
}

/// An I2C HID device model on the simulated wire. The model answers whole
/// transactions; on the wire the read's length is known only at the stop,
/// so what the device would say is taken from a copy of it, and the real
/// device gets the transaction when it is over.
final class WiredHIDDevice: SimulatedI2CTarget, @unchecked Sendable {
  let device: SimulatedI2CHIDDevice
  private var written: [UInt8] = []
  private var answer: [UInt8]?
  private var readCount = 0
  private(set) var disagreements = 0
  private(set) var stops = 0

  init(_ device: SimulatedI2CHIDDevice) { self.device = device }

  func start(reading: Bool) -> Bool {
    guard device.answersAddress else { return false }
    if reading {
      answer =
        (try? device.fork().transfer(write: written, readLength: I2CLimits.readBytes).get()) ?? []
    }
    return true
  }
  func write(_ byte: UInt8) -> Bool {
    written.append(byte)
    return true
  }
  func read() -> UInt8 {
    defer { readCount += 1 }
    guard let answer, readCount < answer.count else { return 0xff }
    return answer[readCount]
  }
  func stop() {
    stops += 1
    if !written.isEmpty || readCount > 0 {
      let real = try? device.transfer(write: written, readLength: readCount).get()
      if let real, let answer, real != Array(answer.prefix(readCount)) { disagreements += 1 }
    }
    written = []
    answer = nil
    readCount = 0
  }
}

struct Lehmer: RandomNumberGenerator {
  var state: UInt64
  mutating func next() -> UInt64 {
    state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
    return state >> 11 | state << 53
  }
}
