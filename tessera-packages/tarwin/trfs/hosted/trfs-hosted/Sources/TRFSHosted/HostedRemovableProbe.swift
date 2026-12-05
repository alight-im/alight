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

private enum HostedRemovableMountedVolume {
  case fat(FatFileSystem<HostedRemovableMedium>)
  case exFat(ExFatFileSystem<HostedRemovableMedium>)
}

extension HostedRemovableServer {
  private static func scan(
    device: HostedBlockDevice
  ) -> (media: SectorVolumeMedia<HostedBlockSectorMedia>, volumes: [HostedRemovableVolume])? {
    guard let medium = SectorVolumeMedia(medium: HostedBlockSectorMedia(device: device)),
      let map = RemovableVolumeMap.scan(
        media: medium, sectorBytes: HostedBlockDevice.blockBytes)
    else { return nil }
    return (medium, HostedRemovableProbe.volumes(media: medium, map: map))
  }

  private static func prepare(
    _ volume: HostedRemovableVolume,
    media: SectorVolumeMedia<HostedBlockSectorMedia>, readOnly: Bool,
    fatClock: @escaping () -> FatStamp,
    exFatClock: @escaping () -> ExFatStamp
  ) -> HostedRemovableMountedVolume? {
    guard let window = VolumeMediaWindow(
      medium: media, offset: volume.range.offset, byteCount: volume.range.byteCount)
    else { return nil }
    switch volume.format {
    case .fat:
      do { return .fat(try FatFileSystem(window, readOnly: readOnly, clock: fatClock)) }
      catch { return nil }
    case .exFat:
      do { return .exFat(try ExFatFileSystem(window, readOnly: readOnly, clock: exFatClock)) }
      catch { return nil }
    }
  }

  private static func serve(
    _ volume: HostedRemovableMountedVolume, epoch: UInt64,
    requests: consuming RingEndpoint, replies: consuming RingEndpoint
  ) -> HostedRemovableServerMount? {
    switch volume {
    case .fat(let mounted):
      guard let server = FatFileServer(
        handler: FatRequestHandler(mounted), epoch: epoch,
        requests: requests, replies: replies)
      else { return nil }
      return .fat(server)
    case .exFat(let mounted):
      guard let server = ExFatFileServer(
        handler: ExFatRequestHandler(mounted), epoch: epoch,
        requests: requests, replies: replies)
      else { return nil }
      return .exFat(server)
    }
  }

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
    guard epoch != 0, let scanned = scan(device: device) else { return nil }
    let mountReadOnly = readOnly || device.readOnly
    for volume in scanned.volumes {
      guard let prepared = prepare(
        volume, media: scanned.media, readOnly: mountReadOnly,
        fatClock: fatClock, exFatClock: exFatClock)
      else { continue }
      return serve(prepared, epoch: epoch, requests: requests, replies: replies)
    }
    return nil
  }

  /// Mount exactly one volume previously returned by `HostedRemovableProbe`.
  /// This is the launcher boundary for a disk with several mountable
  /// partitions: the composition scans once, starts one server for each
  /// volume it chooses, and each server re-authenticates that exact range
  /// and format against the live partition table before taking its ring.
  /// Equality includes the table entry, offset and length, so a changed or
  /// shifted table cannot silently mount different bytes under the old
  /// assignment. There is no fallback to another partition or to whole-media
  /// bytes when the exact candidate is absent or malformed.
  public static func mount(
    device: HostedBlockDevice, volume expected: HostedRemovableVolume,
    readOnly: Bool = false,
    fatClock: @escaping () -> FatStamp = { .epoch },
    exFatClock: @escaping () -> ExFatStamp = { .epoch },
    epoch: UInt64, requests: consuming RingEndpoint, replies: consuming RingEndpoint
  ) -> HostedRemovableServerMount? {
    guard epoch != 0, let scanned = scan(device: device),
      let volume = scanned.volumes.first(where: { $0 == expected }),
      let prepared = prepare(
        volume, media: scanned.media, readOnly: readOnly || device.readOnly,
        fatClock: fatClock, exFatClock: exFatClock)
    else { return nil }
    return serve(prepared, epoch: epoch, requests: requests, replies: replies)
  }
}
