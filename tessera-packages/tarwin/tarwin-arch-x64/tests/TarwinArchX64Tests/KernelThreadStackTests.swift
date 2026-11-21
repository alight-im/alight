import TarwinArchX64
import Testing

@Test func x64KernelThreadStackTopologyRequiresExactGuardDataAndShadowPages() {
  let backing = UnsafeMutableRawBufferPointer.allocate(byteCount: 16 * 4096, alignment: 16)
  defer { backing.deallocate() }
  guard var kernel = X64KernelTranslation(backing: backing, physical: 0x100000, paBits: 44)
  else {
    Issue.record("missing kernel translation")
    return
  }

  let guardVA = x64KernelHalfBase(la57: false) + (UInt64(1) << 32)
  let stackVA = guardVA + 4096
  let shadowVA = guardVA + (UInt64(1) << 24)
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

  // A missing final stack page is not a complete 24 KiB thread stack.
  #expect(X64KernelThreadStack(
    tables: kernel, stackVA: stackVA, stackPA: stackPA,
    shadowVA: shadowVA, shadowPA: shadowPA, shadowBytes: 8192) == nil)

  let insertedLast = kernel.insert(
    virtual: stackVA + 5 * 4096, physical: stackPA + 5 * 4096,
    write: true, execute: false)
  #expect(insertedLast)

  guard let valid = X64KernelThreadStack(
    tables: kernel, stackVA: stackVA, stackPA: stackPA,
    shadowVA: shadowVA, shadowPA: shadowPA, shadowBytes: 8192)
  else {
    Issue.record("valid x64 kernel thread stack rejected")
    return
  }
  #expect(valid.stack == stackVA..<(stackVA + 24576))
  #expect(valid.shadow == shadowVA..<(shadowVA + 8192))
  #expect(valid.stackPhysical == stackPA..<(stackPA + 24576))
  #expect(valid.shadowPhysical == shadowPA..<(shadowPA + 8192))
  #expect(valid.stackTop == stackVA + 24576)
  #expect(valid.initialShadowTokenAddress == shadowVA + 8192 - 16)

  // Input physical contiguity is part of the topology, not a lookup shortcut.
  #expect(X64KernelThreadStack(
    tables: kernel, stackVA: stackVA, stackPA: stackPA + 4096,
    shadowVA: shadowVA, shadowPA: shadowPA, shadowBytes: 8192) == nil)
  #expect(X64KernelThreadStack(
    tables: kernel, stackVA: stackVA, stackPA: stackPA,
    shadowVA: shadowVA, shadowPA: shadowPA + 4096, shadowBytes: 8192) == nil)
  // One shadow page is architecturally sufficient for a first kernel thread;
  // the validated range must simply match the pages actually published.
  #expect(X64KernelThreadStack(
    tables: kernel, stackVA: stackVA, stackPA: stackPA,
    shadowVA: shadowVA, shadowPA: shadowPA, shadowBytes: 4096) != nil)
  #expect(X64KernelThreadStack(
    tables: kernel, stackVA: stackVA, stackPA: stackPA,
    shadowVA: shadowVA, shadowPA: shadowPA, shadowBytes: 8192 + 4096) == nil)

  // Once the guard address itself is mapped, the topology must stop being
  // acceptable even though every data and shadow page still exists.
  let insertedGuard = kernel.insert(virtual: guardVA, physical: 0x700000, write: true, execute: false)
  #expect(insertedGuard)
  #expect(X64KernelThreadStack(
    tables: kernel, stackVA: stackVA, stackPA: stackPA,
    shadowVA: shadowVA, shadowPA: shadowPA, shadowBytes: 8192) == nil)
}

@Test func x64KernelThreadStackRejectsLargeLeafAtGuard() {
  let backing = UnsafeMutableRawBufferPointer.allocate(byteCount: 24 * 4096, alignment: 16)
  defer { backing.deallocate() }
  guard var kernel = X64KernelTranslation(backing: backing, physical: 0x100000, paBits: 44)
  else {
    Issue.record("missing kernel translation")
    return
  }

  let kernelBase = x64KernelHalfBase(la57: false)
  let guardVA = kernelBase + (UInt64(1) << 32) - 4096
  let stackVA = guardVA + 4096
  let shadowVA = kernelBase + (UInt64(1) << 34)
  let largePA: UInt64 = 0x200000
  let stackPA: UInt64 = 0x400000
  let shadowPA: UInt64 = 0x500000

  // The guard is the final 4 KiB page of this transparent 2 MiB leaf, while
  // the thread stack starts in the following 2 MiB region.
  let insertedLarge = kernel.insertLarge(
    virtual: guardVA - (2 * 1024 * 1024 - 4096), physical: largePA,
    write: true, execute: false, level: .page2MiB)
  #expect(insertedLarge)
  for page in 0..<6 {
    let inserted = kernel.insert(
      virtual: stackVA + UInt64(page) * 4096,
      physical: stackPA + UInt64(page) * 4096,
      write: true, execute: false)
    #expect(inserted)
  }
  let insertedShadow = kernel.insertShadow(virtual: shadowVA, physical: shadowPA)
  #expect(insertedShadow)

  #expect(X64KernelThreadStack(
    tables: kernel, stackVA: stackVA, stackPA: stackPA,
    shadowVA: shadowVA, shadowPA: shadowPA, shadowBytes: 4096) == nil)
}
