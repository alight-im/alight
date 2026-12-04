// A small kernel that draws entropy on aarch64 from both sources of Tarwin
// section 5.2 the package reaches (decision AA-065), on QEMU: the
// processor's RNDRRS, and firmware's generator through the Arm TRNG
// firmware interface, served here by the stand-in Boot.S leaves at EL3.
//
// It checks, in order:
//
// 1. the processor has FEAT_RNG and a seed's worth of words comes out of
//    RNDRRS, different each time;
// 2. the firmware interface is found without drawing from it, and a seed's
//    worth of words costs exactly the calls its bits need;
// 3. a call through the package's routine leaves every callee-saved
//    register and the stack pointer alone though firmware overwrites
//    x4-x17, and passes no stray argument;
// 4. firmware with no entropy for a while starves a fill that has too few
//    draws, leaving no partial seed, and a later fill succeeds;
// 5. firmware that answers NOT_SUPPORTED to a draw ends the source: it is
//    not called again;
// 6. firmware that hands out the same words every time fails the health
//    test;
// 7. firmware of another major version, or without the interface, is no
//    source.
//
// A nonzero result of `probe_main` is a failure number, printed by Boot.S
// as two letters ('a' is 0): the high and low four bits of the number.
import KCore
import TarwinArchAarch64

@_extern(c, "probe_firmware_state") func firmwareState() -> UnsafeMutablePointer<UInt64>
@_extern(c, "probe_instruction_features") func instructionFeatures() -> UInt64
@_extern(c, "probe_call_checked")
func callChecked(
  _ function: UInt64, _ a: UInt64, _ b: UInt64, _ c: UInt64,
  _ results: UnsafeMutablePointer<UInt64>
) -> UInt64

// The words of the stand-in's state.
let versionWord = 0
let modeWord = 1
let busyWord = 2
let callsWord = 3
let strayWord = 4

func firmware(_ word: Int) -> UInt64 {
  // Invariant: Boot.S reserves five words at the address; one CPU runs.
  unsafe firmwareState()[word]
}
func setFirmware(_ word: Int, _ value: UInt64) {
  // Invariant: as above.
  unsafe firmwareState()[word] = value
}

typealias Seed = InlineArray<8, UInt64>

/// Eight words of entropy are nonzero and not all one value.
func looksDrawn(_ seed: Seed) -> Bool {
  var index = 1
  var differs = false
  while index < 8 {
    if seed[index] != seed[0] { differs = true }
    index += 1
  }
  return differs && seed[0] != 0
}

func isZero(_ seed: Seed) -> Bool {
  var index = 0
  while index < 8 {
    if seed[index] != 0 { return false }
    index += 1
  }
  return true
}

func same(_ a: Seed, _ b: Seed) -> Bool {
  var index = 0
  while index < 8 {
    if a[index] != b[index] { return false }
    index += 1
  }
  return true
}

@_cdecl("probe_main")
public func probeMain() -> UInt64 {
  // 1. The processor's source.
  let hasRandom = instructionFeatures() >> 60 & 0xf == 1
  guard hasRandom, armEntropySourceKind(processorRandomOnEveryCPU: true, firmwareInterface: true) == .processor
  else { return 1 }
  guard ArmProcessorEntropy(processorRandomOnEveryCPU: false) == nil,
    var processor = ArmProcessorEntropy(processorRandomOnEveryCPU: true)
  else { return 2 }
  var processorHealth = ArmEntropyHealth()
  var first = Seed(repeating: 0)
  var second = Seed(repeating: 0)
  guard armFillEntropy(&first, from: &processor, health: &processorHealth, draws: 64) == .filled,
    armFillEntropy(&second, from: &processor, health: &processorHealth, draws: 64) == .filled
  else { return 3 }
  guard looksDrawn(first), looksDrawn(second), !same(first, second), !processorHealth.failed
  else { return 4 }
  guard firmware(callsWord) == 0 else { return 5 }

  // 2. Firmware's source.
  guard armEntropySourceKind(processorRandomOnEveryCPU: false, firmwareInterface: true) == .firmware,
    var source = ArmFirmwareEntropy(firmware: ArmSecureMonitorEntropyCalls())
  else { return 16 }
  guard source.version == ArmTRNGVersion(major: 1, minor: 0), firmware(callsWord) == 0
  else { return 17 }
  var health = ArmEntropyHealth()
  var seed = Seed(repeating: 0)
  guard armFillEntropy(&seed, from: &source, health: &health, draws: 8) == .filled else { return 18 }
  guard looksDrawn(seed), !same(seed, first), firmware(callsWord) == 3 else { return 19 }
  var again = Seed(repeating: 0)
  guard armFillEntropy(&again, from: &source, health: &health, draws: 8) == .filled,
    looksDrawn(again), !same(again, seed)
  else { return 20 }
  // Sixteen words are five calls of three and one word of a sixth.
  guard firmware(callsWord) == 6 else { return 21 }

  // 3. The call routine against firmware that overwrites x4-x17.
  var results = InlineArray<4, UInt64>(repeating: 0)
  var span = results.mutableSpan
  // Invariant: the span covers the four words of `results` for the call.
  let disturbed = span.withUnsafeMutableBufferPointer { buffer in
    // Invariant: an InlineArray of four words has a base address.
    unsafe callChecked(
      UInt64(ArmTRNGFunctionID.random64.rawValue), 192, 0, 0, buffer.baseAddress!)
  }
  guard disturbed == 0 else { return 32 }
  guard results[0] == 0, results[1] != 0, results[2] != 0, results[3] != 0,
    results[1] != results[2], results[2] != results[3]
  else { return 33 }
  guard firmware(strayWord) == 0 else { return 34 }

  // 4. No entropy for a while.
  guard var hungry = ArmFirmwareEntropy(firmware: ArmSecureMonitorEntropyCalls()) else { return 48 }
  var hungryHealth = ArmEntropyHealth()
  setFirmware(busyWord, 2)
  var starved = Seed(repeating: 7)
  // Two busy answers and eight words need ten draws; nine starve.
  guard armFillEntropy(&starved, from: &hungry, health: &hungryHealth, draws: 9) == .starved
  else { return 49 }
  guard isZero(starved), !hungryHealth.failed, firmware(busyWord) == 0 else { return 50 }
  guard armFillEntropy(&starved, from: &hungry, health: &hungryHealth, draws: 8) == .filled,
    looksDrawn(starved)
  else { return 51 }

  // 5. Firmware that refuses a draw.
  guard var refusedSource = ArmFirmwareEntropy(firmware: ArmSecureMonitorEntropyCalls())
  else { return 64 }
  var refusedHealth = ArmEntropyHealth()
  setFirmware(modeWord, 1)
  let before = firmware(callsWord)
  var refused = Seed(repeating: 7)
  guard armFillEntropy(&refused, from: &refusedSource, health: &refusedHealth, draws: 64) == .failed,
    isZero(refused), refusedHealth.failed, firmware(callsWord) == before + 1
  else { return 65 }
  setFirmware(modeWord, 0)
  guard refusedSource.draw() == .failed,
    armFillEntropy(&refused, from: &refusedSource, health: &refusedHealth, draws: 64) == .failed,
    firmware(callsWord) == before + 1
  else { return 66 }

  // 6. Firmware stuck at one value.
  guard var stuckSource = ArmFirmwareEntropy(firmware: ArmSecureMonitorEntropyCalls())
  else { return 80 }
  var stuckHealth = ArmEntropyHealth()
  setFirmware(modeWord, 2)
  var stuck = Seed(repeating: 7)
  guard armFillEntropy(&stuck, from: &stuckSource, health: &stuckHealth, draws: 64) == .failed,
    isZero(stuck), stuckHealth.failed
  else { return 81 }
  setFirmware(modeWord, 0)

  // 7. Other firmware.
  setFirmware(versionWord, 0x0002_0000)
  guard ArmFirmwareEntropy(firmware: ArmSecureMonitorEntropyCalls()) == nil else { return 96 }
  setFirmware(versionWord, 0xffff_ffff)
  guard ArmFirmwareEntropy(firmware: ArmSecureMonitorEntropyCalls()) == nil else { return 97 }
  setFirmware(versionWord, 0x0001_0000)
  guard ArmFirmwareEntropy(firmware: ArmSecureMonitorEntropyCalls()) != nil else { return 98 }
  return 0
}
