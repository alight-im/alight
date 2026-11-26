import Foundation

/// TEMPORARY emergency compatibility with the pre-2026-11-26 numeric key
/// encoding production already contains.
///
/// The legacy format encoded every nonzero number's exponent one lower than
/// the KiraDB digits-left exponent. This switch exists only so the emergency
/// production restore can read and write that keyspace while the real data
/// migration is built. Remove it when production has migrated to the
/// specification encoding.
enum LegacyNumericKeyCompatibility {
  /// Whether this process uses the legacy numeric key encoding. The value is
  /// read once at first use so every key in one process uses one encoding.
  static let isEnabled = ProcessInfo.processInfo.environment["KWIFTDB_TEMPORARY_LEGACY_NUMBER_KEYS"] == "1"
}
