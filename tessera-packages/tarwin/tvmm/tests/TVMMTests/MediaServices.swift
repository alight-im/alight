import Testing

@testable import TVMM

private func testOperations(_ memory: QueueTestRAM, scheduled: @escaping (Int) -> Void = { _ in })
  -> VirtioServiceOperations
{
  VirtioServiceOperations(
    pinQueue: { _, _ in true },
    resetQueues: { true },
    setBusMaster: { _ in true },
    validatePayload: {
      $0.length == 0 || $0.address < UInt64(memory.bytes.count)
        && $0.length <= UInt64(memory.bytes.count) - $0.address
    },
    readByte: { memory.bytes[Int($0)] },
    writeByte: { memory.bytes[Int($0)] = $1 },
    scheduleContinuation: scheduled,
    injectInterrupt: { _, _ in true },
    setInterruptLine: { _ in })
}

private final class RecordingAudioService: VirtioSoundService {
  var soundIsGranted = true
  var readiness: (() -> Void)?
  var transitions: [(UInt64, UInt64, UInt64, UInt64, UInt64)] = []
  var output: [[UInt8]] = []
  var inputRequests: [(UInt64, Int)] = []
  var outputAnswer = SoundIoAnswer.completed
  var inputAnswer = SoundInputAnswer.frames([], final: true)

  func setSoundReadinessHandler(_ handler: (() -> Void)?) { readiness = handler }
  func soundTransition(
    stream: UInt64, operation: UInt64, bufferBytes: UInt64, periodBytes: UInt64,
    channels: UInt64
  ) -> Bool {
    transitions.append((stream, operation, bufferBytes, periodBytes, channels))
    return true
  }
  func soundConsumeOutput(stream: UInt64, bytes: [UInt8]) -> SoundIoAnswer {
    output.append(bytes)
    return outputAnswer
  }
  func soundProduceInput(stream: UInt64, count: Int) -> SoundInputAnswer {
    inputRequests.append((stream, count))
    return inputAnswer
  }
}

@Test func soundServiceAdapterKeepsAudioStarvationOnReadinessBoundary() {
  let memory = QueueTestRAM()
  var scheduled: [Int] = []
  let operations = testOperations(memory) { scheduled.append($0) }
  let service = RecordingAudioService()
  let host = VirtioSoundServiceHost(
    ram: GuestAperture(base: 0, length: 4096), memory: memory, operations: operations,
    service: service, readiness: {})

  #expect(service.readiness != nil)
  #expect(host.audioGranted)
  #expect(host.transition(stream: 2, operation: 257, bufferBytes: 4096, periodBytes: 1024, channels: 2))
  #expect(service.transitions.count == 1)
  #expect(service.transitions[0] == (2, 257, 4096, 1024, 2))
  service.outputAnswer = .wait
  #expect(host.consumeOutput(stream: 2, bytes: [1, 2, 3, 4]) == .wait)
  #expect(service.output == [[1, 2, 3, 4]])
  host.schedule(queue: 2, waitingForAudio: true)
  #expect(scheduled.isEmpty)
  host.schedule(queue: 0, waitingForAudio: true)
  #expect(scheduled == [0])
  host.schedule(queue: 2, waitingForAudio: false)
  #expect(scheduled == [0, 2])
  #expect(host.produceInput(stream: 3, count: 128) == .frames([], final: true))
  #expect(service.inputRequests.count == 1)
  #expect(service.inputRequests[0] == (3, 128))
}

private final class RecordingDisplayService: VirtioDisplayService {
  var nextImage: UInt64 = 77
  var updates: [(UInt64, PixelRect, [UInt8])] = []
  var destroyed: [UInt64] = []
  var updateAllowed = true

  func displayAllocateImage(format: UInt64, width: UInt64, height: UInt64) -> UInt64 { nextImage }
  func displayDestroyImage(_ image: UInt64) -> Bool {
    destroyed.append(image)
    return true
  }
  func displayUpdateImage(_ image: UInt64, rect: PixelRect, pixels: [UInt8]) -> Bool {
    guard updateAllowed else { return false }
    updates.append((image, rect, pixels))
    return true
  }
  func displayFlushImage(_ image: UInt64, rect: PixelRect) -> Bool { true }
  func displaySetScanout(_ surface: UInt64, image: UInt64, rect: PixelRect) -> Bool { true }
  func displayUpdateCursor(
    _ surface: UInt64, image: UInt64, x: UInt64, y: UInt64, hotX: UInt64, hotY: UInt64
  ) -> Bool { true }
  func displayMoveCursor(_ surface: UInt64, x: UInt64, y: UInt64) -> Bool { true }
}

@Test func displayServiceAdapterTransfersCompleteRowsAcrossScatterBacking() throws {
  let memory = QueueTestRAM()
  let operations = testOperations(memory)
  let service = RecordingDisplayService()
  let host = VirtioDisplayServiceHost(
    ram: GuestAperture(base: 0, length: 4096), memory: memory, operations: operations,
    service: service)
  let image = host.allocateImage(format: 1, width: 4, height: 4)
  #expect(image == 77)

  // Sixty-four logical backing bytes split over three disjoint guest spans.
  let spans = [
    Segment(address: 128, length: 20, writable: false),
    Segment(address: 256, length: 24, writable: false),
    Segment(address: 384, length: 20, writable: false),
  ]
  for index in 0..<64 {
    let address: Int
    if index < 20 {
      address = 128 + index
    } else if index < 44 {
      address = 256 + index - 20
    } else {
      address = 384 + index - 44
    }
    memory.bytes[address] = UInt8(index)
  }
  let token = host.pinImageBacking(spans)
  try #require(token != 0)
  let rect = PixelRect(x: 1, y: 1, width: 2, height: 2)
  #expect(host.transferToImage(image, backing: token, offset: 20, rect: rect))

  // Pixels 5 and 6 of row-major 4-pixel-wide backing, then pixels 9 and 10,
  // four bytes per pixel.
  let expected = (20..<28).map(UInt8.init) + (36..<44).map(UInt8.init)
  #expect(service.updates.count == 1)
  #expect(service.updates[0].0 == image)
  #expect(service.updates[0].1.x == 1 && service.updates[0].1.width == 2)
  #expect(service.updates[0].2 == expected)

  service.updates.removeAll()
  host.unpinImageBacking(token)
  #expect(!host.transferToImage(image, backing: token, offset: 20, rect: rect))
  #expect(service.updates.isEmpty)
}

@Test func displayServiceAdapterMakesMemoryFailurePreEffect() throws {
  let memory = QueueTestRAM()
  let operations = testOperations(memory)
  let service = RecordingDisplayService()
  let host = VirtioDisplayServiceHost(
    ram: GuestAperture(base: 0, length: 4096), memory: memory, operations: operations,
    service: service)
  let image = host.allocateImage(format: 1, width: 4, height: 4)
  let token = host.pinImageBacking([Segment(address: 128, length: 32, writable: false)])
  try #require(token != 0)
  let rect = PixelRect(x: 1, y: 1, width: 2, height: 2)
  #expect(!host.transferToImage(image, backing: token, offset: 20, rect: rect))
  #expect(service.updates.isEmpty)
}
