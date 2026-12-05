#if canImport(Metal)
import Metal
import MosaicMetal
import TvGpuGuest
import XCTest

final class MetalOutputTests: XCTestCase {
  private func mode(_ w: UInt32 = 96, _ h: UInt32 = 64, identity: UInt64 = 7) -> TvGpuOutputMode {
    TvGpuOutputMode(identity: identity, width: w, height: h)!
  }

  private func texture(_ gpu: any MTLDevice, _ w: Int, _ h: Int) throws -> any MTLTexture {
    let d = MTLTextureDescriptor.texture2DDescriptor(
      pixelFormat: .bgra8Unorm, width: w, height: h, mipmapped: false)
    d.storageMode = .shared
    d.usage = [.renderTarget, .shaderRead]
    return try XCTUnwrap(gpu.makeTexture(descriptor: d))
  }

  private func layer(
    _ gpu: any MTLDevice, _ q: any MTLCommandQueue, _ id: UInt64, _ color: UInt32,
    _ x: Int32, _ y: Int32
  ) throws -> MosaicLayer {
    let g = try XCTUnwrap(
      MosaicGrant(
        client: id + 10, context: 44, compositor: 99, epoch: 3, surface: id,
        width: 64, height: 48, chargedBytes: 12288))
    let surface = try XCTUnwrap(
      MetalSurfaceDevice(grant: g, queue: q, target: texture(gpu, 64, 48)))
    var lane = MetalPresentationLane(g)
    let command = try XCTUnwrap(
      lane.present(
        by: g.client, epoch: 3, now: 1, deadline: 100, operation: .clear(color),
        canRead: { _ in false }
      ) { surface.submit(bytes: $0, by: g.client, executionClock: { 1 }) { _ in nil } })
    let limit = ContinuousClock.now + .seconds(5)
    var receipt: MosaicReceipt?
    repeat {
      receipt = surface.poll()
      if receipt == nil { Thread.sleep(forTimeInterval: 0.001) }
    } while receipt == nil && ContinuousClock.now < limit
    XCTAssertEqual(receipt?.phase, .rendered)
    return MosaicLayer(device: surface, frame: command, x: x, y: y)
  }

  private func pump(
    _ output: MosaicMetalOutput, _ proof: MosaicMetalOutputProof
  ) -> [MosaicReceipt]? {
    let limit = ContinuousClock.now + .seconds(5)
    var receipts: [MosaicReceipt]?
    repeat {
      receipts = output.poll(proof)
      if receipts == nil { Thread.sleep(forTimeInterval: 0.001) }
    } while receipts == nil && ContinuousClock.now < limit
    return receipts
  }

  func testGenerationOwnershipLatchReplacementAndDrain() throws {
    guard let gpu = MTLCreateSystemDefaultDevice() else { throw XCTSkip("Metal device required") }
    let q = try XCTUnwrap(gpu.makeCommandQueue())
    let output = try XCTUnwrap(
      MosaicMetalOutput(compositor: 99, mode: mode(), generation: 5, poolSize: 2))
    let backing0 = try texture(gpu, 96, 64)
    let backing1 = try texture(gpu, 96, 64)
    XCTAssertTrue(output.register(slot: 0, backing: 41, texture: backing0))
    XCTAssertTrue(output.register(slot: 1, backing: 42, texture: backing1))

    // Registration rejects duplicates, aliasing textures and bad shapes.
    XCTAssertFalse(output.register(slot: 0, backing: 43, texture: backing0))
    let aliased = try texture(gpu, 96, 64)
    XCTAssertFalse(output.register(slot: 0, backing: 41, texture: aliased))
    XCTAssertFalse(output.register(slot: 0, backing: 0, texture: aliased))
    let wrongShape = try texture(gpu, 64, 64)
    XCTAssertFalse(output.register(slot: 0, backing: 44, texture: wrongShape))
    XCTAssertNil(output.scanningBacking)
    XCTAssertFalse(output.inputMapLive)

    // First frame: acquire, compose, copy-complete, latch.
    let first = try XCTUnwrap(output.acquire(slot: 0, backing: 41))
    XCTAssertNil(output.acquire(slot: 0, backing: 41))
    let layerA = try self.layer(gpu, q, 1, 0xff00_77cc, -16, 8)
    XCTAssertNotNil(output.beginComposition(first, queue: q, layers: [layerA]))
    let receipts = try XCTUnwrap(pump(output, first))
    XCTAssertEqual(receipts.map(\.phase), [.released])
    XCTAssertFalse(output.releaseScanout())
    XCTAssertTrue(output.latch(first))
    XCTAssertEqual(output.scanningBacking, 41)
    XCTAssertTrue(output.inputMapLive)
    XCTAssertEqual(output.hit(x: 0, y: 8)?.surface, 1)
    XCTAssertNil(output.hit(x: 90, y: 5))

    var pixels = [UInt32](repeating: 0, count: 96 * 64)
    pixels.withUnsafeMutableBytes {
      backing0.getBytes(
        $0.baseAddress!, bytesPerRow: 384,
        from: MTLRegionMake2D(0, 0, 96, 64), mipmapLevel: 0)
    }
    var expected = [UInt32](repeating: 0xff00_0000, count: 96 * 64)
    for y in 8..<56 { for x in 0..<48 { expected[y * 96 + x] = 0xff00_77cc } }
    XCTAssertEqual(expected, pixels)

    // A scanning slot cannot be acquired or unregistered.
    XCTAssertNil(output.acquire(slot: 0, backing: 41))
    XCTAssertFalse(output.unregister(slot: 0, backing: 41, referencesDrained: true))

    // Second frame in the other slot: latching atomically retires the first.
    let second = try XCTUnwrap(output.acquire(slot: 1, backing: 42))
    let layerB = try self.layer(gpu, q, 2, 0xffff_aa00, 40, 24)
    XCTAssertNotNil(output.beginComposition(second, queue: q, layers: [layerB]))
    XCTAssertEqual(pump(output, second)?.map(\.phase), [.released])
    XCTAssertTrue(output.latch(second))
    XCTAssertEqual(output.scanningBacking, 42)
    XCTAssertEqual(output.hit(x: 44, y: 30)?.surface, 2)
    // The replaced scanout hit map is dead and its slot is writable again.
    XCTAssertNil(output.hit(x: 0, y: 8))
    let replacement = try XCTUnwrap(output.acquire(slot: 0, backing: 41))
    XCTAssertGreaterThan(replacement.acquisition, first.acquisition)
    XCTAssertFalse(output.latch(first))
    XCTAssertTrue(output.releaseUnlatched(replacement, referencesDrained: false) == false)
    XCTAssertTrue(output.releaseUnlatched(replacement, referencesDrained: true))

    // Stale proofs never match again.
    XCTAssertFalse(output.releaseUnlatched(first, referencesDrained: true))
  }

  func testGenerationRetirementDrainAndRemoval() throws {
    guard let gpu = MTLCreateSystemDefaultDevice() else { throw XCTSkip("Metal device required") }
    let q = try XCTUnwrap(gpu.makeCommandQueue())
    let output = try XCTUnwrap(
      MosaicMetalOutput(compositor: 99, mode: mode(), generation: 5, poolSize: 2))
    let backing0 = try texture(gpu, 96, 64)
    XCTAssertTrue(output.register(slot: 0, backing: 41, texture: backing0))
    let backing1 = try texture(gpu, 96, 64)
    XCTAssertTrue(output.register(slot: 1, backing: 42, texture: backing1))

    // Scanout survives generation retirement but the input map dies.
    let latched = try XCTUnwrap(output.acquire(slot: 0, backing: 41))
    let layerA = try self.layer(gpu, q, 1, 0xff00_77cc, 0, 0)
    XCTAssertNotNil(output.beginComposition(latched, queue: q, layers: [layerA]))
    XCTAssertNotNil(pump(output, latched))
    XCTAssertTrue(output.latch(latched))

    let inFlight = try XCTUnwrap(output.acquire(slot: 1, backing: 42))
    let layerB = try self.layer(gpu, q, 2, 0xffff_aa00, 8, 8)
    XCTAssertNotNil(output.beginComposition(inFlight, queue: q, layers: [layerB]))
    XCTAssertNotNil(pump(output, inFlight))

    XCTAssertNil(output.retireGeneration(for: mode(64, 48, identity: 7), to: 5))
    let newGeneration = try XCTUnwrap(output.retireGeneration(for: mode(64, 48, identity: 7), to: 8))
    XCTAssertEqual(newGeneration, 8)
    XCTAssertFalse(output.inputMapLive)
    XCTAssertNil(output.hit(x: 4, y: 4))
    XCTAssertEqual(output.scanningBacking, 41)

    // The old generation drains but can never latch or acquire again.
    XCTAssertFalse(output.latch(inFlight))
    XCTAssertNil(output.acquire(slot: 0, backing: 41))
    XCTAssertTrue(output.releaseUnlatched(inFlight, referencesDrained: true))
    XCTAssertTrue(output.releaseScanout())
    XCTAssertNil(output.scanningBacking)
    XCTAssertTrue(output.unregister(slot: 0, backing: 41, referencesDrained: true))

    // Re-registration in the new generation validates against the new mode.
    let wrongShape = try texture(gpu, 96, 64)
    XCTAssertFalse(output.register(slot: 0, backing: 43, texture: wrongShape))
    let newBacking = try texture(gpu, 64, 48)
    XCTAssertTrue(output.register(slot: 0, backing: 43, texture: newBacking))
    let proof = try XCTUnwrap(output.acquire(slot: 0, backing: 43))
    XCTAssertEqual(proof.outputGeneration, 8)
    XCTAssertTrue(output.releaseUnlatched(proof, referencesDrained: true))

    output.remove()
    XCTAssertNil(output.acquire(slot: 0, backing: 43))
    XCTAssertFalse(output.register(slot: 1, backing: 44, texture: backing1))
    XCTAssertFalse(output.inputMapLive)
    XCTAssertNil(output.retireGeneration(for: mode()))
  }

  func testExternalCopyOwnershipFailureLatchAndDrain() throws {
    guard let gpu = MTLCreateSystemDefaultDevice() else { throw XCTSkip("Metal device required") }
    let q = try XCTUnwrap(gpu.makeCommandQueue())
    let output = try XCTUnwrap(
      MosaicMetalOutput(compositor: 99, mode: mode(), generation: 5, poolSize: 2))
    let backing0 = try texture(gpu, 96, 64)
    let backing1 = try texture(gpu, 96, 64)
    XCTAssertTrue(output.register(slot: 0, backing: 41, texture: backing0))
    XCTAssertTrue(output.register(slot: 1, backing: 42, texture: backing1))

    // Completion is not evidence before the copy's atomic admission, and a
    // Mosaic composition cannot share the same acquisition.
    let failed = try XCTUnwrap(output.acquire(slot: 0, backing: 41))
    XCTAssertFalse(output.completeExternalCopy(failed, failed: false))
    XCTAssertTrue(output.beginExternalCopy(failed))
    XCTAssertFalse(output.beginExternalCopy(failed))
    XCTAssertNil(output.beginComposition(failed, queue: q, layers: []))
    XCTAssertFalse(output.latch(failed))

    // A terminal failed copy leaves uncertain backing acquired. Its terminal
    // answer is single-use and never becomes a second completion or a latch.
    XCTAssertTrue(output.completeExternalCopy(failed, failed: true))
    XCTAssertFalse(output.completeExternalCopy(failed, failed: true))
    XCTAssertFalse(output.completeExternalCopy(failed, failed: false))
    XCTAssertFalse(output.latch(failed))
    XCTAssertNil(output.acquire(slot: 0, backing: 41))
    XCTAssertFalse(output.releaseUnlatched(failed, referencesDrained: false))
    XCTAssertTrue(output.releaseUnlatched(failed, referencesDrained: true))

    // A successful external copy can latch and has an empty input map rather
    // than invented hit geometry. Replacing it in the other slot is the
    // atomic drain evidence that makes the first backing writable again.
    let first = try XCTUnwrap(output.acquire(slot: 0, backing: 41))
    XCTAssertTrue(output.beginExternalCopy(first))
    XCTAssertTrue(output.completeExternalCopy(first, failed: false))
    XCTAssertFalse(output.completeExternalCopy(first, failed: false))
    XCTAssertTrue(output.latch(first))
    XCTAssertEqual(output.scanningBacking, 41)
    XCTAssertTrue(output.inputMapLive)
    XCTAssertNil(output.hit(x: 0, y: 0))

    let second = try XCTUnwrap(output.acquire(slot: 1, backing: 42))
    XCTAssertTrue(output.beginExternalCopy(second))
    XCTAssertTrue(output.completeExternalCopy(second, failed: false))
    XCTAssertTrue(output.latch(second))
    XCTAssertEqual(output.scanningBacking, 42)
    XCTAssertNil(output.hit(x: 0, y: 0))
    let replacement = try XCTUnwrap(output.acquire(slot: 0, backing: 41))
    XCTAssertGreaterThan(replacement.acquisition, first.acquisition)
    XCTAssertTrue(output.releaseUnlatched(replacement, referencesDrained: true))

    XCTAssertTrue(output.releaseScanout())
    XCTAssertNil(output.scanningBacking)
    XCTAssertFalse(output.inputMapLive)
  }

  func testCopyFailureRequiresPositiveDrain() throws {
    guard let gpu = MTLCreateSystemDefaultDevice() else { throw XCTSkip("Metal device required") }
    let output = try XCTUnwrap(
      MosaicMetalOutput(compositor: 99, mode: mode(), generation: 5, poolSize: 1))
    let backing = try texture(gpu, 96, 64)
    XCTAssertTrue(output.register(slot: 0, backing: 41, texture: backing))
    let proof = try XCTUnwrap(output.acquire(slot: 0, backing: 41))

    // An acquired slot with no composition never completes a copy.
    XCTAssertNil(output.poll(proof))
    XCTAssertFalse(output.latch(proof))

    // Release requires positive drain evidence exactly once.
    XCTAssertFalse(output.releaseUnlatched(proof, referencesDrained: false))
    XCTAssertNil(output.acquire(slot: 0, backing: 41))
    XCTAssertTrue(output.releaseUnlatched(proof, referencesDrained: true))
    XCTAssertFalse(output.releaseUnlatched(proof, referencesDrained: true))

    // After drain the slot is writable again with a fresh acquisition.
    let next = try XCTUnwrap(output.acquire(slot: 0, backing: 41))
    XCTAssertGreaterThan(next.acquisition, proof.acquisition)
  }
}
#endif
