import TRFS
import TarwinBoot
import TarwinPanic
import TarwinPanicRecovery
import TarwinUpdate

// What `check-embedded.sh` compiles and links to hold the recovery program
// to a kernel's rules. `RecoveryProgram` and the operations under it are
// generic, and Embedded Swift emits a generic function only where it is used
// with concrete types: without a use, the module's object holds none of
// their code and nothing checks that it runs without allocating. This file
// is that use, and nothing more: it is not a recovery boot set and is linked
// into none.
//
// The program is composed here from everything this package and the ones
// it joins provide (`TrfsSlotImages`, `TrfsSlotVolumes`,
// `BootDiagnosticSource`, `NoCarriedTrains`), and what only a device has is
// left as C symbols the link reports undefined, `recovery_gate_device_*`:
// the slots' media, the key chain, the driver inventory, the boot-set and
// slot-state stores, the secure element, the diagnostic memory extent and the link. Those
// names belong to this check; a recovery boot set's composition implements
// the protocols however it likes.

@_extern(c, "recovery_gate_device_media_blocks")
func deviceMediaBlocks(_ slot: UInt8) -> UInt64
@_extern(c, "recovery_gate_device_media_read")
func deviceMediaRead(_ slot: UInt8, _ block: UInt64, _ into: UnsafeMutableRawPointer?) -> Bool
@_extern(c, "recovery_gate_device_media_write")
func deviceMediaWrite(_ slot: UInt8, _ block: UInt64, _ from: UnsafeRawPointer?) -> Bool
@_extern(c, "recovery_gate_device_media_flush")
func deviceMediaFlush(_ slot: UInt8) -> Bool

struct GateMedia: TrfsMedia, SectorMedia {
  let slot: UInt8
  var blocks: UInt64 { deviceMediaBlocks(slot) }
  func read(_ block: UInt64, into: UnsafeMutableRawBufferPointer) -> Bool {
    unsafe deviceMediaRead(slot, block, into.baseAddress)  // Invariant: the device memory range is valid for exactly the byte count passed with it.
  }
  func write(_ block: UInt64, from: UnsafeRawBufferPointer) -> Bool {
    unsafe deviceMediaWrite(slot, block, from.baseAddress)  // Invariant: the device memory range is valid for exactly the byte count passed with it.
  }
  func flush() -> Bool { deviceMediaFlush(slot) }
}

@_extern(c, "recovery_gate_device_manifest_authentic")
func deviceManifestAuthentic(
  _ manifest: UnsafeRawPointer?, _ manifestBytes: Int, _ signature: UnsafeRawPointer?,
  _ signatureBytes: Int
) -> Bool
/// Fills 41 bytes: the security version, the system root, the slot.
@_extern(c, "recovery_gate_device_boot_set_claims")
func deviceBootSetClaims(
  _ archive: UnsafeRawPointer?, _ archiveBytes: Int, _ signature: UnsafeRawPointer?,
  _ signatureBytes: Int, _ claims: UnsafeMutableRawPointer?
) -> Bool
@_extern(c, "recovery_gate_device_security_floor")
func deviceSecurityFloor() -> UInt64

struct GateAuthority: TrainAuthority {
  func manifestAuthentic(
    _ manifest: UnsafeRawBufferPointer, signature: UnsafeRawBufferPointer
  ) -> Bool {
    unsafe deviceManifestAuthentic(  // Invariant: the device memory range is valid for exactly the byte count passed with it.
      manifest.baseAddress, manifest.count, signature.baseAddress, signature.count)
  }

  func authenticateBootSet(_ bootSet: BootSetObjects) -> BootSetClaims? {
    var claims: (UInt64, UInt64, UInt64, UInt64, UInt64, UInt64) = (0, 0, 0, 0, 0, 0)
    return withUnsafeMutableBytes(of: &claims) { bytes -> BootSetClaims? in
      guard
        unsafe deviceBootSetClaims(  // Invariant: the device memory range is valid for exactly the byte count passed with it.
          bootSet.archive.baseAddress, bootSet.archive.count, bootSet.signature.baseAddress,
          bootSet.signature.count, bytes.baseAddress),
        let slot = unsafe TarwinBoot.BootSlot(rawValue: bytes[40])  // Invariant: the device memory range is valid for exactly the byte count passed with it.
      else { return nil }
      var version: UInt64 = 0
      for index in 0..<8 { unsafe version |= UInt64(bytes[index]) << (UInt64(index) * 8) }  // Invariant: the device memory range is valid for exactly the byte count passed with it.
      return unsafe BootSetClaims(  // Invariant: the device memory range is valid for exactly the byte count passed with it.
        securityVersion: version, systemRoot: Digest256(UnsafeRawBufferPointer(bytes), at: 8),
        slot: slot)
    }
  }

  func securityFloor() -> UInt64 { deviceSecurityFloor() }
}

@_extern(c, "recovery_gate_device_driver_count")
func deviceDriverCount() -> Int
@_extern(c, "recovery_gate_device_driver_identifier")
func deviceDriverIdentifier(_ index: Int) -> UInt64
/// The Driver API year in the low byte, the month in the next.
@_extern(c, "recovery_gate_device_driver_api")
func deviceDriverAPI(_ index: Int) -> UInt16

struct GateDrivers: RequiredDriverInventory {
  var requiredDriverCount: Int { deviceDriverCount() }
  func requiredDriver(at index: Int) -> RequiredDriver {
    let api = deviceDriverAPI(index)
    // A version the device cannot state is one no train supports.
    let version =
      DriverAPIVersion(year: UInt8(truncatingIfNeeded: api), month: UInt8(truncatingIfNeeded: api >> 8))
      ?? DriverAPIVersion(year: 1, month: 1)!
    return RequiredDriver(identifier: deviceDriverIdentifier(index), api: version)
  }
}

@_extern(c, "recovery_gate_device_boot_set_write")
func deviceBootSetWrite(
  _ slot: UInt8, _ archive: UnsafeRawPointer?, _ archiveBytes: Int,
  _ signature: UnsafeRawPointer?, _ signatureBytes: Int
) -> Bool
/// Points the four words at the slot's archive and signature as stored.
@_extern(c, "recovery_gate_device_boot_set_read")
func deviceBootSetRead(_ slot: UInt8, _ extents: UnsafeMutablePointer<UInt>?) -> Bool

struct GateBootSets: BootSetStore {
  mutating func write(_ bootSet: BootSetObjects, slot: TarwinBoot.BootSlot) -> Bool {
    unsafe deviceBootSetWrite(  // Invariant: the device memory range is valid for exactly the byte count passed with it.
      slot.rawValue, bootSet.archive.baseAddress, bootSet.archive.count,
      bootSet.signature.baseAddress, bootSet.signature.count)
  }

  mutating func read(slot: TarwinBoot.BootSlot, _ body: (BootSetObjects) -> Bool) -> Bool {
    var extents: (UInt, UInt, UInt, UInt) = (0, 0, 0, 0)
    let read = withUnsafeMutablePointer(to: &extents) {
      unsafe $0.withMemoryRebound(to: UInt.self, capacity: 4) { unsafe deviceBootSetRead(slot.rawValue, $0) }  // Invariant: the device memory range is valid for exactly the byte count passed with it.
    }
    guard read else { return false }
    return unsafe body(  // Invariant: the device memory range is valid for exactly the byte count passed with it.
      BootSetObjects(
        archive: UnsafeRawBufferPointer(
          start: UnsafeRawPointer(bitPattern: extents.0), count: Int(bitPattern: extents.1)),
        signature: UnsafeRawBufferPointer(
          start: UnsafeRawPointer(bitPattern: extents.2), count: Int(bitPattern: extents.3))))
  }
}

/// Six bytes: the active slot, A's tries and confirmation, B's, and whether
/// recovery was requested.
@_extern(c, "recovery_gate_device_slot_state_read")
func deviceSlotStateRead(_ state: UnsafeMutablePointer<UInt8>?) -> Bool
@_extern(c, "recovery_gate_device_slot_state_write")
func deviceSlotStateWrite(_ state: UnsafePointer<UInt8>?) -> Bool

struct GateSlots: ProtectedSlotStore {
  mutating func read() -> ProtectedSlotConfiguration? {
    var state: (UInt8, UInt8, UInt8, UInt8, UInt8, UInt8) = (0, 0, 0, 0, 0, 0)
    let read = withUnsafeMutablePointer(to: &state) {
      unsafe $0.withMemoryRebound(to: UInt8.self, capacity: 6) { unsafe deviceSlotStateRead($0) }  // Invariant: the device memory range is valid for exactly the byte count passed with it.
    }
    guard read else { return nil }
    return ProtectedSlotConfiguration(
      active: state.0, a: SlotState(tries: state.1, confirmed: state.2 != 0),
      b: SlotState(tries: state.3, confirmed: state.4 != 0), recoveryRequested: state.5 != 0)
  }

  mutating func write(_ configuration: ProtectedSlotConfiguration) -> Bool {
    var state: (UInt8, UInt8, UInt8, UInt8, UInt8, UInt8) = (
      configuration.active, configuration.a.tries, configuration.a.confirmed ? 1 : 0,
      configuration.b.tries, configuration.b.confirmed ? 1 : 0,
      configuration.recoveryRequested ? 1 : 0
    )
    return withUnsafeMutablePointer(to: &state) {
      unsafe $0.withMemoryRebound(to: UInt8.self, capacity: 6) { unsafe deviceSlotStateWrite($0) }  // Invariant: the device memory range is valid for exactly the byte count passed with it.
    }
  }
}

/// 0 confirmed, 1 rejected, 2 locked out, anything else not enrolled.
@_extern(c, "recovery_gate_device_check_credential")
func deviceCheckCredential(_ credential: UnsafeRawPointer?, _ bytes: Int) -> UInt8
@_extern(c, "recovery_gate_device_destroy_keys")
func deviceDestroyKeys() -> Bool
@_extern(c, "recovery_gate_device_remove_credential")
func deviceRemoveCredential() -> Bool
@_extern(c, "recovery_gate_device_discard_user_data")
func deviceDiscardUserData() -> Bool

struct GateElement: EraseDevice {
  mutating func checkCredential(_ credential: UnsafeRawBufferPointer) -> CredentialVerdict {
    switch unsafe deviceCheckCredential(credential.baseAddress, credential.count) {  // Invariant: the device memory range is valid for exactly the byte count passed with it.
    case 0: return .confirmed
    case 1: return .rejected
    case 2: return .lockedOut
    default: return .notEnrolled
    }
  }
  mutating func destroyKeys() -> Bool { deviceDestroyKeys() }
  mutating func removeCredential() -> Bool { deviceRemoveCredential() }
  mutating func discardUserData() -> Bool { deviceDiscardUserData() }
}

/// The physical extent the kernel may read as diagnostic memory, and the
/// virtual base at which its first byte appears in the direct map.
@_extern(c, "recovery_gate_device_memory_base")
func deviceMemoryBase() -> UInt64
@_extern(c, "recovery_gate_device_memory_bytes")
func deviceMemoryBytes() -> UInt64
@_extern(c, "recovery_gate_device_memory_virtual")
func deviceMemoryVirtual() -> UInt64

/// The recovery kernel's own log: a range of its memory.
@safe struct GateLog: DiagnosticBytes {
  let bytes: UnsafeRawBufferPointer
  mutating func byteCount() -> UInt64? { unsafe bytes.isEmpty ? nil : UInt64(bytes.count) }  // Invariant: the device memory range is valid for exactly the byte count passed with it.
  mutating func read(at offset: UInt64, into: UnsafeMutableRawBufferPointer) -> Bool {
    guard unsafe offset <= UInt64(bytes.count), unsafe UInt64(into.count) <= UInt64(bytes.count) - offset  // Invariant: the device memory range is valid for exactly the byte count passed with it.
    else { return false }
    let from = Int(offset)
    unsafe into.copyMemory(from: UnsafeRawBufferPointer(rebasing: bytes[from..<(from + into.count)]))  // Invariant: the device memory range is valid for exactly the byte count passed with it.
    return true
  }
}

@_extern(c, "recovery_gate_device_link_receive")
func deviceLinkReceive(_ into: UnsafeMutableRawPointer?, _ bytes: Int) -> Bool
@_extern(c, "recovery_gate_device_link_send")
func deviceLinkSend(_ from: UnsafeRawPointer?, _ bytes: Int) -> Bool

struct GateLink: RecoveryLink {
  mutating func receive(into buffer: UnsafeMutableRawBufferPointer) -> Bool {
    unsafe deviceLinkReceive(buffer.baseAddress, buffer.count)  // Invariant: the device memory range is valid for exactly the byte count passed with it.
  }
  mutating func send(_ bytes: UnsafeRawBufferPointer) -> Bool {
    unsafe deviceLinkSend(bytes.baseAddress, bytes.count)  // Invariant: the device memory range is valid for exactly the byte count passed with it.
  }
}

struct GateMachine: RecoveryMachine {
  var authority = GateAuthority()
  var drivers = GateDrivers()
  var images: TrfsSlotImages<GateMedia>
  var snapshots: TrfsSlotVolumes<GateMedia>
  var bootSets = GateBootSets()
  var slots = GateSlots()
  var element = GateElement()
  var diagnostics: BootDiagnosticSource<DirectMapDiagnosticMemory, MemoryRecoveryLog, NoDiagnosticBytes>
  var carried = NoCarriedTrains()
  var audit: MemoryRecoveryLog
}

/// The recovery kernel's main loop: serve the host until it asks for a
/// restart (1) or the link is lost (2); 0 when the kernel was not started
/// from the recovery boot set or was given too little memory. `memory` is
/// cut into three 4096-byte pages, `workWords` words of scrub work memory,
/// `stagingBytes` of train staging and the rest as frame memory.
@_cdecl("recovery_gate_serve")
public func recoveryGateServe(
  _ bootSlot: UInt8, _ debugImage: Bool, _ mapAddress: UInt64, _ mapCount: UInt64,
  _ panicRecord: UInt64, _ logAddress: UInt64, _ logSize: UInt64,
  _ memory: UnsafeMutableRawPointer, _ memoryBytes: Int, _ workWords: Int, _ stagingBytes: Int,
  _ recoveryLog: UnsafeMutableRawPointer?, _ recoveryLogBytes: Int
) -> UInt8 {
  let page = 4096
  guard workWords >= 0, stagingBytes >= 0, workWords <= Int.max / 16,
    UInt(bitPattern: memory) % UInt(MemoryLayout<UInt64>.alignment) == 0
  else { return 0 }
  let fixed = 3 * page + workWords * 8
  guard memoryBytes >= fixed, memoryBytes - fixed >= stagingBytes,
    let slot = TarwinPanic.BootSlot(rawValue: bootSlot)
  else { return 0 }
  let all = unsafe UnsafeMutableRawBufferPointer(start: memory, count: memoryBytes)  // Invariant: the device memory range is valid for exactly the byte count passed with it.
  func cut(_ from: Int, _ count: Int) -> UnsafeMutableRawBufferPointer {
    unsafe UnsafeMutableRawBufferPointer(rebasing: all[from..<(from + count)])  // Invariant: the device memory range is valid for exactly the byte count passed with it.
  }
  let work = unsafe UnsafeMutableBufferPointer<UInt64>(  // Invariant: the device memory range is valid for exactly the byte count passed with it.
    start: (memory + 3 * page).bindMemory(to: UInt64.self, capacity: workWords),
    count: workWords)
  guard
    let images = unsafe TrfsSlotImages(  // Invariant: the device memory range is valid for exactly the byte count passed with it.
      a: GateMedia(slot: 0), b: GateMedia(slot: 1), scratch: cut(0, page), page: cut(page, page),
      work: work),
    let snapshots = unsafe TrfsSlotVolumes(  // Invariant: the device memory range is valid for exactly the byte count passed with it.
      a: GateMedia(slot: 0), b: GateMedia(slot: 1), scratch: cut(2 * page, page))
  else { return 0 }
  var info = emptyBootInfo()
  info.mapAddress = mapAddress
  info.mapCount = mapCount
  info.panicRecord = panicRecord
  info.logAddress = logAddress
  info.logSize = logSize
  guard
    let audit = unsafe MemoryRecoveryLog(  // Invariant: the device memory range is valid for exactly the byte count passed with it.
      memory: UnsafeMutableRawBufferPointer(start: recoveryLog, count: recoveryLogBytes)),
    let physical = DirectMapDiagnosticMemory(
      physicalBase: deviceMemoryBase(), physicalBytes: deviceMemoryBytes(),
      virtualBase: deviceMemoryVirtual())
  else { return 0 }
  let machine = unsafe GateMachine(  // Invariant: the device memory range is valid for exactly the byte count passed with it.
    images: images, snapshots: snapshots,
    diagnostics: BootDiagnosticSource(
      info: info, memory: physical, recoveryLog: audit, kernelDump: NoDiagnosticBytes()),
    audit: audit)
  guard
    var program = unsafe RecoveryProgram(  // Invariant: the device memory range is valid for exactly the byte count passed with it.
      bootSlot: slot, image: debugImage ? .debug : .release, machine: machine, link: GateLink(),
      staging: cut(fixed, stagingBytes),
      frame: cut(fixed + stagingBytes, memoryBytes - fixed - stagingBytes))
  else { return 0 }
  while true {
    switch program.serve() {
    case .restart: return 1
    case .linkLost: return 2
    case .answered, .rejected: continue
    }
  }
}
