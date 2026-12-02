// The end-to-end boot guest: the PE32+ image firmware starts from the
// removable-media path. It runs tarboot's own firmware interface (the Tarboot
// module, unmodified) in the order of the production composition
// `enterMeasuredKernelOnUEFI` and reports each section 6 step it observes as
// one marker line on the firmware console. The host harness reads the
// markers; nothing here decides whether a boot passed.
//
// Marker lines are `TARWIN-E2E <name>[ <hex value>]`. A step that tarboot
// refuses is reported as refused and the guest powers off: it never continues
// a boot the production composition would have stopped.
import Tarboot
import TarwinBoot

private typealias Output = @convention(c) (UnsafeRawPointer, UnsafePointer<UInt16>) -> UInt
private typealias Reset = @convention(c) (UInt32, UInt, UInt, UnsafeRawPointer?) -> Void

nonisolated(unsafe) private var mapStorage = InlineArray<4096, UInt64>(repeating: 0)
nonisolated(unsafe) private var regionStorage = InlineArray<512, FirmwareRegion>(repeating: .empty)
nonisolated(unsafe) private var pathStorage = InlineArray<128, UInt16>(repeating: 0)
nonisolated(unsafe) private var handleStorage = InlineArray<512, UInt64>(repeating: 0)

private struct Console {
  let table: UnsafeRawPointer
  let output: Output

  func character(_ unit: UInt16) {
    var pair = (unit, UInt16(0))
    _ = withUnsafeBytes(of: &pair) {
      output(table, $0.bindMemory(to: UInt16.self).baseAddress!)
    }
  }

  func text(_ message: StaticString) {
    for i in 0..<message.utf8CodeUnitCount { character(UInt16(message.utf8Start[i])) }
  }

  func hex(_ value: UInt64) {
    var started = false
    for shift in stride(from: 60, through: 0, by: -4) {
      let digit = UInt16(truncatingIfNeeded: value >> UInt64(shift)) & 15
      if digit != 0 || started || shift == 0 {
        started = true
        character(digit < 10 ? 48 + digit : 87 + digit)
      }
    }
  }

  func marker(_ name: StaticString) {
    text("TARWIN-E2E ")
    text(name)
    text("\r\n")
  }

  func marker(_ name: StaticString, _ value: UInt64) {
    text("TARWIN-E2E ")
    text(name)
    text(" ")
    hex(value)
    text("\r\n")
  }
}

@_cdecl("efi_main")
public func efiMain(_ image: UnsafeRawPointer?, _ system: UnsafeRawPointer?) -> UInt {
  let unsupported = (UInt(1) << 63) | 3
  guard let image, let system,
    FirmwareBootServices.valid(system, signature: 0x5453_5953_2049_4249, minimum: 120),
    let runtime = system.load(fromByteOffset: 88, as: UnsafeRawPointer?.self),
    FirmwareBootServices.valid(runtime, signature: 0x5652_4553_544e_5552, minimum: 112),
    let shutdown = runtime.load(fromByteOffset: 104, as: Reset?.self),
    let table = system.load(fromByteOffset: 64, as: UnsafeRawPointer?.self),
    let output = table.load(fromByteOffset: 8, as: Output?.self)
  else { return unsupported }
  let console = Console(table: table, output: output)
  // Section 6.1: firmware started tarboot's image.
  console.marker("entered")
  run(image: image, system: system, console: console)
  console.marker("power-off")
  shutdown(2, 0, 0, nil)
  return unsupported
}

private func run(image: UnsafeRawPointer, system: UnsafeRawPointer, console: Console) {
  guard let firmware = FirmwareBootServices(image: image, system: system) else {
    console.marker("boot-services-refused")
    return
  }
  console.marker("boot-services")

  // The conditions of the first guard of `enterMeasuredKernelOnUEFI`, one at
  // a time, so the report names which platform requirement of section 5.2
  // failed. The revision is the validated system table's own header field.
  console.marker("uefi-revision", UInt64(system.load(fromByteOffset: 8, as: UInt32.self)))
  let mode = firmware.firmwareBootMode()
  if let mode {
    console.marker("secure-boot", mode.secureBoot ? 1 : 0)
    console.marker("setup-mode", mode.setupMode ? 1 : 0)
  } else {
    console.marker("firmware-mode-unreadable")
  }

  let tables = firmware.locateTables()
  console.marker("acpi-rsdp", tables.map { $0.rsdp != 0 ? 1 : 0 } ?? 0)
  console.marker("device-tree", tables.map { $0.deviceTree != 0 ? 1 : 0 } ?? 0)

  // Preflight memory map and the ACPI version reached through it.
  var acpi: FirmwareACPIVersion?
  let regionCount: Int? = withUnsafeMutableBytes(of: &mapStorage) { map in
    withUnsafeMutableBytes(of: &regionStorage) { raw in
      var regions = raw.bindMemory(to: FirmwareRegion.self)
      guard let count = firmware.memoryMapSnapshot(map: map, into: &regions) else { return nil }
      if let tables, count > 0, count <= regions.count {
        acpi = firmwareACPIVersion(tables, in: UnsafeBufferPointer(rebasing: regions[..<count]))
      }
      return count
    }
  }
  console.marker("memory-map-regions", UInt64(regionCount ?? 0))
  if let acpi {
    console.marker("acpi-major", UInt64(acpi.major))
    console.marker("acpi-minor", UInt64(acpi.minor))
  } else {
    console.marker("acpi-version-unavailable")
  }

  // Later steps of section 6.2, each through tarboot's own entry point, as
  // observations: what tarboot would find if it reached them. The chain
  // itself stops at the first refusal reported below.
  console.marker("display", firmware.display() == nil ? 0 : 1)

  // Step 3: the slot A boot-set object and its detached signature, loaded
  // into firmware loader pages by the production reader.
  let pairBytes: (UInt64, UInt64)? = withUnsafeMutableBytes(of: &pathStorage) { rawPaths in
    withUnsafeMutableBytes(of: &handleStorage) { handles in
      let paths = rawPaths.bindMemory(to: UInt16.self)
      let half = paths.count / 2
      guard
        let pair = readSelectedUEFIBootSetPair(
          firmware: firmware,
          selection: .slot(.a),
          archivePathScratch: UnsafeMutableBufferPointer(rebasing: paths[..<half]),
          signaturePathScratch: UnsafeMutableBufferPointer(rebasing: paths[half...]),
          handleScratch: handles)
      else { return nil }
      return (UInt64(pair.archiveBytes), UInt64(pair.signatureContents.count))
    }
  }
  if let pairBytes {
    console.marker("boot-set-bytes", pairBytes.0)
    console.marker("boot-signature-bytes", pairBytes.1)
  } else {
    console.marker("boot-set-unavailable")
  }

  // Step 6: the boot seed tarboot hands the kernel for KASLR and the CSPRNG.
  var seed = InlineArray<64, UInt8>(repeating: 0)
  let seeded = withUnsafeMutableBytes(of: &seed) { bytes in
    withUnsafeMutableBytes(of: &mapStorage) { scratch in
      firmware.readBootSeed(into: bytes, scratch: scratch)
    }
  }
  console.marker("boot-seed", seeded ? 1 : 0)

  // The first guard of `enterMeasuredKernelOnUEFI`.
  guard let mode, mode.meetsFirmwareMinimum, let tables, tables.rsdp != 0, let regionCount, regionCount > 0,
    let acpi, acpi.major > 6 || (acpi.major == 6 && acpi.minor >= 4)  // section 5.2: ACPI 6.4
  else {
    console.marker("firmware-admission-refused")
    return
  }
  console.marker("firmware-admission")
}
