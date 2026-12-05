import KCore
import Tarboot
import TarwinBoot

// Glue shared by every architecture's UEFI application: the firmware text
// console, loader working memory, and the trust material built into the
// image (decision BO-057).

/// Zeroed loader pages handed out front to back. Nothing is ever freed:
/// tarboot runs once and the kernel reclaims loader memory from the map.
struct Arena {
  var next: UInt64
  var end: UInt64

  mutating func bytes(_ count: Int, alignment: UInt64 = 16) -> UnsafeMutableRawBufferPointer? {
    guard count > 0 else { return nil }
    let base = (next + alignment - 1) & ~(alignment - 1)
    guard base >= next, base <= end, UInt64(count) <= end - base else { return nil }
    next = base + UInt64(count)
    let raw = UnsafeMutableRawBufferPointer(
      start: UnsafeMutableRawPointer(bitPattern: UInt(base)), count: count)
    raw.initializeMemory(as: UInt8.self, repeating: 0)
    return raw
  }

  mutating func array<T>(_ type: T.Type, _ count: Int) -> UnsafeMutableBufferPointer<T>? {
    guard
      let raw = bytes(
        count * MemoryLayout<T>.stride, alignment: UInt64(MemoryLayout<T>.alignment))
    else { return nil }
    return raw.bindMemory(to: T.self)
  }
}

// The panic record is the first loader allocation of the boot (decision
// BO-081). Its fresh-placement scan needs a firmware memory map before that
// allocation exists, so that scan uses fixed image storage rather than pages
// allocated from firmware. The storage is private to the scan and no handoff
// memory ever names it.
nonisolated(unsafe) private var panicMapScratch = InlineArray<16384, UInt64>(repeating: 0)
nonisolated(unsafe) private var panicRegionScratch = InlineArray<2048, FirmwareRegion>(
  repeating: .empty)

/// Reserve this machine's panic-record region before any loader page is
/// allocated for tarboot's ordinary working memory.
func reserveFirstPanicRecord(
  firmware: borrowing FirmwareBootServices
) -> FirmwareBootServices.PanicRecordPages? {
  withUnsafeMutableBytes(of: &panicMapScratch) { map in
    withUnsafeMutableBytes(of: &panicRegionScratch) { raw in
      var regions = raw.bindMemory(to: FirmwareRegion.self)
      return firmware.reservePanicRecord(map: map, into: &regions)
    }
  }
}

/// Loader memory read as bytes.
struct MemoryBytes: ByteSource {
  let raw: UnsafeRawBufferPointer
  init(_ raw: UnsafeRawBufferPointer) { self.raw = raw }
  func byteCount() -> UInt64 { UInt64(raw.count) }
  func byteAt(_ offset: UInt64) -> UInt8 { raw[Int(offset)] }
}

/// Firmware's text console (ConOut). A machine without one boots silently.
/// Only fixed status lines are written; nothing is ever read.
struct Console {
  let system: UnsafeRawPointer

  func text(_ text: StaticString) {
    typealias OutputString = @convention(c) (UnsafeRawPointer, UnsafePointer<UInt16>) -> UInt
    guard let console = system.load(fromByteOffset: 64, as: UnsafeRawPointer?.self),
      let output = console.load(fromByteOffset: 8, as: OutputString?.self)
    else { return }
    var units = InlineArray<96, UInt16>(repeating: 0)
    let count = min(text.utf8CodeUnitCount, 95)
    for index in 0..<count { units[index] = UInt16(text.utf8Start[index]) }
    withUnsafeMutablePointer(to: &units) {
      $0.withMemoryRebound(to: UInt16.self, capacity: 96) { _ = output(console, $0) }
    }
  }

  func line(_ text: StaticString) {
    self.text(text)
    self.text("\r\n")
  }

  /// One section 35 boot diagnostic line.
  func diagnostic(_ diagnostic: BootDiagnostic) {
    typealias OutputString = @convention(c) (UnsafeRawPointer, UnsafePointer<UInt16>) -> UInt
    guard let console = system.load(fromByteOffset: 64, as: UnsafeRawPointer?.self),
      let output = console.load(fromByteOffset: 8, as: OutputString?.self)
    else { return }
    var units = InlineArray<96, UInt16>(repeating: 0)
    withUnsafeMutablePointer(to: &units) {
      $0.withMemoryRebound(to: UInt16.self, capacity: 96) { text in
        guard
          writeBootDiagnostic(diagnostic, into: UnsafeMutableBufferPointer(start: text, count: 95))
            != nil
        else { return }
        _ = output(console, text)
      }
    }
  }

  /// Why tarboot is not booting, after any section 35 code.
  func reason(_ text: StaticString) {
    self.text("tarboot: ")
    line(text)
  }
}

/// Restart the machine through the runtime services (EfiResetCold), so the
/// next boot selects a slot again (decision BO-062). Returns only when
/// firmware has no ResetSystem or it came back.
func coldReset(system: UnsafeRawPointer) {
  typealias ResetSystem = @convention(c) (UInt32, UInt, UInt, UnsafeRawPointer?) -> Void
  guard let runtime = system.load(fromByteOffset: 88, as: UnsafeRawPointer?.self),
    let reset = runtime.load(fromByteOffset: 104, as: ResetSystem?.self)
  else { return }
  reset(0, 0, 0, nil)
}

@_silgen_name("tarboot_trust_blob")
func trustBlob(_ which: UInt64, _ count: UnsafeMutablePointer<UInt64>) -> UnsafeRawPointer

private func blob(_ which: UInt64) -> UnsafeRawBufferPointer {
  var count: UInt64 = 0
  let start = trustBlob(which, &count)
  return UnsafeRawBufferPointer(start: start, count: Int(count))
}

/// The roots and revocation list this image was built with. Firmware's
/// Secure Boot check of the image is what makes them the enrolled ones; an
/// absent root is empty and matches nothing.
func enrolledTrust() -> (
  release: UnsafeRawBufferPointer, platform: UnsafeRawBufferPointer,
  revocations: UnsafeRawBufferPointer
) {
  (blob(0), blob(1), blob(2))
}

/// The train this tarboot build belongs to (Tarwin 26.11.1).
let applicationTrain = (year: UInt8(26), month: UInt8(11), week: UInt8(1))


func sameSignerClass(_ a: BootSignerClass, _ b: BootSignerClass) -> Bool {
  switch (a, b) {
  case (.tesseraRelease, .tesseraRelease), (.device, .device), (.developer, .developer),
    (.userPlatform, .userPlatform):
    return true
  default: return false
  }
}

/// The first section 5.2 requirement the observed facts miss, for the line
/// printed after TARWIN-B0004. Admission itself is `admitTarwinPlatform`.
func platformShortfall(_ facts: PlatformFacts) -> StaticString {
  if !facts.verified { return "Secure Boot is not enforcing" }
  if facts.firmwareMajor < 2 || (facts.firmwareMajor == 2 && facts.firmwareMinor < 9) {
    return "firmware is older than UEFI 2.9"
  }
  if facts.tableMajor < 6 || (facts.tableMajor == 6 && facts.tableMinor < 4) {
    return "ACPI is older than 6.4"
  }
  if !facts.iommuCoversAll { return "no IOMMU covers every DMA-capable device" }
  if !facts.protectedRoot || !facts.monotonicCounter || !facts.sealedStorage {
    return "no TPM 2.0 with Tarwin's slot state and rollback counter"
  }
  if !facts.entropySource { return "no hardware entropy source" }
  if facts.storageBytes == 0 { return "boot storage is not an NVMe namespace" }
  if facts.storageMajor < 1 || (facts.storageMajor == 1 && facts.storageMinor < 4) {
    return "boot storage is older than NVMe 1.4"
  }
  if facts.storageBytes < 256_000_000_000 { return "boot storage is smaller than 256 GB" }
  return "less than 16 GiB of memory"
}

let efiUnsupported = (UInt(1) << 63) | 3
let efiSecurityViolation = (UInt(1) << 63) | 26

/// Section 35, TARWIN-B0004: the machine lacks something section 5 makes
/// mandatory. Print the code and the reason, then hand back to firmware.
func refuseMachine(_ console: Console, _ reason: StaticString) -> UInt {
  console.diagnostic(.mandatoryHardwareMissing)
  console.reason(reason)
  return efiUnsupported
}

/// Loader working memory. A global because the signature closures that draw
/// from it may not capture a boxed variable: nothing in tarboot allocates.
nonisolated(unsafe) var arena = Arena(next: 0, end: 0)

func copied(_ name: some Any, into arena: inout Arena) -> UnsafeRawBufferPointer? {
  var name = name
  return withUnsafeBytes(of: &name) { bytes -> UnsafeRawBufferPointer? in
    guard let storage = arena.bytes(bytes.count) else { return nil }
    storage.copyMemory(from: bytes)
    return UnsafeRawBufferPointer(storage)
  }
}

