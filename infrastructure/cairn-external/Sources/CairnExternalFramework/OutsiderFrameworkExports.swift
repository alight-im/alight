// CairnClient historically contained the wire client and value types now
// implemented by CairnAPIExternalFramework. Keep those symbols visible to
// existing CairnClient consumers while new public consumers depend on the
// outsider target directly.
@_exported import CairnAPIExternalFramework
