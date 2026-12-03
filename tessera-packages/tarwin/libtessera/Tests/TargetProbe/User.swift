// Process half of the LibTessera target probe: unprivileged code whose only
// way into the kernel is `LibTessera<NativeHardwareGate>`, the library value
// a native Tarwin program holds. Every step calls a typed LibTessera method
// and checks what the method returned or threw. The verdict goes into the
// image header and the process ends by issuing the system-call instruction
// from outside LibTessera's code, which the kernel must not answer.
import LibTesseraNative
import LibTesseraTarwin
import TarwinABI

@_extern(c, "outside_call") func outsideCallStub(_ number: UInt64, _ argument: UInt64)
@_extern(c, "user_report") func report(_ verdict: UInt64)

/// A failed check leaves its number as the verdict and ends the process the
/// same way a pass does, so the kernel reports which check it was.
func stop(_ check: UInt64) -> Never {
  report(check)
  outsideCallStub(TarwinCall.handleClose, 0)
  while true {}
}

/// Whether the kernel refuses to log sixteen bytes at `address`.
func logIsRefused(_ kernel: inout LibTessera<NativeHardwareGate>, _ address: UInt64) -> Bool {
  let foreign = UnsafeRawBufferPointer(
    start: UnsafeRawPointer(bitPattern: UInt(address)), count: 16)
  do throws(TesseraError) {
    try kernel.logWrite(
      .fault, subsystem: Script.bytes(Script.subsystem), category: Script.bytes(Script.category),
      message: foreign)
    return false
  } catch {
    return error.code == .invalidArgument
  }
}

let passVerdict: UInt64 = 0x5441_5257_494e_4f4b

@_cdecl("user_main")
public func userMain(_ first: UInt64, _ kernelAddress: UInt64, _ unmappedAddress: UInt64) -> Never {
  var kernel = LibTessera(gate: NativeHardwareGate())
  let original = Handle(raw: first)

  // 1. Handle.info fills a record on this process's stack; the object is the
  // one the kernel installed.
  guard let info = try? kernel.handleInfo(original), info.type == .job, info.objectId != 0 else {
    stop(1)
  }

  // 2. A duplicate with the same rights is a second name for that object.
  guard let duplicate = try? kernel.handleDuplicate(original, rights: .same),
    duplicate != original, duplicate.isValid,
    let duplicateInfo = try? kernel.handleInfo(duplicate), duplicateInfo == info
  else { stop(2) }

  // 3. Replace reduces the rights and kills the old name.
  let reduced = Rights(rawValue: Rights.inspect.rawValue | Rights.duplicate.rawValue)
  guard let replaced = try? kernel.handleReplace(duplicate, rights: reduced),
    let replacedInfo = try? kernel.handleInfo(replaced), replacedInfo.rights == reduced,
    replacedInfo.objectId == info.objectId
  else { stop(3) }
  do throws(TesseraError) {
    _ = try kernel.handleInfo(duplicate)
    stop(4)
  } catch {
    guard error.code == .invalidHandle else { stop(4) }
  }
  // Rights cannot grow back through a duplicate.
  do throws(TesseraError) {
    _ = try kernel.handleDuplicate(replaced, rights: info.rights)
    stop(5)
  } catch {
    guard error.code != .ok else { stop(5) }
  }

  // 4. Version information decodes to what the kernel published.
  guard let version = try? kernel.versionInfo(), version.osCalVer == Published.osCalVer,
    version.libTesseraAbi == Published.libTesseraAbi, version.buildId == Published.buildId
  else { stop(6) }
  // A buffer too small for the record is refused with the size it needs.
  var small: UInt64 = 0
  var needed: UInt64 = 0
  var refused = false
  withUnsafeMutableBytes(of: &small) { bytes in
    do throws(TesseraError) {
      _ = try kernel.systemInfo(.version, out: bytes)
    } catch {
      refused = error.code == .bufferTooSmall
      needed = error.detail
    }
  }
  guard refused, needed >= UInt64(VersionInfo.byteCount) else { stop(7) }

  // 5. The clock moves forward by the kernel's tick between two reads, and a
  // clock this kernel does not have is an error rather than a time.
  guard let t0 = try? kernel.timeRead(.monotonic), let t1 = try? kernel.timeRead(.monotonic),
    t1 == t0 + Published.tick, let boot = try? kernel.timeRead(.boottime),
    boot == t1 + Published.tick
  else { stop(8) }
  if (try? kernel.timeRead(.realtime)) != nil { stop(9) }

  // 6. Log.write has seven words: more than six, so LibTessera passes them
  // in the argument block the kernel copies from this process.
  guard let shortLevel = LogLevel(rawValue: Script.shortLevel),
    let longLevel = LogLevel(rawValue: Script.longLevel)
  else { stop(10) }
  do throws(TesseraError) {
    try kernel.logWrite(
      shortLevel, subsystem: Script.bytes(Script.subsystem), category: Script.bytes(Script.category),
      message: Script.bytes(Script.shortMessage))
    try kernel.logWrite(
      longLevel, subsystem: Script.bytes(Script.subsystem), category: Script.bytes(Script.category),
      message: Script.bytes(Script.longMessage))
  } catch { stop(10) }
  // Text the process cannot read is not something it can log: the kernel's
  // memory and an unmapped address are both refused.
  for address in [kernelAddress, unmappedAddress] as InlineArray<2, UInt64> {
    guard logIsRefused(&kernel, address) else { stop(11) }
  }

  // 7. Close-many takes its names from this process's memory; afterwards
  // every name is dead.
  var names = (replaced, original)
  var closed = false
  withUnsafeMutableBytes(of: &names) { bytes in
    closed = (try? kernel.handleCloseMany(UnsafeBufferPointer(bytes.bindMemory(to: Handle.self))))
      != nil
  }
  guard closed else { stop(12) }
  do throws(TesseraError) {
    try kernel.handleClose(original)
    stop(13)
  } catch {
    guard error.code == .invalidHandle else { stop(13) }
  }

  // 8. The same instruction outside LibTessera's code ends the process.
  report(passVerdict)
  outsideCallStub(TarwinCall.handleClose, 0)
  while true {}
}
