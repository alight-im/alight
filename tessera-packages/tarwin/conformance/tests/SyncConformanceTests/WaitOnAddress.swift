import TarwinSync
import Testing

// Section 34 conformance pins for the synchronization suite (section 15).
// These pin the spec-visible wait-on-address word layout and validation, and
// the bounded adaptive-spin contract of the sleeping mutex. They are hosted
// pins only; lock-order validation, FIFO handoff and priority inheritance
// under contention remain with the owning package's tests and the native
// acceptance cases.

@Test func waitAddressOwnerWordLayoutIsSpecExact() {
  // Section 15.2: a 32-bit word holds an owner thread identifier in its low
  // bits with a waiters flag. Bit 31 is the flag; the low 31 bits are the
  // owner, meaningful with or without the flag.
  #expect(WaitAddress.owner32(1) == 1)
  #expect(WaitAddress.owner32(0x7fff_ffff) == 0x7fff_ffff)
  #expect(WaitAddress.owner32(0x8000_0001) == 1)
  #expect(WaitAddress.owner32(0xffff_ffff) == 0x7fff_ffff)
  // Zero never names a thread, and the word is 32-bit: wider input is not a
  // wait word at all.
  #expect(WaitAddress.owner32(0) == nil)
  #expect(WaitAddress.owner32(0x8000_0000) == nil)
  #expect(WaitAddress.owner32(0x1_0000_0000) == nil)
  #expect(WaitAddress.owner32(UInt64.max) == nil)

  #expect(WaitAddress.waiters32(0x8000_0000))
  #expect(WaitAddress.waiters32(0xffff_ffff))
  #expect(!WaitAddress.waiters32(0x7fff_ffff))
  #expect(!WaitAddress.waiters32(1))
  // The flag belongs to the 32-bit layout; wider words are not wait words.
  #expect(!WaitAddress.waiters32(0x1_8000_0000))
  #expect(!WaitAddress.waiters32(UInt64.max))
}

@Test func waitAddressValidationAcceptsOnlyAlignedInPageWords() {
  // Section 15.2 queues waiters on a physical page and offset: the word must
  // lie inside one pinned page at its natural alignment, for the page sizes
  // the kernel supports and the two widths the calls define.
  let address = WaitAddress(frame: 1, offset: 0)
  #expect(address.valid(4096, 4))
  #expect(address.valid(4096, 8))
  #expect(address.valid(16_384, 4))
  #expect(address.valid(16_384, 8))
  // Widths other than the wait32/wait64 pair and other page sizes are not
  // wait-on-address inputs.
  #expect(!address.valid(4096, 1))
  #expect(!address.valid(4096, 2))
  #expect(!address.valid(4096, 16))
  #expect(!address.valid(8192, 4))
  #expect(!address.valid(2048, 4))

  // Natural alignment and containment, exactly at the boundary.
  var aligned = WaitAddress(frame: 1, offset: 4092)
  #expect(aligned.valid(4096, 4))
  aligned = WaitAddress(frame: 1, offset: 4088)
  #expect(aligned.valid(4096, 8))
  let misaligned = WaitAddress(frame: 1, offset: 4092)
  #expect(!misaligned.valid(4096, 8))
  let straddling = WaitAddress(frame: 1, offset: 4093)
  #expect(!straddling.valid(4096, 4))
  let beyond = WaitAddress(frame: 1, offset: 4096)
  #expect(!beyond.valid(4096, 4))
}

@Test func waitAddressKeyIgnoresWidthButBindsFrameAndOffset() {
  // Sync.wake takes only an address, so the wake key is exactly the physical
  // frame and offset: two widths of one word share one queue.
  let a = WaitAddress(frame: 7, offset: 64)
  #expect(a.same(WaitAddress(frame: 7, offset: 64)))
  #expect(!a.same(WaitAddress(frame: 8, offset: 64)))
  #expect(!a.same(WaitAddress(frame: 7, offset: 65)))
  // Distinct addresses must not collide trivially in the bucket hash.
  #expect(a.bucketHash() != WaitAddress(frame: 7, offset: 65).bucketHash())
  #expect(a.bucketHash() != WaitAddress(frame: 8, offset: 64).bucketHash())
}

@Test func mutexAdaptiveSpinIsBoundedAndNeverSpinsOnASleepingOwner() {
  // Section 15.1: the mutex spins adaptively — a bounded fast path while the
  // owner can make progress, and no spinning at all once the owner is
  // sleeping, where spinning could only delay the wake.
  let running = KernelMutex.adaptiveSpinLimit(ownerRunning: true)
  #expect(running > 0)
  #expect(running <= 4096)
  #expect(KernelMutex.adaptiveSpinLimit(ownerRunning: false) == 0)
}
