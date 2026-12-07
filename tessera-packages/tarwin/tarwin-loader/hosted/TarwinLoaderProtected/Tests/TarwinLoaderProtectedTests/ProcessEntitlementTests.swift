import Foundation
import TarwinArchHostedMachine
import TarwinLoader
import TarwinLoaderKernel
import TarwinSecurity
import TarwinSecurityHosted
import XCTest

/// Sections 7.2, 9.5 and 25.4: what a process is entitled to is what the
/// loader admitted for its executable, held in the protected entitlement
/// records from process creation to termination.
final class ProcessEntitlementTests: XCTestCase {
  private func data(processes: Int = 4) throws -> HostedProtectedData {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1))
    let layout = try XCTUnwrap(
      ResourceRightsDirectoryLayout(slotCount: 8, kindCount: 4, maximumRights: 0xff))
    // Backing slot zero of each protected record table is the sacrificial
    // speculation target, so usable capacity is one less than the backing
    // the capacity arguments allocate.
    return try XCTUnwrap(
      HostedProtectedData(
        machine: machine, imageCapacity: 2, processCapacity: processes + 1, resources: layout))
  }

  private func bit(_ entitlement: KernelEntitlement) -> UInt64 { 1 << UInt64(entitlement.rawValue) }

  /// An admission as the loader returns it for an image whose signed note
  /// grants `entitlements`.
  private func admitted(_ entitlements: [KernelEntitlement]) throws -> LoaderExecutionAdmission {
    let code = try CodeImageFixture()
    return .admitted(
      code.inspected, KernelEntitlements(mask: entitlements.reduce(0) { $0 | bit($1) }))
  }

  func testAProcessHoldsWhatItsExecutableWasAdmittedWithWithinItsJob() throws {
    let data = try data()
    let admission = try admitted([.hypervisor, .networkClient])
    data.machine.run(cpu: 0) {
      data.machine.restoreInterrupts(0)
      guard
        case .recorded(let process) = data.kernel.recordProcess(
          owner: 41, admission: admission, jobCeiling: ~bit(.networkClient))
      else { return XCTFail("not recorded") }
      // Process creation is given the signed mask; the ceiling is the job's.
      XCTAssertEqual(process.executableEntitlements, bit(.hypervisor) | bit(.networkClient))
      XCTAssertTrue(data.kernel.granted(.hypervisor, to: process))
      XCTAssertFalse(data.kernel.granted(.networkClient, to: process))
      XCTAssertFalse(data.kernel.granted(.networkServer, to: process))

      XCTAssertEqual(data.kernel.narrow(process, jobCeiling: 0), .written)
      XCTAssertFalse(data.kernel.granted(.hypervisor, to: process))

      XCTAssertEqual(data.kernel.endProcess(process), .written)
      XCTAssertEqual(data.liveProcessCount, 0)
      // The slot's next process is not the ended one.
      guard
        case .recorded(let next) = data.kernel.recordProcess(
          owner: 42, admission: admission, jobCeiling: ~0)
      else { return XCTFail("not recorded") }
      XCTAssertEqual(next.slot, process.slot)
      XCTAssertTrue(data.kernel.granted(.hypervisor, to: next))
      XCTAssertFalse(data.kernel.granted(.hypervisor, to: process))
      XCTAssertNotEqual(data.kernel.endProcess(process), .written)
      XCTAssertTrue(data.kernel.granted(.hypervisor, to: next))
    }
  }

  func testARefusedImageRecordsNoProcess() throws {
    let data = try data()
    data.machine.run(cpu: 0) {
      data.machine.restoreInterrupts(0)
      XCTAssertEqual(
        data.kernel.recordProcess(
          owner: 7, admission: .refused(.signatureInvalid), jobCeiling: ~0),
        .imageRefused(.signatureInvalid))
      XCTAssertEqual(data.liveProcessCount, 0)
    }
  }

  func testAFullTableAndAThreadOnNoCPURecordNothing() throws {
    let data = try data(processes: 1)
    let admission = try admitted([.hypervisor])
    XCTAssertEqual(
      data.kernel.recordProcess(owner: 1, admission: admission, jobCeiling: ~0),
      .refused(.refused(.aliasOpenFailed)))
    data.machine.run(cpu: 0) {
      data.machine.restoreInterrupts(0)
      guard
        case .recorded = data.kernel.recordProcess(owner: 1, admission: admission, jobCeiling: ~0)
      else { return XCTFail("not recorded") }
      XCTAssertEqual(
        data.kernel.recordProcess(owner: 2, admission: admission, jobCeiling: ~0),
        .refused(.full))
      XCTAssertEqual(
        data.kernel.recordProcess(owner: 0, admission: admission, jobCeiling: ~0),
        .refused(.invalidOwner))
    }
  }

  /// Recording and ending a process costs the same beside 16 processes and
  /// beside 20,000.
  func testRecordingAProcessDoesNotGrowWithTheNumberOfProcesses() throws {
    let admission = try admitted([.hypervisor])
    func cost(live: Int) throws -> UInt64 {
      let data = try data(processes: live + 1)
      var best = UInt64.max
      data.machine.run(cpu: 0) {
        data.machine.restoreInterrupts(0)
        for owner in 1...UInt64(live) {
          guard
            case .recorded = data.kernel.recordProcess(
              owner: owner, admission: admission, jobCeiling: ~0)
          else { return XCTFail("fill stopped at \(owner)") }
        }
        for _ in 0..<5 {
          let start = DispatchTime.now().uptimeNanoseconds
          for round in 0..<300 {
            guard
              case .recorded(let process) = data.kernel.recordProcess(
                owner: UInt64(live + 1 + round), admission: admission, jobCeiling: ~0)
            else { return XCTFail("table full") }
            _ = data.kernel.granted(.hypervisor, to: process)
            _ = data.kernel.endProcess(process)
          }
          best = min(best, DispatchTime.now().uptimeNanoseconds - start)
        }
      }
      return best
    }
    _ = try cost(live: 16)
    let small = try cost(live: 16)
    let large = try cost(live: 20_000)
    print("300 process records: \(small) ns beside 16 processes, \(large) ns beside 20000")
    XCTAssertLessThan(large, small * 8 + 1_000_000)
  }
}
