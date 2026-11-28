import TarwinArchX64
import Testing

@Test func x64ACPIResetRegisterAdmissionRequiresACPIByteRegisterShape() {
  let io = X64ACPIResetRegister(
    space: 1, bitWidth: 8, bitOffset: 0, address: 0xcf9, value: 0x06)
  #expect(io != nil)
  #expect(io?.space == .systemIO)
  #expect(io?.address == 0xcf9)
  #expect(io?.value == 0x06)

  let memory = X64ACPIResetRegister(
    space: 0, bitWidth: 8, bitOffset: 0, address: 0xfed1_c000, value: 0x01)
  #expect(memory != nil)
  #expect(memory?.space == .systemMemory)

  // Not eight bits, a nonzero bit offset, a null register address, or an
  // unknown/pci-configuration address space is not something the primitive
  // may write as a guessed reset register.
  #expect(X64ACPIResetRegister(space: 1, bitWidth: 16, bitOffset: 0, address: 0xcf9, value: 0x06) == nil)
  #expect(X64ACPIResetRegister(space: 1, bitWidth: 8, bitOffset: 1, address: 0xcf9, value: 0x06) == nil)
  #expect(X64ACPIResetRegister(space: 1, bitWidth: 8, bitOffset: 0, address: 0, value: 0x06) == nil)
  #expect(X64ACPIResetRegister(space: 2, bitWidth: 8, bitOffset: 0, address: 0x20, value: 0x06) == nil)
  #expect(X64ACPIResetRegister(space: 1, bitWidth: 8, bitOffset: 0, address: 0x1_0000, value: 0x06) == nil)
}

@Test func x64ACPIResetWriteValidationFollowsTheAddressSpace() {
  guard let validIO = X64ACPIResetRegister(
    space: 1, bitWidth: 8, bitOffset: 0, address: 0xffff, value: 1),
    let validMemory = X64ACPIResetRegister(
      space: 0, bitWidth: 8, bitOffset: 0, address: 0x1000, value: 1)
  else {
    Issue.record("valid ACPI reset registers rejected")
    return
  }
  #expect(x64ACPIResetWriteValid(validIO))
  #expect(x64ACPIResetWriteValid(validMemory))
}
