// What the serial link (PN-056) costs per byte moved: register accesses and
// time, receiving and sending through both ports against a line that always
// has the next byte and always has room.

import TarwinPanicRecovery

/// A PL011 whose host never stops sending and never stops reading.
private struct ReadyPL011: SerialRegisterIO {
  var next: UInt8 = 0
  var sum: UInt64 = 0
  var accesses = 0

  mutating func read(_ offset: UInt32) -> UInt32 {
    accesses += 1
    switch offset {
    case 0x000:
      next &+= 1
      return UInt32(next)
    case 0x018: return 1 << 7  // data waiting, room to send, transmitter idle
    default: return 0
    }
  }

  mutating func write(_ offset: UInt32, _ value: UInt32) {
    accesses += 1
    if offset == 0 { sum &+= UInt64(value & 0xff) }
  }
}

/// A 16550 with a FIFO, likewise.
private struct Ready16550: SerialRegisterIO {
  var next: UInt8 = 0
  var sum: UInt64 = 0
  var accesses = 0
  var lineControl: UInt32 = 0

  mutating func read(_ offset: UInt32) -> UInt32 {
    accesses += 1
    switch offset {
    case 0:
      next &+= 1
      return UInt32(next)
    case 2: return 0xc1  // FIFOs on, nothing pending
    case 3: return lineControl
    case 5: return 0x61  // data ready, holding register and shifter empty
    default: return 0
    }
  }

  mutating func write(_ offset: UInt32, _ value: UInt32) {
    accesses += 1
    if offset == 3 { lineControl = value }
    if offset == 0, lineControl & 0x80 == 0 { sum &+= UInt64(value & 0xff) }
  }
}

private struct Cost {
  var receivePerByte: Double
  var sendPerByte: Double
  var receiveRate: Double
  var sendRate: Double
}

private func megabytesPerSecond(_ bytes: Int, _ elapsed: Duration) -> Double {
  let seconds =
    Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
  return Double(bytes) / Double(1 << 20) / seconds
}

private func measure<Port: SerialPort>(
  _ port: consuming Port, bytes: Int, accesses: (Port) -> Int
) -> Cost {
  var link = SerialRecoveryLink(port: port, wait: SerialWaitForever())
  let buffer = UnsafeMutableRawBufferPointer.allocate(byteCount: bytes, alignment: 8)
  defer { buffer.deallocate() }
  let clock = ContinuousClock()

  var before = accesses(link.port)
  var start = clock.now
  guard link.receive(into: buffer) else { fail("the serial link lost a ready line") }
  let receiveTime = clock.now - start
  let received = accesses(link.port) - before
  // The line counts 1, 2, 3, …: what arrived is what it sent, in order.
  for index in stride(from: 0, to: bytes, by: 4093)
  where buffer[index] != UInt8(truncatingIfNeeded: index + 1) {
    fail("the serial link delivered byte \(index) wrongly")
  }

  before = accesses(link.port)
  start = clock.now
  guard link.send(UnsafeRawBufferPointer(buffer)), link.drain() else {
    fail("the serial link could not send on a ready line")
  }
  let sendTime = clock.now - start
  let sent = accesses(link.port) - before
  guard link.damagedBytes == 0, link.overruns == 0 else {
    fail("the serial link reported damage on a clean line")
  }
  return Cost(
    receivePerByte: Double(received) / Double(bytes),
    sendPerByte: Double(sent) / Double(bytes),
    receiveRate: megabytesPerSecond(bytes, receiveTime),
    sendRate: megabytesPerSecond(bytes, sendTime))
}

func runSerial() {
  let speed = SerialLineSpeed(clockHertz: 24_000_000, bitsPerSecond: 115_200)
  let sizes = [1 << 20, 16 << 20]
  var pl011: [Cost] = []
  var ns16550: [Cost] = []
  for bytes in sizes {
    guard let port = PL011Port(io: ReadyPL011(), speed: speed) else {
      fail("the PL011 did not come up")
    }
    pl011.append(measure(port, bytes: bytes) { $0.io.accesses })
    guard let other = NS16550Port(io: Ready16550(), speed: speed) else {
      fail("the 16550 did not come up")
    }
    ns16550.append(measure(other, bytes: bytes) { $0.io.accesses })
  }
  for (name, costs) in [("PL011", pl011), ("16550", ns16550)] {
    for (bytes, cost) in zip(sizes, costs) {
      print(
        "serial link, \(name), \(bytes >> 20) MiB each way: "
          + "\(cost.receivePerByte) register accesses per byte received "
          + "(\(Int(cost.receiveRate)) MiB/s), "
          + "\(cost.sendPerByte) per byte sent (\(Int(cost.sendRate)) MiB/s)")
    }
    guard costs[1].receivePerByte <= costs[0].receivePerByte * 1.5,
      costs[1].sendPerByte <= costs[0].sendPerByte * 1.5
    else { fail("the \(name) link's register accesses per byte grew with the transfer") }
  }
}
