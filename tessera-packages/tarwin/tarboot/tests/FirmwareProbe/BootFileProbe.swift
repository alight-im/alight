import KCore
import Tarboot

// The firmware diagnostic uses tarboot's own no-allocation archive digest and
// ELF preflight. It deliberately does not link the hosted kernel loader: the
// boot-loader half of section 7 must be the code that can exist before the
// kernel loader and its runtime are available.
private struct PinnedArchiveBytes: ByteSource {
  let bytes: UnsafeRawBufferPointer

  func byteCount() -> UInt64 { UInt64(bytes.count) }

  func byteAt(_ offset: UInt64) -> UInt8 {
    precondition(offset < UInt64(bytes.count))
    return bytes[Int(offset)]
  }
}

private enum RawMemberInspection {
  case invalidArchive
  case notFound
  case compressed
  case digestMismatch
  case intact(Range<Int>)
}

nonisolated(unsafe) private var digest = BootBlake3Scratch()

private func inspectRawMember(
  _ archive: UnsafeRawBufferPointer, path: UnsafeRawBufferPointer,
  scratch: inout BootBlake3Scratch
) -> RawMemberInspection {
  let source = PinnedArchiveBytes(bytes: archive)
  let member = findBootMember(source, name: PinnedArchiveBytes(bytes: path))
  guard member.validArchive else { return .invalidArchive }
  guard member.found else { return .notFound }
  guard member.compression == 0 else { return .compressed }
  guard member.offset <= UInt64(archive.count), member.size <= UInt64(archive.count) - member.offset,
    member.digestAt <= UInt64(archive.count), UInt64(32) <= UInt64(archive.count) - member.digestAt,
    member.size > 0, member.size <= UInt64(Int.max)
  else { return .invalidArchive }
  let lower = Int(member.offset)
  let upper = lower + Int(member.size)
  let digestAt = Int(member.digestAt)
  let expected = UnsafeRawBufferPointer(rebasing: archive[digestAt..<(digestAt + 32)])
  guard bootMemberDigestMatches(
    source, offset: member.offset, length: member.size,
    expected: expected, scratch: &scratch)
  else { return .digestMismatch }
  return .intact(lower..<upper)
}

private func inspectBootKernelMember(
  _ archive: UnsafeRawBufferPointer, path: UnsafeRawBufferPointer,
  target: UInt16, addressLimit: UInt64, scratch: inout BootBlake3Scratch
) -> (member: Range<Int>, image: InspectedImage)? {
  guard case .intact(let extent) = inspectRawMember(archive, path: path, scratch: &scratch)
  else { return nil }
  let bytes = UnsafeRawBufferPointer(rebasing: archive[extent])
  guard let image = inspectELF(
    bytes, target: target, addressLimit: addressLimit,
    finalized: false, requiresEntry: true)
  else { return nil }
  return (extent, image)
}

func exerciseFile(
  _ boot: inout FirmwareBootServices, system: UnsafeRawPointer, console: UnsafeRawPointer,
  output: Output, into out: UnsafeMutableRawBufferPointer
) -> Int? {
  let filename: StaticString = "\\BOOT.TIR"
  var path = InlineArray<10, UInt16>(repeating: 0)
  for i in 0..<filename.utf8CodeUnitCount { path[i] = UInt16(filename.utf8Start[i]) }
  return withUnsafeBytes(of: &path) { names in
    let path = names.bindMemory(to: UInt16.self)
    guard
      boot.readBootFile(path: path, into: UnsafeMutableRawBufferPointer(rebasing: out[..<1]))
        == nil,
      let size = boot.readBootFile(path: path, into: out)
    else { return nil }
    let bytes = UnsafeRawBufferPointer(rebasing: UnsafeRawBufferPointer(out)[..<size])
    let member: StaticString = "kernel"
    let name = UnsafeRawBufferPointer(start: member.utf8Start, count: member.utf8CodeUnitCount)
    #if arch(arm64)
      let target: UInt16 = 183
    #elseif arch(x86_64)
      let target: UInt16 = 62
    #elseif arch(riscv64)
      let target: UInt16 = 243
    #endif
    #if TARBOOT_TEST_STAGE0
      func memberRange(_ key: StaticString) -> Range<Int>? {
        let path = UnsafeRawBufferPointer(start: key.utf8Start, count: key.utf8CodeUnitCount)
        if case .intact(let range) = inspectRawMember(bytes, path: path, scratch: &digest) {
          return range
        }
        return nil
      }
      guard let kernelRange = memberRange("kernel"), let configRange = memberRange("boot.json"),
        !kernelRange.overlaps(configRange)
      else { return nil }
      let kernel = UnsafeRawBufferPointer(rebasing: bytes[kernelRange])
      let config = UnsafeRawBufferPointer(rebasing: bytes[configRange])
      guard let parsed = DebugBootConfig(config), parsed.slot == 0, parsed.securityVersion == 1
      else { return nil }
      #if !TARBOOT_TEST_SIGNED
      // The stage-0 fixture is intentionally unsigned. Validate its debug
      // unsigned build ID and kernel-profile note as artifact evidence, then
      // require signed-image preflight to reject it before any mapping or
      // entry decision; the unsigned bytes are never a launch candidate.
      guard
        let artifact = inspectUnsignedELF(
          kernel, target: target, addressLimit: 1 << 30,
          finalized: false, requiresEntry: true, requiresLoaderRecords: true,
          scratch: &digest),
        let profile = artifact.notes.profile, profile.count == 2,
        kernel[profile.lowerBound] == 3, kernel[profile.lowerBound + 1] == 4,
        inspectELF(
          kernel, target: target, addressLimit: 1 << 30,
          finalized: false, requiresEntry: true, requiresLoaderRecords: true) == nil
      else { return nil }
      writeDiagnostic("TARWIN-STAGE0-UNSIGNED-NOT-LAUNCHABLE\r\n", console: console, output: output)
      #endif
    #else
      guard let inspected = inspectBootKernelMember(
        bytes, path: name, target: target,
        addressLimit: 0x10000, scratch: &digest)
      else { return nil }
      #if arch(arm64)
        let expectedMember = 24..<16580
        let expectedBuildID = 16404..<16436
      #else
        let expectedMember = 24..<4292
        let expectedBuildID = 4116..<4148
      #endif
      guard inspected.member == expectedMember && inspected.image.entry == 0x4100
        && inspected.image.notes.buildID == expectedBuildID
      else { return nil }
      let json: StaticString = #"{"flags":[],"slot":"A"}"#
      let config = UnsafeRawBufferPointer(start: json.utf8Start, count: json.utf8CodeUnitCount)
    #endif
    #if TARBOOT_TEST_TPM
      guard
        exerciseMeasurements(
          &boot, archive: bytes, config: config, system: system, console: console, output: output)
      else { return nil }
    #endif
    return size
  }
}
