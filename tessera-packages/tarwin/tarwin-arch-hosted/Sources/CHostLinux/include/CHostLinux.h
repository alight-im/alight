#ifndef C_HOST_LINUX_H
#define C_HOST_LINUX_H
#include <stdint.h>

enum {
  THL_EPOLL_IN = 0x001,
  THL_EPOLL_OUT = 0x004,
  THL_EPOLL_ERR = 0x008,
  THL_EPOLL_HUP = 0x010,
  THL_EPOLL_RDHUP = 0x2000
};

typedef struct {
  uint32_t events;
  uint64_t user;
} thl_event;

int thl_epoll_create(void);
int thl_epoll_add(int epoll_fd, int fd, uint32_t events, uint64_t user);
int thl_epoll_modify(int epoll_fd, int fd, uint32_t events, uint64_t user);
int thl_epoll_delete(int epoll_fd, int fd);
int thl_epoll_wait(int epoll_fd, thl_event *events, int capacity, int timeout_ms);
int thl_eventfd_create(void);
int thl_eventfd_signal(int fd);
int thl_timerfd_create(void);
int thl_timerfd_set_absolute(int fd, uint64_t deadline_ns, uint64_t interval_ns);
int thl_pidfd_open(int pid);
int thl_fionread(int fd, int *bytes);
int thl_affinity_cpu_count(void);
void thl_set_thread_name(const char *name);

#endif
