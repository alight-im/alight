import TarwinProbe
import TarwinSecurity

/// Cryptographic commitment carried in a bound verification artifact. The
/// digest is SHA-256 over one canonical compile-input preimage: the unbound
/// TPVF evidence bytes, the exact hook/target/train/hardening/map facts, the
/// verified worst-case stack depth, the native code byte length and entry
/// offset, and every native code byte. It binds the compiler's structured
/// control-flow evidence to the exact machine bytes the compile service is
/// about to wrap and sign. The digest is evidence
/// consistency inside the compile service, not a substitute for re-verifying
/// the terms or for authenticating the final probe image.
public struct ProbeCompileBinding: Equatable, Sendable {
  private let word0: UInt64
  private let word1: UInt64
  private let word2: UInt64
  private let word3: UInt64

  public init?(digestBytes: [UInt8]) {
    guard digestBytes.count == 32 else { return nil }
    func word(_ at: Int) -> UInt64 {
      var value: UInt64 = 0
      var index = 0
      while index < 8 {
        value = (value << 8) | UInt64(digestBytes[at + index])
        index += 1
      }
      return value
    }
    word0 = word(0)
    word1 = word(8)
    word2 = word(16)
    word3 = word(24)
  }

  /// Byte `index` of the canonical 32-byte SHA-256 digest. Out-of-range
  /// indexes produce zero so fixed writers can serialize unconditionally.
  public func byte(_ index: UInt64) -> UInt8 {
    guard index < 32 else { return 0 }
    let word: UInt64
    switch index / 8 {
    case 0: word = word0
    case 1: word = word1
    case 2: word = word2
    default: word = word3
    }
    return UInt8((word >> (56 - (index % 8) * 8)) & 255)
  }
}

private func bindingUpdate(_ state: inout SHA256, _ bytes: [UInt8]) {
  bytes.withUnsafeBytes { state.update($0) }
}

private func bindingUpdateInteger(_ state: inout SHA256, _ value: UInt64, bytes: UInt64) {
  var encoded = [UInt8](repeating: 0, count: Int(bytes))
  var index: UInt64 = 0
  while index < bytes {
    encoded[Int(index)] = UInt8((value >> (index * 8)) & 255)
    index += 1
  }
  bindingUpdate(&state, encoded)
}

private func bindingUpdateByte(_ state: inout SHA256, _ value: UInt8) {
  bindingUpdate(&state, [value])
}

private func bindingUpdateZeroes(_ state: inout SHA256, _ count: UInt64) {
  if count != 0 { bindingUpdate(&state, [UInt8](repeating: 0, count: Int(count))) }
}

/// Calculate the binding for the exact inputs to one compile/sign operation.
/// `artifactLength` and `artifactByte` name only the unbound TPVF prefix
/// (header and postorder terms), never the appended binding bytes. All integer
/// fields are little-endian in the preimage; variable-length strands are
/// explicitly length-prefixed, so no two input tuples can collide by framing.
public func probeCompileBindingDigest(
  artifactLength: UInt64, artifactByte: (UInt64) -> UInt8,
  hook: ProbeHook, hookIdentifier: UInt64,
  maps: [ProbeMapShape], architecture: ProbeArchitecture, train: ProbeTrainVersion,
  hardening: UInt64, stackBytes: UInt64,
  codeBytes: UInt64, codeByte: (UInt64) -> UInt8, entryOffset: UInt64
) -> ProbeCompileBinding? {
  guard artifactLength <= UInt64(Int.max), codeBytes <= UInt64(Int.max), maps.count <= 64
  else { return nil }

  var state = SHA256()
  bindingUpdate(&state, Array("Tarwin probe compile binding v2\0".utf8))

  bindingUpdateInteger(&state, artifactLength, bytes: 8)
  var copied: UInt64 = 0
  var chunk = [UInt8](repeating: 0, count: 4096)
  while copied < artifactLength {
    let take = min(UInt64(chunk.count), artifactLength - copied)
    var index: UInt64 = 0
    while index < take {
      chunk[Int(index)] = artifactByte(copied + index)
      index += 1
    }
    chunk.withUnsafeBytes { buffer in
      state.update(UnsafeRawBufferPointer(rebasing: buffer.prefix(Int(take))))
    }
    copied += take
  }

  bindingUpdateByte(&state, hook.rawValue)
  bindingUpdateZeroes(&state, 7)
  bindingUpdateInteger(&state, hookIdentifier, bytes: 8)
  bindingUpdateByte(&state, architecture.rawValue)
  bindingUpdateZeroes(&state, 7)
  bindingUpdateByte(&state, train.year)
  bindingUpdateByte(&state, train.month)
  bindingUpdateByte(&state, train.week)
  bindingUpdateZeroes(&state, 5)
  bindingUpdateInteger(&state, hardening, bytes: 8)
  bindingUpdateInteger(&state, stackBytes, bytes: 8)
  bindingUpdateInteger(&state, UInt64(maps.count), bytes: 8)
  for shape in maps {
    bindingUpdateByte(&state, shape.kind.rawValue)
    bindingUpdateZeroes(&state, 7)
    bindingUpdateInteger(&state, shape.capacity, bytes: 8)
    bindingUpdateInteger(&state, shape.elementSize, bytes: 8)
  }
  bindingUpdateInteger(&state, entryOffset, bytes: 8)
  bindingUpdateInteger(&state, codeBytes, bytes: 8)

  copied = 0
  while copied < codeBytes {
    let take = min(UInt64(chunk.count), codeBytes - copied)
    var index: UInt64 = 0
    while index < take {
      chunk[Int(index)] = codeByte(copied + index)
      index += 1
    }
    chunk.withUnsafeBytes { buffer in
      state.update(UnsafeRawBufferPointer(rebasing: buffer.prefix(Int(take))))
    }
    copied += take
  }

  var digest = [UInt8](repeating: 0, count: 32)
  digest.withUnsafeMutableBytes { state.finalize(into: $0) }
  return ProbeCompileBinding(digestBytes: digest)
}
