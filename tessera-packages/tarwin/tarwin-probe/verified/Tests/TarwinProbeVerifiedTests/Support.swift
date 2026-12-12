import ProbeAnalysis
import TarwinCallKernel
import TarwinObject
import TarwinObjectCalls
import TarwinProbe
import TarwinSecurity
import TarwinProbeVerified
import TarwinSync
import TarwinSyncCalls
import TarwinSyscall

let verifiedTestTrain = ProbeTrainVersion(year: 26, month: 1, week: 1)
let verifiedTestHardening = ProbeHardeningPolicy.minimumWord(for: .x64)
let verifiedX64Text: [UInt8] = [0xf3, 0x0f, 0x1e, 0xfa, 0xc3]  // endbr64; ret

struct MachineCopy: UserCopyPrimitive {
  func loadUserByte(from address: UInt64) -> UInt8? { nil }
  func storeUserByte(_ value: UInt8, to address: UInt64) -> Bool { false }
  func loadUserBytes(from address: UInt64, into destination: UnsafeMutableRawBufferPointer) -> Bool {
    false
  }
  func storeUserBytes(_ source: UnsafeRawBufferPointer, to address: UInt64) -> Bool { false }
}

struct MachineWord: PinnedWaitWord {
  var physical: WaitAddress { WaitAddress(frame: 0, offset: 0) }
  func load() -> UInt64? { nil }
}

/// A minimal ordinary call machine shared by adapter tests. It keeps every
/// non-probe operation inert so evidence names the verified adapter's added
/// behavior rather than a second hosted-kernel fixture.
struct MachineBase: CallMachine {
  typealias Copy = MachineCopy
  typealias Word = MachineWord

  var copy: MachineCopy { MachineCopy() }
  var userRange: Range<UInt64> { 0..<0 }
  var cpuSlot: Int { 0 }
  var threadSlot: Int { 0 }

  func withWaitWord<R>(_ address: UInt64, width: UInt32, _ body: (MachineWord) -> R) -> R? { nil }
  func critical<R>(_ body: () -> R) -> R { body() }
  func monotonic() -> UInt64 { 0 }
  func liveOwner32(encodedWord: UInt32) -> UInt64 { 0 }
  func schedule(_ event: AddressChange, deadline: UInt64) {}
  func park(_ ticket: SleepTicket) -> WaitEnd { .cancelled }
  func destroy(_ header: UnsafePointer<ObjectHeader>) {}
  func objectInfo(
    _ object: UnsafePointer<ObjectHeader>, version: UInt32, address: UInt64,
    bytesAvailable: UInt64
  ) -> ObjectInfoOutcome { .unsupported }
  func lastHandleClosed(koid: UInt64, kind: UInt32) {}
  func invalidated(process: UInt64, name: UInt64) {}
  func signalsChanged(_ object: UnsafePointer<ObjectHeader>) {}
  func kick(process: UnsafeMutablePointer<ProcessCallState>) {}
  func stop(thread: UInt64, of process: UnsafeMutablePointer<ProcessCallState>) {}
  func exitCurrentThread(code: Int64) {}
  func terminated(process: UnsafeMutablePointer<ProcessCallState>) {}
  func prepareThread(
    _ thread: UnsafePointer<ObjectHeader>, launch: ThreadLaunch,
    of process: UnsafeMutablePointer<ProcessCallState>
  ) -> ThreadPreparation { .invalidArgument }
  func discardThread(_ thread: UInt64, of process: UnsafeMutablePointer<ProcessCallState>) {}
  func started(thread: UInt64, of process: UnsafeMutablePointer<ProcessCallState>) {}
  func apply(
    _ policy: ThreadPolicy, toThread thread: UInt64,
    of process: UnsafeMutablePointer<ProcessCallState>
  ) -> ThreadApplyResult { .unsupported }
}

func verifiedHexBytes(_ hex: String) -> [UInt8] {
  var bytes: [UInt8] = []
  bytes.reserveCapacity(hex.count / 2)
  var high: UInt8? = nil
  for character in hex {
    let value: UInt8
    switch character {
    case "0"..."9": value = character.asciiValue! - 48
    case "a"..."f": value = character.asciiValue! - 87
    case "A"..."F": value = character.asciiValue! - 55
    default: continue
    }
    if let first = high {
      bytes.append(first << 4 | value)
      high = nil
    } else {
      high = value
    }
  }
  return bytes
}

func digestBytes(_ digest: ProbeBuildIdentifier) -> [UInt8] {
  var bytes: [UInt8] = []
  bytes.reserveCapacity(32)
  for index in 0..<UInt64(32) { bytes.append(digest.byte(index)) }
  return bytes
}

func canonicalProbeImage(
  hook: ProbeHook = .audit,
  hookIdentifier: UInt64 = ProbeCanonicalHookSet.kernelWide.audit,
  train: ProbeTrainVersion = verifiedTestTrain,
  hardening: UInt64 = verifiedTestHardening,
  cost: UInt64 = 1000,
  maps: [ProbeMapShape] = [],
  architecture: ProbeArchitecture = .x64,
  text: [UInt8]? = nil
) -> [UInt8]? {
  let text = text ?? verifiedX64Text
  let manifestLength = ProbeManifestLayout.headerBytes
    + UInt64(maps.count) * ProbeManifestLayout.mapBytes
  var manifest = [UInt8](repeating: 0, count: Int(manifestLength))
  guard encodeProbeManifest(
    hook: hook, hookIdentifier: hookIdentifier, architecture: architecture,
    train: train, hardening: hardening, worstCaseCost: cost,
    mapCount: UInt64(maps.count),
    map: { index in index < UInt64(maps.count) ? maps[Int(index)] : nil },
    write: { index, byte in
      guard index < UInt64(manifest.count) else { return false }
      manifest[Int(index)] = byte
      return true
    })
  else { return nil }

  var output = [UInt8](repeating: 0, count: 8192)
  let imageBytes = emitProbeELFImage(
    architecture: architecture,
    codeBytes: UInt64(text.count),
    codeByte: { text[Int($0)] },
    entryOffset: 0,
    elfFlags: 0,
    manifestBytes: UInt64(manifest.count),
    manifestByte: { manifest[Int($0)] },
    write: { index, byte in
      guard index < UInt64(output.count) else { return false }
      output[Int(index)] = byte
      return true
    })
  guard imageBytes != 0, imageBytes <= UInt64(output.count) else { return nil }
  return Array(output.prefix(Int(imageBytes)))
}

struct VerifiedDeviceKeyFixture {
  let edSeed: [UInt8]
  let mlSeed: [UInt8]
  let edPublic: [UInt8]
  let mlPublic: [UInt8]

  init?() {
    edSeed = (0..<32).map { UInt8(($0 * 17 + 3) % 256) }
    mlSeed = (0..<32).map { UInt8(($0 * 11 + 97) % 256) }
    var edPublic = [UInt8](repeating: 0, count: 32)
    let edMade: Bool? = edSeed.withUnsafeBytes { seed in
      withEd25519SigningKey(seed: seed) { key in
        edPublic.withUnsafeMutableBytes { key.copyPublicKey(into: $0) }
      }
    }
    guard edMade == true else { return nil }

    var mlPublic = [UInt8](repeating: 0, count: mldsa65PublicKeyByteCount)
    var work = [Int32](repeating: 0, count: mldsa65SigningWorkCount)
    let mlMade: Bool = mlSeed.withUnsafeBytes { seed in
      mlPublic.withUnsafeMutableBytes { publicKey in
        work.withUnsafeMutableBufferPointer {
          mldsa65GenerateKey(seed: seed, publicKey: publicKey, secretKey: nil, work: $0)
        }
      }
    }
    guard mlMade else { return nil }
    self.edPublic = edPublic
    self.mlPublic = mlPublic
  }

  func sign(message: [UInt8]) -> (ed: [UInt8], ml: [UInt8])? {
    var edSignature = [UInt8](repeating: 0, count: 64)
    let edSigned: Bool? = edSeed.withUnsafeBytes { seed in
      withEd25519SigningKey(seed: seed) { key in
        message.withUnsafeBytes { message in
          edSignature.withUnsafeMutableBytes { key.sign(message, into: $0) }
        }
      }
    }
    guard edSigned == true else { return nil }

    var mlSignature = [UInt8](repeating: 0, count: mldsa65SignatureByteCount)
    var work = [Int32](repeating: 0, count: mldsa65SeedSigningWorkCount)
    let random = [UInt8](repeating: 0, count: 32)
    let context = [UInt8]()
    let mlSigned: Bool = mlSeed.withUnsafeBytes { seed in
      message.withUnsafeBytes { message in
        context.withUnsafeBytes { context in
          random.withUnsafeBytes { random in
            mlSignature.withUnsafeMutableBytes { signature in
              work.withUnsafeMutableBufferPointer {
                mldsa65Sign(
                  seed: seed, message: message, context: context, random: random,
                  into: signature, work: $0)
              }
            }
          }
        }
      }
    }
    guard mlSigned else { return nil }
    return (edSignature, mlSignature)
  }

  func signProbeImage(_ image: [UInt8]) -> [UInt8]? {
    guard let messageBytes = probeSigningInputBytes(UInt64(image.count)) else { return nil }
    var message = [UInt8](repeating: 0, count: Int(messageBytes))
    guard writeProbeSigningInput(
      imageLength: UInt64(image.count), imageByte: { image[Int($0)] },
      write: { index, byte in
        guard index < UInt64(message.count) else { return false }
        message[Int(index)] = byte
        return true
      })
    else { return nil }
    guard let signatures = sign(message: message) else { return nil }
    return signatures.ed + signatures.ml
  }

  func signedWire(image: [UInt8]) -> [UInt8]? {
    guard let signature = signProbeImage(image) else { return nil }
    return image + signature
  }
}
