import XCTest

@testable import TarwinSecurity

final class TarwinSecurityTests: XCTestCase {
  func testDomainContracts() {
    let rx = MappingRights(writable: false, executable: true, user: true)
    let rw = MappingRights(writable: true, executable: false, user: true)
    let kw = MappingRights(writable: true, executable: false, user: false)
    let wx = MappingRights(writable: true, executable: true, user: true)
    XCTAssertTrue(mappingAllowed(.signedImageCode, rx))
    XCTAssertFalse(mappingAllowed(.signedImageCode, rw))
    XCTAssertFalse(mappingAllowed(.anonymous, rx))
    XCTAssertFalse(mappingAllowed(.sealedCompileCode, wx))
    XCTAssertFalse(mappingAllowed(.kernelData, rw))
    XCTAssertFalse(mappingAllowed(.pageTable, kw))
    XCTAssertFalse(mappingAllowed(.deviceMemory, rx))
    XCTAssertFalse(mappingAllowed(.guestRam, rx))
    XCTAssertFalse(protectedRightsMayNarrow(1, 3))
    XCTAssertFalse(signerPermitted(.enrolledPlatform, .system, true, false, true, 1, false))
    XCTAssertFalse(signerPermitted(.developer, .application, false, true, false, 183, false))
    XCTAssertFalse(signerPermitted(.developer, .application, false, false, false, 90, false))
    XCTAssertTrue(signerPermitted(.developer, .bootSet, false, true, false, 90, false))
    XCTAssertFalse(signerPermitted(.developer, .bootSet, true, true, false, 90, false))
    XCTAssertTrue(signerPermitted(.developer, .system, false, true, false, 90, false))
    XCTAssertTrue(signerPermitted(.developer, .driver, false, true, false, 90, false))
    XCTAssertFalse(signerPermitted(.developer, .probe, false, true, false, 90, false))
    XCTAssertFalse(signerPermitted(.developer, .dynamicCode, false, true, false, 90, false))
    XCTAssertFalse(signerPermitted(.device, .dynamicCode, true, false, false, 0, false))
    XCTAssertFalse(signerPermitted(.release, .driver, true, false, false, 0, true))
    XCTAssertTrue(signerPermitted(.device, .finalized, true, false, true, 0, false))
    XCTAssertEqual(processEntitlements(5, 3), 1)

    let dynamicMask = UInt64(1) << KernelEntitlement.dynamicTIR.rawValue
    XCTAssertTrue(
      sealedDynamicCodeExecutionPermitted(
        sealedByCompileServiceRole: true, deviceSignatureValid: true, localDevice: true,
        targetSignedMask: dynamicMask, targetJobCeiling: dynamicMask))
    XCTAssertFalse(
      sealedDynamicCodeExecutionPermitted(
        sealedByCompileServiceRole: false, deviceSignatureValid: true, localDevice: true,
        targetSignedMask: dynamicMask, targetJobCeiling: dynamicMask))
    XCTAssertFalse(
      sealedDynamicCodeExecutionPermitted(
        sealedByCompileServiceRole: true, deviceSignatureValid: false, localDevice: true,
        targetSignedMask: dynamicMask, targetJobCeiling: dynamicMask))
    XCTAssertFalse(
      sealedDynamicCodeExecutionPermitted(
        sealedByCompileServiceRole: true, deviceSignatureValid: true, localDevice: false,
        targetSignedMask: dynamicMask, targetJobCeiling: dynamicMask))
    XCTAssertFalse(
      sealedDynamicCodeExecutionPermitted(
        sealedByCompileServiceRole: true, deviceSignatureValid: true, localDevice: true,
        targetSignedMask: 0, targetJobCeiling: dynamicMask))
    XCTAssertFalse(
      sealedDynamicCodeExecutionPermitted(
        sealedByCompileServiceRole: true, deviceSignatureValid: true, localDevice: true,
        targetSignedMask: dynamicMask, targetJobCeiling: 0))
  }

  func testKernelEntitlementOperationsUseExactEffectiveGrants() {
    func bit(_ entitlement: KernelEntitlement) -> UInt64 {
      UInt64(1) << entitlement.rawValue
    }
    let realtime = bit(.realtimeScheduling)
    let hypervisor = bit(.hypervisor)
    let memory = bit(.extendedMemoryLimit)
    let unrelated = bit(.networkServer)

    XCTAssertTrue(deadlineSchedulingPermitted(signedMask: realtime, jobCeiling: realtime))
    XCTAssertFalse(deadlineSchedulingPermitted(signedMask: realtime, jobCeiling: 0))
    XCTAssertFalse(deadlineSchedulingPermitted(signedMask: unrelated, jobCeiling: unrelated))

    XCTAssertTrue(virtualMachineCreationPermitted(
      signedMask: hypervisor, jobCeiling: hypervisor, hypervisorResourceAuthorized: false))
    XCTAssertFalse(virtualMachineCreationPermitted(
      signedMask: hypervisor, jobCeiling: 0, hypervisorResourceAuthorized: false))
    XCTAssertFalse(virtualMachineCreationPermitted(
      signedMask: realtime, jobCeiling: realtime, hypervisorResourceAuthorized: false))
    // Section 23.1's Hypervisor resource is an independent capability. It
    // does not depend on, or broaden, the process entitlement mask.
    XCTAssertTrue(virtualMachineCreationPermitted(
      signedMask: 0, jobCeiling: 0, hypervisorResourceAuthorized: true))

    XCTAssertTrue(extendedMemoryFootprintLimitPermitted(
      signedMask: memory, jobCeiling: memory))
    XCTAssertFalse(extendedMemoryFootprintLimitPermitted(
      signedMask: memory, jobCeiling: hypervisor))
    XCTAssertFalse(extendedMemoryFootprintLimitPermitted(
      signedMask: hypervisor, jobCeiling: hypervisor))
  }
}
