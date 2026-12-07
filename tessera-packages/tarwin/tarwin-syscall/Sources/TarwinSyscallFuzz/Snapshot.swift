/// One snapshot restore refusal. The reason is operator-facing evidence only;
/// restoration is binary fail-closed behavior, never a partial import.
public struct SyscallFuzzSnapshotError: Error, CustomStringConvertible, Sendable {
  public var description: String
  public init(_ description: String) { self.description = description }
}

/// Serialization and strict restoration of the syscall fuzzer's continuity
/// evidence.
///
/// The document format is deliberately split in two trust classes. The health
/// prefix describes the live campaign to the conformance controller. Input rows
/// after its terminator are the only state carried across a restart. Restore
/// validates the envelope and identity strictly, returns input bytes, and lets
/// `SyscallFuzzEngine.restoreCorpus` rediscover every coverage, failure and
/// counterexample fact by executing the real dispatcher oracle.
public enum SyscallFuzzSnapshot {
  /// Encode one fixed-size input as lowercase hexadecimal.
  public static func hexadecimal(for input: SyscallFuzzInput) -> String {
    let digits = Array("0123456789abcdef".utf8)
    var out = String()
    out.reserveCapacity(SyscallFuzzInput.byteCount * 2)
    for byte in input.bytes {
      out.append(Character(UnicodeScalar(digits[Int(byte >> 4)])))
      out.append(Character(UnicodeScalar(digits[Int(byte & 15)])))
    }
    return out
  }

  /// Decode exactly one fixed-size lowercase-or-uppercase hexadecimal input.
  /// Any other length or digit is no input at all rather than a truncated one.
  public static func input(fromHex text: String) -> SyscallFuzzInput? {
    guard text.utf8.count == SyscallFuzzInput.byteCount * 2 else { return nil }
    var bytes = [UInt8](repeating: 0, count: SyscallFuzzInput.byteCount)
    var nibbleIndex = 0
    for character in text.utf8 {
      let value: UInt8
      switch character {
      case 48...57: value = character - 48
      case 65...70: value = character - 65 + 10
      case 97...102: value = character - 97 + 10
      default: return nil
      }
      if nibbleIndex & 1 == 0 {
        bytes[nibbleIndex / 2] = value << 4
      } else {
        bytes[nibbleIndex / 2] |= value
      }
      nibbleIndex += 1
    }
    return SyscallFuzzInput(bytes: bytes)
  }

  /// Serialize an engine's health prefix plus its bounded corpus and
  /// counterexample evidence. Input sections use independent zero-based dense
  /// indexes, so a missing row or duplicate rewrite is detectable on restore.
  public static func document(
    engine: SyscallFuzzEngine, collection: String, arch: String, build: String, run: String,
    active: Bool
  ) -> String {
    var text = engine.healthPrefix(
      collection: collection, arch: arch, build: build, run: run, active: active)
    for (index, input) in engine.corpus.enumerated() {
      text += "corpus\t\(index)\t\(hexadecimal(for: input))\n"
    }
    for (index, input) in engine.counterexampleInputs.enumerated() {
      text += "counterexample\t\(index)\t\(hexadecimal(for: input))\n"
    }
    return text
  }

  /// Validate one v1 document for this collection and architecture and return
  /// the exact corpus-then-counterexample input sequence it carries.
  ///
  /// The health terminator precedes variable-length input evidence by design.
  /// Therefore input rows are malformed before it, health fields are malformed
  /// after it, and unknown or duplicated structure fails the whole restore.
  /// Snapshot counters are intentionally not interpreted: they are claims,
  /// while the input rows are replayable evidence.
  public static func restoreInputs(
    from text: String, collection expectedCollection: String, arch expectedArch: String
  ) throws -> [SyscallFuzzInput] {
    var corpus: [SyscallFuzzInput] = []
    var counterexamples: [SyscallFuzzInput] = []
    var corpusInputs = Set<SyscallFuzzInput>()
    var counterexampleInputs = Set<SyscallFuzzInput>()
    var sawCounterexampleRows = false
    var sawHeader = false
    var sawEnd = false
    var sawCollection = false
    var sawArch = false
    var sawKey = false
    var sawMethod = false
    var sawSurface = false
    var sawInputs = false
    var seenHealthFields = Set<String>()
    var seenMutations = Set<String>()
    var body = text[...]
    if body.last == "\n" { body = body.dropLast() }
    for line in body.split(separator: "\n", omittingEmptySubsequences: false) {
      let fields = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
      guard let key = fields.first else {
        throw SyscallFuzzSnapshotError("malformed empty snapshot line")
      }
      switch key {
      case "tarwin-fuzz-health":
        guard fields == ["tarwin-fuzz-health", "v1", "26.11.1"], !sawHeader else {
          throw SyscallFuzzSnapshotError("unsupported or duplicate snapshot health header")
        }
        sawHeader = true
      case "collection", "arch", "build", "run", "method", "surface", "inputs",
        "coverage-edges", "corpus-entries", "executions", "counterexamples", "failures",
        "active", "key":
        guard fields.count == 2, sawHeader, !sawEnd,
          seenHealthFields.insert(key).inserted
        else {
          throw SyscallFuzzSnapshotError("malformed snapshot health field \(key)")
        }
        if key == "collection" { sawCollection = true }
        if key == "arch" { sawArch = true }
        if key == "key" {
          sawKey = true
          guard fields[1] == "syscall.continuous-fuzz" else {
            throw SyscallFuzzSnapshotError("snapshot evidence key is not the syscall campaign")
          }
        }
        if key == "method" {
          sawMethod = true
          guard fields[1] == "coverage-guided" else {
            throw SyscallFuzzSnapshotError("snapshot method is not coverage-guided")
          }
        }
        if key == "surface" {
          sawSurface = true
          guard fields[1] == "system-call-entry" else {
            throw SyscallFuzzSnapshotError("snapshot surface is not the system-call entry")
          }
        }
        if key == "inputs" {
          sawInputs = true
          guard fields[1] == "valid-and-invalid" else {
            throw SyscallFuzzSnapshotError("snapshot input population is not valid-and-invalid")
          }
        }
        if key == "collection", fields[1] != expectedCollection {
          throw SyscallFuzzSnapshotError("snapshot collection does not match the campaign")
        }
        if key == "arch", fields[1] != expectedArch {
          throw SyscallFuzzSnapshotError("snapshot architecture does not match the campaign")
        }
      case "mutation":
        guard fields.count == 3, sawHeader, !sawEnd, fields[2] == "enabled",
          SyscallFuzzMutation(rawValue: fields[1]) != nil,
          seenMutations.insert(fields[1]).inserted
        else {
          throw SyscallFuzzSnapshotError("malformed snapshot mutation field")
        }
      case "corpus", "counterexample":
        guard fields.count == 3, sawHeader, sawEnd,
          let index = Int(fields[1]), index >= 0,
          let input = input(fromHex: fields[2]),
          fields[2] == hexadecimal(for: input)
        else { throw SyscallFuzzSnapshotError("malformed snapshot input row") }
        if key == "corpus" {
          guard !sawCounterexampleRows, index == corpus.count,
            index < SyscallFuzzEngine.maximumCorpusEntries,
            corpusInputs.insert(input).inserted
          else {
            throw SyscallFuzzSnapshotError("snapshot corpus rows are not dense, ordered, unique and bounded")
          }
          corpus.append(input)
        } else {
          sawCounterexampleRows = true
          guard index == counterexamples.count,
            index < SyscallFuzzEngine.maximumCounterexampleEntries,
            counterexampleInputs.insert(input).inserted
          else {
            throw SyscallFuzzSnapshotError(
              "snapshot counterexample rows are not dense, ordered, unique and bounded")
          }
          counterexamples.append(input)
        }
      case "end":
        guard fields == ["end", "tarwin-fuzz-health"], sawHeader, !sawEnd else {
          throw SyscallFuzzSnapshotError("malformed snapshot terminator")
        }
        sawEnd = true
      default:
        throw SyscallFuzzSnapshotError("unrecognized snapshot field \(key)")
      }
    }
    guard sawHeader, sawEnd, sawCollection, sawArch, sawKey, sawMethod, sawSurface,
      sawInputs, seenMutations.count == SyscallFuzzMutation.allCases.count
    else {
      throw SyscallFuzzSnapshotError("snapshot health envelope is incomplete")
    }
    return corpus + counterexamples
  }
}
