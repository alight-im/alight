import TarwinDevice
import TarwinObject

// The kernel types take caller-supplied storage and never allocate. Tests
// describe inputs as arrays; these helpers copy an array into a buffer that
// lives for the test process, standing in for the kernel's static or
// object-owned storage.

func immortal<T>(_ values: [T]) -> UnsafeMutableBufferPointer<T> {
  let buffer = UnsafeMutableBufferPointer<T>.allocate(capacity: values.count)
  _ = buffer.initialize(from: values)
  return buffer
}

func scratchWords(_ count: Int) -> UnsafeMutableBufferPointer<UInt64> {
  let buffer = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: Swift.max(count, 1))
  buffer.initialize(repeating: 0)
  return buffer
}

extension SlotInterruptInventory {
  init?(slot: UnsafePointer<ObjectHeader>, lease: GroupLease, interrupts: [UnsafePointer<ObjectHeader>]) {
    self.init(
      slot: slot, lease: lease, interrupts: UnsafeBufferPointer(immortal(interrupts)),
      scratch: scratchWords(interrupts.count))
  }
}

extension SlotVectorAllocation {
  init?(lease: GroupLease, vectors: [DeviceVectorObject], count: UInt32) {
    self.init(
      lease: lease, vectors: UnsafeBufferPointer(immortal(vectors)), count: count,
      scratch: scratchWords(vectors.count * 2))
  }
}

extension MsiXVectorProgramming {
  init?(capability: MsiXCapability, assignments: [MsiXVectorAssignment]) {
    self.init(capability: capability, assignments: immortal(assignments))
  }
}

extension MsiXVectorRetirement {
  init?(capability: MsiXCapability, vectors: [UInt16]) {
    self.init(capability: capability, vectors: immortal(vectors))
  }
}

extension SlotFirmwareServices {
  init?(slot: UnsafePointer<ObjectHeader>, lease: GroupLease, services: [FirmwareService]) {
    self.init(slot: slot, lease: lease, services: UnsafeBufferPointer(immortal(services)))
  }
}

extension PciConfigSecurityCapabilityList {
  /// Nil when the list does not fit or two capabilities share an offset.
  init?(_ capabilities: [PciConfigSecurityCapability]) {
    self.init()
    for capability in capabilities { guard insert(capability) else { return nil } }
  }
}

extension PciConfigWriteFilter {
  init?(
    headerType: UInt8, securityCapabilities: [PciConfigSecurityCapability],
    writableRegisters: [PciWritableConfigRegister]
  ) {
    guard let list = PciConfigSecurityCapabilityList(securityCapabilities) else { return nil }
    self.init(
      headerType: headerType, securityCapabilities: list,
      writableRegisters: immortal(writableRegisters))
  }
}
