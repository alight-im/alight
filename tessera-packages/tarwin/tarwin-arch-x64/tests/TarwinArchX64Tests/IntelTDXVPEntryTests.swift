import Testing

@testable import TarwinArchX64

private func vpEntryGeometry() -> X64IntelMemoryEncryptionGeometry {
  guard let geometry = X64IntelMemoryEncryptionGeometry(hostAddressBits: 48, keyIDBits: 4)
  else {
    Issue.record("valid test encryption geometry refused")
    return X64IntelMemoryEncryptionGeometry(hostAddressBits: 48, keyIDBits: 4)!
  }
  return geometry
}

private func vpEntryPartition() -> X64IntelKeyIDPartition? {
  // A 4-bit KeyID width admits fifteen nonzero keys; one MKTME key leaves
  // keys 2...15 to TDX, the first of which is the module global key.
  X64IntelKeyIDPartition(
    partitioningMSR: 1 | UInt64(14) << 32, keyIDBits: 4)
}

@Suite("Intel TDX virtual-processor entry and key-reuse ordering")
struct IntelTDXVPEntryTests {
  @Test("Initial entry operands validate the root page as a data-physical operand")
  func entryOperands() {
    let geometry = vpEntryGeometry()
    #expect(X64TDXVPEnterOperands(tdvprPhysical: 0x50_0000, geometry: geometry)?.rcx
      == 0x50_0000)
    #expect(X64TDXVPEnterOperands(tdvprPhysical: 0, geometry: geometry) == nil)
    #expect(X64TDXVPEnterOperands(tdvprPhysical: 0x50_0800, geometry: geometry) == nil)
    #expect(X64TDXVPEnterOperands(tdvprPhysical: UInt64(1) << 44, geometry: geometry) == nil)
  }

  @Test("Initial entry register images carry the operand and architectural zero")
  func entryRegisterImage() {
    let geometry = vpEntryGeometry()
    guard let operands = X64TDXVPEnterOperands(tdvprPhysical: 0x50_0000, geometry: geometry)
    else {
      Issue.record("valid entry operands refused")
      return
    }
    var storage = [UInt64](repeating: 0xffff_ffff_ffff_ffff, count: 8)
    storage.withUnsafeMutableBufferPointer { registers in
      #expect(x64TDXWriteVPEnterRegisterImage(operands, into: registers))
      #expect(registers[0] == 0x50_0000)
      var index = 1
      while index < 6 {
        #expect(registers[index] == 0)
        index += 1
      }
    }
  }

  @Test("Key-reuse evidence begins only inside the firmware guest partition")
  func keyReuseConstruction() {
    guard let partition = vpEntryPartition() else {
      Issue.record("valid test partition refused")
      return
    }
    guard let guests = partition.tdxGuestKeyIDs else {
      Issue.record("test partition has no guest keys")
      return
    }
    // Keys 3...15 are guest keys in this partition; key 2 is the global key.
    #expect(guests == 3..<16)
    #expect(X64TDXKeyReuseEvidence(keyID: 3, partition: partition) != nil)
    #expect(X64TDXKeyReuseEvidence(keyID: 15, partition: partition) != nil)
    #expect(X64TDXKeyReuseEvidence(keyID: 2, partition: partition) == nil)
    #expect(X64TDXKeyReuseEvidence(keyID: 1, partition: partition) == nil)
    #expect(X64TDXKeyReuseEvidence(keyID: 0, partition: partition) == nil)
  }

  @Test("Key reuse requires flush proof, complete writeback, then key free")
  func keyReuseOrdering() {
    guard let partition = vpEntryPartition(),
      var evidence = X64TDXKeyReuseEvidence(keyID: 3, partition: partition)
    else {
      Issue.record("valid key-reuse evidence construction refused")
      return
    }
    #expect(evidence.phase == .vended)
    #expect(evidence.cacheWritebackRequired)
    #expect(!evidence.reusePermitted)
    // Neither writeback nor key release is lifecycle progress before the
    // domain-wide virtual-processor flush proof.
    #expect(!evidence.writebackCompletionPermitted)
    let transition1 = evidence.recordWritebackCompletion()
    #expect(!transition1)
    #expect(!evidence.keyFreePermitted)
    let transition2 = evidence.recordKeyFreeSuccess()
    #expect(!transition2)
    #expect(evidence.phase == .vended)

    #expect(evidence.virtualProcessorFlushDonePermitted)
    let transition3 = evidence.recordVirtualProcessorFlushDoneSuccess()
    #expect(transition3)
    #expect(evidence.phase == .virtualProcessorsFlushed)
    let transition4 = evidence.recordVirtualProcessorFlushDoneSuccess()
    #expect(!transition4)
    // Flushing translations is not enough: dirty ciphertext lines must be
    // written back before KEY.FREEID can be architectural progress.
    #expect(!evidence.keyFreePermitted)
    let transition5 = evidence.recordKeyFreeSuccess()
    #expect(!transition5)

    #expect(evidence.writebackCompletionPermitted)
    let transition6 = evidence.recordWritebackCompletion()
    #expect(transition6)
    #expect(evidence.phase == .writebackComplete)
    #expect(!evidence.reusePermitted)
    let transition7 = evidence.recordWritebackCompletion()
    #expect(!transition7)

    #expect(evidence.keyFreePermitted)
    let transition8 = evidence.recordKeyFreeSuccess()
    #expect(transition8)
    #expect(evidence.phase == .freed)
    #expect(evidence.reusePermitted)
    // Terminal evidence has no further transitions.
    let transition9 = evidence.recordVirtualProcessorFlushDoneSuccess()
    #expect(!transition9)
    let transition10 = evidence.recordWritebackCompletion()
    #expect(!transition10)
    let transition11 = evidence.recordKeyFreeSuccess()
    #expect(!transition11)
  }

  @Test("An architectural writeback skip never skips the flush proof")
  func keyReuseWritebackSkipOrdering() {
    guard let partition = vpEntryPartition(),
      var evidence = X64TDXKeyReuseEvidence(
        keyID: 3, partition: partition, cacheWritebackRequired: false)
    else {
      Issue.record("valid key-reuse evidence construction refused")
      return
    }
    #expect(!evidence.cacheWritebackRequired)
    #expect(!evidence.keyFreePermitted)
    let transition12 = evidence.recordKeyFreeSuccess()
    #expect(!transition12)
    // A skipped writeback is not completion evidence and cannot be invented.
    #expect(!evidence.writebackCompletionPermitted)
    let transition13 = evidence.recordWritebackCompletion()
    #expect(!transition13)

    let transition14 = evidence.recordVirtualProcessorFlushDoneSuccess()
    #expect(transition14)
    #expect(evidence.keyFreePermitted)
    let transition15 = evidence.recordKeyFreeSuccess()
    #expect(transition15)
    #expect(evidence.phase == .freed)
    #expect(evidence.reusePermitted)
  }
}
