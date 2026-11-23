import Foundation
import Testing

@testable import TarwinProbe

// The dispatcher's side of trap recovery (PR-045) with a trampoline written
// in Swift standing in for the assembly: what a trap is taken to be depends
// on where it happened and on which hit is current, and the hit it belongs
// to fails.

private struct Stage {
  var frames: UnsafeMutablePointer<ProbeHelperFrames>?
  var extents: TestExtents?
  var trapAt: UInt64 = 0
  var answered: UnsafeMutableRawPointer?
  var given: UnsafeMutableRawPointer?
  var nested: (() -> Void)?
}

private nonisolated(unsafe) var stage = Stage()
private let staged = NSLock()

/// An image that calls back into the kernel (as an interrupt would), then
/// traps at `stage.trapAt` if that is set, else returns its context word.
private let trampoline: ProbeEntryTrampoline = { entry, context, state in
  stage.given = state
  let nested = stage.nested
  stage.nested = nil
  nested?()
  if stage.trapAt != 0, let frames = stage.frames, let extents = stage.extents {
    stage.answered = frames.pointee.trapped(
      programCounter: stage.trapAt, cpu: 0, extents: extents.extents)
  }
  return entry &+ (context?.load(as: UInt64.self) ?? 0)
}

private func withStage(_ body: (UnsafeMutablePointer<ProbeHelperFrames>, TestExtents) -> Void) {
  staged.lock()
  defer { staged.unlock() }
  let frameStorage = UnsafeMutableRawBufferPointer.allocate(
    byteCount: Int(ProbeHelperFrames.storageBytes(cpus: 2)!), alignment: 16)
  let extentStorage = UnsafeMutableRawBufferPointer.allocate(
    byteCount: Int(ProbeImageExtents.storageBytes(capacity: 4)!), alignment: 8)
  let frames = UnsafeMutablePointer<ProbeHelperFrames>.allocate(capacity: 1)
  frames.initialize(to: ProbeHelperFrames(storage: frameStorage, cpus: 2)!)
  let extents = TestExtents(ProbeImageExtents(storage: extentStorage)!)
  stage = Stage(frames: frames, extents: extents)
  body(frames, extents)
  stage = Stage()
  frames.deinitialize(count: 1)
  frames.deallocate()
  frameStorage.deallocate()
  extentStorage.deallocate()
}

private func hit(
  _ frames: UnsafeMutablePointer<ProbeHelperFrames>, entry: UInt64, context: UInt64 = 0
) -> (word: UInt64, faulted: Bool) {
  var frame = ProbeHelperFrame(
    hook: .tracepoint, cpu: 0, maps: UnsafeBufferPointer(start: nil, count: 0))!
  var context = context
  let word = withUnsafeBytes(of: &context) {
    frames.pointee.run(
      &frame, entry: entry, context: $0.baseAddress, shadowStack: false, through: trampoline)
  }
  return (word, frame.faulted)
}

@Test func aHitThatDoesNotTrapReturnsItsImagesWord() {
  withStage { frames, extents in
    #expect(extents.insert(image: 1, base: 0x4000, bytes: 0x1000))
    let result = hit(frames, entry: 0x4000, context: 5)
    #expect(result.word == 0x4005)
    #expect(!result.faulted)
    #expect(frames.pointee.current(cpu: 0) == nil)
  }
}

@Test func aTrapInsideARecordedImageFailsTheCurrentHit() {
  withStage { frames, extents in
    #expect(extents.insert(image: 1, base: 0x4000, bytes: 0x1000))
    stage.trapAt = 0x4abc
    let result = hit(frames, entry: 0x4000, context: 5)
    // The trap handler was told to unwind to the state this hit was entered
    // with, and the hit failed whatever the image went on to return.
    #expect(stage.answered != nil)
    #expect(stage.answered == stage.given)
    #expect(result.word == ProbeNativeVerdict.failed)
    #expect(result.faulted)
  }
}

@Test func aTrapOutsideEveryImageOrWithNoHitIsNotAProbes() {
  withStage { frames, extents in
    #expect(extents.insert(image: 1, base: 0x4000, bytes: 0x1000))
    // Kernel text, one byte before the image and one byte past it.
    for address: UInt64 in [0x9000, 0x3fff, 0x5000] {
      stage.trapAt = address
      stage.answered = nil
      let result = hit(frames, entry: 0x4000, context: 5)
      #expect(stage.answered == nil)
      #expect(result.word == 0x4005)
      #expect(!result.faulted)
    }
    // Inside the image's text but with no hit on the CPU, on a CPU with no
    // hit while another runs one, and on a CPU the table does not have.
    #expect(frames.pointee.trapped(programCounter: 0x4abc, cpu: 0, extents: extents.extents) == nil)
    stage.nested = {
      #expect(
        frames.pointee.trapped(programCounter: 0x4abc, cpu: 1, extents: extents.extents) == nil)
      #expect(
        frames.pointee.trapped(programCounter: 0x4abc, cpu: 9, extents: extents.extents) == nil)
    }
    let result = hit(frames, entry: 0x4000)
    #expect(!result.faulted)
    // A detached image's text is the kernel's again.
    #expect(extents.remove(image: 1, base: 0x4000))
    stage.trapAt = 0x4abc
    stage.answered = nil
    #expect(hit(frames, entry: 0x4000).word == 0x4000)
    #expect(stage.answered == nil)
  }
}

@Test func aTrapBelongsToTheInnermostHit() {
  withStage { frames, extents in
    #expect(extents.insert(image: 1, base: 0x4000, bytes: 0x1000))
    var inner: (word: UInt64, faulted: Bool) = (0, false)
    var innerState: UnsafeMutableRawPointer?
    var innerAnswer: UnsafeMutableRawPointer?
    // The interrupting hit traps; the interrupted one does not.
    stage.nested = {
      stage.trapAt = 0x4010
      inner = hit(frames, entry: 0x4000)
      innerState = stage.given
      innerAnswer = stage.answered
      stage.trapAt = 0
      stage.answered = nil
    }
    let outer = hit(frames, entry: 0x4000, context: 3)
    #expect(inner.word == ProbeNativeVerdict.failed)
    #expect(inner.faulted)
    #expect(innerAnswer != nil)
    #expect(innerAnswer == innerState)
    #expect(outer.word == 0x4003)
    #expect(!outer.faulted)
    // The other way round: the trap after the interrupting hit has ended is
    // the interrupted hit's, and names its state, not the ended one's.
    stage.nested = {
      inner = hit(frames, entry: 0x4000, context: 1)
      innerState = stage.given
      stage.trapAt = 0x4010
    }
    let trapped = hit(frames, entry: 0x4000, context: 3)
    #expect(inner.word == 0x4001)
    #expect(!inner.faulted)
    #expect(trapped.word == ProbeNativeVerdict.failed)
    #expect(trapped.faulted)
    #expect(stage.answered != nil)
    #expect(frames.pointee.current(cpu: 0) == nil)
  }
}

/// The trap lookup is one binary search over the recorded extents and one
/// slot read, however many images are attached.
@Test func theTrapLookupStaysCheapWithManyImages() {
  staged.lock()
  defer { staged.unlock() }
  func cost(images: UInt64) -> Double {
    let frameStorage = UnsafeMutableRawBufferPointer.allocate(
      byteCount: Int(ProbeHelperFrames.storageBytes(cpus: 1)!), alignment: 16)
    let extentStorage = UnsafeMutableRawBufferPointer.allocate(
      byteCount: Int(ProbeImageExtents.storageBytes(capacity: images)!), alignment: 8)
    defer {
      frameStorage.deallocate()
      extentStorage.deallocate()
    }
    let frames = ProbeHelperFrames(storage: frameStorage, cpus: 1)!
    let extents = TestExtents(ProbeImageExtents(storage: extentStorage)!)
    for image in 0..<images {
      #expect(extents.insert(image: image + 1, base: (image + 1) << 16, bytes: 0x1000))
    }
    var frame = ProbeHelperFrame(
      hook: .tracepoint, cpu: 0, maps: UnsafeBufferPointer(start: nil, count: 0))!
    var best = Double.infinity
    for _ in 0..<5 {
      var found = 0
      let start = DispatchTime.now().uptimeNanoseconds
      _ = frames.with(&frame) {
        var state = ProbeEntryState(shadowStack: false)
        withUnsafeMutablePointer(to: &state) { state in
          frames.current(cpu: 0)!.pointee.entryState = state
          var address: UInt64 = 0x9e37_79b9
          for _ in 0..<200_000 {
            address = address &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            let image = (address >> 33) % images + 1
            if frames.trapped(
              programCounter: image << 16 | (address & 0xfff), cpu: 0, extents: extents.extents)
              != nil
            {
              found += 1
            }
          }
          frames.current(cpu: 0)!.pointee.entryState = nil
        }
      }
      best = min(best, Double(DispatchTime.now().uptimeNanoseconds - start) / 200_000)
      #expect(found == 200_000)
    }
    return best
  }
  let few = cost(images: 16)
  let many = cost(images: 16_384)
  print("probe trap lookup: \(few) ns among 16 images, \(many) ns among 16384")
  // A thousand times the images, a small multiple of the work.
  #expect(many < few * 8 + 200)
}
