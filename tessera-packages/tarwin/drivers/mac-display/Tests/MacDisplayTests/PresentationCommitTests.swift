import Foundation
@testable import MacDisplay
import Metal
import XCTest

/// Records the command-buffer state visible when scanout reaches the drawable.
/// A direct or schedule-time flip would run before copy completion; the Mosaic
/// scanout path may invoke the drawable only after the blit is complete.
private final class RecordingDrawable: NSObject, MTLDrawable {
  private let lock = NSLock()
  private var observedStatus: MTLCommandBufferStatus?
  private let status: () -> MTLCommandBufferStatus

  init(status: @escaping () -> MTLCommandBufferStatus) {
    self.status = status
  }

  var lastStatus: MTLCommandBufferStatus? {
    lock.lock()
    defer { lock.unlock() }
    return observedStatus
  }

  private func record() {
    let value = status()
    lock.lock()
    observedStatus = value
    lock.unlock()
  }

  func present() { record() }
  func present(at presentationTime: CFTimeInterval) { record() }
  func present(afterMinimumDuration duration: CFTimeInterval) { record() }
  func addPresentedHandler(_ block: @escaping (any MTLDrawable) -> Void) {}
  var presentedTime: CFTimeInterval { 0 }
  var drawableID: Int { 0 }
}

final class PresentationCommitTests: XCTestCase {
  @MainActor
  func testScanoutReachesDrawableOnlyAfterCopyCompletion() async throws {
    let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
    let queue = try XCTUnwrap(device.makeCommandQueue())
    let descriptor = MTLTextureDescriptor.texture2DDescriptor(
      pixelFormat: .bgra8Unorm, width: 256, height: 256, mipmapped: false)
    descriptor.storageMode = .shared
    descriptor.usage = [.renderTarget, .shaderRead]
    let source = try XCTUnwrap(device.makeTexture(descriptor: descriptor))
    let target = try XCTUnwrap(device.makeTexture(descriptor: descriptor))
    let buffer = try XCTUnwrap(queue.makeCommandBuffer())
    let blit = try XCTUnwrap(buffer.makeBlitCommandEncoder())
    blit.copy(
      from: source, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(),
      sourceSize: MTLSize(width: 256, height: 256, depth: 1),
      to: target, destinationSlice: 0, destinationLevel: 0, destinationOrigin: MTLOrigin())
    blit.endEncoding()

    let drawable = RecordingDrawable { buffer.status }
    MacDisplayOutput.presentAfterCompletionAndCommit(buffer, drawable: drawable)

    let limit = ContinuousClock.now + .seconds(5)
    while ContinuousClock.now < limit {
      if let status = drawable.lastStatus {
        XCTAssertEqual(status, .completed)
        return
      }
      try await Task.sleep(for: .milliseconds(1))
    }
    XCTFail("completion-mediated drawable presentation did not arrive")
  }
}
