import TarwinArchX64
import Testing

@Test func x64PerCPUExceptionStackTopologyRequiresExactControlDataGuardAndShadowPages() {
  let backing = UnsafeMutableRawBufferPointer.allocate(byteCount: 32 * 4096, alignment: 16)
  defer { backing.deallocate() }
  guard var kernel = X64KernelTranslation(backing: backing, physical: 0x100000, paBits: 44)
  else {
    Issue.record("missing kernel translation")
    return
  }

  let kernelBase = x64KernelHalfBase(la57: false)
  let controlPageVA = kernelBase + (UInt64(1) << 33)
  let controlVA = controlPageVA + 4032
  let controlPagePA: UInt64 = 0x610000
  let controlPA = controlPagePA + 4032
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

  // A missing final data page is not the complete 24 KiB exception stack.
  #expect(X64PerCPUExceptionStack(
    tables: kernel,
    controlVA: controlVA, controlPA: controlPA, controlBytes: 128,
    stackVA: stackVA, stackPA: stackPA,
    shadowVA: shadowVA, shadowPA: shadowPA, shadowBytes: 8192) == nil)

  let insertedLast = kernel.insert(
    virtual: stackVA + 5 * 4096, physical: stackPA + 5 * 4096,
    write: true, execute: false)
  #expect(insertedLast)

  guard let valid = X64PerCPUExceptionStack(
    tables: kernel,
    controlVA: controlVA, controlPA: controlPA, controlBytes: 128,
    stackVA: stackVA, stackPA: stackPA,
    shadowVA: shadowVA, shadowPA: shadowPA, shadowBytes: 8192)
  else {
    Issue.record("valid x64 per-CPU exception stack rejected")
    return
  }
  #expect(valid.control == controlVA..<(controlVA + 128))
  #expect(valid.controlPhysical == controlPA..<(controlPA + 128))
  #expect(valid.stack == stackVA..<(stackVA + 24576))
  #expect(valid.shadow == shadowVA..<(shadowVA + 8192))
  #expect(valid.stackTop == stackVA + 24576)

  // Control contiguity is evidence across the page boundary: a shifted input
  // physical range is not the mapping that was published.
  #expect(X64PerCPUExceptionStack(
    tables: kernel,
    controlVA: controlVA, controlPA: controlPA + 4096, controlBytes: 128,
    stackVA: stackVA, stackPA: stackPA,
    shadowVA: shadowVA, shadowPA: shadowPA, shadowBytes: 8192) == nil)

  // Ordinary writable data cannot replace the exact CET shadow encoding.
  #expect(X64PerCPUExceptionStack(
    tables: kernel,
    controlVA: controlVA, controlPA: controlPA, controlBytes: 128,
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
  #expect(X64PerCPUExceptionStack(
    tables: kernel,
    controlVA: aliasControlPageVA + 4032, controlPA: stackPA + 4032, controlBytes: 128,
    stackVA: stackVA, stackPA: stackPA,
    shadowVA: shadowVA, shadowPA: shadowPA, shadowBytes: 8192) == nil)

  // Once the guard itself is mapped the trap stack no longer has its required
  // lower red zone, even if every data, control and shadow page is intact.
  let insertedGuard = kernel.insert(virtual: guardVA, physical: 0x700000, write: true, execute: false)
  #expect(insertedGuard)
  #expect(X64PerCPUExceptionStack(
    tables: kernel,
    controlVA: controlVA, controlPA: controlPA, controlBytes: 128,
    stackVA: stackVA, stackPA: stackPA,
    shadowVA: shadowVA, shadowPA: shadowPA, shadowBytes: 8192) == nil)
}

@Test func x64PerCPUExceptionStackRejectsLargeLeafAtGuard() {
  let backing = UnsafeMutableRawBufferPointer.allocate(byteCount: 32 * 4096, alignment: 16)
  defer { backing.deallocate() }
  guard var kernel = X64KernelTranslation(backing: backing, physical: 0x100000, paBits: 44)
  else {
    Issue.record("missing kernel translation")
    return
  }

  let kernelBase = x64KernelHalfBase(la57: false)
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

  #expect(X64PerCPUExceptionStack(
    tables: kernel,
    controlVA: controlVA, controlPA: controlPA, controlBytes: 64,
    stackVA: stackVA, stackPA: stackPA,
    shadowVA: shadowVA, shadowPA: shadowPA, shadowBytes: 4096) == nil)
}
