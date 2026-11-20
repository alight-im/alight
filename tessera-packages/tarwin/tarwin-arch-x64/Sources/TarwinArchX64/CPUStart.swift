/// Secondary-CPU startup command construction for x64. Timing, firmware
/// discovery, trampoline installation and the started CPU's publication
/// handshake belong to boot composition; these types make the architectural
/// command and mailbox bytes exact.
public struct X64StartupIPIs: Equatable, Sendable {
  public let initAssertCommand: X64InterruptCommand
  public let initDeassertCommand: X64InterruptCommand
  public let startupCommand: X64InterruptCommand
  public let startupVector: UInt8

  /// `trampolinePhysical` is the 4-KiB-aligned physical entry page executed
  /// in real mode by the target CPU. Its page number must fit the SIPI vector
  /// field; memory above 1 MiB therefore cannot be a classic SIPI trampoline.
  public init?(trampolinePhysical: UInt64, destination: UInt32) {
    guard trampolinePhysical != 0, trampolinePhysical & 4095 == 0,
      trampolinePhysical < 1 << 20
    else { return nil }
    let vector = UInt8(trampolinePhysical >> 12)
    guard vector != 0,
      let initAssertCommand = X64InterruptCommand(
        vector: 0, deliveryMode: .initDelivery, trigger: .level,
        levelAsserted: true, destination: destination),
      let initDeassertCommand = X64InterruptCommand(
        vector: 0, deliveryMode: .initDelivery, trigger: .level,
        levelAsserted: false, destination: destination),
      let startupCommand = X64InterruptCommand(
        vector: vector, deliveryMode: .startup, trigger: .edge,
        levelAsserted: true, destination: destination)
    else { return nil }
    self.initAssertCommand = initAssertCommand
    self.initDeassertCommand = initDeassertCommand
    self.startupCommand = startupCommand
    self.startupVector = vector
  }
}

/// ACPI multiprocessor wakeup mailbox layout. The structure is exactly one
/// 4 KiB memory-resident mailbox: command at 0, APIC ID at 4, wakeup vector
/// at 8, bytes 16...2047 reserved for OS use and bytes 2048...4095 reserved
/// for firmware use.
public enum X64ACPIWakeupMailbox {
  public static let bytes = 4096
  public static let commandOffset = 0
  public static let apicIDOffset = 4
  public static let wakeupVectorOffset = 8
  public static let osReservedOffset = 16
  public static let firmwareReservedOffset = 2048
  public static let commandWake: UInt16 = 1
  public static let commandTest: UInt16 = 2

  /// Serialize a wakeup request with the command byte last in program order.
  /// The caller publishes that final store with the release ordering required
  /// by its coherent-firmware handoff and polls command becoming zero as the
  /// acknowledgment; cancellation is architecturally impossible.
  public static func encodeWakeRequest(
    into mailbox: UnsafeMutableRawBufferPointer, apicID: UInt32, entryPhysical: UInt64
  ) -> Bool {
    guard mailbox.count >= bytes, let base = mailbox.baseAddress,
      entryPhysical != 0, entryPhysical & 4095 == 0, entryPhysical < 1 << 52
    else { return false }
    base.storeBytes(of: UInt16(0), toByteOffset: commandOffset, as: UInt16.self)
    base.storeBytes(of: UInt16(0), toByteOffset: 2, as: UInt16.self)
    base.storeBytes(of: apicID.littleEndian, toByteOffset: apicIDOffset, as: UInt32.self)
    base.storeBytes(of: entryPhysical.littleEndian, toByteOffset: wakeupVectorOffset, as: UInt64.self)
    base.storeBytes(of: commandWake.littleEndian, toByteOffset: commandOffset, as: UInt16.self)
    return true
  }

  /// Decode only the architectural command/state fields for tests and boot
  /// diagnostics. Reserved bytes are intentionally not interpreted.
  public static func decodeCommandState(
    _ mailbox: UnsafeRawBufferPointer
  ) -> (command: UInt16, apicID: UInt32, entryPhysical: UInt64)? {
    guard mailbox.count >= bytes, let base = mailbox.baseAddress else { return nil }
    return (
      UInt16(littleEndian: base.load(fromByteOffset: commandOffset, as: UInt16.self)),
      UInt32(littleEndian: base.load(fromByteOffset: apicIDOffset, as: UInt32.self)),
      UInt64(littleEndian: base.load(fromByteOffset: wakeupVectorOffset, as: UInt64.self))
    )
  }
}
