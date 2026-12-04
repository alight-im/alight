import TarwinSecurity

// The boot information block's security byte is decoded once, in
// TarwinSecurity, because the loader's image trust and the security
// service's attestation mode must never develop two readings of it. The
// loader names remain for the image-loading interface.
public typealias LoaderBootSecurityState = BootSecurityState
