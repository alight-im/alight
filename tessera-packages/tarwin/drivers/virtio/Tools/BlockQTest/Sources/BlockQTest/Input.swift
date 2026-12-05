import Darwin
import Foundation
import VirtioGuest

private func writeInputDescriptor(
  _ q: QTest, _ memory: QueueMemory, _ index: Int, _ address: UInt64, _ length: UInt32,
  _ flags: UInt16, _ next: UInt16
) {
  let at = memory.descriptors + UInt64(index) * 16
  q.write("q", at, address)
  q.write("l", at + 8, length)
  q.write("w", at + 12, flags)
  q.write("w", at + 14, next)
}

private func submitInputBuffer(
  _ q: QTest, _ owner: inout InputQueueOwner, _ memory: QueueMemory, cookie: UInt64,
  iova: UInt64, bytes: UInt32
) throws {
  try q.require(
    owner.submit(
      cookie: cookie, iova: iova, bytes: bytes,
      descriptor: { index, address, length, flags, next in
        writeInputDescriptor(q, memory, index, address, length, flags, next)
      },
      available: { index, head in q.write("w", memory.available + 4 + UInt64(index) * 2, head) },
      publish: { q.write("w", memory.available + 2, $0) }), "input buffer submission failed")
}

private func inputCompletion(
  _ q: QTest, _ owner: inout InputQueueOwner, _ memory: QueueMemory
) throws -> InputQueueOwner.Completion {
  let end = ContinuousClock.now + .seconds(3)
  while .now < end {
    if let completion = owner.poll(
      acquire: { UInt16(q.read("w", memory.used + 2)) },
      head: { UInt32(q.read("l", memory.used + 4 + UInt64($0) * 8)) },
      written: { UInt32(q.read("l", memory.used + 8 + UInt64($0) * 8)) })
    { return completion }
    try q.require(!owner.broken, "input queue broke while waiting for completion")
    _ = q.send("clock_step 1000000")
    if let error = q.error { throw error }
    usleep(500)
  }
  throw Failure("virtio-input completion timed out")
}

/// Exercise virtio-input's configuration inventory, device-written event
/// queue and driver-written status queue against QEMU's independent keyboard
/// model. QMP injects only the key press; the harness never synthesizes the
/// virtqueue completion it later checks.
func testInput(binary: String, disk: URL, machine: Machine) throws {
  try withPipePair { _, monitor, input, output in
    let model = machine == .x64 ? "virtio-keyboard-pci,disable-legacy=on,addr=07.0" : "virtio-keyboard-device"
    let q = try QTest(
      binary: binary, machine: machine, disk: disk, translated: false, neighbors: false,
      extraDevices: [
        "-device", model + ",iommu_platform=on",
        "-chardev", "pipe,id=inputcontrol,path=" + monitor,
        "-object", "monitor-qmp,id=inputqmp,chardev=inputcontrol",
      ])
    defer { q.close() }
    func ring(_ index: Int) -> QueueMemory {
      let base = machine.ram + 0x800000 + UInt64(index) * 65536
      return QueueMemory(count: 8, descriptors: base, available: base + 4096, used: base + 8192)
    }
    let eventRing = ring(0)
    let statusRing = ring(1)
    let port = try transport(
      q, machine, type: virtioInputDeviceID, supported: 0, queues: [eventRing, statusRing])
    let inventory = discoverInputDevice(
      select: { select, subselection in
        port.writeConfig(0, select)
        port.writeConfig(1, subselection)
      },
      byte: { port.config(8 + $0) },
      size: { port.config(2) })
    guard case .success(let device) = inventory else { throw Failure("input inventory failed closed") }
    guard device.name?.isEmpty == false, device.ids != nil,
      device.eventTypes.contains(where: { $0.type == 1 && $0.bitmap.contains(code: 30) })
    else { throw Failure("QEMU keyboard inventory lacks its identity or KEY_A capability") }

    // QEMU terminates both the press and the release with an input sync record,
    // and every record takes its own virtqueue element. Pin four independent
    // one-record buffers rather than assuming packing or completion order.
    let eventData = machine.ram + 0x900000
    var events = InputQueueOwner(kind: .events, count: Int(eventRing.count))!
    for cookie in UInt64(1)...4 {
      _ = q.send("memset \(eventData + (cookie - 1) * 256) 8 0xdc")
      try submitInputBuffer(
        q, &events, eventRing, cookie: cookie, iova: eventData + (cookie - 1) * 256, bytes: 8)
    }
    port.notify(0)

    try qmpConnect(input, output)
    try qmpExecute(
      input, output, "send-key",
      ["keys": [["type": "qcode", "data": "a"]], "hold-time": 20])

    var observed: [InputEvent] = []
    var pins: [UInt64: UInt32] = [:]
    for _ in 0..<4 {
      let completion = try inputCompletion(q, &events, eventRing)
      pins[completion.cookie] = completion.written
      let base = eventData + (completion.cookie - 1) * 256
      observed += decodeInputEvents(written: completion.written, bufferBytes: 8) {
        UInt8(q.read("b", base + UInt64($0)))
      }
    }
    let press = InputEvent(type: 1, code: 30, value: 1)
    let release = InputEvent(type: 1, code: 30, value: 0)
    let sync = InputEvent(type: 0, code: 0, value: 0)
    guard observed.contains(press), observed.contains(release),
      observed.filter({ $0 == sync }).count == 2, observed.count == 4
    else { throw Failure("injected key did not complete as exact press/sync and release/sync input events") }
    for (cookie, written) in pins {
      guard events.release(cookie: cookie, drain: { true }) == written else {
        throw Failure("input event pin did not retire exactly")
      }
    }
    port.acknowledge()

    // The status queue is the reverse direction: the driver writes one whole
    // LED event and the device completes the span after consuming it.
    let statusData = machine.ram + 0x908000
    let led = InputEvent(type: 0x11, code: 1, value: 1).bytes
    _ = q.send(
      "write \(statusData) 8 0x" + led.map { String(format: "%02x", $0) }.joined())
    var status = InputQueueOwner(kind: .status, count: Int(statusRing.count))!
    try submitInputBuffer(q, &status, statusRing, cookie: 7, iova: statusData, bytes: 8)
    port.notify(1)
    let sent = try inputCompletion(q, &status, statusRing)
    guard sent.cookie == 7, sent.written == 0,
      status.release(cookie: 7, drain: { true }) == 0
    else { throw Failure("keyboard status event was not consumed exactly") }
    port.acknowledge()
  }
}
