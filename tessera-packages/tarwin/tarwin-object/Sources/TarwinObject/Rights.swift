/// LibTessera §3.3 generic rights bits as UInt64 masks.
public enum TarwinRights {
  public static let duplicate: UInt64 = 1 << 0
  public static let transfer: UInt64 = 1 << 1
  public static let read: UInt64 = 1 << 2
  public static let write: UInt64 = 1 << 3
  public static let map: UInt64 = 1 << 4
  public static let execute: UInt64 = 1 << 5
  public static let signal: UInt64 = 1 << 6
  public static let wait: UInt64 = 1 << 7
  public static let inspect: UInt64 = 1 << 8
  public static let manage: UInt64 = 1 << 9
  public static let setProperty: UInt64 = 1 << 10
  public static let enumerate: UInt64 = 1 << 11
  public static let create: UInt64 = 1 << 12
  public static let delete: UInt64 = 1 << 13
  public static let traverse: UInt64 = 1 << 14
  public static let grant: UInt64 = 1 << 15
  public static let same: UInt64 = .max
  public static let genericMask: UInt64 = 0xffff
  public static let validMask: UInt64 = 0xffff_ffff
  public static let defaultCreated: UInt64 =
    duplicate | transfer | read | write | signal | wait | inspect | manage | setProperty
}

/// LibTessera §3.4 signal bits as UInt32 masks.
public enum TarwinSignal {
  public static let readable: UInt32 = 1 << 0
  public static let writable: UInt32 = 1 << 1
  public static let peerClosed: UInt32 = 1 << 2
  public static let signaled: UInt32 = 1 << 3
  public static let terminated: UInt32 = 1 << 4
  public static let error: UInt32 = 1 << 5
  public static let overrun: UInt32 = 1 << 6
  public static let user0: UInt32 = 1 << 24
  public static let userMask: UInt32 = 0xff00_0000
}
