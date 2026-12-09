/// This client's release, sent with every request to the server in
/// `X-Cairn-Client`.
///
/// The server serves only clients at or above its minimum release and
/// answers older ones `426 Upgrade Required`, telling the user to install
/// the latest Cairn. Raise ``current`` whenever a client change must reach
/// every machine before the server relies on it; the server's minimum is
/// raised to match once the release is out.
public enum CairnClientRelease {
  /// Release 1: the daemon's background drift check asks only for what
  /// changed since its last check.
  public static let current = 1

  /// The request header carrying ``current``.
  public static let header = "X-Cairn-Client"
}
