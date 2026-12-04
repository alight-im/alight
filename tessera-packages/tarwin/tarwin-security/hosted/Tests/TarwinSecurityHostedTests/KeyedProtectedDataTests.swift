import TarwinArchHostedMachine
import TarwinSecurity
import TarwinSecurityKernel
import XCTest

@testable import TarwinSecurityHosted

private func keyedIdentity(_ n: UInt64) -> CodeSigningIdentity { CodeSigningIdentity(n, 2, 3, 4) }

private let keyedResourceLayout = ResourceRightsDirectoryLayout(
  slotCount: 8, kindCount: 4, maximumRights: 0xff)!

/// Section 25.2.1's protection-key form on the hosted machine: protected
/// records are written through the same gate as alias-protected records,
/// while the key itself is what refuses writes outside the gate.
final class KeyedProtectedDataTests: XCTestCase {
  private func data(cpus: Int = 1, tables: Int = 0) throws -> HostedKeyedProtectedData {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: cpus))
    XCTAssertTrue(machine.installProtectionKeys(count: 2))
    return try XCTUnwrap(
      HostedKeyedProtectedData(
        machine: machine, imageCapacity: 3, processCapacity: 2,
        resources: keyedResourceLayout, pageTablePageCount: tables))
  }

  private func acceptsHardware<H: ProtectionKeyHardware>(_ hardware: H) -> Int {
    hardware.cpuCount
  }

  func testHostedProtectionKeyIsTheKernelHardwarePort() throws {
    let data = try data()
    XCTAssertEqual(acceptsHardware(data.protectionKey), data.machine.cpuCount)
    XCTAssertFalse(data.closeKeyOnCurrentCPU(), "no CPU has a key register")
  }

  func testKeyedRecordsChangeOnlyThroughTheGate() throws {
    let data = try data()
    data.machine.run(cpu: 0) {
      data.machine.restoreInterrupts(0)
      XCTAssertTrue(data.closeKeyOnCurrentCPU())
      XCTAssertEqual(
        data.machine.protectionKeyRegister?.rights(of: data.protectionKey.key), .readOnly)

      let faults = data.machine.protectionKeyFaultCount
      XCTAssertFalse(data.memory.storeWord(0xdead, at: 0))
      XCTAssertGreaterThan(data.machine.protectionKeyFaultCount, faults)
      XCTAssertEqual(data.codeSigningPages.load(0), 0)

      let naming = data.kernel.nameImage(
        source: .verifiedImage, identity: keyedIdentity(1), canonicalByteCount: 0x4000,
        train: 26)
      guard case .named(let image) = naming else {
        XCTFail("image not named: \(naming)")
        return
      }
      XCTAssertFalse(data.kernel.permitsExecution(image, identity: keyedIdentity(1)))
      XCTAssertEqual(data.kernel.markExecutable(image), .written)
      XCTAssertTrue(data.kernel.permitsExecution(image, identity: keyedIdentity(1)))

      // Opening the key for one validated store did not leave it open, and
      // the gate restored the interrupt state it found.
      XCTAssertFalse(data.protectionKey.writesOpen)
      XCTAssertFalse(data.machine.interruptsMasked)
      XCTAssertFalse(data.aliasLeftOpen)
    }
  }

  func testKeyedCompositionHasWholeTranslationTablePages() throws {
    let data = try data(tables: 2)
    XCTAssertEqual(data.pageTablePages.wordCount, 2 * data.memory.pageBytes / MemoryLayout<UInt64>.size)
    XCTAssertEqual(data.pageTablePages.load(0), 0)
    XCTAssertEqual(data.pageTablePages.load(data.pageTablePages.wordCount), 0)
  }
}
