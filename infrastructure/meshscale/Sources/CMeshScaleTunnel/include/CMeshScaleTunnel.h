#ifndef CMESHSCALE_TUNNEL_H
#define CMESHSCALE_TUNNEL_H

#include <stddef.h>

/// Opens the kernel's layer-3 tunnel device: `/dev/net/tun` on Linux (an
/// `IFF_TUN | IFF_NO_PI` interface named `name`, or a kernel-chosen name
/// when `name` is empty) and a `utun` control socket on Apple platforms
/// (always kernel-named). The interface's name is written back into `name`.
///
/// Returns the file descriptor, or `-errno` on failure. Lives in C because
/// the `ioctl` request macros (`TUNSETIFF`, `CTLIOCGINFO`) don't import
/// into Swift and `ioctl` itself is variadic.
int meshscale_tunnel_open(char *name, size_t name_capacity);

#endif
