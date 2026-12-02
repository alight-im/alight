#include "CMeshScaleTunnel.h"

#include <errno.h>
#include <string.h>
#include <sys/ioctl.h>
#include <unistd.h>

#if defined(__APPLE__)

#include <sys/kern_control.h>
#include <sys/socket.h>
#include <sys/sys_domain.h>
#include <net/if_utun.h>

int meshscale_tunnel_open(char *name, size_t name_capacity) {
  int fd = socket(PF_SYSTEM, SOCK_DGRAM, SYSPROTO_CONTROL);
  if (fd < 0) return -errno;
  struct ctl_info info;
  memset(&info, 0, sizeof info);
  strlcpy(info.ctl_name, UTUN_CONTROL_NAME, sizeof info.ctl_name);
  if (ioctl(fd, CTLIOCGINFO, &info) < 0) {
    int error = errno;
    close(fd);
    return -error;
  }
  struct sockaddr_ctl address;
  memset(&address, 0, sizeof address);
  address.sc_len = sizeof address;
  address.sc_family = AF_SYSTEM;
  address.ss_sysaddr = AF_SYS_CONTROL;
  address.sc_id = info.ctl_id;
  address.sc_unit = 0;  // the kernel picks the next free utunN
  if (connect(fd, (struct sockaddr *)&address, sizeof address) < 0) {
    int error = errno;
    close(fd);
    return -error;
  }
  socklen_t length = (socklen_t)name_capacity;
  if (getsockopt(fd, SYSPROTO_CONTROL, UTUN_OPT_IFNAME, name, &length) < 0) {
    int error = errno;
    close(fd);
    return -error;
  }
  return fd;
}

#elif defined(__linux__)

#include <fcntl.h>
#include <net/if.h>

// From <linux/if_tun.h>, spelled out so the static musl SDK needs no
// kernel headers.
#define MESHSCALE_TUNSETIFF 0x400454ca
#define MESHSCALE_IFF_TUN 0x0001
#define MESHSCALE_IFF_NO_PI 0x1000

int meshscale_tunnel_open(char *name, size_t name_capacity) {
  int fd = open("/dev/net/tun", O_RDWR | O_CLOEXEC);
  if (fd < 0) return -errno;
  struct ifreq request;
  memset(&request, 0, sizeof request);
  request.ifr_flags = MESHSCALE_IFF_TUN | MESHSCALE_IFF_NO_PI;
  strncpy(request.ifr_name, name, IFNAMSIZ - 1);
  if (ioctl(fd, MESHSCALE_TUNSETIFF, &request) < 0) {
    int error = errno;
    close(fd);
    return -error;
  }
  strncpy(name, request.ifr_name, name_capacity - 1);
  name[name_capacity - 1] = '\0';
  return fd;
}

#else

int meshscale_tunnel_open(char *name, size_t name_capacity) {
  (void)name;
  (void)name_capacity;
  return -ENOTSUP;
}

#endif
