import TarwinArchRv64
import Testing

@Test func rvPerCPUExceptionStackTopologyRequiresExactControlDataGuardAndShadowPages() {
  let backing = UnsafeMutableRawBufferPointer.allocate(byteCount: 32 * 4096, alignment: 16)
  defer { backing.deallocate() }
  guard var kernel = RvKernelTranslation(backing: backing, physical: 0x100000)
  else {
    Issue.record("missing kernel translation")
    return
  }

  let kernelBase = rvKernelHalfBase(sv57: false)
  let controlPageVA = kernelBase + (UInt64(1) << 33)
  // The smallest control block, placed so it crosses into a second page.
  let controlBytes = UInt64(Rv64PerCPULayout.minimumSize)
  let controlVA = controlPageVA + 4096 - UInt64(Rv64PerCPULayout.alignment)
  let controlPagePA: UInt64 = 0x610000
  let controlPA = controlPagePA + (controlVA - controlPageVA)
  let insertedControl0 = kernel.insert(virtual: controlPageVA, physical: controlPagePA, write: true, execute: false)
  let insertedControl1 = kernel.insert(virtual: controlPageVA + 4096, physical: controlPagePA + 4096, write: true, execute: false)
  #expect(insertedControl0 && insertedControl1)

  let guardVA = kernelBase + (UInt64(1) << 32)
  let stackVA = guardVA + 4096
  let shadowVA = kernelBase + (UInt64(1) << 34)
  let stackPA: UInt64 = 0x400000
  let shadowPA: UInt64 = 0x500000
  for page in 0..<5 {
    let inserted = kernel.insert(
      virtual: stackVA + UInt64(page) * 4096,
      physical: stackPA + UInt64(page) * 4096,
      write: true, execute: false)
    #expect(inserted)
  }
  let insertedShadow0 = kernel.insertShadow(virtual: shadowVA, physical: shadowPA)
  let insertedShadow1 = kernel.insertShadow(virtual: shadowVA + 4096, physical: shadowPA + 4096)
  #expect(insertedShadow0 && insertedShadow1)

  #expect(RvPerCPUExceptionStack(
    tables: kernel,
    controlVA: controlVA, controlPA: controlPA, controlBytes: controlBytes,
    stackVA: stackVA, stackPA: stackPA,
    shadowVA: shadowVA, shadowPA: shadowPA, shadowBytes: 8192) == nil)

  let insertedLast = kernel.insert(
    virtual: stackVA + 5 * 4096, physical: stackPA + 5 * 4096,
    write: true, execute: false)
  #expect(insertedLast)

  guard let valid = RvPerCPUExceptionStack(
    tables: kernel,
    controlVA: controlVA, controlPA: controlPA, controlBytes: controlBytes,
    stackVA: stackVA, stackPA: stackPA,
    shadowVA: shadowVA, shadowPA: shadowPA, shadowBytes: 8192)
  else {
    Issue.record("valid rv64 per-CPU exception stack rejected")
    return
  }
  #expect(valid.control == controlVA..<(controlVA + controlBytes))
  #expect(valid.controlPhysical == controlPA..<(controlPA + controlBytes))
  #expect(valid.stack == stackVA..<(stackVA + 24576))
  #expect(valid.shadow == shadowVA..<(shadowVA + 8192))
  #expect(valid.stackTop == stackVA + 24576)

  #expect(RvPerCPUExceptionStack(
    tables: kernel,
    controlVA: controlVA, controlPA: controlPA + 4096, controlBytes: controlBytes,
    stackVA: stackVA, stackPA: stackPA,
    shadowVA: shadowVA, shadowPA: shadowPA, shadowBytes: 8192) == nil)
  #expect(RvPerCPUExceptionStack(
    tables: kernel,
    controlVA: controlVA, controlPA: controlPA, controlBytes: controlBytes,
    stackVA: stackVA, stackPA: stackPA,
    shadowVA: shadowVA, shadowPA: shadowPA + 4096, shadowBytes: 8192) == nil)

  // Even when the control range's own bytes do not intersect the stack, a
  // backing page shared with the trap stack is an alias rather than distinct
  // pinned per-CPU control storage.
  let aliasControlPageVA = kernelBase + (UInt64(1) << 35)
  let aliasControl0 = kernel.insert(
    virtual: aliasControlPageVA, physical: stackPA, write: true, execute: false)
  let aliasControl1 = kernel.insert(
    virtual: aliasControlPageVA + 4096, physical: stackPA + 4096,
    write: true, execute: false)
  #expect(aliasControl0 && aliasControl1)
  #expect(RvPerCPUExceptionStack(
    tables: kernel,
    controlVA: aliasControlPageVA + 4032, controlPA: stackPA + 4032, controlBytes: controlBytes,
    stackVA: stackVA, stackPA: stackPA,
    shadowVA: shadowVA, shadowPA: shadowPA, shadowBytes: 8192) == nil)

  let insertedGuard = kernel.insert(virtual: guardVA, physical: 0x700000, write: true, execute: false)
  #expect(insertedGuard)
  #expect(RvPerCPUExceptionStack(
    tables: kernel,
    controlVA: controlVA, controlPA: controlPA, controlBytes: controlBytes,
    stackVA: stackVA, stackPA: stackPA,
    shadowVA: shadowVA, shadowPA: shadowPA, shadowBytes: 8192) == nil)
}

@Test func rvPerCPUExceptionStackRejectsLargeLeafAtGuard() {
  let backing = UnsafeMutableRawBufferPointer.allocate(byteCount: 32 * 4096, alignment: 16)
  defer { backing.deallocate() }
  guard var kernel = RvKernelTranslation(backing: backing, physical: 0x100000)
  else {
    Issue.record("missing kernel translation")
    return
  }

  let kernelBase = rvKernelHalfBase(sv57: false)
  let guardVA = kernelBase + (UInt64(1) << 32) - 4096
  let stackVA = guardVA + 4096
  let controlVA = kernelBase + (UInt64(1) << 33)
  let shadowVA = kernelBase + (UInt64(1) << 34)
  let largePA: UInt64 = 0x200000
  let controlPA: UInt64 = 0x610000
  let stackPA: UInt64 = 0x400000
  let shadowPA: UInt64 = 0x500000

  // The guard is the final 4 KiB page of this transparent 2 MiB leaf, while
  // the ordinary trap stack starts in the following 2 MiB region.
  let insertedLarge = kernel.insertLarge(
    virtual: guardVA - (2 * 1024 * 1024 - 4096), physical: largePA,
    write: true, execute: false, level: .page2MiB)
  #expect(insertedLarge)
  let insertedControl = kernel.insert(virtual: controlVA, physical: controlPA, write: true, execute: false)
  #expect(insertedControl)
  for page in 0..<6 {
    let inserted = kernel.insert(
      virtual: stackVA + UInt64(page) * 4096,
      physical: stackPA + UInt64(page) * 4096,
      write: true, execute: false)
    #expect(inserted)
  }
  let insertedShadow = kernel.insertShadow(virtual: shadowVA, physical: shadowPA)
  #expect(insertedShadow)

  #expect(RvPerCPUExceptionStack(
    tables: kernel,
    controlVA: controlVA, controlPA: controlPA, controlBytes: UInt64(Rv64PerCPULayout.minimumSize),
    stackVA: stackVA, stackPA: stackPA,
    shadowVA: shadowVA, shadowPA: shadowPA, shadowBytes: 4096) == nil)
}
