// A complete signed Tessera native image for one machine, laid out as
// IMAGE-WIRE.md orders it and signed with the probe's identity: one
// executable page, one writable data page fragment whose slots, TLS offset,
// feature byte and dispatch data field the loader binds, the loader-record
// directory describing those bindings, a small PT_TLS template, two ordered
// native initializers and the notes of an initial user process.
import TarwinLoader

/// The code of the image: the indirect-branch landing pad the machine's
/// profile requires at the entry, then three typed local function entries.
/// Two authenticate relocation slots; the first and third are a dispatch
/// set's fallback and preferred candidates. A process executable places its
/// startup entry at 0x10 so the fixed startup type evidence before it lies
/// inside the executable segment; a library has no startup entry and keeps
/// the compact layout.
func entryCode(_ machine: UInt16, processEntry: Bool = false) -> [UInt8]? {
  let startupAt = processEntry ? 0x10 : 0
  let firstTarget = processEntry ? 0x20 : 0x10
  let secondTarget = processEntry ? 0x30 : 0x20
  let thirdTarget = processEntry ? 0x40 : 0x30
  var code = [UInt8](repeating: 0, count: processEntry ? 0x50 : 0x40)
  func write(_ bytes: [UInt8], _ at: Int) {
    for index in 0..<bytes.count { code[at + index] = bytes[index] }
  }
  let firstTag: UInt32 = 0xd441_5060
  let secondTag: UInt32 = 0xd8d1_d4c7
  switch machine {
  case ElfMachine.aarch64:
    write([0x5f, 0x24, 0x03, 0xd5, 0xc0, 0x03, 0x5f, 0xd6], startupAt)
    for (target, tag) in [(firstTarget, firstTag), (secondTarget, secondTag), (thirdTarget, firstTag)] {
      write(little(UInt64(tag), 4), target - 4)
      write([0x5f, 0x24, 0x03, 0xd5, 0xc0, 0x03, 0x5f, 0xd6], target)
    }
  case ElfMachine.x64:
    write([0xf3, 0x0f, 0x1e, 0xfa, 0xc3], startupAt)
    for (target, tag) in [(firstTarget, firstTag), (secondTarget, secondTag), (thirdTarget, firstTag)] {
      code[target - 5] = 0xb8
      write(little(UInt64(tag), 4), target - 4)
      write([0xf3, 0x0f, 0x1e, 0xfa, 0xc3], target)
    }
  case ElfMachine.rv64:
    write([0x17, 0x00, 0x00, 0x00, 0x67, 0x80, 0x00, 0x00], startupAt)
    for (target, tag) in [(firstTarget, firstTag), (secondTarget, secondTag), (thirdTarget, firstTag)] {
      write(little(UInt64(tag), 4), target - 4)
      write(little(UInt64(tag << 12 | 0x17), 4), target)
      write([0x67, 0x80, 0x00, 0x00], target + 4)
    }
  default: return nil
  }
  return code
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

/// The optional feature the probe can withhold from its trusted CPU set:
/// present for ordinary selection, absent for the fallback case. It is never
/// part of the image's baseline target closure, so both outcomes are real
/// admissions of the same signed image.
private func optionalDispatchFeature(_ machine: UInt16) -> String? {
  switch machine {
  case ElfMachine.aarch64: return "fpac"
  case ElfMachine.x64: return "avx512f"
  case ElfMachine.rv64: return "zvkned"
  default: return nil
  }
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

/// Sign a laid-out probe image with the probe identity after recomputing its
/// canonical build identifier, then prove that the loader's own structural
/// inspection and initializer validation accept the exact bytes emitted.
private func finishSignedProbeImage(
  _ file: inout [UInt8], machine: UInt16, identity: ProbeIdentity,
  requiresEntry: Bool, initializerCount: Int
) -> Bool {
  var scratch = [BlakeCv](repeating: zeroCv(), count: 54)
  func inspected() -> InspectedImage? {
    file.withUnsafeBytes {
      inspectELF(
        $0, target: machine, addressLimit: UInt64.max, finalized: false,
        requiresEntry: requiresEntry, requiresLoaderRecords: true)
    }
  }
  guard let image = inspected(), let identifier = image.notes.buildID,
    let root = file.withUnsafeBytes({ bytes in
      scratch.withUnsafeMutableBufferPointer { nativeSigningID(bytes, image: image, scratch: $0) }
    })
  else { return false }
  file.replaceSubrange(
    identifier.lowerBound..<identifier.upperBound,
    with: [root.w0, root.w1, root.w2, root.w3, root.w4, root.w5, root.w6, root.w7]
      .flatMap { little(UInt64($0), 4) })
  guard let signed = inspected(), let signature = signed.notes.signature,
    let bytes = file.withUnsafeBytes({ nativeSigningMessageByteCount($0, notes: signed.notes) })
  else { return false }
  var message = [UInt8](repeating: 0, count: bytes)
  guard file.withUnsafeBytes({ image in
      message.withUnsafeMutableBytes { nativeSigningMessage(image, notes: signed.notes, into: $0) }
    }) == bytes
  else { return false }
  file.replaceSubrange(
    signature.upperBound - (64 + 3309)..<signature.upperBound,
    with: identity.ed25519.sign(message) + identity.mldsa65.sign(message))
  // Admission itself does not consume `.tirinit`; do not write a fixture whose
  // initializer table the execution probe cannot validate.
  return file.withUnsafeBytes { bytes in
    guard let plan = inspectImageInitializers(
      signed, file: bytes, machine: machine, context: .processMainThread)
    else { return false }
    if requiresEntry && !validUserProcessEntry(image: signed, file: bytes, machine: machine) {
      return false
    }
    return plan.count == initializerCount
  }
}

/// The signed image, or nil when the loader's own inspection does not accept
/// what was laid out.
func signedProbeImage(machine: UInt16, identity: ProbeIdentity) -> [UInt8]? {
  guard let code = entryCode(machine, processEntry: true), let target = baselineTargetNote(machine),
    let optionalFeature = optionalDispatchFeature(machine)
  else { return nil }
  let codeAt = 0x4000
  let dataAt = 0x8000
  let metadataAt = 0xc000
  let entryAt = codeAt + 0x10
  let dataBytes = 0x310
  let firstTag: UInt64 = 0xd441_5060
  let secondTag: UInt64 = 0xd8d1_d4c7

  func text(_ string: String) -> [UInt8] {
    little(UInt64(string.utf8.count), 2) + Array(string.utf8)
  }

  // The loader-record directory: two explicit RELR slots, two authenticated
  // slots, one function import, one runtime entry, one dispatch set, one TLS
  // offset, one CPU feature byte and one dispatch data field. Import, runtime
  // and dispatch slots live in the image's sealed `.tirimport` area; the
  // feature byte is the whole sealed `.tirfeat` section and the TLS slot and
  // dispatch field are sealed `.data.rel.ro`. The GPU table is present only
  // to carry its required zero count.
  let relative = little(UInt64(dataAt + 0x100), 8) + little(UInt64(dataAt + 0x108), 8)
  let authenticated =
    little(UInt64(dataAt + 0x200), 8) + little(firstTag, 4)
    + little(UInt64(dataAt + 0x208), 8) + little(secondTag, 4)
  let functionImport =
    little(UInt64(dataAt + 0x10), 8) + [0, 1] + [UInt8](repeating: 0, count: 16)
    + little(firstTag, 4) + text("ProbeLib") + text("entry")
  // Runtime entry 0x0050 (a memory operation of TVISA section 12.2) follows
  // the function-import slot, and the dispatch slot follows the runtime slot.
  let runtime = little(UInt64(dataAt + 0x18), 8) + little(0x0050, 2)
  // One dispatch set of the first entry's type. Its preferred candidate is
  // the third local entry and requires one optional feature outside the
  // baseline; its featureless default is the first local entry.
  func featureSet(_ names: [String]) -> [UInt8] {
    little(UInt64(names.count), 2) + names.flatMap { text($0) }
  }
  let dispatch = little(UInt64(dataAt + 0x20), 8) + little(firstTag, 4) + little(2, 2)
    + little(UInt64(codeAt + 0x40), 8) + featureSet([optionalFeature])
    + little(UInt64(codeAt + 0x20), 8) + featureSet([])
  // The feature byte follows the exactly-sized import slot area. Its name is
  // the same optional CPU feature as the preferred dispatch candidate, so a
  // CPU snapshot determines both independent forms of dispatch state. The TLS
  // slot names symbol offset four of the image's PT_TLS template; the process
  // layout supplies the signed TP-relative block offset when binding.
  let featureBytes = little(UInt64(dataAt + 0x28), 8) + text(optionalFeature)
  let tlsOffsets = little(UInt64(dataAt + 0x30), 8) + little(4, 8)
  // The data field starts life as the RVA of the set's featureless fallback.
  // Selection replaces it with the same final virtual address installed in
  // the dispatch slot at dataAt + 0x20.
  let dispatchFields = little(UInt64(dataAt + 0x38), 8) + little(UInt64(dataAt + 0x20), 8)

  // Two native initializers of the image's typed local entries. Their order
  // is the canonical `(priority, function index)` order, deliberately not
  // the order of the entries in the text: the guest proves that the loader
  // emits exactly the signed order and none before the load is sealed.
  func initializerRecord(_ entry: UInt64, priority: UInt64, index: UInt64) -> [UInt8] {
    little(UInt64(codeAt) + entry, 8) + little(firstTag, 4) + little(priority, 2)
      + little(0, 2) + little(index, 4)
  }
  let initializerBytes = [0x54, 0x49, 0x4e, 0x49] + little(1, 2) + little(0, 2)
    + little(2, 4) + little(0, 4)
    + initializerRecord(0x40, priority: 4, index: 9)
    + initializerRecord(0x20, priority: 4, index: 11)
  let tables = [
    relative, authenticated, functionImport, runtime, dispatch, tlsOffsets, little(0, 4),
    featureBytes, dispatchFields,
  ]
  let counts: [UInt64] = [2, 2, 1, 1, 1, 1, 1, 1, 1]
  let total = 160 + tables.reduce(0) { $0 + $1.count }
  var directory = little(0x3144_4c54, 4) + little(2, 2) + little(9, 2) + little(UInt64(total), 4)
    + little(0, 4)
  var tableAt = 160
  for (index, table) in tables.enumerated() {
    directory += little(UInt64(tableAt), 4) + little(UInt64(table.count), 4)
      + little(counts[index], 4) + little(0, 4)
    tableAt += table.count
  }
  for table in tables { directory += table }

  let names = Array("\0.text\0.data\0.tirimport\0.tirfeat\0.note.tessera\0.tirload\0.data.rel.ro\0.tdata\0.tbss\0.tirinit\0.shstrtab\0".utf8)
  let chain = identity.chain
  let envelope = Array("TSG1".utf8) + little(UInt64(chain.count), 4) + chain
    + [UInt8](repeating: 0, count: 64 + 3309)
  let notes = note(1, [UInt8](repeating: 0, count: 32)) + note(3, Array("[]".utf8))
    // Built on train 26.11.1 with TIR 26.11.2, expiring with that train.
    + note(4, [26, 11, 1, 26, 11, 2, 26, 11, 1]) + note(5, target)
    // An initial user process.
    + note(7, [1, 0]) + note(2, envelope)

  let directoryAt = metadataAt
  let initializerAt = directoryAt + directory.count
  let namesAt = initializerAt + initializerBytes.count
  let sectionsAt = (namesAt + names.count + 7) & ~7
  let notesAt = sectionsAt + 12 * 64

  var file = [UInt8](repeating: 0, count: notesAt + notes.count)
  func put(_ bytes: [UInt8], _ at: Int) { file.replaceSubrange(at..<at + bytes.count, with: bytes) }
  put([0x7f, 0x45, 0x4c, 0x46, 2, 1, 1], 0)
  put(little(3, 2) + little(UInt64(machine), 2) + little(1, 4) + little(UInt64(entryAt), 8)
    + little(64, 8) + little(UInt64(sectionsAt), 8) + little(0, 4) + little(64, 2)
    + little(56, 2) + little(5, 2) + little(64, 2) + little(12, 2) + little(11, 2), 16)
  func program(
    _ index: Int, _ kind: UInt64, _ flags: UInt64, _ offset: Int, _ address: Int, _ bytes: Int,
    _ alignment: UInt64
  ) {
    put(little(kind, 4) + little(flags, 4) + little(UInt64(offset), 8)
      + little(UInt64(address), 8) + little(UInt64(address), 8) + little(UInt64(bytes), 8)
      + little(UInt64(bytes), 8) + little(alignment, 8), 64 + index * 56)
  }
  program(0, 1, 5, codeAt, codeAt, code.count, imagePage(machine))
  program(1, 1, 6, dataAt, dataAt, dataBytes, imagePage(machine))
  program(2, 0x6474_e552, 4, dataAt, dataAt, 0x48, 8)
  // Eight file-backed initializer bytes in a sixteen-byte TLS template.
  put(little(7, 4) + little(4, 4) + little(UInt64(dataAt + 0x300), 8)
    + little(UInt64(dataAt + 0x300), 8) + little(UInt64(dataAt + 0x300), 8)
    + little(8, 8) + little(0x10, 8) + little(8, 8), 64 + 3 * 56)
  program(4, 4, 4, notesAt, 0, notes.count, 4)
  put(code, codeAt)
  // `_tarwin_process_start` carries the startup ABI's fixed typed-entry
  // evidence immediately before the first instruction (and, on rv64, as the
  // LPAD label). The bytes precede the first instruction inside the same
  // file-backed executable page; they are not another entry.
  switch machine {
  case ElfMachine.aarch64:
    put(little(UInt64(TarwinProcessEntry.typeTag), 4), entryAt - 4)
  case ElfMachine.x64:
    file[entryAt - 5] = 0xb8
    put(little(UInt64(TarwinProcessEntry.typeTag), 4), entryAt - 4)
  case ElfMachine.rv64:
    put(little(UInt64(TarwinProcessEntry.typeTag), 4), entryAt - 4)
    put(little(UInt64(TarwinProcessEntry.typeTag << 12 | 0x17), 4), entryAt)
  default:
    return nil
  }
  // Original words of the relocation slots: RVAs that become virtual
  // addresses when the image's load bias is added. Import, runtime and
  // dispatch slots start zero; binding installs their selected addresses. The
  // feature byte's signed zero is likewise input state, not CPU evidence;
  // the TLS slot's zero is not yet a thread-layout offset.
  put(little(1, 4) + little(0, 4) + little(1, 4) + little(1, 4), dataAt)
  put(little(UInt64(entryAt), 8), dataAt + 0x100)
  put(little(UInt64(entryAt + 4), 8), dataAt + 0x108)
  put(little(UInt64(entryAt + 0x10), 8), dataAt + 0x200)
  put(little(UInt64(entryAt + 0x20), 8), dataAt + 0x208)
  // The signed dispatch-field input is the fallback candidate's RVA, as
  // TLD1 version 2 requires; it is not the selected virtual address.
  put(little(UInt64(codeAt + 0x20), 8), dataAt + 0x38)
  put([0x54, 0x4c, 0x53, 0x31, 0x32, 0x33, 0x34, 0x35], dataAt + 0x300)
  put(directory, directoryAt)
  put(initializerBytes, initializerAt)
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
  section(2, 13, 1, 3, dataAt, dataAt, 0x28, 8)
  section(3, 24, 1, 3, dataAt + 0x28, dataAt + 0x28, 1, 1)
  section(4, 56, 1, 3, dataAt + 0x30, dataAt + 0x30, 0x18, 8)
  section(5, 7, 1, 3, dataAt + 0x100, dataAt + 0x100, 0x110, 8)
  section(6, 69, 1, 0x403, dataAt + 0x300, dataAt + 0x300, 8, 8)
  section(7, 76, 8, 0x403, dataAt + 0x308, dataAt + 0x308, 8, 8)
  section(8, 33, 7, 0, 0, notesAt, notes.count, 4)
  section(9, 47, 1, 0, 0, directoryAt, directory.count, 8)
  section(10, 82, 1, 0, 0, initializerAt, initializerBytes.count, 1)
  section(11, 91, 3, 0, 0, namesAt, names.count, 1)
  put(notes, notesAt)

  // The build identifier covers the laid-out image; the signatures cover the
  // message that binds it to the train, target and entitlement notes.
  guard finishSignedProbeImage(
    &file, machine: machine, identity: identity, requiresEntry: true, initializerCount: 2)
  else { return nil }
  return file
}

/// A minimal signed package framework exporting the function the executable
/// probe image imports as `ProbeLib.entry`. The framework has one tagged
/// entry in executable memory, a dynamic symbol table that names it, an empty
/// relocation directory, its own PT_TLS template of distinct file-backed
/// bytes in a small writable data segment and one signed initializer, so the
/// process loader can prove dependency ordering, main-thread initializer
/// handoff and late-image TLS initialization with real authenticated records
/// rather than synthetic module state or a reused template shape.
func signedProbeLibrary(machine: UInt16, identity: ProbeIdentity) -> [UInt8]? {
  guard let code = entryCode(machine), let target = baselineTargetNote(machine)
  else { return nil }
  let codeAt = 0x4000
  let dataAt = 0x8000
  let metadataAt = 0xc000
  let firstTag: UInt64 = 0xd441_5060

  // An empty TLD1 version-1 directory apart from the required zero GPU
  // scalar. The framework itself needs no relocation records; dependency
  // resolution is driven by the executable's signed import.
  let tables: [[UInt8]] = [[], [], [], [], [], [], little(0, 4), []]
  let counts: [UInt64] = [0, 0, 0, 0, 0, 0, 1, 0]
  let total = 144 + tables.reduce(0) { $0 + $1.count }
  var directory = little(0x3144_4c54, 4) + little(1, 2) + little(8, 2) + little(UInt64(total), 4)
    + little(0, 4)
  var tableAt = 144
  for (index, table) in tables.enumerated() {
    directory += little(UInt64(tableAt), 4) + little(UInt64(table.count), 4)
      + little(counts[index], 4) + little(0, 4)
    tableAt += table.count
  }
  for table in tables { directory += table }

  // One initializer of the exported entry. It deliberately has a priority
  // and function index unlike either executable initializer so handoff order
  // distinguishes image order from ordering inside one image.
  let initializerBytes = [0x54, 0x49, 0x4e, 0x49] + little(1, 2) + little(0, 2)
    + little(1, 4) + little(0, 4)
    + little(UInt64(codeAt + 0x10), 8) + little(firstTag, 4) + little(3, 2)
    + little(0, 2) + little(5, 4)

  // One dynamic function symbol, `entry`, naming the tagged landing pad at
  // codeAt + 0x10 in section 1 (.text).
  let exportName = Array("entry\0".utf8)
  var symbols = [UInt8](repeating: 0, count: 24)
  symbols += little(1, 4) + [0x12, 0] + little(1, 2)
    + little(UInt64(codeAt + 0x10), 8) + little(4, 8)
  let strings: [UInt8] = [0] + exportName

  let chain = identity.chain
  let envelope = Array("TSG1".utf8) + little(UInt64(chain.count), 4) + chain
    + [UInt8](repeating: 0, count: 64 + 3309)
  let notes = note(1, [UInt8](repeating: 0, count: 32)) + note(3, Array("[]".utf8))
    + note(4, [26, 11, 1, 26, 11, 2, 26, 11, 1]) + note(5, target)
    // A system framework.
    + note(7, [1, 1]) + note(2, envelope)

  var names: [UInt8] = [0]
  func sectionName(_ text: String) -> Int {
    let at = names.count
    names += Array(text.utf8) + [0]
    return at
  }
  let textName = sectionName(".text")
  let loadName = sectionName(".tirload")
  let initName = sectionName(".tirinit")
  let dynsymName = sectionName(".dynsym")
  let dynstrName = sectionName(".dynstr")
  let noteName = sectionName(".note.tessera")
  let tdataName = sectionName(".tdata")
  let tbssName = sectionName(".tbss")
  let stringsName = sectionName(".shstrtab")

  var cursor = metadataAt
  let directoryAt = cursor
  cursor += directory.count
  let initializerAt = cursor
  cursor += initializerBytes.count
  cursor = (cursor + 7) & ~7
  let symbolsAt = cursor
  cursor += symbols.count
  let stringsAt = cursor
  cursor += strings.count
  cursor = (cursor + 3) & ~3
  let notesAt = cursor
  cursor += notes.count
  let namesAt = cursor
  cursor += names.count
  cursor = (cursor + 7) & ~7
  let sectionsAt = cursor
  let sectionCount = 10

  var file = [UInt8](repeating: 0, count: sectionsAt + sectionCount * 64)
  func put(_ bytes: [UInt8], _ at: Int) { file.replaceSubrange(at..<at + bytes.count, with: bytes) }
  put([0x7f, 0x45, 0x4c, 0x46, 2, 1, 1], 0)
  put(little(3, 2) + little(UInt64(machine), 2) + little(1, 4) + little(0, 8)
    + little(64, 8) + little(UInt64(sectionsAt), 8) + little(0, 4) + little(64, 2)
    + little(56, 2) + little(4, 2) + little(64, 2) + little(UInt64(sectionCount), 2)
    + little(9, 2), 16)
  func program(
    _ index: Int, _ kind: UInt64, _ flags: UInt64, _ offset: Int, _ address: Int, _ bytes: Int,
    _ alignment: UInt64
  ) {
    put(little(kind, 4) + little(flags, 4) + little(UInt64(offset), 8)
      + little(UInt64(address), 8) + little(UInt64(address), 8) + little(UInt64(bytes), 8)
      + little(UInt64(bytes), 8) + little(alignment, 8), 64 + index * 56)
  }
  program(0, 1, 5, codeAt, codeAt, code.count, imagePage(machine))
  program(1, 1, 6, dataAt, dataAt, 0x50, imagePage(machine))
  // Eight file-backed initializer bytes in a sixteen-byte TLS template,
  // deliberately not the executable's bytes: the late-image TLS evidence is
  // this framework's own authenticated template, not a reused shape.
  put(little(7, 4) + little(4, 4) + little(UInt64(dataAt + 0x40), 8)
    + little(UInt64(dataAt + 0x40), 8) + little(UInt64(dataAt + 0x40), 8)
    + little(8, 8) + little(0x10, 8) + little(8, 8), 64 + 2 * 56)
  program(3, 4, 4, notesAt, 0, notes.count, 4)
  put(code, codeAt)
  put(Array("FWTLS001".utf8), dataAt + 0x40)
  put(directory, directoryAt)
  put(initializerBytes, initializerAt)
  put(symbols, symbolsAt)
  put(strings, stringsAt)
  put(notes, notesAt)
  put(names, namesAt)
  func section(
    _ index: Int, _ name: Int, _ kind: UInt64, _ flags: UInt64, _ address: Int, _ offset: Int,
    _ bytes: Int, link: UInt64 = 0, info: UInt64 = 0, alignment: UInt64 = 1,
    entryBytes: UInt64 = 0
  ) {
    put(little(UInt64(name), 4) + little(kind, 4) + little(flags, 8)
      + little(UInt64(address), 8) + little(UInt64(offset), 8) + little(UInt64(bytes), 8)
      + little(link, 4) + little(info, 4) + little(alignment, 8) + little(entryBytes, 8),
      sectionsAt + index * 64)
  }
  section(1, textName, 1, 6, codeAt, codeAt, code.count, alignment: 16)
  section(2, loadName, 1, 0, 0, directoryAt, directory.count, alignment: 8)
  section(3, initName, 1, 0, 0, initializerAt, initializerBytes.count)
  section(
    4, dynsymName, 11, 0, 0, symbolsAt, symbols.count, link: 5, info: 1,
    alignment: 8, entryBytes: 24)
  section(5, dynstrName, 3, 0, 0, stringsAt, strings.count)
  section(6, noteName, 7, 0, 0, notesAt, notes.count, alignment: 4)
  section(7, tdataName, 1, 0x403, dataAt + 0x40, dataAt + 0x40, 8, alignment: 8)
  section(8, tbssName, 8, 0x403, dataAt + 0x48, dataAt + 0x48, 8, alignment: 8)
  section(9, stringsName, 3, 0, 0, namesAt, names.count)

  guard finishSignedProbeImage(
    &file, machine: machine, identity: identity, requiresEntry: false, initializerCount: 1)
  else { return nil }
  return file
}
