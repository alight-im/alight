import Tarboot
import Testing

private func writePath(_ selection: ProtectedBootSelection, into storage: inout [UInt16]) -> Int? {
  storage.withUnsafeMutableBufferPointer { writeBootSetPath(selection, into: $0) }
}

private func writeSignaturePath(_ selection: ProtectedBootSelection, into storage: inout [UInt16]) -> Int? {
  storage.withUnsafeMutableBufferPointer { writeBootSetSignaturePath(selection, into: $0) }
}

private func utf16(_ count: Int?, _ output: [UInt16]) -> [UInt16]? {
  guard let count else { return nil }
  return Array(output.prefix(count))
}

@Test func bootSetPathsNameExactlyTheSelectedProtectedObject() {
  var storage = [UInt16](repeating: 0xffff, count: maximumBootSetPathUTF16Count)
  let a = utf16(writePath(.slot(.a), into: &storage), storage)
  let b = utf16(writePath(.slot(.b), into: &storage), storage)
  let recovery = utf16(writePath(.recovery, into: &storage), storage)

  #expect(a == Array("\\EFI\\TARWIN\\BOOT-A.TIR".utf16) + [0])
  #expect(b == Array("\\EFI\\TARWIN\\BOOT-B.TIR".utf16) + [0])
  #expect(recovery == Array("\\EFI\\TARWIN\\BOOT-RECOVERY.TIR".utf16) + [0])
  #expect(a != b && a != recovery && b != recovery)
  for path in [a, b, recovery] {
    guard let path else {
      Issue.record("expected a boot-set path")
      continue
    }
    #expect(path.count <= maximumBootSetPathUTF16Count)
    #expect(path.last == 0)
    #expect(!path.dropLast().contains(0))
    #expect(!path.contains(UInt16(Character("/").asciiValue!)))
    #expect(!path.contains(UInt16(Character(":").asciiValue!)))
  }
  #expect(writePath(.persistenceUncertain, into: &storage) == nil)

  let sigA = utf16(writeSignaturePath(.slot(.a), into: &storage), storage)
  let sigB = utf16(writeSignaturePath(.slot(.b), into: &storage), storage)
  let sigRecovery = utf16(writeSignaturePath(.recovery, into: &storage), storage)
  #expect(sigA == Array("\\EFI\\TARWIN\\BOOT-A.SIG".utf16) + [0])
  #expect(sigB == Array("\\EFI\\TARWIN\\BOOT-B.SIG".utf16) + [0])
  #expect(sigRecovery == Array("\\EFI\\TARWIN\\BOOT-RECOVERY.SIG".utf16) + [0])
  #expect(sigA != sigB && sigA != sigRecovery && sigB != sigRecovery)
  #expect(writeSignaturePath(.persistenceUncertain, into: &storage) == nil)

  #expect(bootSetUsesRecoveryVolume(.slot(.a)) == false)
  #expect(bootSetUsesRecoveryVolume(.slot(.b)) == false)
  #expect(bootSetUsesRecoveryVolume(.recovery) == true)
  #expect(bootSetUsesRecoveryVolume(.persistenceUncertain) == nil)
}

@Test func bootSetPathRequiresEnoughFixedStorage() {
  var short = [UInt16](repeating: 0xffff, count: 4)
  #expect(writePath(.slot(.a), into: &short) == nil)

  var exact = [UInt16](repeating: 0xffff, count: maximumBootSetPathUTF16Count)
  let count = writePath(.recovery, into: &exact)
  #expect(count == "\\EFI\\TARWIN\\BOOT-RECOVERY.TIR".utf16.count + 1)
  guard let count else { return }
  var clipped = [UInt16](repeating: 0xffff, count: count - 1)
  #expect(writePath(.recovery, into: &clipped) == nil)
  #expect(writeSignaturePath(.recovery, into: &clipped) == nil)
}
