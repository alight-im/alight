import TRFS
import TRFSCpuAes
import TRFSKeys
import TarwinSecurity

// Instantiates the keying path with concrete types so that the Embedded
// compiler specializes all of it: derivation in the keyring, the binding, and
// both ciphers keyed into caller-pinned storage.

struct Bracket: TrfsVectorBracket {
  mutating func enter() -> Bool { true }
  mutating func leave() {}
}

@_cdecl("trfs_keys_profile")
public func profile(
  slotMemory: UnsafeMutableRawPointer, count: Int, root: UInt64,
  context: UnsafeMutableRawPointer,
  portableMemory: UnsafeMutableRawPointer, cpuMemory: UnsafeMutableRawPointer
) -> UInt64 {
  let slots = slotMemory.assumingMemoryBound(to: KeyringSlot.self)
  let portable = portableMemory.assumingMemoryBound(to: TrfsAes256XtsCipher.self)
  let cpu = cpuMemory.assumingMemoryBound(to: TrfsCpuAesXtsCipher<Bracket>.self)
  guard var keyring = KernelKeyring(storage: .init(start: slots, count: count)),
    let parent = KernelKey(id: 1, kind: .hardwareRoot, reference: root),
    let identity = FilesystemVolumeIdentity(
      partitionLow: 1, partitionHigh: 2, firstSector: 0, sectorCount: 1024, keyEpoch: 1),
    let key = deriveFilesystemVolumeKey(
      parent: parent, identity: identity, objectID: 2,
      contextStorage: .init(start: context, count: filesystemVolumeKeyContextByteCount()),
      keyring: &keyring),
    let binding = TrfsVolumeKey.binding(of: key, mounting: identity)
  else { return 0 }
  if TrfsVolumeKey.keyCpu(
    cpu, with: key, mounting: identity, keyring: keyring, bracket: Bracket(),
    riscvScalarCrypto: true)
  {
    return binding.keyObject
  }
  return TrfsVolumeKey.keyPortable(portable, with: key, mounting: identity, keyring: keyring)
    ? binding.keyObject : 0
}
