import Foundation

/// Machine-readable provenance for the Linux comparator of §34.2. The
/// controller cannot decide from inside an archive whether the laboratory
/// really chose today's stable upstream kernel; that judgment remains review.
/// It can require the comparator claim to be exact, complete, digest-bound
/// and tied to the inventory's immutable Linux build identifier, so a vague
/// "Linux" row cannot conceal a kernel version, configuration or toolchain
/// substitution.
struct LinuxComparatorEvidence: Equatable {
  let kernelVersion: String
  let configurationDigest: String
  let compiler: String
  let compilerOptionsDigest: String
}

private func linuxDecimalComponent(_ text: String) -> Bool {
  !text.isEmpty && text.utf8.allSatisfy({ (48...57).contains($0) })
    && (text == "0" || !text.hasPrefix("0"))
}

/// Canonical upstream kernel versions in comparator evidence are decimal
/// `major.minor` or `major.minor.patch` releases. Local-version suffixes,
/// distribution kernel names, release candidates, leading zeroes and prose
/// are not the latest-stable-mainline claim the specification names.
func validLinuxMainlineVersion(_ text: String) -> Bool {
  let parts = text.components(separatedBy: ".")
  guard (2...3).contains(parts.count), parts.allSatisfy(linuxDecimalComponent)
  else { return false }
  return parts[0] != "0"
}

private func linuxArtifactLines(_ text: String) -> [String]? {
  guard text.hasSuffix("\n"), !text.contains("\r") else { return nil }
  var lines = text.components(separatedBy: "\n")
  guard lines.last == "" else { return nil }
  lines.removeLast()
  return lines
}

/// Validates one strict comparator-build artifact. The kernel configuration
/// and compiler options are carried as reviewable UTF-8 encoded in lowercase
/// hexadecimal, while the row carries only their SHA-256 digests. The checker
/// decodes the bytes and recomputes both digests rather than trusting the
/// adapter's labels. A malformed artifact is missing evidence because the
/// laboratory has not supplied a contradiction-free comparator description;
/// using a different kernel, configuration or toolchain after sealing breaks
/// the collection receipt.
func linuxComparatorEvidence(
  _ text: String, ref: Reference, collection: UUID
) -> LinuxComparatorEvidence? {
  guard let lines = linuxArtifactLines(text), lines.count == 13,
    lines[0] == "tarwin-linux-comparator-evidence\tv1\t26.11.1",
    lines[1] == "collection\t" + collection.uuidString,
    lines[2] == "arch\t" + ref.arch,
    lines[3] == "serial\t" + ref.serial,
    lines[4] == "linux-build\t" + ref.linux,
    lines[5] == "kernel-series\tmainline-stable",
    lines[12] == "end\ttarwin-linux-comparator-evidence"
  else { return nil }

  let versionFields = lines[6].components(separatedBy: "\t")
  guard versionFields.count == 2, versionFields[0] == "kernel-version",
    validLinuxMainlineVersion(versionFields[1])
  else { return nil }

  let configurationFields = lines[7].components(separatedBy: "\t")
  guard configurationFields.count == 4,
    configurationFields[0] == "kernel-configuration",
    referenceLowerHexDigest(configurationFields[1]),
    let configuration = referenceHexPayloadBytes(configurationFields[2]),
    !configuration.isEmpty,
    configurationFields[3] == "configuration-utf8-hex",
    String(bytes: configuration, encoding: .utf8) != nil,
    configuration.withUnsafeBytes({ performanceSHA256Hex($0) }) == configurationFields[1]
  else { return nil }

  let compilerFields = lines[8].components(separatedBy: "\t")
  guard compilerFields.count == 2, compilerFields[0] == "compiler",
    safeID(compilerFields[1])
  else { return nil }

  let optionFields = lines[9].components(separatedBy: "\t")
  guard optionFields.count == 4,
    optionFields[0] == "compiler-options",
    referenceLowerHexDigest(optionFields[1]),
    let options = referenceHexPayloadBytes(optionFields[2]),
    optionFields[3] == "options-utf8-hex",
    String(bytes: options, encoding: .utf8) != nil,
    options.withUnsafeBytes({ performanceSHA256Hex($0) }) == optionFields[1]
  else { return nil }

  // Rows ten and eleven are exact nonempty review references for the upstream
  // release and configuration inputs. Their payloads are hex-encoded so URLs or path
  // text cannot introduce TSV structure; unlike the configuration bytes they
  // are provenance pointers and are not hashed into method comparison rows.
  for (index, name) in [(10, "kernel-release-reference"), (11, "kernel-configuration-reference")] {
    let fields = lines[index].components(separatedBy: "\t")
    guard fields.count == 3, fields[0] == name,
      let bytes = referenceHexPayloadBytes(fields[1]),
      !bytes.isEmpty,
      String(bytes: bytes, encoding: .utf8) != nil,
      fields[2] == "reference-utf8-hex"
    else { return nil }
  }

  return LinuxComparatorEvidence(
    kernelVersion: versionFields[1], configurationDigest: configurationFields[1],
    compiler: compilerFields[1], compilerOptionsDigest: optionFields[1])
}

/// Reads the sealed comparator-build artifact for one physical reference.
func linuxComparatorEvidence(
  root: String, ref: Reference, collection: UUID
) -> LinuxComparatorEvidence? {
  guard ref.target == .physical else { return nil }
  let directory = URL(fileURLWithPath: root).standardizedFileURL.resolvingSymlinksInPath()
    .appendingPathComponent(ref.serial).appendingPathComponent("reference")
  guard let text = referenceArtifactText(directory, "linux-comparator-build.tsv")
  else { return nil }
  return linuxComparatorEvidence(text, ref: ref, collection: collection)
}

/// Canonical comparator evidence used by tests and reference adapters. The
/// adapter replaces the illustrative version, configuration, compiler and
/// provenance references with the exact facts of the Linux build it executed;
/// the strict shape and digest recomputation remain controller-owned.
func requiredLinuxComparatorEvidence(
  ref: Reference, collection: UUID, kernelVersion: String = "6.18.0"
) -> String {
  let configuration = Array("CONFIG_LOCALVERSION=\"\"\nCONFIG_SMP=y\n".utf8)
  let options = Array("-O2\n".utf8)
  let releaseReference = Array("https://kernel.org/\n".utf8)
  let configurationReference = Array("linux-build-configuration\n".utf8)
  let configurationDigest = configuration.withUnsafeBytes { performanceSHA256Hex($0) }
  let optionsDigest = options.withUnsafeBytes { performanceSHA256Hex($0) }
  return [
    "tarwin-linux-comparator-evidence\tv1\t26.11.1",
    "collection\t" + collection.uuidString,
    "arch\t" + ref.arch,
    "serial\t" + ref.serial,
    "linux-build\t" + ref.linux,
    "kernel-series\tmainline-stable",
    "kernel-version\t" + kernelVersion,
    "kernel-configuration\t" + configurationDigest + "\t" + referenceLowerHex(configuration)
      + "\tconfiguration-utf8-hex",
    "compiler\treference-linux-compiler",
    "compiler-options\t" + optionsDigest + "\t" + referenceLowerHex(options)
      + "\toptions-utf8-hex",
    "kernel-release-reference\t" + referenceLowerHex(releaseReference)
      + "\treference-utf8-hex",
    "kernel-configuration-reference\t" + referenceLowerHex(configurationReference)
      + "\treference-utf8-hex",
    "end\ttarwin-linux-comparator-evidence",
  ].joined(separator: "\n") + "\n"
}
