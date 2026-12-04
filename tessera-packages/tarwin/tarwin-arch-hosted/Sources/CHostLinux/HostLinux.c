#define _GNU_SOURCE
#include "CHostLinux.h"
#include <sys/epoll.h>
#include <sys/eventfd.h>
#include <sys/ioctl.h>
#include <sys/syscall.h>
#include <sys/timerfd.h>
#include <pthread.h>
#include <sched.h>
#include <unistd.h>

static uint32_t thl_events(uint32_t events) {
  uint32_t result = 0;
  if (events & THL_EPOLL_IN) result |= EPOLLIN;
  if (events & THL_EPOLL_OUT) result |= EPOLLOUT;
  if (events & THL_EPOLL_RDHUP) result |= EPOLLRDHUP;
  return result;
}

int thl_epoll_create(void) {
  return epoll_create1(EPOLL_CLOEXEC);
}

int thl_epoll_add(int epoll_fd, int fd, uint32_t events, uint64_t user) {
  struct epoll_event event = {0};
  event.events = thl_events(events);
  event.data.u64 = user;
  return epoll_ctl(epoll_fd, EPOLL_CTL_ADD, fd, &event);
}

int thl_epoll_modify(int epoll_fd, int fd, uint32_t events, uint64_t user) {
  struct epoll_event event = {0};
  event.events = thl_events(events);
  event.data.u64 = user;
  return epoll_ctl(epoll_fd, EPOLL_CTL_MOD, fd, &event);
}

int thl_epoll_delete(int epoll_fd, int fd) {
  return epoll_ctl(epoll_fd, EPOLL_CTL_DEL, fd, NULL);
}

int thl_epoll_wait(int epoll_fd, thl_event *events, int capacity, int timeout_ms) {
  struct epoll_event raw[64];
  if (capacity > 64) capacity = 64;
  int count = epoll_wait(epoll_fd, raw, capacity, timeout_ms);
  if (count <= 0) return count;
  for (int i = 0; i < count; ++i) {
    events[i].events = 0;
    if (raw[i].events & EPOLLIN) events[i].events |= THL_EPOLL_IN;
    if (raw[i].events & EPOLLOUT) events[i].events |= THL_EPOLL_OUT;
    if (raw[i].events & EPOLLERR) events[i].events |= THL_EPOLL_ERR;
    if (raw[i].events & EPOLLHUP) events[i].events |= THL_EPOLL_HUP;
    if (raw[i].events & EPOLLRDHUP) events[i].events |= THL_EPOLL_RDHUP;
    events[i].user = raw[i].data.u64;
  }
  return count;
}

int thl_eventfd_create(void) {
  return eventfd(0, EFD_CLOEXEC | EFD_NONBLOCK);
}

int thl_eventfd_signal(int fd) {
  uint64_t one = 1;
  return write(fd, &one, sizeof(one)) == (ssize_t)sizeof(one) ? 0 : -1;
}

int thl_timerfd_create(void) {
  return timerfd_create(CLOCK_MONOTONIC, TFD_CLOEXEC | TFD_NONBLOCK);
}

int thl_timerfd_set_absolute(int fd, uint64_t deadline_ns, uint64_t interval_ns) {
  struct itimerspec spec = {0};
  spec.it_value.tv_sec = (time_t)(deadline_ns / 1000000000ull);
  spec.it_value.tv_nsec = (long)(deadline_ns % 1000000000ull);
  spec.it_interval.tv_sec = (time_t)(interval_ns / 1000000000ull);
  spec.it_interval.tv_nsec = (long)(interval_ns % 1000000000ull);
  return timerfd_settime(fd, TFD_TIMER_ABSTIME, &spec, NULL);
}

int thl_pidfd_open(int pid) {
#ifdef SYS_pidfd_open
  return (int)syscall(SYS_pidfd_open, pid, 0);
#else
  return (int)syscall(__NR_pidfd_open, pid, 0);
#endif
}

int thl_fionread(int fd, int *bytes) {
  return ioctl(fd, FIONREAD, bytes);
}

int thl_affinity_cpu_count(void) {
  cpu_set_t set;
  CPU_ZERO(&set);
  if (sched_getaffinity(0, sizeof(set), &set) != 0) return -1;
  return CPU_COUNT(&set);
}

void thl_set_thread_name(const char *name) {
  pthread_setname_np(pthread_self(), name);
}
