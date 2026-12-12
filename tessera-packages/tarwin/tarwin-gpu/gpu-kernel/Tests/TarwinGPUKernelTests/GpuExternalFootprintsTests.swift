import Foundation
import TarwinCallKernel
import TarwinGPUKernel
import TarwinObject
import XCTest

/// The test lifecycle edge: it records every complete external aggregate it
/// is offered and can be told which answer the atomic publication would make.
private final class ExternalFootprintSink: GpuExternalFootprintSink, @unchecked Sendable {
  private let lock = NSLock()
  private(set) var publications: [UInt64] = []
  var answer: DeviceMemoryCharge = .charged

  private(set) var replacements: [UInt64] = []

  func publishExternalFootprint(
    of process: UnsafeMutablePointer<ProcessCallState>, replacing oldBytes: UInt64, to bytes: UInt64
  ) -> DeviceMemoryCharge {
    lock.lock()
    publications.append(bytes)
    replacements.append(oldBytes)
    let answer = self.answer
    lock.unlock()
    return answer
  }
}

/// External-footprint aggregation (Tarwin §13.13 and §22.1 rule 2): the GPU
/// owner publishes one term, but lifecycle must receive the complete sum of
/// every external owner atomically.
final class GpuExternalFootprintsTests: XCTestCase {
  private func makeTable(
    _ capacity: Int = 16
  ) -> UnsafeMutablePointer<KernelGpuExternalFootprints> {
    let records = UnsafeMutableBufferPointer<GpuExternalFootprintRecord>.allocate(capacity: capacity)
    let table = UnsafeMutablePointer<KernelGpuExternalFootprints>.allocate(capacity: 1)
    table.initialize(to: KernelGpuExternalFootprints(records: records)!)
    return table
  }

  func testEveryOwnerPublishesOneCompleteSumAndARefusalCommitsNothing() {
    let host = Host(slots: 2)
    let table = makeTable()
    let sink = ExternalFootprintSink()
    let publisher = GpuExternalFootprintPublisher(footprints: UnsafePointer(table), sink: sink)
    let process = host.process(handles: 4)
    let client = process.pointee.header

    XCTAssertEqual(table.pointee.publish(owner: 3, of: process, to: 100, sink: sink), .charged)
    XCTAssertEqual(sink.publications, [100])
    XCTAssertEqual(publisher.publishGpuFootprint(of: process, to: 40), .charged)
    XCTAssertEqual(sink.publications, [100, 140])
    XCTAssertEqual(table.pointee.term(owner: 0, of: client), 40)
    XCTAssertEqual(table.pointee.term(owner: 3, of: client), 100)
    XCTAssertEqual(table.pointee.externalBytes(of: client), 140)

    sink.answer = .overLimit
    XCTAssertEqual(publisher.publishGpuFootprint(of: process, to: 80), .overLimit)
    XCTAssertEqual(sink.publications, [100, 140, 180])
    XCTAssertEqual(table.pointee.term(owner: 0, of: client), 40)
    XCTAssertEqual(table.pointee.externalBytes(of: client), 140)
    XCTAssertEqual(table.pointee.recordCount, 1)

    sink.answer = .charged
    XCTAssertEqual(publisher.publishGpuFootprint(of: process, to: 0), .charged)
    XCTAssertEqual(sink.publications, [100, 140, 180, 100])
    XCTAssertEqual(sink.replacements, [0, 100, 140, 140])
    XCTAssertEqual(table.pointee.term(owner: 0, of: client), 0)
    XCTAssertEqual(table.pointee.term(owner: 3, of: client), 100)
    XCTAssertEqual(table.pointee.externalBytes(of: client), 100)
    XCTAssertEqual(table.pointee.publish(owner: 3, of: process, to: 0, sink: sink), .charged)
    XCTAssertEqual(table.pointee.externalBytes(of: client), 0)
    XCTAssertEqual(table.pointee.recordCount, 0)
  }

  func testSaturatedPublicationDoesNotMakeTheExactOwnerTermsSticky() {
    let host = Host(slots: 2)
    let table = makeTable()
    let sink = ExternalFootprintSink()
    let process = host.process(handles: 4)
    let client = process.pointee.header

    XCTAssertEqual(
      table.pointee.publish(owner: 1, of: process, to: UInt64.max - 3, sink: sink), .charged)
    XCTAssertEqual(table.pointee.publish(owner: 2, of: process, to: 10, sink: sink), .charged)
    XCTAssertEqual(sink.publications, [UInt64.max - 3, UInt64.max])
    XCTAssertEqual(table.pointee.externalBytes(of: client), .max)

    // The saturated sum was only the lifecycle-facing representation of the
    // candidate state. Removing the large owner republishes the exact small
    // term that remained.
    XCTAssertEqual(table.pointee.publish(owner: 1, of: process, to: 0, sink: sink), .charged)
    XCTAssertEqual(sink.publications.last, 10)
    XCTAssertEqual(table.pointee.externalBytes(of: client), 10)
    XCTAssertEqual(table.pointee.term(owner: 2, of: client), 10)
  }

  func testTheGpuLedgerComposesThroughTheAdapterAndReleaseRepublishesTheOtherTerms() {
    let host = Host(slots: 2)
    let table = makeTable()
    let sink = ExternalFootprintSink()
    let publisher = GpuExternalFootprintPublisher(footprints: UnsafePointer(table), sink: sink)
    let process = host.process(handles: 4)
    let client = process.pointee.header

    XCTAssertEqual(table.pointee.publish(owner: 4, of: process, to: 96, sink: sink), .charged)
    XCTAssertEqual(
      host.footprints.pointee.charge(client: client, bytes: 4096, publisher: publisher), .charged)
    XCTAssertEqual(sink.publications, [96, 4192])
    XCTAssertEqual(host.footprints.pointee.gpuBytes(of: client), 4096)

    host.footprints.pointee.release(client: client, bytes: 4096, publisher: publisher)
    XCTAssertEqual(sink.publications, [96, 4192, 96])
    XCTAssertEqual(host.footprints.pointee.gpuBytes(of: client), 0)
    XCTAssertEqual(table.pointee.term(owner: 4, of: client), 96)
    XCTAssertEqual(table.pointee.externalBytes(of: client), 96)

    sink.answer = .overLimit
    XCTAssertEqual(
      host.footprints.pointee.charge(client: client, bytes: 4096, publisher: publisher), .overLimit)
    XCTAssertEqual(host.footprints.pointee.gpuBytes(of: client), 0)
    XCTAssertEqual(table.pointee.term(owner: 0, of: client), 0)
  }

  func testClientExitingAndTerminationDropTheNeverReusedProcessRecord() {
    let host = Host(slots: 2)
    let table = makeTable()
    let sink = ExternalFootprintSink()
    let process = host.process(handles: 4)
    let client = process.pointee.header

    XCTAssertEqual(table.pointee.publish(owner: 1, of: process, to: 32, sink: sink), .charged)
    XCTAssertEqual(table.pointee.publish(owner: 2, of: process, to: 8, sink: sink), .charged)
    sink.answer = .clientExiting
    XCTAssertEqual(table.pointee.publish(owner: 1, of: process, to: 64, sink: sink), .clientExiting)
    XCTAssertEqual(table.pointee.externalBytes(of: client), 0)
    XCTAssertEqual(table.pointee.recordCount, 0)

    // Termination uses a second live process: a true exiting answer is not
    // a transient refusal after which the same process can take new memory.
    sink.answer = .charged
    let terminating = host.process(handles: 4)
    let terminatingClient = terminating.pointee.header
    XCTAssertEqual(table.pointee.publish(owner: 1, of: terminating, to: 16, sink: sink), .charged)
    XCTAssertEqual(table.pointee.recordCount, 1)
    let publisher = GpuExternalFootprintPublisher(footprints: UnsafePointer(table), sink: sink)
    publisher.gpuFootprintPublicationTerminated(terminatingClient)
    XCTAssertEqual(table.pointee.externalBytes(of: terminatingClient), 0)
    XCTAssertEqual(table.pointee.recordCount, 0)
  }

  func testTheLastSlotStaysEmptyAndAnInvalidOwnerMutatesNothing() {
    let host = Host(slots: 2, processes: 8)
    let table = makeTable(4)
    let sink = ExternalFootprintSink()
    let processes = (0..<3).map { _ in host.process(handles: 4) }
    for process in processes {
      XCTAssertEqual(table.pointee.publish(owner: 1, of: process, to: 4096, sink: sink), .charged)
    }
    XCTAssertEqual(table.pointee.recordCount, 3)

    let fourth = host.process(handles: 4)
    XCTAssertEqual(table.pointee.publish(owner: 1, of: fourth, to: 4096, sink: sink), .overLimit)
    XCTAssertEqual(table.pointee.externalBytes(of: fourth.pointee.header), 0)
    XCTAssertEqual(
      table.pointee.publish(owner: 8, of: processes[0], to: 8192, sink: sink), .overLimit)
    XCTAssertEqual(table.pointee.term(owner: 1, of: processes[0].pointee.header), 4096)

    // Even when the table is full, a zero publication is already the
    // committed state and never creates an empty record.
    XCTAssertEqual(table.pointee.publish(owner: 1, of: fourth, to: 0, sink: sink), .charged)
    XCTAssertEqual(table.pointee.recordCount, 3)
  }

  func testRemovalInsideProbeRunsKeepsEverySurvivingOwnerTermFindable() {
    let host = Host(slots: 2, processes: 8)
    let table = makeTable(16)
    let sink = ExternalFootprintSink()
    let processes = (0..<6).map { _ in host.process(handles: 4) }
    var model = Array(repeating: [UInt64](repeating: 0, count: 8), count: processes.count)

    // A deterministic mixed-radix trace covers creations, updates, removals
    // and probe-run repairs without depending on hash ordering.
    var state: UInt64 = 0x243f_6a88_85a3_08d3
    for round in 0..<400 {
      state = state &* 6364136223846793005 &+ 1442695040888963407
      let at = Int((state >> 32) % UInt64(processes.count))
      let owner = UInt8(1 + ((state >> 24) % 7))
      let bytes = round % 5 == 0 ? 0 : ((state >> 8) % 97) * 4096
      XCTAssertEqual(
        table.pointee.publish(owner: owner, of: processes[at], to: bytes, sink: sink), .charged)
      model[at][Int(owner)] = bytes
    }

    for at in processes.indices {
      let client = processes[at].pointee.header
      var total: UInt64 = 0
      for owner in 1..<8 {
        XCTAssertEqual(table.pointee.term(owner: UInt8(owner), of: client), model[at][owner])
        let (added, overflow) = total.addingReportingOverflow(model[at][owner])
        total = overflow ? .max : added
      }
      XCTAssertEqual(table.pointee.externalBytes(of: client), total)
    }
  }

  func testConcurrentOwnerUpdatesAreSerializedIntoIndependentExactTerms() {
    let host = Host(slots: 2)
    let table = makeTable()
    let sink = ExternalFootprintSink()
    nonisolated(unsafe) let tablePointer = table
    nonisolated(unsafe) let sinkReference = sink
    nonisolated(unsafe) let process = host.process(handles: 4)
    let client = process.pointee.header
    let rounds = 8_000

    func ownerThread(_ owner: UInt8, salt: UInt64) -> Thread {
      Thread {
        for round in 0..<rounds {
          let bytes = UInt64((round + Int(salt)) % 31) * 4096
          XCTAssertEqual(
            tablePointer.pointee.publish(owner: owner, of: process, to: bytes, sink: sinkReference),
            .charged)
        }
        XCTAssertEqual(
          tablePointer.pointee.publish(owner: owner, of: process, to: salt * 4096, sink: sinkReference),
          .charged)
      }
    }

    let first = ownerThread(1, salt: 32)
    let second = ownerThread(2, salt: 33)
    first.start()
    second.start()
    while !first.isFinished || !second.isFinished { usleep(1000) }
    XCTAssertEqual(table.pointee.term(owner: 1, of: client), 32 * 4096)
    XCTAssertEqual(table.pointee.term(owner: 2, of: client), 33 * 4096)
    XCTAssertEqual(table.pointee.externalBytes(of: client), 65 * 4096)
    XCTAssertEqual(sink.publications.last, 65 * 4096)
  }
}
