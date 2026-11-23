// A complete signed Tessera native image for one machine: one executable
// page, an empty loader-record directory and the notes of an initial user
// process, laid out as IMAGE-WIRE.md orders them and signed with the probe's
// identity.
import TarwinLoader

/// The code of the image: the indirect-branch landing pad the machine's
/// profile requires at an entry, then a return.
func entryCode(_ machine: UInt16) -> [UInt8]? {
  switch machine {
  case ElfMachine.aarch64: return [0x5f, 0x24, 0x03, 0xd5, 0xc0, 0x03, 0x5f, 0xd6]
  case ElfMachine.x64: return [0xf3, 0x0f, 0x1e, 0xfa, 0xc3]
  case ElfMachine.rv64: return [0x17, 0x00, 0x00, 0x00, 0x67, 0x80, 0x00, 0x00]
  default: return nil
  }
}

/// Note 5 for the machine's baseline target: its name, its complete feature
/// closure and its scalable-vector mode.
func baselineTargetNote(_ machine: UInt16) -> [UInt8]? {
  let name: String
  let scale: UInt8
  switch machine {
  case ElfMachine.aarch64: (name, scale) = ("aarch64.base", 1)
  case ElfMachine.x64: (name, scale) = ("x64.v3", 2)
  case ElfMachine.rv64: (name, scale) = ("rv64.base", 0)
  default: return nil
  }
  var features = [UInt8](repeating: 0, count: baselineCPUFeatureSetByteCount(machine))
  guard features.withUnsafeMutableBytes({ writeBaselineCPUFeatureSet(machine, into: $0) })
      == features.count
  else { return nil }
  return [UInt8(name.utf8.count), 0] + Array(name.utf8) + features + [scale == 0 ? 0 : 1, scale]
}

private func little(_ value: UInt64, _ bytes: Int) -> [UInt8] {
  (0..<bytes).map { UInt8(truncatingIfNeeded: value >> (8 * UInt64($0))) }
}

private func note(_ kind: UInt32, _ descriptor: [UInt8]) -> [UInt8] {
  little(8, 4) + little(UInt64(descriptor.count), 4) + little(UInt64(kind), 4)
    + Array("Tessera\0".utf8) + descriptor
    + [UInt8](repeating: 0, count: (4 - descriptor.count % 4) % 4)
}

private func zeroCv() -> BlakeCv { BlakeCv(w0: 0, w1: 0, w2: 0, w3: 0, w4: 0, w5: 0, w6: 0, w7: 0) }

/// The signed image, or nil when the loader's own inspection does not accept
/// what was laid out.
func signedProbeImage(machine: UInt16, identity: ProbeIdentity) -> [UInt8]? {
  guard let code = entryCode(machine), let target = baselineTargetNote(machine) else { return nil }
  let codeAt = 0x4000
  let metadataAt = 0x8000

  // The loader-record directory: eight tables, none with a record but the
  // GPU table's entry count, which is zero.
  var directory = little(0x3144_4c54, 4) + little(1, 2) + little(8, 2) + little(148, 4)
    + little(0, 4)
  for table in 0..<8 {
    directory += little(table < 6 ? 144 : (table == 6 ? 144 : 148), 4)
    directory += little(table == 6 ? 4 : 0, 4) + little(table == 6 ? 1 : 0, 4) + little(0, 4)
  }
  directory += little(0, 4)

  let names = Array("\0.text\0.note.tessera\0.tirload\0.shstrtab\0".utf8)
  let chain = identity.chain
  let envelope = Array("TSG1".utf8) + little(UInt64(chain.count), 4) + chain
    + [UInt8](repeating: 0, count: 64 + 3309)
  let notes = note(1, [UInt8](repeating: 0, count: 32)) + note(3, Array("[]".utf8))
    // Built on train 26.11.1 with TIR 26.11.2, expiring with that train.
    + note(4, [26, 11, 1, 26, 11, 2, 26, 11, 1]) + note(5, target)
    // An initial user process.
    + note(7, [1, 0]) + note(2, envelope)

  let directoryAt = metadataAt
  let namesAt = directoryAt + directory.count
  let sectionsAt = (namesAt + names.count + 7) & ~7
  let notesAt = sectionsAt + 5 * 64

  var file = [UInt8](repeating: 0, count: notesAt + notes.count)
  func put(_ bytes: [UInt8], _ at: Int) { file.replaceSubrange(at..<at + bytes.count, with: bytes) }
  put([0x7f, 0x45, 0x4c, 0x46, 2, 1, 1], 0)
  put(little(3, 2) + little(UInt64(machine), 2) + little(1, 4) + little(UInt64(codeAt), 8)
    + little(64, 8) + little(UInt64(sectionsAt), 8) + little(0, 4) + little(64, 2)
    + little(56, 2) + little(2, 2) + little(64, 2) + little(5, 2) + little(4, 2), 16)
  func program(
    _ index: Int, _ kind: UInt64, _ flags: UInt64, _ offset: Int, _ address: Int, _ bytes: Int,
    _ alignment: UInt64
  ) {
    put(little(kind, 4) + little(flags, 4) + little(UInt64(offset), 8)
      + little(UInt64(address), 8) + little(UInt64(address), 8) + little(UInt64(bytes), 8)
      + little(UInt64(bytes), 8) + little(alignment, 8), 64 + index * 56)
  }
  program(0, 1, 5, codeAt, codeAt, code.count, imagePage(machine))
  program(1, 4, 4, notesAt, 0, notes.count, 4)
  put(code, codeAt)
  put(directory, directoryAt)
  put(names, namesAt)
  func section(
    _ index: Int, _ name: Int, _ kind: UInt64, _ flags: UInt64, _ address: Int, _ offset: Int,
    _ bytes: Int, _ alignment: UInt64
  ) {
    put(little(UInt64(name), 4) + little(kind, 4) + little(flags, 8)
      + little(UInt64(address), 8) + little(UInt64(offset), 8) + little(UInt64(bytes), 8)
      + little(0, 8) + little(alignment, 8) + little(0, 8), sectionsAt + index * 64)
  }
  section(1, 1, 1, 6, codeAt, codeAt, code.count, 16)
  section(2, 7, 7, 0, 0, notesAt, notes.count, 4)
  section(3, 21, 1, 0, 0, directoryAt, directory.count, 8)
  section(4, 30, 3, 0, 0, namesAt, names.count, 1)
  put(notes, notesAt)

  // The build identifier covers the laid-out image; the signatures cover the
  // message that binds it to the train, target and entitlement notes.
  var scratch = [BlakeCv](repeating: zeroCv(), count: 54)
  func inspected() -> InspectedImage? {
    file.withUnsafeBytes {
      inspectELF(
        $0, target: machine, addressLimit: UInt64.max, finalized: false, requiresEntry: true,
        requiresLoaderRecords: true)
    }
  }
  guard let image = inspected(), let identifier = image.notes.buildID,
    let root = file.withUnsafeBytes({ bytes in
      scratch.withUnsafeMutableBufferPointer { nativeSigningID(bytes, image: image, scratch: $0) }
    })
  else { return nil }
  put([root.w0, root.w1, root.w2, root.w3, root.w4, root.w5, root.w6, root.w7]
    .flatMap { little(UInt64($0), 4) }, identifier.lowerBound)
  guard let signed = inspected(), let signature = signed.notes.signature,
    let bytes = file.withUnsafeBytes({ nativeSigningMessageByteCount($0, notes: signed.notes) })
  else { return nil }
  var message = [UInt8](repeating: 0, count: bytes)
  guard file.withUnsafeBytes({ image in
      message.withUnsafeMutableBytes { nativeSigningMessage(image, notes: signed.notes, into: $0) }
    }) == bytes
  else { return nil }
  put(identity.ed25519.sign(message) + identity.mldsa65.sign(message),
    signature.upperBound - (64 + 3309))
  return file
}
