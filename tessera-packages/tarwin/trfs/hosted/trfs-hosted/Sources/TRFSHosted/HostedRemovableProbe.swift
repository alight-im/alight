import TarwinBlockHosted
import TarwinExFAT
import TarwinFAT
import TarwinFsWire
import TarwinIPC
import TarwinReadOnlyFS

/// The byte-range medium of one partition or whole hosted removable image.
public typealias HostedRemovableMedium =
  VolumeMediaWindow<SectorVolumeMedia<HostedBlockSectorMedia>>

/// One removable range whose boot bytes name a file system this package can
/// serve. Partition layout is evidence only; the file-system constructor is
/// still the authoritative validation before a server exists.
public struct HostedRemovableVolume: Equatable {
  public enum Format: Equatable {
    case fat, exFat
  }

  public let range: RemovableVolumeRange
  public let format: Format
}

public enum HostedRemovableProbe {
  /// Scan the hosted image as a whole medium, an MBR disk or a GPT disk and
  /// probe each range in disk order. Unsupported and malformed file systems
  /// are absent from the answer; malformed partition geometry scans as no
  /// ranges rather than falling through to bytes outside the partition.
  public static func volumes(device: HostedBlockDevice) -> [HostedRemovableVolume] {
    guard let medium = SectorVolumeMedia(medium: HostedBlockSectorMedia(device: device)),
      let map = RemovableVolumeMap.scan(
        media: medium, sectorBytes: HostedBlockDevice.blockBytes)
    else { return [] }
    return volumes(media: medium, map: map)
  }

  static func volumes(
    media: SectorVolumeMedia<HostedBlockSectorMedia>, map: RemovableVolumeMap
  ) -> [HostedRemovableVolume] {
    var found: [HostedRemovableVolume] = []
    for range in map.volumes {
      guard let window = VolumeMediaWindow(
        medium: media, offset: range.offset, byteCount: range.byteCount),
        let format = format(window)
      else { continue }
      found.append(HostedRemovableVolume(range: range, format: format))
    }
    return found
  }

  private static func format<M: VolumeMedia>(_ media: M) -> HostedRemovableVolume.Format? {
    guard let boot = media.read(at: 0, count: 512), boot.count == 512,
      boot[510] == 0x55, boot[511] == 0xaa
    else { return nil }
    if Array(boot[3..<11]) == Array("EXFAT   ".utf8) { return .exFat }
    let bytesPerSector = Int(boot[11]) | Int(boot[12]) << 8
    guard boot[0] == 0xeb || boot[0] == 0xe9,
      bytesPerSector >= 512, bytesPerSector.nonzeroBitCount == 1
    else { return nil }
    return .fat
  }
}

/// One mounted removable server. The exact server type stays visible because
/// the two file-system implementations are distinct generic owners; the
/// launcher steps whichever one the probe and format validation produced.
public enum HostedRemovableServerMount: ~Copyable {
  case fat(FatFileServer<HostedRemovableMedium>)
  case exFat(ExFatFileServer<HostedRemovableMedium>)

  public var format: HostedRemovableVolume.Format {
    switch self {
    case .fat: return .fat
    case .exFat: return .exFat
    }
  }
}

extension HostedRemovableServer {
  /// Mount the first valid FAT or exFAT volume in disk order. Unsupported
  /// partitions before it do not hide it; a malformed candidate does not
  /// construct a partial server, and a malformed partition table never falls
  /// back to interpreting table bytes as a whole-disk file system.
  public static func mount(
    device: HostedBlockDevice, readOnly: Bool = false,
    fatClock: @escaping () -> FatStamp = { .epoch },
    exFatClock: @escaping () -> ExFatStamp = { .epoch },
    epoch: UInt64, requests: consuming RingEndpoint, replies: consuming RingEndpoint
  ) -> HostedRemovableServerMount? {
    guard epoch != 0,
      let medium = SectorVolumeMedia(medium: HostedBlockSectorMedia(device: device)),
      let map = RemovableVolumeMap.scan(
        media: medium, sectorBytes: HostedBlockDevice.blockBytes)
    else { return nil }
    let mountReadOnly = readOnly || device.readOnly
    for volume in HostedRemovableProbe.volumes(media: medium, map: map) {
      guard let window = VolumeMediaWindow(
        medium: medium, offset: volume.range.offset, byteCount: volume.range.byteCount)
      else { continue }
      switch volume.format {
      case .fat:
        do {
          let mounted = try FatFileSystem(window, readOnly: mountReadOnly, clock: fatClock)
          guard let server = FatFileServer(
            handler: FatRequestHandler(mounted), epoch: epoch,
            requests: requests, replies: replies)
          else { return nil }
          return .fat(server)
        } catch { continue }
      case .exFat:
        do {
          let mounted = try ExFatFileSystem(window, readOnly: mountReadOnly, clock: exFatClock)
          guard let server = ExFatFileServer(
            handler: ExFatRequestHandler(mounted), epoch: epoch,
            requests: requests, replies: replies)
          else { return nil }
          return .exFat(server)
        } catch { continue }
      }
    }
    return nil
  }
}
