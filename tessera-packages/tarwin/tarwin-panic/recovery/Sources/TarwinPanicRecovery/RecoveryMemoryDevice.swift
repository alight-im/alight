// Discovery of the memory device a recovery kernel serves (Tarwin §30.3).
// The kernel never guesses a physical address: tarboot's memory map is the
// provenance for where firmware put persistent or reserved device memory.

/// The UEFI write-back memory-attribute bit preserved in Appendix A memory
/// map entries.
public let recoveryWriteBackMemoryAttribute: UInt32 = 0x8

/// Whether one Appendix A memory-map entry is the recovery memory device.
///
/// `kind` and `attributes` are the entry's wire fields. Kind 6 is persistent
/// memory, the form tarboot publishes for a UEFI type-14 NVDIMM. Kind 1 is
/// reserved memory, which some firmware uses for an equivalent device extent.
/// Either must be write-back memory: that distinguishes a memory device the
/// recovery program may use from MMIO and ordinary firmware reservations.
///
/// `requiredBytes` is the smallest span the recovery layout needs and
/// `mappedBytes` the physical span the kernel's entry actually maps. The
/// extent must fit wholly inside that span. The subtraction form is
/// deliberate: a corrupt or future map entry whose base and length would
/// overflow when added is rejected rather than wrapped.
public func recoveryMemoryExtentIsDevice(
  kind: UInt32, attributes: UInt32, base: UInt64, length: UInt64,
  requiredBytes: UInt64, mappedBytes: UInt64
) -> Bool {
  guard kind == 6 || kind == 1 else { return false }
  guard attributes & recoveryWriteBackMemoryAttribute != 0 else { return false }
  guard length >= requiredBytes, length <= mappedBytes else { return false }
  return base <= mappedBytes - length
}
