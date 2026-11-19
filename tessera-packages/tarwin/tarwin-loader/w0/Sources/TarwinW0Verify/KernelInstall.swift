import Tarboot
import TarwinLoader

private func elf16(_ bytes: UnsafeRawBufferPointer, _ at: Int) -> UInt16 {
  UInt16(littleEndian: bytes.loadUnaligned(fromByteOffset: at, as: UInt16.self))
}

private func elf32(_ bytes: UnsafeRawBufferPointer, _ at: Int) -> UInt32 {
  UInt32(littleEndian: bytes.loadUnaligned(fromByteOffset: at, as: UInt32.self))
}

private func elf64(_ bytes: UnsafeRawBufferPointer, _ at: Int) -> UInt64 {
  UInt64(littleEndian: bytes.loadUnaligned(fromByteOffset: at, as: UInt64.self))
}

/// Zero an exclusive kernel-image reservation and install the authorized W0
/// kernel's bounded readable/executable PT_LOAD file bytes at their RVAs.
///
/// W0's restricted kernel subset has no writable load, no memory-only bytes
/// and no relocations. `memory` is the complete private physical reservation
/// and must be disjoint from the immutable ELF. Validation of every segment
/// and the entry completes before the first write, so nil leaves the memory
/// unchanged. The result is the physical entry address only: it establishes
/// no virtual mapping, cache state, DMA exclusion or authority to branch.
public func installW0KernelImage(
  _ kernel: W0Kernel, memory: UnsafeMutableRawBufferPointer, physicalBase: UInt64
) -> UInt64? {
  let file = kernel.bytes
  guard file.count >= 64, memory.count > 0 else { return nil }
  let page = imagePage(elf16(file, 18))
  guard page != 0, physicalBase % page == 0,
    physicalBase <= UInt64.max - UInt64(memory.count - 1)
  else { return nil }
  var sawLoad = false
  for at in stride(
    from: kernel.image.programHeaders.lowerBound, to: kernel.image.programHeaders.upperBound,
    by: 56)
  where elf32(file, at) == 1 {
    let flags = elf32(file, at + 4)
    let fileOffset = elf64(file, at + 8)
    let address = elf64(file, at + 16)
    let fileBytes = elf64(file, at + 32)
    let memoryBytes = elf64(file, at + 40)
    guard flags == 4 || flags == 5, fileBytes == memoryBytes,
      imageContains(UInt64(file.count), fileOffset, fileBytes),
      imageContains(UInt64(memory.count), address, memoryBytes)
    else { return nil }
    sawLoad = sawLoad || memoryBytes != 0
  }
  guard sawLoad, imageContains(UInt64(memory.count), kernel.image.entry, 4) else { return nil }
  for i in 0..<memory.count { memory[i] = 0 }
  for at in stride(
    from: kernel.image.programHeaders.lowerBound, to: kernel.image.programHeaders.upperBound,
    by: 56)
  where elf32(file, at) == 1 {
    let fileOffset = Int(elf64(file, at + 8))
    let address = Int(elf64(file, at + 16))
    let bytes = Int(elf64(file, at + 32))
    guard bytes != 0, let source = file.baseAddress, let target = memory.baseAddress else {
      continue
    }
    target.advanced(by: address).copyMemory(from: source.advanced(by: fileOffset), byteCount: bytes)
  }
  return physicalBase + kernel.image.entry
}

/// Install the separate AArch64 debug kernel in the pages reserved by tarboot.
/// The returned physical entry is valid only after the firmware-exit fence,
/// TBIB, stack, cache maintenance and entry-state requirements complete.
#if arch(arm64) || arch(riscv64) || (arch(x86_64) && (os(Windows) || TARBOOT_EFI_PE_COFF))
public func installArmKernel(
  _ kernel: W0Kernel, in image: borrowing FirmwareBootServices.LoaderPages
) -> UInt64? {
  guard kernel.bytes.count >= 64, elf16(kernel.bytes, 18) == ElfMachine.aarch64,
    image.length > 0, image.length <= UInt64(Int.max),
    let base = UnsafeMutableRawPointer(bitPattern: UInt(image.base))
  else { return nil }
  return installW0KernelImage(
    kernel, memory: UnsafeMutableRawBufferPointer(start: base, count: Int(image.length)),
    physicalBase: image.base)
}
#endif
