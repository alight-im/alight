import KCore

/// Hardware-identity namespace tag in a boot-time processor duplicate index.
/// The ACPI UID namespace is distinct even when its integer value equals a
/// hardware identifier: the two names answer different firmware questions.
let processorIdentityHardwareTag: UInt16 = 0
/// ACPI-UID namespace tag in a boot-time processor duplicate index.
let processorIdentityACPIUIDTag: UInt16 = 1

/// Mix one processor identity for open-addressed probing. The namespace uses
/// a large nonzero additive constant rather than a shift of the identity so
/// every bit of a 64-bit hardware identifier still participates in the hash.
func processorIdentityProbeHash(_ key: UInt64, tag: UInt16) -> UInt64 {
  let namespaceMix: UInt64 = tag == processorIdentityHardwareTag ? 0 : 0x9E37_79B9_7F4A_7C15
  return kernelMix64(key ^ namespaceMix)
}

/// Encode one zero-based inventory index and namespace in a nonzero table
/// slot. Index zero therefore cannot alias an empty slot. The processor
/// ceiling of 4,096 leaves ample room in the 16-bit boot-only encoding.
func processorIdentitySlotValue(inventoryIndex: Int, tag: UInt16) -> UInt16 {
  UInt16((inventoryIndex + 1) << 1 | Int(tag))
}

/// Decode the inventory index carried by a nonempty slot. Callers use this
/// only as a candidate: equality of the exact payload identity remains the
/// duplicate proof because equal hashes are not duplicate evidence.
func processorIdentitySlotInventoryIndex(_ stored: UInt16) -> Int {
  Int(stored >> 1) - 1
}

/// The namespace tag carried by a nonempty slot.
func processorIdentitySlotTag(_ stored: UInt16) -> UInt16 {
  stored & 1
}
