import TarwinCallKernel
import TarwinGPU
import TarwinGPUKernel
import XCTest

/// The production machine-service witnesses: the kernel machine does not
/// restate footprint arithmetic or native translation facts beside the
/// spaces that consume them.
final class GpuServiceTests: XCTestCase {
  private let page: UInt64 = 4096

  func testDeviceMemoryWitnessesUseTheComposedFootprintLedger() {
    let fixed = fixedJobCharge(handles: 4)
    let host = Host(slots: 2, rootFootprint: 8 * page + fixed)
    let machine = host.bootMachine
    let process = host.process(handles: 4)
    let client = process.pointee.header
    XCTAssertTrue(client.pointee.retainIfLive())

    XCTAssertEqual(machine.chargeDeviceMemory(client: client, bytes: 6 * page), .charged)
    XCTAssertEqual(host.footprints.pointee.gpuBytes(of: client), 6 * page)
    XCTAssertEqual(
      host.publishedFootprintTerms(of: client), HostFootprintTerms(gpu: 6 * page, memory: 0))

    // A growth past the job ceiling is atomic at the service boundary: the
    // ledger and the lifecycle publication both keep the prior exact term.
    XCTAssertEqual(machine.chargeDeviceMemory(client: client, bytes: 3 * page), .overLimit)
    XCTAssertEqual(host.footprints.pointee.gpuBytes(of: client), 6 * page)
    XCTAssertEqual(
      host.publishedFootprintTerms(of: client), HostFootprintTerms(gpu: 6 * page, memory: 0))

    XCTAssertEqual(machine.chargeDeviceMemory(client: client, bytes: 2 * page), .charged)
    machine.releaseDeviceMemory(client: client, bytes: 5 * page)
    XCTAssertEqual(host.footprints.pointee.gpuBytes(of: client), 3 * page)
    XCTAssertEqual(
      host.publishedFootprintTerms(of: client), HostFootprintTerms(gpu: 3 * page, memory: 0))

    XCTAssertTrue(
      host.tasks.pointee.terminate(
        process, cause: TaskExit(.killed, code: 0), machine: host.bootMachine))
    XCTAssertEqual(host.footprints.pointee.gpuBytes(of: client), 0)
    XCTAssertEqual(host.footprints.pointee.recordCount, 0)
  }

  /// Compile-time proof that the production refinement carries the exact
  /// `DoorbellCallMachine` witness; the host machine cannot use it because
  /// doorbell tests deliberately vary the facts their board reports.
  private func inheritedFacts<M: GpuNativeDoorbellServiceMachine>(of machine: M)
    -> DoorbellTranslationFacts
  {
    machine.doorbellTranslation
  }

  func testNativeDoorbellWitnessSuppliesTheSupportedStageOneFacts() {
    let facts = DoorbellTranslationFacts.nativeStageOne
    XCTAssertEqual(facts, .nativeStageOne)
    XCTAssertEqual(
      DoorbellEnforcement.decide(
        translation: facts, backing: .trapped(loadsFault: true, fetchesFault: true)),
      .deviceModel)
    XCTAssertEqual(
      DoorbellEnforcement.decide(translation: facts, backing: .memoryMapped),
      .refused(.readable))
  }
}
