import TarwinKMetal
import TarwinKMetalTvGpu
import TvGpuGuest
import XCTest

struct CountingBell: TvGpuDoorbellHook {
  var rings = 0
  mutating func ring() { rings += 1 }
}

struct CountingInterrupt: TvGpuCompletionInterruptHook {
  var raises = 0
  mutating func raise() { raises += 1 }
}

typealias ParavirtualQueue = KMetalPresentationQueue<KMetalTvGpuPresentation<CountingBell>>

/// The memory of one guest and host pair: the queue pair, the surface the
/// device renders into, one source image and the host compositor's output.
final class ParavirtualMemory {
  let width: UInt32
  let height: UInt32
  let outputWidth: UInt32 = 8
  let outputHeight: UInt32 = 8
  private var blocks: [UnsafeMutableRawBufferPointer] = []
  let commandRing: UnsafeMutableRawBufferPointer
  let receiptRing: UnsafeMutableRawBufferPointer
  let surface: UnsafeMutableRawBufferPointer
  let sourcePixels: UnsafeMutableRawBufferPointer
  let output: UnsafeMutableRawBufferPointer
  let scratch: [UnsafeMutableRawBufferPointer]

  init(width: UInt32, height: UInt32, capacity: Int = 64) {
    self.width = width
    self.height = height
    var made: [UnsafeMutableRawBufferPointer] = []
    func block(_ bytes: Int, fill: UInt8 = 0) -> UnsafeMutableRawBufferPointer {
      let pointer = UnsafeMutableRawBufferPointer.allocate(byteCount: bytes, alignment: 64)
      pointer.initializeMemory(as: UInt8.self, repeating: fill)
      made.append(pointer)
      return pointer
    }
    commandRing = block(TvGpuTransportLayout.commandBytes(capacity: capacity)!)
    receiptRing = block(TvGpuTransportLayout.receiptBytes(capacity: capacity)!)
    surface = block(Int(width * height * 4), fill: 0x7f)
    sourcePixels = block(Int(width * height * 4))
    output = block(8 * 8 * 4, fill: 0xcc)
    scratch = (0..<4).map { _ in block(64) }
    blocks = made
  }

  deinit { for block in blocks { block.deallocate() } }

  func pixel(_ memory: UnsafeMutableRawBufferPointer, _ index: Int) -> UInt32 {
    UInt32(memory[index * 4]) | UInt32(memory[index * 4 + 1]) << 8
      | UInt32(memory[index * 4 + 2]) << 16 | UInt32(memory[index * 4 + 3]) << 24
  }

  func outputPixel(x: Int, y: Int) -> UInt32 { pixel(output, y * Int(outputWidth) + x) }
}

let testProcess: UInt64 = 5
let testAdapter: UInt64 = 31
let testCompositor: UInt64 = 9
let testSurface: UInt64 = 19
let sourceBinding: UInt64 = 77

/// One KMetal client and the paravirtual GPU's device side for one epoch,
/// connected only by the shared queue pair.
func withParavirtualGpu(
  context contextID: UInt64 = 44, epoch: UInt64 = 7, width: UInt32 = 4, height: UInt32 = 4,
  operations: UInt64 = KMetalOperation.render, textureCapacity: Int = 4,
  _ body: (
    inout ParavirtualQueue, inout TvGpuSoftwareDeviceLane, inout KMetalContext,
    inout KMetalTextureTable, ParavirtualMemory, MosaicGrant
  ) -> Void
) {
  let memory = ParavirtualMemory(width: width, height: height)
  let bytes = UInt64(width) * UInt64(height) * 4
  guard
    let capabilities = TvGpuParavirtualCapabilities(
      device: testAdapter, slotEpoch: epoch, features: TvGpuParavirtualFeature.validMask,
      maximumCommandCapacity: 65_536, maximumReceiptCapacity: 65_536),
    let negotiation = TvGpuQueueNegotiation.negotiate(
      capabilities: capabilities, client: testProcess, context: contextID, profileVersion: 1,
      requestedFeatures: 0, commandCapacity: 64, receiptCapacity: 64),
    let guest = TvGpuGuestEndpoint.initialize(
      commandMemory: memory.commandRing, receiptMemory: memory.receiptRing,
      negotiation: negotiation),
    let device = TvGpuDeviceEndpoint(
      openingCommandMemory: memory.commandRing, receiptMemory: memory.receiptRing,
      negotiation: negotiation),
    let grant = MosaicGrant(
      client: testProcess, context: contextID, compositor: testCompositor, epoch: epoch,
      surface: testSurface, width: width, height: height, chargedBytes: bytes),
    let target = TvGpuSoftwareImage(bytes: memory.surface, width: width, height: height),
    let surface = TvGpuSoftwareSurface(grant: grant, target: target),
    var lane = TvGpuSoftwareDeviceLane(
      surface: surface, endpoint: device,
      identity: TvGpuLaneIdentity(adapter: testAdapter, queue: 41)!,
      commandScratch: memory.scratch[2], completionScratch: memory.scratch[3]),
    let backend = KMetalTvGpuPresentation(
      grant: grant, endpoint: guest, commandScratch: memory.scratch[0],
      receiptScratch: memory.scratch[1], doorbell: CountingBell()),
    var context = KMetalContext(
      process: testProcess, adapter: testAdapter, id: contextID, epoch: epoch,
      operations: operations),
    var queue = KMetalPresentationQueue(context: context, backend: backend)
  else { return XCTFail("paravirtual GPU setup rejected") }
  let slots = UnsafeMutableBufferPointer<KMetalTextureSlot>.allocate(capacity: textureCapacity)
  slots.initialize(repeating: KMetalTextureSlot())
  defer {
    slots.deinitialize()
    slots.deallocate()
  }
  guard var textures = KMetalTextureTable(slots: slots) else { return XCTFail() }
  body(&queue, &lane, &context, &textures, memory, grant)
}

/// The driver's read grant for the test's one source image.
func sourceGrant(
  _ memory: ParavirtualMemory, _ grant: MosaicGrant
) -> (UInt64) -> TvGpuSoftwareSourceGrant? {
  { image in
    guard image == sourceBinding,
      let pixels = TvGpuSoftwareImage(
        bytes: memory.sourcePixels, width: memory.width, height: memory.height)
    else { return nil }
    return TvGpuSoftwareSourceGrant(
      image: image, client: grant.client, context: grant.context, epoch: grant.epoch,
      pixels: pixels)
  }
}

/// The host compositor path: sample the completed surface, copy it into the
/// output at (`x`, `y`), latch, and only then publish the release.
func hostCompose(
  _ lane: inout TvGpuSoftwareDeviceLane, _ memory: ParavirtualMemory, x: Int32, y: Int32,
  interrupt: inout CountingInterrupt, file: StaticString = #filePath, line: UInt = #line
) {
  guard let command = lane.outstanding,
    let sampled = lane.sample(by: testCompositor, command: command),
    let output = TvGpuSoftwareImage(
      bytes: memory.output, width: memory.outputWidth, height: memory.outputHeight)
  else { return XCTFail("the compositor could not sample the frame", file: file, line: line) }
  lane.holdForCopy()
  let layer = TvGpuSoftwareLayer(grant: sampled.grant, image: sampled.image.readOnly, x: x, y: y)
  withUnsafePointer(to: layer) { pointer in
    let (admission, composition) = TvGpuSoftwareComposition.begin(
      by: testCompositor, output: output,
      layers: UnsafeBufferPointer(start: pointer, count: 1))
    XCTAssertEqual(admission, .admitted, file: file, line: line)
    guard var composition else { return }
    XCTAssertTrue(composition.collect(), file: file, line: line)
    XCTAssertTrue(composition.latch(by: testCompositor), file: file, line: line)
  }
  lane.endCopy()
  XCTAssertEqual(
    lane.publishRelease(
      by: testCompositor, epoch: command.epoch, serial: command.serial, interrupt: &interrupt),
    .published, file: file, line: line)
}
