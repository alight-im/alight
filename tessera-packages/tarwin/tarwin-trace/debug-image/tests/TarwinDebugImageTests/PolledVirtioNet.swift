import TarwinDebugImage
import Testing

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

private func netBenchmarkNanoseconds() -> UInt64 {
  var time = timespec()
  clock_gettime(CLOCK_MONOTONIC, &time)
  return UInt64(time.tv_sec) &* 1_000_000_000 &+ UInt64(time.tv_nsec)
}

private func netTestFrame(seed: UInt8, bytes: Int) -> [UInt8] {
  var frame = [UInt8](repeating: 0, count: bytes)
  frame[0] = 0x02
  frame[5] = 0x15
  frame[6] = 0x02
  frame[11] = 0x02
  frame[12] = 0x08
  frame[13] = 0x00
  var index = 14
  while index < bytes {
    frame[index] = seed &+ UInt8(truncatingIfNeeded: index)
    index += 1
  }
  return frame
}

private func netRig() -> DumpRig {
  DumpRig(workPages: PolledVirtioNetLayout.requiredPages, memoryBytes: 4096, diskBytes: 512)
}

@Test func virtioNetMmioTransmitsAndReceivesFramesWithoutOffload() {
  let rig = netRig()
  let model = VirtioNetModel(rig: rig, bus: .mmio)
  guard var device = PolledVirtioNet(access: model, transport: model.transport, work: rig.work)
  else {
    Issue.record("virtio-net device did not start")
    return
  }
  let mac = device.mac
  let linkUp = device.linkUp
  #expect(mac == 0x0000_0200_0000_0015)
  #expect(linkUp == true)
  #expect(model.invalidChains == 0)

  let outgoing = netTestFrame(seed: 0x31, bytes: 60)
  let sent = device.transmitFrame(length: UInt64(outgoing.count), byte: { outgoing[Int($0)] })
  let transmittedCount = device.transmittedFrames
  #expect(sent)
  #expect(model.transmitted == [outgoing])
  #expect(transmittedCount == 1)

  let incoming = netTestFrame(seed: 0x72, bytes: 128)
  model.ingest(incoming)
  var receiveBytes = [UInt8](repeating: 0, count: Int(device.maximumFrameBytes))
  let received = receiveBytes.withUnsafeMutableBytes { buffer in
    device.receiveFrame(into: buffer)
  }
  #expect(received == .frame(bytes: UInt64(incoming.count)))
  #expect(Array(receiveBytes.prefix(incoming.count)) == incoming)
  let empty = receiveBytes.withUnsafeMutableBytes { buffer in
    device.receiveFrame(into: buffer)
  }
  #expect(empty == .empty)
  #expect(!rig.strayed)
}

@Test func virtioNetRepostsEveryReceiveBuffer() {
  let rig = netRig()
  let model = VirtioNetModel(rig: rig, bus: .mmio)
  guard var device = PolledVirtioNet(access: model, transport: model.transport, work: rig.work)
  else {
    Issue.record("virtio-net device did not start")
    return
  }

  let count = 19
  var frames: [[UInt8]] = []
  for index in 0..<count {
    let frame = netTestFrame(seed: UInt8(index + 1), bytes: 60 + index)
    frames.append(frame)
    model.ingest(frame)
  }

  var received: [[UInt8]] = []
  var scratch = [UInt8](repeating: 0, count: Int(device.maximumFrameBytes))
  while received.count < count {
    let result = scratch.withUnsafeMutableBytes { buffer in
      device.receiveFrame(into: buffer)
    }
    guard case .frame(let bytes) = result else {
      Issue.record("receive ring stopped before every frame was reposted")
      return
    }
    received.append(Array(scratch.prefix(Int(bytes))))
  }
  let receivedCount = device.receivedFrames
  #expect(received == frames)
  #expect(model.receiveCompletions == count)
  #expect(model.invalidChains == 0)
  #expect(receivedCount == UInt64(count))
}

@Test func virtioNetPciTransportStartsAndTransmits() {
  let rig = netRig()
  let model = VirtioNetModel(rig: rig, bus: .pci)
  guard var device = PolledVirtioNet(access: model, transport: model.transport, work: rig.work)
  else {
    Issue.record("PCI virtio-net device did not start")
    return
  }

  let frame = netTestFrame(seed: 0xa0, bytes: 240)
  let sent = device.transmitFrame(length: UInt64(frame.count), byte: { frame[Int($0)] })
  #expect(sent)
  #expect(model.transmitted == [frame])
  #expect(model.invalidChains == 0)
  // The device offered checksum offload, but the debug driver neither asked
  // for nor used it: the frame the device received is exactly the frame the
  // debugger endpoint emitted.
  #expect(model.accepted & 1 == 0)
  #expect(!rig.strayed)
}

@Test func virtioNetHonoursTheConfiguredMtu() {
  let rig = netRig()
  let model = VirtioNetModel(rig: rig, bus: .mmio)
  model.mtu = 1280
  guard var device = PolledVirtioNet(access: model, transport: model.transport, work: rig.work)
  else {
    Issue.record("virtio-net device did not start")
    return
  }
  let maximum = device.maximumFrameBytes
  #expect(maximum == 1294)

  let frame = netTestFrame(seed: 0xc0, bytes: Int(maximum))
  let sent = device.transmitFrame(length: maximum, byte: { frame[Int($0)] })
  let oversized = device.transmitFrame(length: maximum + 1, byte: { frame[Int(min($0, maximum - 1))] })
  #expect(sent)
  #expect(!oversized)
  #expect(model.transmitted == [frame])
}

@Test func virtioNetRefusesDevicesThatCannotCarryTheDebugger() {
  for refusal in NetRefusal.allCases {
    let rig = netRig()
    let model = VirtioNetModel(rig: rig, bus: .mmio)
    switch refusal {
    case .notVersionOne: model.offered &= ~(1 << 32)
    case .noMacFeature: model.offered &= ~(1 << 5)
    case .zeroMac: model.macBytes = [0, 0, 0, 0, 0, 0]
    case .multicastMac: model.macBytes[0] |= 1
    case .smallQueues: model.queueLimit = 4
    case .badMtu: model.mtu = 67
    }
    var started = false
    if let device = PolledVirtioNet(access: model, transport: model.transport, work: rig.work) {
      started = device.maximumFrameBytes != 0
    }
    #expect(!started)
  }
}

private enum NetRefusal: CaseIterable {
  case notVersionOne
  case noMacFeature
  case zeroMac
  case multicastMac
  case smallQueues
  case badMtu
}

@Test func virtioNetMalformedReceiveCompletionFailsClosed() {
  let rig = netRig()
  let model = VirtioNetModel(rig: rig, bus: .mmio)
  guard var device = PolledVirtioNet(access: model, transport: model.transport, work: rig.work)
  else {
    Issue.record("virtio-net device did not start")
    return
  }

  model.corruptReceiveLength = 8
  model.ingest(netTestFrame(seed: 0x55, bytes: 60))
  var scratch = [UInt8](repeating: 0, count: Int(device.maximumFrameBytes))
  let result = scratch.withUnsafeMutableBytes { buffer in
    device.receiveFrame(into: buffer)
  }
  let deviceFailed = device.failed
  let sentAfterFailure = device.transmitFrame(length: 60, byte: { _ in 0 })
  #expect(result == .failed)
  #expect(deviceFailed)
  #expect(!sentAfterFailure)
}

@Test func virtioNetTransmitSilenceIsBoundedAndFailsClosed() {
  let rig = netRig()
  let model = VirtioNetModel(rig: rig, bus: .mmio)
  let limits = PolledLimits(
    commandMicroseconds: 100, resetMicroseconds: 1000, spins: 0, pollMicroseconds: 10)
  guard var device = PolledVirtioNet(
    access: model, transport: model.transport, work: rig.work, limits: limits)
  else {
    Issue.record("virtio-net device did not start")
    return
  }
  model.silentAtTransmit = 1

  let frame = netTestFrame(seed: 0x92, bytes: 60)
  let sent = device.transmitFrame(length: UInt64(frame.count), byte: { frame[Int($0)] })
  let deviceFailed = device.failed
  #expect(!sent)
  #expect(deviceFailed)
  #expect(model.transmitted.isEmpty)
  #expect(model.stalled <= 110)
}

@Test func virtioNetDeviceResetDuringTransmitFailsClosed() {
  let rig = netRig()
  let model = VirtioNetModel(rig: rig, bus: .mmio)
  let limits = PolledLimits(
    commandMicroseconds: 100, resetMicroseconds: 1000, spins: 0, pollMicroseconds: 10)
  guard var device = PolledVirtioNet(
    access: model, transport: model.transport, work: rig.work, limits: limits)
  else {
    Issue.record("virtio-net device did not start")
    return
  }
  model.resetAtTransmit = 1

  let frame = netTestFrame(seed: 0x93, bytes: 60)
  let sent = device.transmitFrame(length: UInt64(frame.count), byte: { frame[Int($0)] })
  let deviceFailed = device.failed
  #expect(!sent)
  #expect(deviceFailed)
  #expect(model.transmitted.isEmpty)
  #expect(model.stalled == 0)
}

@Test func virtioNetPacketOperationsDoNotGrowWithHistory() {
  let rig = netRig()
  let model = VirtioNetModel(rig: rig, bus: .mmio)
  guard var device = PolledVirtioNet(access: model, transport: model.transport, work: rig.work)
  else {
    Issue.record("virtio-net device did not start")
    return
  }

  var scratch = [UInt8](repeating: 0, count: Int(device.maximumFrameBytes))
  func roundTrip(_ seed: UInt8) {
    let frame = netTestFrame(seed: seed, bytes: 128)
    let sent = device.transmitFrame(length: UInt64(frame.count), byte: { frame[Int($0)] })
    #expect(sent)
    model.ingest(frame)
    let result = scratch.withUnsafeMutableBytes { buffer in
      device.receiveFrame(into: buffer)
    }
    #expect(result == .frame(bytes: UInt64(frame.count)))
  }

  // Warm both directions and their arrays before measuring.
  for index in 0..<64 { roundTrip(UInt8(index)) }
  var perOperation: [Double] = []
  for count in [256, 1024] {
    let start = netBenchmarkNanoseconds()
    for index in 0..<count { roundTrip(UInt8(truncatingIfNeeded: index)) }
    perOperation.append(Double(netBenchmarkNanoseconds() - start) / Double(count))
  }
  if let first = perOperation.first, let worst = perOperation.max() {
    print("polled virtio-net round trips: \(perOperation) ns")
    // Generous on a shared host. Queue position, descriptor choice and
    // reposting are ring-index arithmetic, so a scan over history would make
    // the longer run much slower rather than merely noisier.
    #expect(worst < first * 4)
  }
}
