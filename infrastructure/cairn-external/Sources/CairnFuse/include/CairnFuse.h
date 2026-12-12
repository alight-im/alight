/* CairnFuse — libfuse3 `fuse_lowlevel` bindings for the Swift `Backing`
 * engine (`client/src/fuse.rs`'s `Fs(Backing)` and
 * `fuser::BackgroundSession`, ported so the session and request plumbing
 * stay C while every filesystem op is a callback into Swift).
 *
 * Everything replies through `cairn_fuse_reply_*` with the request the
 * callback received; replies may be made on any thread, after the
 * callback returns — teardown is `cairn_fuse_shutdown` (no callback is in
 * flight after it), then `cairn_fuse_destroy` once every dispatched
 * request has been answered. `forget` is the one callback without a
 * request: it balances the lookup reference a successful entry reply took.
 */
#ifndef CAIRN_FUSE_H
#define CAIRN_FUSE_H

#include <stddef.h>
#include <stdint.h>
#include <sys/types.h>

#ifdef __cplusplus
extern "C" {
#endif

/* An in-flight request (`fuse_req_t`). */
typedef struct cairn_fuse_request *cairn_fuse_request_t;

/* A mounted session (`fuse_session_t` plus its worker threads). */
typedef struct cairn_fuse_session *cairn_fuse_session_t;

/* One inode and lookup count in a batch forget. */
typedef struct {
  uint64_t ino;
  uint64_t nlookup;
} cairn_fuse_forget_t;

/* A flat `struct stat`: `mode` is `S_IFMT | permissions`, times are
 * sec/nsec pairs — `to_attr` in fuse.rs. */
typedef struct {
  uint64_t ino;
  uint64_t size;
  uint32_t mode;
  uint32_t uid;
  uint32_t gid;
  uint32_t nlink;
  int64_t atime_sec, atime_nsec;
  int64_t mtime_sec, mtime_nsec;
  int64_t ctime_sec, ctime_nsec;
} cairn_fuse_stat_t;

/* A `setattr` request: `valid` is the kernel's `FUSE_SET_ATTR_*` mask;
 * `*_now` flags mean the current time. */
typedef struct {
  int32_t valid;
  uint32_t mode;
  uint64_t size;
  int64_t atime_sec, atime_nsec;
  int64_t mtime_sec, mtime_nsec;
} cairn_fuse_setattr_t;

/* The `fuse_lowlevel_ops` table, minus the plumbing — every op the Rust
 * `Filesystem` impl answers. `context` is the pointer `cairn_fuse_mount`
 * was given. */
typedef struct {
  void (*lookup)(void *context, cairn_fuse_request_t req, uint64_t parent,
                 const char *name);
  void (*getattr)(void *context, cairn_fuse_request_t req, uint64_t ino);
  void (*setattr)(void *context, cairn_fuse_request_t req, uint64_t ino,
                  const cairn_fuse_setattr_t *attr);
  void (*readlink)(void *context, cairn_fuse_request_t req, uint64_t ino);
  void (*mkdir)(void *context, cairn_fuse_request_t req, uint64_t parent,
                const char *name, uint32_t mode, uint32_t umask);
  void (*unlink)(void *context, cairn_fuse_request_t req, uint64_t parent,
                 const char *name);
  void (*rmdir)(void *context, cairn_fuse_request_t req, uint64_t parent,
                const char *name);
  void (*symlink)(void *context, cairn_fuse_request_t req, const char *target,
                  uint64_t parent, const char *name);
  void (*rename)(void *context, cairn_fuse_request_t req, uint64_t parent,
                 const char *name, uint64_t new_parent, const char *new_name);
  void (*open)(void *context, cairn_fuse_request_t req, uint64_t ino,
               int32_t flags);
  void (*read)(void *context, cairn_fuse_request_t req, uint64_t ino,
               uint64_t size, int64_t offset);
  void (*write)(void *context, cairn_fuse_request_t req, uint64_t ino,
                const uint8_t *data, size_t length, int64_t offset);
  void (*flush)(void *context, cairn_fuse_request_t req, uint64_t ino);
  void (*fsync)(void *context, cairn_fuse_request_t req, uint64_t ino,
                int32_t datasync);
  void (*readdir)(void *context, cairn_fuse_request_t req, uint64_t ino,
                  uint64_t size, int64_t offset);
  void (*create)(void *context, cairn_fuse_request_t req, uint64_t parent,
                 const char *name, uint32_t mode, uint32_t umask, int32_t flags);
  /* The last close of one `open`/`create`: a file removed while open keeps
   * its contents until then. */
  void (*release)(void *context, cairn_fuse_request_t req, uint64_t ino);
  /* The kernel dropped `nlookup` lookup references to `ino`. There is no
   * reply; when they were the removed file's last use, its contents go. */
  void (*forget)(void *context, uint64_t ino, uint64_t nlookup);
  /* The same references forgotten in one kernel batch (`rm -rf` of a
   * large tree is thousands): one callback, not one task per inode. */
  void (*forget_multi)(void *context, size_t count, const cairn_fuse_forget_t *forgets);
} cairn_fuse_ops;

/* Replies — each forwards to the `fuse_reply_*` of the same shape;
 * `errno` is the POSIX error number (0 = success). */
int cairn_fuse_reply_err(cairn_fuse_request_t req, int err);
int cairn_fuse_reply_entry(cairn_fuse_request_t req, const cairn_fuse_stat_t *attr,
                           double attr_timeout);
int cairn_fuse_reply_attr(cairn_fuse_request_t req, const cairn_fuse_stat_t *attr,
                          double attr_timeout);
int cairn_fuse_reply_create(cairn_fuse_request_t req, const cairn_fuse_stat_t *attr,
                            double attr_timeout, uint64_t file_handle);
int cairn_fuse_reply_open(cairn_fuse_request_t req, uint64_t file_handle);
int cairn_fuse_reply_buf(cairn_fuse_request_t req, const void *data, size_t length);
int cairn_fuse_reply_write(cairn_fuse_request_t req, size_t written);
int cairn_fuse_reply_readlink(cairn_fuse_request_t req, const char *target);

/* A directory stream (`fuser::ReplyDirectory`): entries are added until
 * the request's `size` cap, then `cairn_fuse_dirents_reply` sends and
 * frees the buffer. */
typedef struct cairn_fuse_dirents *cairn_fuse_dirents_t;
cairn_fuse_dirents_t cairn_fuse_dirents_new(void);
/* Adds `name` whose next-offset token is `next_offset`; returns 0 when
 * the entry does not fit the request's `max_size` (the caller stops and
 * replies with what fit). */
int cairn_fuse_dirents_add(cairn_fuse_dirents_t stream, cairn_fuse_request_t req,
                           const char *name, const cairn_fuse_stat_t *attr,
                           uint64_t next_offset, size_t max_size);
void cairn_fuse_dirents_reply(cairn_fuse_dirents_t stream, cairn_fuse_request_t req);
void cairn_fuse_dirents_free(cairn_fuse_dirents_t stream);

/* Mounts `mountpoint` (`fsname=cairn subtype=cairn default_permissions`)
 * and starts `threads` request workers. `ops` is copied. NULL on failure. */
cairn_fuse_session_t cairn_fuse_mount(const cairn_fuse_ops *ops, void *context,
                                      const char *mountpoint, int32_t threads);

/* Unmounts and joins the workers: no callback runs after this returns,
 * and the kernel sends no new requests. Replies for requests dispatched
 * before it may still be in flight on other threads, so the session must
 * not be destroyed until they have answered — `cairn_fuse_destroy` is the
 * caller's once they have. */
void cairn_fuse_shutdown(cairn_fuse_session_t session);

/* Destroys and frees a shut-down session. Every request it was given
 * must have been answered by now: a reply through a destroyed session
 * writes through freed memory. */
void cairn_fuse_destroy(cairn_fuse_session_t session);

/* Reserves disk space without extending the visible file size. */
int cairn_linux_reserve_space(int descriptor, off_t offset, off_t length);

/* Linux xattr calls used by the backing store; glibc does not expose
 * sys/xattr.h through Swift's Glibc module. */
ssize_t cairn_linux_getxattr(const char *path, const char *name, void *value,
                             size_t size);
ssize_t cairn_linux_listxattr(const char *path, void *list, size_t size);
int cairn_linux_setxattr(const char *path, const char *name, const void *value,
                         size_t size, int flags);
int cairn_linux_removexattr(const char *path, const char *name);

#ifdef __cplusplus
}
#endif

#endif /* CAIRN_FUSE_H */
