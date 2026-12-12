import Testing

@testable import TarwinArchX64

@Suite("x64 direct-store operands")
struct DirectStoreTests {
  private func evidence(movdir64b: Bool) -> X64OptionalMachineFeatureEvidence {
    X64OptionalMachineFeatureEvidence(
      cpuid7EBX: 0,
      cpuid7EDX: 0,
      cpuid7Subleaf1EAX: 0,
      cpuid7Subleaf1EDX: 0,
      xsaveSubleaf0EAX: x64XSaveOrdinaryComponentMask,
      xsaveSubleaf1EAX: 0,
      avx10Subleaf0EBX: 0,
      cpuid7ECX: movdir64b ? UInt64(1) << 28 : 0)
  }

  @Test("MOVDIR64B operands require feature evidence and exact destination alignment")
  func operandsAreExact() throws {
    let present = evidence(movdir64b: true)
    let operands = try #require(X64DirectStore64BOperands(
      destination: 0x2000, source: 0x1234, evidence: present))
    #expect(operands.destination == 0x2000)
    #expect(operands.source == 0x1234)

    // The architecture restricts destination alignment only. An unaligned
    // source remains one exact normal memory operand.
    #expect(X64DirectStore64BOperands(
      destination: 0x2040, source: 1, evidence: present) != nil)
    #expect(X64DirectStore64BOperands(
      destination: 0x2040, source: 0x1234, evidence: evidence(movdir64b: false)) == nil)
    // Address zero is alignment-valid shape; whether it is mapped or owned is
    // composition evidence outside this operand type.
    #expect(X64DirectStore64BOperands(
      destination: 0, source: 0x1234, evidence: present) != nil)
    for destination in [UInt64(1), 8, 32, 0x2001, 0x2020] {
      #expect(X64DirectStore64BOperands(
        destination: destination, source: 0x1234, evidence: present) == nil)
    }
  }
}
