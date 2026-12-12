import TarwinSyscall
import Testing

@testable import TarwinProbe

func probeHardening(for architecture: ProbeArchitecture) -> UInt64 {
  ProbeHardeningPolicy.minimumWord(for: architecture)
}

private func put16(_ bytes: inout [UInt8], _ at: Int, _ value: UInt64) {
  bytes[at] = UInt8(value & 255)
  bytes[at + 1] = UInt8((value >> 8) & 255)
}

private func put32(_ bytes: inout [UInt8], _ at: Int, _ value: UInt64) {
  for i in 0..<4 { bytes[at + i] = UInt8((value >> (UInt64(i) * 8)) & 255) }
}

private func put64(_ bytes: inout [UInt8], _ at: Int, _ value: UInt64) {
  for i in 0..<8 { bytes[at + i] = UInt8((value >> (UInt64(i) * 8)) & 255) }
}

private func section(
  _ bytes: inout [UInt8], _ index: Int, name: UInt64, type: UInt64, flags: UInt64,
  address: UInt64, offset: UInt64, size: UInt64, alignment: UInt64
) {
  let at = 0x1058 + index * 64
  put32(&bytes, at, name)
  put32(&bytes, at + 4, type)
  put64(&bytes, at + 8, flags)
  put64(&bytes, at + 16, address)
  put64(&bytes, at + 24, offset)
  put64(&bytes, at + 32, size)
  put64(&bytes, at + 48, alignment)
}

func makeProbeELF(
  architecture: ProbeArchitecture = .aarch64, hook: ProbeHook = .tracepoint
) -> [UInt8] {
  var bytes = [UInt8](repeating: 0, count: 0x1158)
  bytes[0] = 0x7f
  bytes[1] = 69
  bytes[2] = 76
  bytes[3] = 70
  bytes[4] = 2
  bytes[5] = 1
  bytes[6] = 1
  put16(&bytes, 16, 3)
  put16(&bytes, 18, architecture == .aarch64 ? 183 : architecture == .x64 ? 62 : 243)
  put32(&bytes, 20, 1)
  put64(&bytes, 24, 0x1000)
  put64(&bytes, 32, 0x40)
  put64(&bytes, 40, 0x1058)
  put16(&bytes, 52, 64)
  put16(&bytes, 54, 56)
  put16(&bytes, 56, 1)
  put16(&bytes, 58, 64)
  put16(&bytes, 60, 4)
  put16(&bytes, 62, 3)

  // One RX load containing the text and the entry point.
  put32(&bytes, 0x40, 1)
  put32(&bytes, 0x44, 5)
  put64(&bytes, 0x48, 0x1000)
  put64(&bytes, 0x50, 0x1000)
  put64(&bytes, 0x60, 0x10)
  put64(&bytes, 0x68, 0x10)
  put64(&bytes, 0x70, 0x1000)

  // Entries at offsets zero and eight both begin with the target architecture's
  // forward-edge landing pad, so tests can exercise nonzero in-code entries.
  let pad: [UInt8]
  switch architecture {
  case .x64: pad = [0xf3, 0x0f, 0x1e, 0xfa]
  case .aarch64: pad = [0x5f, 0x24, 0x03, 0xd5]
  case .rv64: pad = [0x17, 0, 0, 0]
  }
  for entry in [0, 8] {
    for i in pad.indices { bytes[0x1000 + entry + i] = pad[i] }
  }
  let encoded = encodeProbeManifest(
    hook: hook, hookIdentifier: 44, architecture: architecture,
    train: ProbeTrainVersion(year: 26, month: 11, week: 1), hardening: probeHardening(for: architecture),
    worstCaseCost: 19, mapCount: 0, map: { _ in nil },
    write: { at, byte in
      bytes[0x1010 + Int(at)] = byte
      return true
    })
  if !encoded { Issue.record("fixture manifest did not encode") }

  let strings: [UInt8] = [
    0, 46, 116, 101, 120, 116, 0,
    46, 116, 97, 114, 119, 105, 110, 46, 112, 114, 111, 98, 101, 0,
    46, 115, 104, 115, 116, 114, 116, 97, 98, 0,
  ]
  for i in strings.indices { bytes[0x1038 + i] = strings[i] }

  section(
    &bytes, 1, name: 1, type: 1, flags: 6, address: 0x1000, offset: 0x1000,
    size: 0x10, alignment: 16)
  section(
    &bytes, 2, name: 7, type: 1, flags: 0, address: 0, offset: 0x1010,
    size: ProbeManifestLayout.headerBytes, alignment: 8)
  section(
    &bytes, 3, name: 21, type: 3, flags: 0, address: 0, offset: 0x1038,
    size: UInt64(strings.count), alignment: 1)
  return bytes
}

private func parse(_ bytes: [UInt8], architecture: ProbeArchitecture = .aarch64) -> ProbeImageLayout? {
  return parseProbeELFImage(length: UInt64(bytes.count), architecture: architecture) {
    bytes[Int($0)]
  }
}

@Test func probeELFImageLocatesImmutableManifestAndExecutableEntry() {
  for architecture: ProbeArchitecture in [.aarch64, .x64, .rv64] {
    let bytes = makeProbeELF(architecture: architecture)
    guard let image = parse(bytes, architecture: architecture) else {
      Issue.record("valid \(architecture) probe image rejected")
      continue
    }
    #expect(image.entry == 0x1000)
    #expect(image.executableBytes == 0x10)
    #expect(image.manifestOffset == 0x1010)
    #expect(image.manifestLength == ProbeManifestLayout.headerBytes)

    let manifest = parseProbeImageManifest(
      length: UInt64(bytes.count), architecture: architecture, hardening: probeHardening(for: architecture),
      train: ProbeTrainVersion(year: 26, month: 11, week: 1)) { bytes[Int($0)] }
    #expect(manifest?.hook == .tracepoint)
    #expect(manifest?.hookIdentifier == 44)
    #expect(manifest?.worstCaseCost == 19)

    let signedTrain = probeSignedImageTrain(length: UInt64(bytes.count)) { bytes[Int($0)] }
    #expect(signedTrain?.architecture == architecture)
    #expect(signedTrain?.train == ProbeTrainVersion(year: 26, month: 11, week: 1))
  }
}

@Test func signedImageTrainExtractionRequiresTheWholeCanonicalManifest() {
  let bytes = makeProbeELF(architecture: .x64)
  #expect(probeSignedImageTrain(length: UInt64(bytes.count)) { bytes[Int($0)] } != nil)

  // The train fact is extracted only from the complete canonical manifest,
  // never from the three bytes alone. Corrupting the hardening word therefore
  // makes the fact unavailable even though the train bytes still read as the
  // fixture train.
  var hardeningDamaged = bytes
  hardeningDamaged[0x1010 + 12] = 0xff
  #expect(probeSignedImageTrain(length: UInt64(hardeningDamaged.count)) {
    hardeningDamaged[Int($0)]
  } == nil)

  var malformed = bytes
  malformed[0x1010] = 0
  #expect(probeSignedImageTrain(length: UInt64(malformed.count)) { malformed[Int($0)] } == nil)

  var unknownTarget = bytes
  put16(&unknownTarget, 18, 1)
  #expect(probeSignedImageTrain(length: UInt64(unknownTarget.count)) { unknownTarget[Int($0)] } == nil)
}

@Test func probeELFImageRejectsWrongContainerTargetAndEntryOutsideCode() {
  var bytes = makeProbeELF()
  bytes[4] = 1
  #expect(parse(bytes) == nil)

  bytes = makeProbeELF()
  bytes[5] = 2
  #expect(parse(bytes) == nil)

  bytes = makeProbeELF()
  put16(&bytes, 16, 2)
  #expect(parse(bytes) == nil)

  bytes = makeProbeELF()
  put16(&bytes, 18, 62)
  #expect(parse(bytes) == nil)

  bytes = makeProbeELF()
  bytes[9] = 1
  #expect(parse(bytes) == nil)

  bytes = makeProbeELF()
  put64(&bytes, 24, 0)
  #expect(parse(bytes) == nil)

  bytes = makeProbeELF()
  put64(&bytes, 24, 0x2000)
  #expect(parse(bytes) == nil)

  bytes = makeProbeELF()
  bytes[0x1000] = 0x90
  #expect(parse(bytes) == nil)

  bytes = makeProbeELF()
  put64(&bytes, 24, 0x1008)
  #expect(parse(bytes) != nil)

  // An in-code entry still needs the complete architecture landing pad. A
  // one-byte tail is file-backed but cannot contain the pad, and fixed-width
  // targets do not accept an otherwise correct pad at an unaligned byte.
  bytes = makeProbeELF()
  put64(&bytes, 24, 0x100f)
  #expect(parse(bytes) == nil)

  bytes = makeProbeELF()
  bytes[0x1009] = 0x5f
  bytes[0x100a] = 0x24
  bytes[0x100b] = 0x03
  bytes[0x100c] = 0xd5
  put64(&bytes, 24, 0x1009)
  #expect(parse(bytes) == nil)

  // The last byte of executable memory is supplied by the file. An entry in
  // zero-filled memory past file bytes is not executable probe code.
  bytes = makeProbeELF()
  put64(&bytes, 0x68, 0x20)
  put64(&bytes, 24, 0x1010)
  #expect(parse(bytes) == nil)
}

@Test func probeELFImageRejectsDynamicAndWritableMemory() {
  var bytes = makeProbeELF()
  put32(&bytes, 0x44, 7)
  #expect(parse(bytes) == nil)

  // Writable image memory is not a declared probe map even when it is not
  // executable. Add a second R+W load beside the valid RX load: attachment
  // must reject the artifact rather than give probe code hidden mutable
  // kernel state.
  bytes = makeProbeELF()
  put16(&bytes, 56, 2)
  put32(&bytes, 0x78, 1)
  put32(&bytes, 0x7c, 6)
  put64(&bytes, 0x80, 0x1000)
  put64(&bytes, 0x88, 0x2000)
  put64(&bytes, 0x98, 4)
  put64(&bytes, 0xa0, 4)
  put64(&bytes, 0xa8, 1)
  #expect(parse(bytes) == nil)

  bytes = makeProbeELF()
  put32(&bytes, 0x40, 2)
  #expect(parse(bytes) == nil)

  bytes = makeProbeELF()
  put32(&bytes, 0x40, 3)
  #expect(parse(bytes) == nil)

  bytes = makeProbeELF()
  section(
    &bytes, 1, name: 1, type: 1, flags: 7, address: 0x1000, offset: 0x100,
    size: 0x10, alignment: 16)
  #expect(parse(bytes) == nil)

  // Canonical section evidence may not describe writable probe-image state
  // either, including an allocated non-executable data section.
  bytes = makeProbeELF()
  bytes.append(contentsOf: [UInt8](repeating: 0, count: 64))
  put16(&bytes, 60, 5)
  section(
    &bytes, 4, name: 1, type: 1, flags: 3, address: 0x2000, offset: 0x1000,
    size: 4, alignment: 8)
  #expect(parse(bytes) == nil)

  bytes = makeProbeELF()
  put16(&bytes, 56, 0)
  #expect(parse(bytes) == nil)
}

@Test func probeELFImageRequiresExactlyOneBoundedManifestSection() {
  var bytes = makeProbeELF()
  put32(&bytes, 0x1058 + 2 * 64, 0)
  #expect(parse(bytes) == nil)

  bytes = makeProbeELF()
  bytes.append(contentsOf: [UInt8](repeating: 0, count: 64))
  put16(&bytes, 60, 5)
  section(
    &bytes, 4, name: 7, type: 1, flags: 0, address: 0, offset: 0x1010,
    size: ProbeManifestLayout.headerBytes, alignment: 1)
  #expect(parse(bytes) == nil)

  bytes = makeProbeELF()
  section(
    &bytes, 2, name: 7, type: 8, flags: 0, address: 0, offset: 0x1010,
    size: ProbeManifestLayout.headerBytes, alignment: 1)
  #expect(parse(bytes) == nil)

  bytes = makeProbeELF()
  section(
    &bytes, 2, name: 7, type: 1, flags: 0, address: 0, offset: UInt64(bytes.count) - 8,
    size: ProbeManifestLayout.headerBytes, alignment: 1)
  #expect(parse(bytes) == nil)

  bytes = makeProbeELF()
  bytes[0x1010] = 0
  #expect(parse(bytes) != nil)
  #expect(
    parseProbeImageManifest(
      length: UInt64(bytes.count), architecture: .aarch64, hardening: probeHardening(for: .aarch64),
      train: ProbeTrainVersion(year: 26, month: 11, week: 1)) { bytes[Int($0)] } == nil)
}

@Test func completeImageAttachValidatesContainerAndManifestBeforeCryptographicPin() {
  let bytes = makeProbeELF()
  var attachment = ProbeAttachment()
  var verifies = 0
  let attached = attachSignedProbeImageAfterAuthority(
    TarwinCall.probeAttach, &attachment, true,
    module: 8, hookToken: 44, hook: .tracepoint,
    imageLength: UInt64(bytes.count), imageRead: { bytes[Int($0)] },
    architecture: .aarch64, hardening: probeHardening(for: .aarch64),
    train: ProbeTrainVersion(year: 26, month: 11, week: 1),
    cpus: 1, byteQuota: 0,
    attachmentMap: { _ in nil },
    pinMap: { _ in 1 }, unpinMap: { _ in },
    verifyAndPin: { module, hook in
      verifies += 1
      return module == 8 && hook == 44 ? 55 : 0
    },
    publish: { _, _ in true }, unpin: { _ in })
  #expect(attached && verifies == 1)
  #expect(attachment.image == 55 && attachment.verifiedCost == 19)

  var malformed = bytes
  malformed[9] = 1
  var rejected = ProbeAttachment()
  verifies = 0
  let malformedAttached = attachSignedProbeImageAfterAuthority(
    TarwinCall.probeAttach, &rejected, true,
    module: 8, hookToken: 44, hook: .tracepoint,
    imageLength: UInt64(malformed.count), imageRead: { malformed[Int($0)] },
    architecture: .aarch64, hardening: probeHardening(for: .aarch64),
    train: ProbeTrainVersion(year: 26, month: 11, week: 1),
    cpus: 1, byteQuota: 0,
    attachmentMap: { _ in nil },
    pinMap: { _ in 1 }, unpinMap: { _ in },
    verifyAndPin: { _, _ in
      verifies += 1
      return 55
    },
    publish: { _, _ in true }, unpin: { _ in })
  #expect(!malformedAttached && verifies == 0 && rejected.image == 0)

  var wrongManifest = bytes
  wrongManifest[0x1010 + 20] = 0
  verifies = 0
  let wrongAttached = attachSignedProbeImageAfterAuthority(
    TarwinCall.probeAttach, &rejected, true,
    module: 8, hookToken: 44, hook: .tracepoint,
    imageLength: UInt64(wrongManifest.count), imageRead: { wrongManifest[Int($0)] },
    architecture: .aarch64, hardening: probeHardening(for: .aarch64),
    train: ProbeTrainVersion(year: 26, month: 11, week: 1),
    cpus: 1, byteQuota: 0,
    attachmentMap: { _ in nil },
    pinMap: { _ in 1 }, unpinMap: { _ in },
    verifyAndPin: { _, _ in
      verifies += 1
      return 55
    },
    publish: { _, _ in true }, unpin: { _ in })
  #expect(!wrongAttached && verifies == 0)
}

@Test func probeELFImageRejectsMalformedTablesWithoutReadingOutsideTheImage() {
  var bytes = makeProbeELF()
  put64(&bytes, 32, UInt64(bytes.count) - 8)
  #expect(parse(bytes) == nil)

  bytes = makeProbeELF()
  put64(&bytes, 40, UInt64(bytes.count) - 8)
  #expect(parse(bytes) == nil)

  bytes = makeProbeELF()
  put16(&bytes, 62, 4)
  #expect(parse(bytes) == nil)

  bytes = makeProbeELF()
  section(
    &bytes, 3, name: 21, type: 3, flags: 0, address: 0, offset: UInt64(bytes.count) - 4,
    size: 31, alignment: 1)
  #expect(parse(bytes) == nil)

  bytes = makeProbeELF()
  put64(&bytes, 0x68, 8)
  #expect(parse(bytes) == nil)

  bytes = makeProbeELF()
  put64(&bytes, 0x70, 3)
  #expect(parse(bytes) == nil)

  // A program or section table may not overlap the fixed ELF header or the
  // other table even when its total extent remains inside the image.
  bytes = makeProbeELF()
  put64(&bytes, 32, 0x20)
  #expect(parse(bytes) == nil)

  bytes = makeProbeELF()
  put64(&bytes, 40, 0x48)
  #expect(parse(bytes) == nil)

  // ELF processor/ABI flags are unexamined target metadata; the canonical
  // manifest hardening word is the only authority for those facts.
  bytes = makeProbeELF()
  put32(&bytes, 48, 1)
  #expect(parse(bytes) == nil)

  // Canonical signed padding and trailing bytes are part of the artifact
  // contract: they cannot carry a second unexamined meaning.
  bytes = makeProbeELF()
  bytes[0x80] = 1
  #expect(parse(bytes) == nil)

  bytes = makeProbeELF()
  bytes[0x1057] = 1
  #expect(parse(bytes) == nil)

  bytes = makeProbeELF()
  bytes.append(0)
  #expect(parse(bytes) == nil)

  // The ELF physical-address field is not a second loader contract for a
  // kernel probe and must remain zero.
  bytes = makeProbeELF()
  put64(&bytes, 0x58, 0x1000)
  #expect(parse(bytes) == nil)

  // Load placement is canonical: the probe text is the file-backed RX load at
  // 0x1000, not an arbitrary congruent ELF segment.
  bytes = makeProbeELF()
  put64(&bytes, 0x48, 0x100)
  #expect(parse(bytes) == nil)
}
