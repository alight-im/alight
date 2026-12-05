import Testing

@testable import TVMM

// Stopped-state records of device models (VM-046): what a snapshot holds
// of a virtio function, and what a restore accepts.

private final class Port: QueueTestRAM, ConsoleHost {
  let ram = GuestAperture(base: 0, length: 4096)
  var input = [UInt8](), output = [UInt8]()
  var writable = false
  var messages: [UInt32] = []
  func pin(queue: Int, layout: SplitQueueLayout) -> Bool { true }
  func reset() -> Bool { true }
  func setBusMaster(_ enabled: Bool) -> Bool { true }
  func withPinnedPayload(_ spans: [Segment], _ body: () -> QueueTransfer) -> QueueTransfer {
    body()
  }
  func readByte(_ address: UInt64) -> UInt8 { bytes[Int(address)] }
  func writeByte(_ address: UInt64, _ value: UInt8) { bytes[Int(address)] = value }
  func receive(_ capacity: Int) -> [UInt8] {
    let portion = Array(input.prefix(capacity))
    input.removeFirst(portion.count)
    return portion
  }
  func transmit(_ bytes: [UInt8]) -> Bool {
    guard writable else { return false }
    output += bytes
    return true
  }
  func schedule(queue: Int, waitingForPort: Bool) {}
  func inject(message: UInt64, data: UInt32) -> Bool {
    messages.append(data)
    return true
  }
  func setINTx(asserted: Bool) {}
}

private let base: UInt64 = 0xc000_0000

private struct Machine {
  let host = Port()
  let device: VirtioConsole
  let bridge: VirtioPCIBridge
  init() throws {
    device = try #require(VirtioConsole(queueSize: 4, vectors: 3, host: host))
    bridge = try #require(VirtioPCIBridge(aperture: .init(base: base, length: 1 << 20)))
    try #require(bridge.install(device.function, slot: 0))
  }
  func put(_ at: UInt64, _ width: Int, _ value: UInt64) -> Bool {
    bridge.write(address: base + at, width: width, value: value)
  }
  /// Everything a guest can read of the function without side effects:
  /// its configuration space and its common configuration, per queue.
  func visible() -> [UInt64?] {
    var seen: [UInt64?] = (0..<64).map { bridge.configRead(offset: $0 * 4, width: 4) }
    // The queue the driver has selected is state too, and is left as found.
    let selected = bridge.read(address: base + 22, width: 2)
    seen.append(selected)
    for queue in UInt64(0)...1 {
      _ = put(22, 2, queue)
      seen += [20, 24, 26, 28, 30].map { bridge.read(address: base + $0, width: 2) }
      seen += [32, 40, 48].map { bridge.read(address: base + $0, width: 8) }
    }
    _ = put(22, 2, selected ?? 0)
    return seen
  }
}

/// A driver's bring-up with MSI-X: both queues enabled, a receive buffer
/// and a transmit request posted while the host port can take nothing.
private func broughtUp() throws -> Machine {
  let machine = try Machine()
  let (bridge, host, put) = (machine.bridge, machine.host, machine.put)
  try #require(bridge.configWrite(offset: 16, width: 4, value: base))
  try #require(bridge.configWrite(offset: 4, width: 2, value: 6))
  // MSI-X on, each queue with its own vector and message.
  let control = try #require(bridge.configRead(offset: 0x98, width: 4))
  try #require(bridge.configWrite(offset: 0x98, width: 4, value: control | 0x8000_0000))
  try #require(put(20, 1, 1) && put(20, 1, 3) && put(8, 4, 1) && put(12, 4, 1) && put(20, 1, 11))
  for q in UInt64(0)...1 {
    let d = q * 256
    try #require(put(22, 2, q) && put(26, 2, q + 1) && put(32, 8, d) && put(40, 8, d + 64))
    try #require(put(48, 8, d + 128) && put(28, 2, 1))
    host.put(d, 1024 + q * 16, 8)
    host.put(d + 8, 4, 4)
    host.put(d + 12, q == 0 ? 2 : 0, 2)
    host.put(d + 66, 1, 2)
  }
  try #require(put(20, 1, 15))
  host.bytes.replaceSubrange(1040..<1044, with: [72, 105, 13, 10])
  #expect(put(4096, 2, 0) && put(4100, 2, 1))
  return machine
}

/// The MSI-X table of the function in BAR terms, found through its
/// capability, programmed so that vector `v` sends data `0x40 + v`.
private func programMessages(_ machine: Machine) throws {
  let table = UInt64(try #require(machine.bridge.configRead(offset: 0x9c, width: 4)) & ~7)
  for vector in UInt64(0)..<3 {
    try #require(machine.put(table + vector * 16, 4, 0xfee0_0000))
    try #require(machine.put(table + vector * 16 + 8, 4, 0x40 + vector))
    try #require(machine.put(table + vector * 16 + 12, 4, 0))
  }
}

@Test func functionStoppedStateCarriesADeviceInUseToAFreshFunction() throws {
  let first = try broughtUp()
  try programMessages(first)
  let record = try #require(first.device.function.stoppedState())

  // A second machine of the same construction, with the guest's memory.
  let second = try Machine()
  second.host.bytes = first.host.bytes
  #expect(second.visible() != first.visible())
  try #require(second.device.function.restoreStoppedState(record))
  #expect(second.visible() == first.visible())
  // Taking the state again gives the same record.
  #expect(second.device.function.stoppedState() == record)

  // Both carry on alike: the host port opens, the posted buffers are
  // served, and each queue's message is sent.
  for machine in [first, second] {
    machine.host.input = [65, 66]
    machine.host.writable = true
    for queue in 0...1 {
      machine.device.resume(queue: queue)
      machine.device.resume(queue: queue)
    }
  }
  #expect(first.host.output == [72, 105, 13, 10])
  #expect(second.host.output == first.host.output)
  #expect(second.host.bytes == first.host.bytes)
  #expect(!first.host.messages.isEmpty)
  #expect(second.host.messages == first.host.messages)
}

@Test func functionRefusesAStoppedStateItCouldNotHaveProduced() throws {
  let first = try broughtUp()
  try programMessages(first)
  let record = try #require(first.device.function.stoppedState())
  let untouched = try Machine().visible()

  func refused(_ bytes: [UInt8]) throws -> Bool {
    let machine = try Machine()
    machine.host.bytes = first.host.bytes
    guard !machine.device.function.restoreStoppedState(bytes) else { return false }
    // Nothing of it is in use: the function reads as one never touched,
    // apart from nothing, and no queue serves the host.
    machine.host.writable = true
    machine.device.resume(queue: 1)
    return machine.visible() == untouched && machine.host.output.isEmpty
  }
  // Every truncation, and one byte more.
  for length in 0..<record.count { #expect(try refused(Array(record[..<length]))) }
  #expect(try refused(record + [0]))
  // The PCI command register and the device model carry the same bus-master
  // fact. Separating them is not a state the driver could have reached, even
  // though each half is individually well formed.
  var splitMaster = record
  splitMaster[1] &= ~4
  #expect(try refused(splitMaster))
  // Any single corrupted byte either is refused or gives a function whose
  // own record says what it was given: nothing is half applied.
  for index in record.indices {
    var bytes = record
    bytes[index] ^= 0x80
    let machine = try Machine()
    machine.host.bytes = first.host.bytes
    if machine.device.function.restoreStoppedState(bytes) {
      #expect(machine.device.function.stoppedState() == bytes)
    } else {
      #expect(machine.visible() == untouched)
    }
  }
  // A function of another construction does not take it.
  let host = Port()
  let other = try #require(VirtioConsole(queueSize: 2, vectors: 3, host: host))
  #expect(!other.function.restoreStoppedState(record))
}

/// The cost of a function's record does not depend on how many functions
/// the machine has: taking and restoring one is constant work.
@Test func functionStoppedStateBenchmark() throws {
  let source = try broughtUp()
  let record = try #require(source.device.function.stoppedState())
  var report = "virtio function stopped state (ns per capture + restore):"
  for count in [1, 16, 256] {
    let machines = try (0..<count).map { _ in try Machine() }
    for machine in machines { machine.host.bytes = source.host.bytes }
    let start = ContinuousClock.now
    for machine in machines {
      guard machine.device.function.restoreStoppedState(record),
        machine.device.function.stoppedState() == record
      else {
        Issue.record("a record did not round trip")
        return
      }
    }
    let elapsed = ContinuousClock.now - start
    let each =
      (elapsed.components.seconds * 1_000_000_000 + elapsed.components.attoseconds / 1_000_000_000)
      / Int64(count)
    report += " \(count) functions: \(each);"
  }
  print(report)
}
