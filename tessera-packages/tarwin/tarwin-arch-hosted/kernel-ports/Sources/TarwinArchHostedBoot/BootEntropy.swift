import TarwinArchHostedMachine
import TarwinBoot

/// Fill the boot information block's 64-byte seed from the hosted
/// processors' entropy instruction.
///
/// This is the hosted boot composition of Tarwin.md section 5.2's hardware
/// entropy row: eight seed words are drawn through `HostedMachineEntropy`
/// and health-checked by `hostedFillEntropyWords` before the boot block is
/// touched. The caller must execute on one of the machine's CPUs, as boot
/// code does on its boot processor. `health` is the source's continuing
/// health state: keep it for later fills from the same machine so a repeated
/// word across boots or reseeds is still caught. `draws` is the complete
/// draw budget, retries included; fewer than eight can never succeed. False
/// leaves `info` unchanged, whether the machine has no entropy source, the
/// caller is off its CPUs, the source starves or its health test fails.
///
/// The intermediate words and byte seed are erased on every path. The seed
/// is written in the boot information block's little-endian byte order, so
/// `transferBootEntropy` stores word `i`'s bytes in entropy word `i`.
public func transferHostedMachineBootEntropy(
  into info: inout BootInfo,
  machine: HostedMachine,
  health: inout HostedEntropyHealth,
  draws: Int
) -> Bool {
  var words = InlineArray<8, UInt64>(repeating: 0)
  var seed = InlineArray<64, UInt8>(repeating: 0)
  return withUnsafeMutableBytes(of: &seed) { seedBytes in
    defer {
      for index in 0..<8 { words[index] = 0 }
      seedBytes.initializeMemory(as: UInt8.self, repeating: 0)
    }
    guard var source = HostedMachineEntropy(machine: machine) else { return false }
    guard hostedFillEntropyWords(&words, from: &source, health: &health, draws: draws) == .filled
    else { return false }
    for wordIndex in 0..<8 {
      var word = words[wordIndex]
      for byteIndex in 0..<8 {
        seedBytes[wordIndex * 8 + byteIndex] = UInt8(truncatingIfNeeded: word)
        word >>= 8
      }
    }
    return transferBootEntropy(&info, seed: seedBytes)
  }
}
