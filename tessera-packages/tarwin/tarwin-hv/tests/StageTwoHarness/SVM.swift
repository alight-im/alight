// Private VMCB and fixed state for the two single-CPU long-mode diagnostics.
func configureSVM(_ vmcb: UnsafeMutableRawPointer, root: UInt64, cr3: UInt64, rip: UInt64) {
  func put<T: FixedWidthInteger>(_ offset: Int, _ value: T) {
    vmcb.storeBytes(of: value, toByteOffset: offset, as: T.self)
  }
  put(VMCB.interceptExceptions, UInt32.max)  // intercept exceptions
  put(VMCB.intercept3, UInt32.max)  // intercept I/O, control and external events
  put(VMCB.intercept4, UInt32.max)  // including VMRUN and VMMCALL
  put(VMCB.asid, UInt32(1))  // ASID
  put(VMCB.nestedControl, UInt64(1))  // nested paging
  put(VMCB.nestedCR3, root)
  for seg in 0..<4 {  // ES, CS, SS, DS
    let off = VMCB.es + seg * 16
    put(off, UInt16(seg == 1 ? 8 : 16))
    put(off + 2, UInt16(seg == 1 ? 0xa9b : 0xc93))
    put(off + 4, UInt32.max)
  }
  put(VMCB.efer, UInt64(0x1d00))  // EFER: SVME, NXE, LMA, LME
  put(VMCB.cr4, UInt64(0x20))
  put(VMCB.cr3, cr3)
  put(VMCB.cr0, UInt64(0x8001_0011))
  put(VMCB.dr7, UInt64(0x400))
  put(VMCB.rflags, UInt64(2))
  put(VMCB.rip, rip)
}
