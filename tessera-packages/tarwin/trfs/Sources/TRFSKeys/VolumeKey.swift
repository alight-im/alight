import TRFS
import TRFSCpuAes
import TarwinSecurity

/// How a mounted volume gets its key (Tarwin sections 20.3 and 25.7, TRFS.md
/// "Storage, keys and trust"): from a volume key object the security service
/// derived for exactly this partition, geometry and key epoch, and from
/// nowhere else. The mount hands in the trusted identity it is about to
/// mount; a key derived for another identity keys nothing.
///
/// The two AES-256 halves are lent by the kernel keyring for the length of
/// the schedule expansion. They are never copied out, never returned and
/// never reach a block link: what leaves this file is the binding (an object
/// number and geometry) and a cipher holding schedules in storage the mount
/// pinned.
public enum TrfsVolumeKey {
  /// The media binding of `key` for a mount of `identity`. Nil unless the
  /// key was derived for that identity, and nil for key epoch zero, which
  /// names no key generation.
  public static func binding(
    of key: borrowing FilesystemVolumeKey, mounting identity: FilesystemVolumeIdentity
  ) -> TrfsVolumeCryptoBinding? {
    guard key.identity == identity,
      let partition = TrfsPartitionIdentity(
        low: identity.partitionLow, high: identity.partitionHigh)
    else { return nil }
    return TrfsVolumeCryptoBinding(
      partition: partition, keyEpoch: identity.keyEpoch, keyObject: key.objectID,
      blocks: identity.sectorCount)
  }

  /// Key the portable cipher in `storage`, which is uninitialized pinned
  /// kernel memory. False leaves it uninitialized: the key is for another
  /// identity, is locked, retired or not a storage pair, or its halves are
  /// equal.
  public static func keyPortable(
    _ storage: UnsafeMutablePointer<TrfsAes256XtsCipher>,
    with key: borrowing FilesystemVolumeKey, mounting identity: FilesystemVolumeIdentity,
    keyring: borrowing KernelKeyring
  ) -> Bool {
    let object = key.objectID
    return key.operate(forMount: identity) { reference -> Bool? in
      keyring.withStoragePair(reference) { tweakKey, dataKey in
        guard
          let cipher = TrfsAes256XtsCipher(
            keyObject: object, tweakKey: tweakKey, dataKey: dataKey)
        else { return false }
        storage.initialize(to: cipher)
        return true
      }
    } ?? false
  }

  #if arch(x86_64) || arch(arm64) || arch(riscv64)
    /// Key the cipher that uses the CPU's AES instructions in `storage`
    /// (section 20.3 item 2). False as for `keyPortable`, and when the
    /// processor has no AES instructions or the vector bracket refuses; the
    /// mount then keys the portable cipher.
    public static func keyCpu<Bracket: TrfsVectorBracket>(
      _ storage: UnsafeMutablePointer<TrfsCpuAesXtsCipher<Bracket>>,
      with key: borrowing FilesystemVolumeKey, mounting identity: FilesystemVolumeIdentity,
      keyring: borrowing KernelKeyring, bracket: Bracket,
      riscvScalarCrypto: Bool = false
    ) -> Bool {
      let object = key.objectID
      return key.operate(forMount: identity) { reference -> Bool? in
        keyring.withStoragePair(reference) { tweakKey, dataKey in
          guard
            let cipher = TrfsCpuAesXtsCipher(
              keyObject: object, tweakKey: tweakKey, dataKey: dataKey, bracket: bracket,
              riscvScalarCrypto: riscvScalarCrypto)
          else { return false }
          storage.initialize(to: cipher)
          return true
        }
      } ?? false
    }
  #endif
}
