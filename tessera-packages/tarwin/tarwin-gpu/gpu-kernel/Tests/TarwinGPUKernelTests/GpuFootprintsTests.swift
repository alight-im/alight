import Foundation
import TarwinCallKernel
import TarwinGPUKernel
import TarwinObject
import XCTest

/// The GPU footprint ledger and its lifecycle publication edge (Tarwin
/// §22.1 rule 2, §13.13, §11.1): the ledger owns the GPU term, while the
/// host's lifecycle model composes it with memory and fixed backing under
/// the process's job limit.
final class GpuFootprintsTests: XCTestCase {
  private let page: UInt64 = 4096

  private func exit(_ host: Host, _ process: UnsafeMutablePointer<ProcessCallState>) {
    XCTAssertTrue(
      host.tasks.pointee.terminate(
        process, cause: TaskExit(.killed, code: 0), machine: host.bootMachine))
  }

  func testGpuMemoryAndTheMemoryPackagesTermAreOneFootprintUnderTheJobsLimit() {
    // Two processes stand in the job; their invariant charges are added to
    // the ceiling so the scenario's arithmetic stays in the variable terms.
    let host = Host(slots: 2, rootFootprint: 10 * page + 2 * fixedJobCharge(handles: 4))
    let ledger = host.footprints
    let machine = host.bootMachine
    let first = host.process(handles: 4).pointee.header
    let second = host.process(handles: 4).pointee.header

    XCTAssertEqual(ledger.pointee.charge(client: first, bytes: 6 * page, publisher: machine), .charged)
    XCTAssertEqual(ledger.pointee.gpuBytes(of: first), 6 * page)
    // The job counts the first process's GPU memory: the second has room
    // for four pages of its own memory and no more.
    XCTAssertFalse(host.setMemoryBytes(of: second, to: 5 * page))
    XCTAssertEqual(host.publishedFootprintTerms(of: second), HostFootprintTerms())
    XCTAssertTrue(host.setMemoryBytes(of: second, to: 3 * page))
    // And GPU memory is refused where the processes' memory left no room,
    // with nothing changed.
    XCTAssertEqual(ledger.pointee.charge(client: second, bytes: 2 * page, publisher: machine), .overLimit)
    XCTAssertEqual(host.publishedFootprintTerms(of: second), HostFootprintTerms(gpu: 0, memory: 3 * page))
    XCTAssertEqual(ledger.pointee.charge(client: second, bytes: page, publisher: machine), .charged)
    XCTAssertEqual(host.publishedFootprintTerms(of: second), HostFootprintTerms(gpu: page, memory: 3 * page))

    // The memory package's term changes without touching the GPU's.
    XCTAssertTrue(host.setMemoryBytes(of: second, to: page))
    XCTAssertEqual(ledger.pointee.gpuBytes(of: second), page)
    // What is released is room again, for either term of either process.
    ledger.pointee.release(client: first, bytes: 6 * page, publisher: machine)
    XCTAssertEqual(ledger.pointee.gpuBytes(of: first), 0)
    XCTAssertTrue(host.setMemoryBytes(of: first, to: 8 * page))
    XCTAssertEqual(ledger.pointee.charge(client: first, bytes: page, publisher: machine), .overLimit)
    XCTAssertTrue(host.setMemoryBytes(of: first, to: 0))
    XCTAssertTrue(host.setMemoryBytes(of: second, to: 0))
    ledger.pointee.release(client: second, bytes: page, publisher: machine)
    XCTAssertEqual(ledger.pointee.recordCount, 0)
    XCTAssertEqual(ledger.pointee.charge(client: first, bytes: 10 * page, publisher: machine), .charged)
    XCTAssertEqual(ledger.pointee.charge(client: second, bytes: 1, publisher: machine), .overLimit)
  }

  func testATerminatedProcessTakesNoChargeAndItsFootprintLeavesTheJob() {
    let host = Host(slots: 2, rootFootprint: 8 * page + 2 * fixedJobCharge(handles: 4))
    let ledger = host.footprints
    let machine = host.bootMachine
    let leaving = host.process(handles: 4)
    let staying = host.process(handles: 4).pointee.header
    let header = leaving.pointee.header
    XCTAssertTrue(header.pointee.retainIfLive())
    XCTAssertEqual(ledger.pointee.charge(client: header, bytes: 5 * page, publisher: machine), .charged)
    XCTAssertTrue(host.setMemoryBytes(of: header, to: 2 * page))
    XCTAssertEqual(ledger.pointee.charge(client: staying, bytes: 2 * page, publisher: machine), .overLimit)

    exit(host, leaving)
    // Its record went with it and its job has the room back.
    XCTAssertEqual(host.publishedFootprintTerms(of: header), HostFootprintTerms())
    XCTAssertEqual(ledger.pointee.charge(client: staying, bytes: 8 * page, publisher: machine), .charged)
    // It takes nothing new, and the late release of its device memory
    // takes nothing from anybody.
    XCTAssertEqual(ledger.pointee.charge(client: header, bytes: page, publisher: machine), .clientExiting)
    XCTAssertFalse(host.setMemoryBytes(of: header, to: page))
    ledger.pointee.release(client: header, bytes: 5 * page, publisher: machine)
    XCTAssertEqual(ledger.pointee.gpuBytes(of: staying), 8 * page)
    XCTAssertEqual(ledger.pointee.recordCount, 1)
  }

  func testAnObjectThatIsNoProcessIsNotCharged() {
    let host = Host(slots: 2)
    let machine = host.bootMachine
    let memory = host.memory(words: 1)
    XCTAssertEqual(
      host.footprints.pointee.charge(client: memory, bytes: page, publisher: machine), .clientExiting)
    XCTAssertFalse(host.setMemoryBytes(of: memory, to: page))
    host.footprints.pointee.release(client: memory, bytes: page, publisher: machine)
    XCTAssertEqual(host.footprints.pointee.recordCount, 0)
  }

  /// Device-local memory a driver describes is in the client's job's
  /// footprint: the limit of the job refuses a description, and releasing
  /// one makes room for the memory package.
  func testDescribedDeviceMemoryIsChargedToTheClientsJob() {
    let host = Host(
      slots: 4,
      rootFootprint: 6 * registerPage + fixedJobCharge(handles: 32) + 2 * fixedJobCharge(handles: 4))
    XCTAssertTrue(host.plug([gpuWithMemory(1, group: 1)]))
    var driver = MemoryKernel(host, host.process(handles: 32))
    let ranges = driver.base.ranges(driver.base.slot(host.node(1)))
    let client = driver.base.client()
    let other = driver.base.client()
    let name = driver.described(ranges[1], client.name, 0, 4 * registerPage)
    XCTAssertEqual(
      driver.describe(ranges[1], other.name, 8 * registerPage, 3 * registerPage).status, status(30))
    XCTAssertFalse(host.setMemoryBytes(of: other.header, to: 3 * registerPage))
    XCTAssertEqual(driver.release(ranges[1], name), 0)
    XCTAssertTrue(host.setMemoryBytes(of: other.header, to: 6 * registerPage))
    XCTAssertEqual(driver.describe(ranges[1], client.name, 0, registerPage).status, status(30))
  }

  /// Every operation in a random order, on a table small enough that
  /// records share probe runs and move when one is freed, against a model
  /// of what the GPU term and the job's ceiling consumption must be.
  func testARandomHistoryAgreesWithAModelOfTheTermsAndTheJobsTotal() {
    let limit: UInt64 = 1 << 20
    let count = 48
    let host = Host(slots: 2, processes: count + 2, rootFootprint: limit)
    let machine = host.bootMachine
    let records = UnsafeMutableBufferPointer<GpuFootprintRecord>.allocate(capacity: 64)
    defer { records.deallocate() }
    let ledger = KernelGpuFootprints(tasks: host.tasks, records: records)!
    let processes = (0..<count).map { _ in host.process(handles: 4) }
    let headers = processes.map { $0.pointee.header }
    for header in headers { XCTAssertTrue(header.pointee.retainIfLive()) }
    var gpu = [UInt64](repeating: 0, count: count)
    var memory = [UInt64](repeating: 0, count: count)
    var gone = [Bool](repeating: false, count: count)
    // The job ceiling is consumed by each live process's fixed backing and
    // occupied member slot beside the variable terms (Tarwin §13.13). The
    // model's total carries them for every process that has not terminated.
    let fixed = fixedJobCharge(handles: 4)
    var total: UInt64 = fixed * UInt64(count)
    var generator = SystemRandomNumberGenerator()
    var seed = generator.next() | 1
    func random(_ bound: UInt64) -> UInt64 {
      seed ^= seed << 13
      seed ^= seed >> 7
      seed ^= seed << 17
      return seed % bound
    }
    for step in 0..<20_000 {
      let at = Int(random(UInt64(count)))
      let bytes = random(limit / 8)
      switch random(64) {
      case 0..<24:
        let fits = !gone[at] && bytes <= limit - total
        let answer = ledger.charge(client: headers[at], bytes: bytes, publisher: machine)
        XCTAssertEqual(
          answer, gone[at] ? .clientExiting : fits ? .charged : .overLimit, "seed \(seed) step \(step)")
        if fits {
          gpu[at] += bytes
          total += bytes
        }
      case 24..<40:
        let taken = min(bytes, gpu[at])
        ledger.release(client: headers[at], bytes: bytes, publisher: machine)
        if !gone[at] {
          gpu[at] -= taken
          total -= taken
        }
      case 40..<63:
        let fits = !gone[at] && (bytes <= memory[at] || bytes - memory[at] <= limit - total)
        XCTAssertEqual(host.setMemoryBytes(of: headers[at], to: bytes), fits)
        if fits {
          total = total - memory[at] + bytes
          memory[at] = bytes
        }
      default:
        guard !gone[at] else { continue }
        host.tasks.pointee.terminate(
          processes[at], cause: TaskExit(.killed, code: 0), machine: host.bootMachine)
        ledger.terminated(headers[at])
        total -= gpu[at] + memory[at] + fixed
        gpu[at] = 0
        memory[at] = 0
        gone[at] = true
      }
      XCTAssertEqual(ledger.gpuBytes(of: headers[at]), gpu[at], "seed \(seed) step \(step)")
      XCTAssertEqual(
        host.publishedFootprintTerms(of: headers[at]), HostFootprintTerms(gpu: gpu[at], memory: memory[at]),
        "seed \(seed) step \(step)")
    }
    for at in 0..<count {
      XCTAssertEqual(ledger.gpuBytes(of: headers[at]), gpu[at])
      XCTAssertEqual(host.publishedFootprintTerms(of: headers[at]), HostFootprintTerms(gpu: gpu[at], memory: memory[at]))
    }
    XCTAssertEqual(ledger.recordCount, (0..<count).filter { gpu[$0] != 0 }.count)
    // The job tree holds exactly the model's total: one more process may
    // take what is left and not a byte more.
    let last = host.process(handles: 4).pointee.header
    total += fixed
    XCTAssertEqual(
      ledger.charge(client: last, bytes: limit - total + 1, publisher: machine), .overLimit)
    if total < limit {
      XCTAssertEqual(ledger.charge(client: last, bytes: limit - total, publisher: machine), .charged)
    }
  }

  /// The GPU owner and the memory-package owner publish their terms at
  /// once, from different processors; neither loses the other's.
  func testTheTwoOwnersOfAFootprintDoNotLoseEachOthersTerm() {
    let limit: UInt64 = 1 << 30
    let host = Host(slots: 2, rootFootprint: limit)
    nonisolated(unsafe) let ledger = host.footprints
    nonisolated(unsafe) let client = host.process(handles: 4).pointee.header
    let machine = host.bootMachine
    let rounds = 40_000
    let driver = Thread {
      for round in 0..<rounds {
        XCTAssertEqual(ledger.pointee.charge(client: client, bytes: 4096, publisher: machine), .charged)
        if round % 2 == 0 { ledger.pointee.release(client: client, bytes: 4096, publisher: machine) }
      }
    }
    let done = NSCondition()
    nonisolated(unsafe) var finished = false
    let pager = Thread {
      for round in 1...rounds {
        XCTAssertTrue(host.setMemoryBytes(of: client, to: UInt64(round % 97) * 4096))
      }
      XCTAssertTrue(host.setMemoryBytes(of: client, to: 12_288))
      done.lock()
      finished = true
      done.signal()
      done.unlock()
    }
    driver.start()
    pager.start()
    done.lock()
    while !finished { done.wait() }
    done.unlock()
    while !driver.isFinished { usleep(1000) }
    let gpu = UInt64(rounds / 2) * 4096
    XCTAssertEqual(host.publishedFootprintTerms(of: client), HostFootprintTerms(gpu: gpu, memory: 12_288))
    // The job's number is the sum of the two terms plus each process's
    // fixed backing and member slot, exactly.
    let other = host.process(handles: 4).pointee.header
    let room = limit - gpu - 12_288 - 2 * fixedJobCharge(handles: 4)
    XCTAssertEqual(ledger.pointee.charge(client: other, bytes: room + 1, publisher: machine), .overLimit)
    XCTAssertEqual(ledger.pointee.charge(client: other, bytes: room, publisher: machine), .charged)
  }
}
