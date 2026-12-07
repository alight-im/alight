import Foundation
import Testing

@testable import TarwinArchX64

private func enhancedPageRequest(
  device: UInt16 = 0x1234,
  pasid: UInt32 = 0xc89ab,
  groupIndex: UInt16 = 0x145,
  lastInGroup: Bool = true,
  flags: UInt64 = 0x166,
  type: UInt8 = 1,
  address: UInt64 = 0x0000_7fff_ffff_d000
) -> X64AmdViPageRequest {
  let first = UInt64(type) << 60 | UInt64(device) | UInt64(pasid & 0xffff) << 16
    | UInt64((pasid >> 16) & 0xf) << 42 | UInt64(groupIndex & 0x1ff) << 32
    | (lastInGroup ? UInt64(1) << 41 : 0) | ((flags & 0xfff) << 48)
  return X64AmdViPageRequest(first: first, address: address)
}

@Test func enhancedPPRDecodesArchitecturalFieldsWithoutLosingWireEvidence() {
  let record = enhancedPageRequest()
  #expect(record.rawFirst == 0x1166_3345_89ab_1234)
  #expect(record.requestType == 1)
  #expect(record.device == 0x1234)
  #expect(record.pasid == 0xc89ab)
  #expect(record.groupIndex == 0x145)
  #expect(record.lastInGroup)
  #expect(record.readRequested)
  #expect(record.writeRequested)
  #expect(record.executeRequested)
  #expect(record.userAccess)
  #expect(record.pasidAndAddressEvidenceValid)
  #expect(!record.reservedFormatViolation)
  #expect(record.access == [.read, .write, .execute])
  #expect(record.pageAlignedAddress == 0x0000_7fff_ffff_d000)
}

@Test func enhancedPPRAdmitsOnlyExactSharedProcessFaultEvidence() {
  switch enhancedPageRequest().validateForSharedAddressing(maximumPASIDBits: 20) {
  case .service(let service):
    #expect(service.device == 0x1234)
    #expect(service.pasid == 0xc89ab)
    #expect(service.groupIndex == 0x145)
    #expect(service.lastInGroup)
    #expect(service.userAccess)
    #expect(service.access == [.read, .write, .execute])
    #expect(service.address == 0x0000_7fff_ffff_d000)
  case .reject(let rejection):
    Issue.record("valid enhanced PPR was rejected: \(rejection)")
  }

  #expect(
    enhancedPageRequest(type: 0).validateForSharedAddressing(maximumPASIDBits: 20)
      == .reject(.unsupportedType))
  #expect(
    enhancedPageRequest(flags: 0x066).validateForSharedAddressing(maximumPASIDBits: 20)
      == .reject(.missingPASIDAndAddressEvidence))
  #expect(
    enhancedPageRequest(flags: 0x1e6).validateForSharedAddressing(maximumPASIDBits: 20)
      == .reject(.reservedFormatViolation))
  #expect(
    enhancedPageRequest(flags: 0x167).validateForSharedAddressing(maximumPASIDBits: 20)
      == .reject(.unsupportedFlagBits))
  #expect(
    enhancedPageRequest(address: 0x0000_7fff_ffff_d001)
      .validateForSharedAddressing(maximumPASIDBits: 20) == .reject(.unalignedAddress))
  #expect(
    enhancedPageRequest(pasid: 0).validateForSharedAddressing(maximumPASIDBits: 20)
      == .reject(.zeroPASID))
  #expect(
    enhancedPageRequest(pasid: 0x100).validateForSharedAddressing(maximumPASIDBits: 8)
      == .reject(.pasidBeyondMachineWidth))
  #expect(
    enhancedPageRequest().validateForSharedAddressing(maximumPASIDBits: 0)
      == .reject(.pasidBeyondMachineWidth))
  #expect(
    enhancedPageRequest().validateForSharedAddressing(maximumPASIDBits: 21)
      == .reject(.pasidBeyondMachineWidth))
  #expect(
    enhancedPageRequest(flags: 0x100).validateForSharedAddressing(maximumPASIDBits: 20)
      == .reject(.noAccess))
}

@Test func invalidPPREventPreservesCorrelationAndSuppressesOnlyForbiddenResponses() {
  let baseFirst = UInt64(9) << 60 | UInt64(0x1234) | UInt64(0x89ab) << 16
    | UInt64(0xc) << 42 | UInt64(0x145) << 32 | UInt64(1) << 41 | UInt64(1) << 57
  guard let event = X64AmdViInvalidPageRequestEvent(
    first: baseFirst, address: 0x0000_7fff_ffff_d000)
  else {
    Issue.record("architectural invalid-PPR evidence was rejected")
    return
  }
  #expect(event.device == 0x1234)
  #expect(event.pasid == 0xc89ab)
  #expect(event.groupIndex == 0x145)
  #expect(event.lastInGroup)
  #expect(event.pasidAndAddressEvidenceValid)
  #expect(event.completionPermitted)
  #expect(event.failureResponse?.status == .responseFailure)
  #expect(event.failureResponse?.pasid == 0xc89ab)
  #expect(event.failureResponse?.pasidValid == true)

  let receiveViolation = X64AmdViInvalidPageRequestEvent(
    first: baseFirst | (UInt64(1) << 48), address: event.address)
  #expect(receiveViolation?.receiveFormatViolation == true)
  #expect(receiveViolation?.completionPermitted == false)
  #expect(receiveViolation?.failureResponse == nil)

  let withoutPASIDEvidence = X64AmdViInvalidPageRequestEvent(
    first: baseFirst & ~(UInt64(1) << 57), address: event.address)
  #expect(withoutPASIDEvidence?.failureResponse?.pasidValid == false)
  #expect(withoutPASIDEvidence?.failureResponse?.pasid == 0)
  #expect(X64AmdViInvalidPageRequestEvent(first: UInt64(1) << 60, address: 0) == nil)
}

@Test func completePPREncodingMatchesWireLayoutAndCanonicalDecode() {
  guard let response = X64AmdViPageResponse(
    device: 0x1234, pasid: 0xc89ab, groupIndex: 0x145, status: .invalidRequest)
  else {
    Issue.record("valid page response input was rejected")
    return
  }
  let command = response.command
  #expect(command.kind == .completePageRequest)
  #expect(command.low == 0x700c_89ab_0000_1234)
  #expect(command.high == 0x0000_1145_0000_0004)

  // Linux's architectural dword layout is data0=device, data1=PASID,
  // data2=GN control and data3=tag plus the page-response status at bits
  // 15...12; those dwords form the low and high qwords little-endian.
  let referenceLow = UInt64(0x1234) | (UInt64(0xc89ab) << 32)
  let referenceHigh = UInt64(4) | (UInt64(0x145 | (1 << 12)) << 32)
  #expect(command.low == referenceLow | (UInt64(7) << 60))
  #expect(command.high == referenceHigh)
  #expect(X64AmdViPageResponse(command: command) == response)

  guard case .service(let service) = enhancedPageRequest()
    .validateForSharedAddressing(maximumPASIDBits: 20)
  else {
    Issue.record("valid enhanced PPR did not become service evidence")
    return
  }
  #expect(response.correlatesWithGroup(of: service))
  #expect(response.completes(service))
  guard case .service(let intermediate) = enhancedPageRequest(lastInGroup: false)
    .validateForSharedAddressing(maximumPASIDBits: 20)
  else { return }
  #expect(response.correlatesWithGroup(of: intermediate))
  #expect(!response.completes(intermediate))
  guard let otherGroup = X64AmdViPageResponse(
    device: 0x1234, pasid: 0xc89ab, groupIndex: 0x146, status: .invalidRequest)
  else { return }
  #expect(!otherGroup.correlatesWithGroup(of: service))
  #expect(!otherGroup.completes(service))

  #expect(
    X64AmdViPageResponse(
      device: 0x1234, pasid: 1 << 20, groupIndex: 0, status: .success) == nil)
  #expect(
    X64AmdViPageResponse(
      device: 0x1234, pasid: 0, groupIndex: 0x200, status: .success) == nil)
  #expect(
    X64AmdViPageResponse(
      device: 0x1234, pasid: 1, groupIndex: 0, status: .success, pasidValid: false) == nil)
}

@Test func completePPRDecodeRejectsReservedAndUncorrelatableBits() {
  guard let canonical = X64AmdViPageResponse(
    device: 0x1234, pasid: 0xc89ab, groupIndex: 0x145, status: .success)
  else { return }
  let command = canonical.command
  #expect(X64AmdViPageResponse(command: command) != nil)

  let reservedMutations: [(UInt64, UInt64)] = [
    (UInt64(1) << 16, 0),
    (UInt64(1) << 52, 0),
    (0, 1),
    (0, 1 << 3),
    (0, UInt64(1) << 41),
    (0, UInt64(1) << 43),
    (0, UInt64(1) << 48),
    (0, UInt64(1) << 60),
  ]
  for mutation in reservedMutations {
    #expect(
      X64AmdViPageResponse(
        command: X64AmdViCommand(low: command.low | mutation.0, high: command.high | mutation.1))
        == nil)
  }

  let reservedStatus = X64AmdViCommand(
    low: command.low,
    high: (command.high & ~(UInt64(0xf) << 44)) | UInt64(3) << 44)
  #expect(X64AmdViPageResponse(command: reservedStatus) == nil)
  let otherOpcode = X64AmdViCommand(low: command.low & ~(UInt64(0xf) << 60), high: command.high)
  #expect(X64AmdViPageResponse(command: otherOpcode) == nil)

  guard let withoutPASID = X64AmdViPageResponse(
    device: 0x1234, pasid: 0, groupIndex: 0x145, status: .responseFailure, pasidValid: false)
  else { return }
  #expect(X64AmdViPageResponse(command: withoutPASID.command) == withoutPASID)
  let ignoredPASID = X64AmdViCommand(low: withoutPASID.command.low | UInt64(1) << 32, high: withoutPASID.command.high)
  #expect(X64AmdViPageResponse(command: ignoredPASID) == nil)
}

@Test func commandAndPPRLogImagesUseExactLittleEndianSixteenByteRecords() {
  guard let response = X64AmdViPageResponse(
    device: 0x1234, pasid: 0xc89ab, groupIndex: 0x145, status: .success)
  else { return }
  let command = response.command
  let allocation = UnsafeMutableRawPointer.allocate(byteCount: 128, alignment: 16)
  allocation.initializeMemory(as: UInt8.self, repeating: 0xa5, count: 128)
  defer { allocation.deallocate() }

  let writeStorage = UnsafeMutableRawBufferPointer(start: allocation, count: 128)
  #expect(command.writeImage(into: writeStorage, at: 32))
  guard let record = x64ReadAmdViLogRecord(
    from: UnsafeRawBufferPointer(writeStorage), at: 32)
  else {
    Issue.record("a complete command image could not be read")
    return
  }
  #expect(record.low == command.low)
  #expect(record.high == command.high)
  #expect(allocation.load(fromByteOffset: 32, as: UInt8.self) == UInt8(command.low & 0xff))
  #expect(allocation.load(fromByteOffset: 47, as: UInt8.self) == UInt8(command.high >> 56))
  #expect(!command.writeImage(into: writeStorage, at: 113))

  let input = enhancedPageRequest()
  let requestStorage = UnsafeMutableRawBufferPointer(start: allocation, count: 128)
  #expect(
    X64AmdViCommand(low: input.rawFirst, high: input.rawAddress).writeImage(
      into: requestStorage, at: 64))
  #expect(
    x64ReadAmdViPageRequest(from: UnsafeRawBufferPointer(requestStorage), at: 64) == input)
  #expect(x64ReadAmdViPageRequest(from: UnsafeRawBufferPointer(requestStorage), at: 113) == nil)
}

@Test func amdViLogCursorObservesConsumesWrapsAndNeverLaundersMalformedTails() {
  guard let ring = X64AmdViRingBase(physical: 0x20_0000, lengthCode: 8) else {
    Issue.record("valid one-page ring was rejected")
    return
  }
  var cursor = X64AmdViLogCursor(ring: ring)
  #expect(cursor.isEmpty)
  #expect(cursor.nextRecordOffset == nil)
  #expect(cursor.consumeRecord() == nil)

  #expect(cursor.observeTail(48) == 3)
  #expect(cursor.nextRecordOffset == 0)
  #expect(cursor.consumeRecord() == 16)
  #expect(cursor.pendingRecords == 2)
  #expect(cursor.consumeRecord() == 32)
  #expect(cursor.consumeRecord() == 48)
  #expect(cursor.isEmpty)

  #expect(cursor.observeTail(4080) == 252)
  for _ in 0..<252 {
    #expect(cursor.consumeRecord() != nil)
  }
  #expect(cursor.softwareHeadOffset == 4080)
  #expect(cursor.isEmpty)

  var fullCursor = X64AmdViLogCursor(ring: ring)
  #expect(fullCursor.observeTail(4080) == 255)
  for _ in 0..<255 {
    #expect(fullCursor.consumeRecord() != nil)
  }
  #expect(fullCursor.softwareHeadOffset == 4080)
  #expect(fullCursor.isEmpty)

  #expect(fullCursor.observeTail(32) == 3)
  #expect(fullCursor.consumeRecord() == 0)
  #expect(fullCursor.consumeRecord() == 16)
  #expect(fullCursor.consumeRecord() == 32)
  #expect(fullCursor.isEmpty)

  #expect(fullCursor.observeTail(48) == 1)
  let stateBeforeFault = fullCursor
  #expect(fullCursor.observeTail(1) == nil)
  #expect(fullCursor.observeTail(4096) == nil)
  #expect(fullCursor.observeTail(.max) == nil)
  #expect(fullCursor == stateBeforeFault)
  #expect(fullCursor.observedTailOffset == 48)
}

@Test func amdViLogCursorConsumptionCostDoesNotGrowWithRecordHistory() {
  guard let ring = X64AmdViRingBase(physical: 0x20_0000, lengthCode: 8) else { return }
  var cursor = X64AmdViLogCursor(ring: ring)

  func rounds(_ count: Int) {
    var remaining = count
    while remaining != 0 {
      if cursor.isEmpty {
        let nextTail = (cursor.softwareHeadOffset + 16) % cursor.byteCapacity
        _ = cursor.observeTail(nextTail)
      }
      _ = cursor.consumeRecord()
      remaining -= 1
    }
  }

  rounds(4096)
  let early = ContinuousClock().measure { rounds(2048) }
  rounds(131072)
  let late = ContinuousClock().measure { rounds(2048) }
  #expect(late < early * 8 + .milliseconds(5))
}
