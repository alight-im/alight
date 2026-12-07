import TarwinImage
import TarwinLoader

// Independent validation of the process-entry and LibTessera system-call
// shapes that generic ELF structure cannot express. These are not new image
// policy decisions: section 11.2 fixes the `_tarwin_process_start` tagged
// landing pad and section 10.1 makes LibTessera's executable system-call
// interval singular. Verification proves both before an artifact is reported
// as boot-set or reproduction evidence, rather than leaving the discovery to
// process creation after installation.

/// Whether the ELF entry of one app or system executable is exactly the startup
/// ABI's `_tarwin_process_start` landing pad.
///
/// The check uses the immutable artifact's own program headers, so it does
/// not assume file offsets and image RVAs are numerically equal. It is
/// structural evidence only: initializer completion, final protections and
/// the bootstrap-channel handoff remain loader/process responsibilities.
func validNativeProcessExecutableEntry(
  _ bytes: UnsafeRawBufferPointer, architecture: KernelImageArchitecture
) -> Bool {
  guard let elf = NativeImageELFLayout(bytes), bytes.count >= 64 else { return false }
  let entry = NativeImageELFLayout.u64(bytes, 24)
  return validNativeTypedLocalEntry(
    bytes, architecture: architecture, programsAt: elf.programsAt,
    programCount: elf.programCount, entry: entry, tag: TarwinProcessEntry.typeTag)
}

/// The zero-based memory interval of the singular executable segment that
/// becomes LibTessera's system-call interval after placement.
///
/// Section 10.1 admits one interval per process, and the loader's production
/// registration rule requires the trusted LibTessera image to have exactly
/// one executable PT_LOAD whose memory extent lies inside the image
/// reservation. Artifact verification cannot know the final load bias, but
/// it can and must prove the zero-based interval exists uniquely before a
/// boot-set member is accepted as LibTessera evidence.
func libTesseraSystemCallImageInterval(
  _ bytes: UnsafeRawBufferPointer, architecture: KernelImageArchitecture
) -> Range<UInt64>? {
  guard let elf = NativeImageELFLayout(bytes) else { return nil }
  var result: Range<UInt64>?
  var imageEnd: UInt64 = 0
  for index in 0..<elf.programCount {
    let header = elf.programHeaderAt(index)
    guard NativeImageELFLayout.u32(bytes, header) == 1 else { continue }
    let virtualAddress = NativeImageELFLayout.u64(bytes, header + 16)
    let memoryBytes = NativeImageELFLayout.u64(bytes, header + 40)
    guard memoryBytes <= UInt64.max - virtualAddress else { return nil }
    imageEnd = max(imageEnd, virtualAddress + memoryBytes)
    guard NativeImageELFLayout.u32(bytes, header + 4) & 1 != 0 else { continue }
    // Match the production registration consumer exactly: its singular test
    // is ELF executability after the general artifact inspection has already
    // admitted the protection flags. Inventing a narrower read-execute rule
    // here would make verification disagree with the process loader.
    guard result == nil, memoryBytes != 0 else { return nil }
    result = virtualAddress..<(virtualAddress + memoryBytes)
  }
  guard let result, imageEnd != 0 else { return nil }
  let page = architecture.pageBytes
  guard imageEnd <= UInt64.max - (page - 1) else { return nil }
  let reservationEnd = (imageEnd + page - 1) & ~(page - 1)
  guard result.upperBound <= reservationEnd else { return nil }
  return result
}
