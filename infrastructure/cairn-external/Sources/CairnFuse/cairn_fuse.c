/* CairnFuse — the `fuse_lowlevel` side of the Linux projection.
 *
 * `fuse.rs` drove fuser: a session over `Backing` on a pool of threads,
 * mounted `fsname=cairn subtype=cairn default_permissions`. This keeps
 * that shape: each `fuse_lowlevel_ops` entry unwraps the request and
 * forwards to the Swift callback table `cairn_fuse_mount` recorded.
 */

#ifndef _GNU_SOURCE
#define _GNU_SOURCE
#endif
#define FUSE_USE_VERSION 31

#if defined(__has_include) && !__has_include(<fuse3/fuse_lowlevel.h>)
/* Headers taken straight from a libfuse source checkout (syntax checks,
 * development machines); installed systems keep them under `fuse3/`. */
#include <fuse_lowlevel.h>
#include <fuse_opt.h>
#else
#include <fuse3/fuse_lowlevel.h>
#include <fuse3/fuse_opt.h>
#endif

#include <errno.h>
#include <fcntl.h>
#include <pthread.h>
#include <stdlib.h>
#include <string.h>
#include <sys/xattr.h>
#include <unistd.h>

#include "CairnFuse.h"

/* `struct stat`'s per-stamp `timespec` member: `st_atim` under glibc,
 * `st_atimespec` on Darwin and the BSDs. */
#if defined(__APPLE__) || defined(__FreeBSD__) || defined(__NetBSD__) ||       \
    defined(__OpenBSD__) || defined(__DragonFly__)
#define CAIRN_ST_ATIM st_atimespec
#define CAIRN_ST_MTIM st_mtimespec
#define CAIRN_ST_CTIM st_ctimespec
#else
#define CAIRN_ST_ATIM st_atim
#define CAIRN_ST_MTIM st_mtim
#define CAIRN_ST_CTIM st_ctim
#endif

/* ---------------------------------------------------------------------------
 * The session
 * ------------------------------------------------------------------------ */

struct cairn_fuse_session {
  struct fuse_session *session;
  struct fuse_args args;
  cairn_fuse_ops ops;
  void *context;
  int32_t worker_count;
  pthread_t workers[];
};

struct cairn_fuse_dirents {
  char *buffer;
  size_t length;
  size_t capacity;
};

static void cairn_to_stat(const cairn_fuse_stat_t *in, struct stat *out) {
  memset(out, 0, sizeof(*out));
  out->st_ino = in->ino;
  out->st_size = (off_t)in->size;
  out->st_mode = in->mode;
  out->st_uid = (uid_t)in->uid;
  out->st_gid = (gid_t)in->gid;
  out->st_nlink = (nlink_t)in->nlink;
  out->CAIRN_ST_ATIM.tv_sec = (time_t)in->atime_sec;
  out->CAIRN_ST_ATIM.tv_nsec = (long)in->atime_nsec;
  out->CAIRN_ST_MTIM.tv_sec = (time_t)in->mtime_sec;
  out->CAIRN_ST_MTIM.tv_nsec = (long)in->mtime_nsec;
  out->CAIRN_ST_CTIM.tv_sec = (time_t)in->ctime_sec;
  out->CAIRN_ST_CTIM.tv_nsec = (long)in->ctime_nsec;
}

static struct cairn_fuse_session *cairn_session_of(fuse_req_t req) {
  return (struct cairn_fuse_session *)fuse_req_userdata(req);
}

/* ---------------------------------------------------------------------------
 * fuse_lowlevel_ops → the Swift callback table
 * ------------------------------------------------------------------------ */

static void cairn_ll_lookup(fuse_req_t req, fuse_ino_t parent, const char *name) {
  struct cairn_fuse_session *session = cairn_session_of(req);
  session->ops.lookup(session->context, (cairn_fuse_request_t)req, parent, name);
}

static void cairn_ll_getattr(fuse_req_t req, fuse_ino_t ino, struct fuse_file_info *info) {
  (void)info;
  struct cairn_fuse_session *session = cairn_session_of(req);
  session->ops.getattr(session->context, (cairn_fuse_request_t)req, ino);
}

static void cairn_ll_setattr(fuse_req_t req, fuse_ino_t ino, struct stat *attr,
                             int to_set, struct fuse_file_info *info) {
  (void)info;
  struct cairn_fuse_session *session = cairn_session_of(req);
  cairn_fuse_setattr_t fields;
  memset(&fields, 0, sizeof(fields));
  fields.valid = to_set;
  fields.mode = attr->st_mode;
  fields.size = (uint64_t)attr->st_size;
  fields.atime_sec = attr->CAIRN_ST_ATIM.tv_sec;
  fields.atime_nsec = attr->CAIRN_ST_ATIM.tv_nsec;
  fields.mtime_sec = attr->CAIRN_ST_MTIM.tv_sec;
  fields.mtime_nsec = attr->CAIRN_ST_MTIM.tv_nsec;
  session->ops.setattr(session->context, (cairn_fuse_request_t)req, ino, &fields);
}

static void cairn_ll_readlink(fuse_req_t req, fuse_ino_t ino) {
  struct cairn_fuse_session *session = cairn_session_of(req);
  session->ops.readlink(session->context, (cairn_fuse_request_t)req, ino);
}

static void cairn_ll_mkdir(fuse_req_t req, fuse_ino_t parent, const char *name,
                           mode_t mode) {
  struct cairn_fuse_session *session = cairn_session_of(req);
  session->ops.mkdir(session->context, (cairn_fuse_request_t)req, parent, name,
                     (uint32_t)mode, fuse_req_ctx(req)->umask);
}

static void cairn_ll_unlink(fuse_req_t req, fuse_ino_t parent, const char *name) {
  struct cairn_fuse_session *session = cairn_session_of(req);
  session->ops.unlink(session->context, (cairn_fuse_request_t)req, parent, name);
}

static void cairn_ll_rmdir(fuse_req_t req, fuse_ino_t parent, const char *name) {
  struct cairn_fuse_session *session = cairn_session_of(req);
  session->ops.rmdir(session->context, (cairn_fuse_request_t)req, parent, name);
}

static void cairn_ll_symlink(fuse_req_t req, const char *target, fuse_ino_t parent,
                             const char *name) {
  struct cairn_fuse_session *session = cairn_session_of(req);
  session->ops.symlink(session->context, (cairn_fuse_request_t)req, target, parent,
                       name);
}

static void cairn_ll_rename(fuse_req_t req, fuse_ino_t parent, const char *name,
                            fuse_ino_t new_parent, const char *new_name,
                            unsigned int flags) {
  (void)flags;
  struct cairn_fuse_session *session = cairn_session_of(req);
  session->ops.rename(session->context, (cairn_fuse_request_t)req, parent, name,
                      new_parent, new_name);
}

static void cairn_ll_open(fuse_req_t req, fuse_ino_t ino, struct fuse_file_info *info) {
  struct cairn_fuse_session *session = cairn_session_of(req);
  session->ops.open(session->context, (cairn_fuse_request_t)req, ino, info->flags);
}

static void cairn_ll_read(fuse_req_t req, fuse_ino_t ino, size_t size, off_t offset,
                          struct fuse_file_info *info) {
  (void)info;
  struct cairn_fuse_session *session = cairn_session_of(req);
  session->ops.read(session->context, (cairn_fuse_request_t)req, ino, size, offset);
}

static void cairn_ll_write(fuse_req_t req, fuse_ino_t ino, const char *data,
                           size_t length, off_t offset, struct fuse_file_info *info) {
  (void)info;
  struct cairn_fuse_session *session = cairn_session_of(req);
  session->ops.write(session->context, (cairn_fuse_request_t)req, ino,
                     (const uint8_t *)data, length, offset);
}

static void cairn_ll_flush(fuse_req_t req, fuse_ino_t ino, struct fuse_file_info *info) {
  (void)info;
  struct cairn_fuse_session *session = cairn_session_of(req);
  session->ops.flush(session->context, (cairn_fuse_request_t)req, ino);
}

static void cairn_ll_release(fuse_req_t req, fuse_ino_t ino, struct fuse_file_info *info) {
  (void)info;
  struct cairn_fuse_session *session = cairn_session_of(req);
  session->ops.release(session->context, (cairn_fuse_request_t)req, ino);
}

static void cairn_ll_forget(fuse_req_t req, fuse_ino_t ino, uint64_t nlookup) {
  struct cairn_fuse_session *session = cairn_session_of(req);
  /* A forget has no reply: it only balances the lookup references taken
   * by successful entry replies. */
  session->ops.forget(session->context, ino, nlookup);
}

static void cairn_ll_forget_multi(fuse_req_t req, size_t count,
                                  struct fuse_forget_data *forgets) {
  struct cairn_fuse_session *session = cairn_session_of(req);
  /* Same shape in the same order (`ino`, then `nlookup`), handed across as
   * one batch so a large removal does not fan out into a task per inode. */
  session->ops.forget_multi(session->context, count, (const cairn_fuse_forget_t *)forgets);
}

static void cairn_ll_fsync(fuse_req_t req, fuse_ino_t ino, int datasync,
                           struct fuse_file_info *info) {
  (void)info;
  struct cairn_fuse_session *session = cairn_session_of(req);
  session->ops.fsync(session->context, (cairn_fuse_request_t)req, ino, datasync);
}

static void cairn_ll_readdir(fuse_req_t req, fuse_ino_t ino, size_t size, off_t offset,
                             struct fuse_file_info *info) {
  (void)info;
  struct cairn_fuse_session *session = cairn_session_of(req);
  session->ops.readdir(session->context, (cairn_fuse_request_t)req, ino, size, offset);
}

static void cairn_ll_create(fuse_req_t req, fuse_ino_t parent, const char *name,
                            mode_t mode, struct fuse_file_info *info) {
  struct cairn_fuse_session *session = cairn_session_of(req);
  /* The caller's umask rides in the request context — where fuser's
   * `create`/`mkdir` get it for `mode & !umask`. */
  session->ops.create(session->context, (cairn_fuse_request_t)req, parent, name,
                      (uint32_t)mode, fuse_req_ctx(req)->umask, info->flags);
}

/* ---------------------------------------------------------------------------
 * Replies
 * ------------------------------------------------------------------------ */

int cairn_fuse_reply_err(cairn_fuse_request_t req, int err) {
  return fuse_reply_err((fuse_req_t)req, err);
}

int cairn_fuse_reply_entry(cairn_fuse_request_t req, const cairn_fuse_stat_t *attr,
                           double attr_timeout) {
  struct fuse_entry_param param;
  memset(&param, 0, sizeof(param));
  param.ino = attr->ino;
  param.generation = 0;
  cairn_to_stat(attr, &param.attr);
  param.attr_timeout = attr_timeout;
  param.entry_timeout = attr_timeout;
  return fuse_reply_entry((fuse_req_t)req, &param);
}

int cairn_fuse_reply_attr(cairn_fuse_request_t req, const cairn_fuse_stat_t *attr,
                          double attr_timeout) {
  struct stat st;
  cairn_to_stat(attr, &st);
  return fuse_reply_attr((fuse_req_t)req, &st, attr_timeout);
}

int cairn_fuse_reply_create(cairn_fuse_request_t req, const cairn_fuse_stat_t *attr,
                            double attr_timeout, uint64_t file_handle) {
  struct fuse_entry_param param;
  struct fuse_file_info info;
  memset(&param, 0, sizeof(param));
  memset(&info, 0, sizeof(info));
  param.ino = attr->ino;
  param.generation = 0;
  cairn_to_stat(attr, &param.attr);
  param.attr_timeout = attr_timeout;
  param.entry_timeout = attr_timeout;
  info.fh = file_handle;
  return fuse_reply_create((fuse_req_t)req, &param, &info);
}

int cairn_fuse_reply_open(cairn_fuse_request_t req, uint64_t file_handle) {
  struct fuse_file_info info;
  memset(&info, 0, sizeof(info));
  info.fh = file_handle;
  return fuse_reply_open((fuse_req_t)req, &info);
}

int cairn_fuse_reply_buf(cairn_fuse_request_t req, const void *data, size_t length) {
  return fuse_reply_buf((fuse_req_t)req, (const char *)data, length);
}

int cairn_fuse_reply_write(cairn_fuse_request_t req, size_t written) {
  return fuse_reply_write((fuse_req_t)req, written);
}

int cairn_fuse_reply_readlink(cairn_fuse_request_t req, const char *target) {
  return fuse_reply_readlink((fuse_req_t)req, target);
}

/* ---------------------------------------------------------------------------
 * Directory streams
 * ------------------------------------------------------------------------ */

cairn_fuse_dirents_t cairn_fuse_dirents_new(void) {
  struct cairn_fuse_dirents *stream = calloc(1, sizeof(*stream));
  return stream;
}

static int cairn_dirents_grow(struct cairn_fuse_dirents *stream, size_t needed) {
  size_t capacity = stream->capacity ? stream->capacity : 4096;
  while (capacity - stream->length < needed) {
    capacity *= 2;
  }
  char *grown = realloc(stream->buffer, capacity);
  if (!grown) {
    return -1;
  }
  stream->buffer = grown;
  stream->capacity = capacity;
  return 0;
}

int cairn_fuse_dirents_add(cairn_fuse_dirents_t stream, cairn_fuse_request_t req,
                           const char *name, const cairn_fuse_stat_t *attr,
                           uint64_t next_offset, size_t max_size) {
  if (!stream) {
    return 0;
  }
  struct stat st;
  cairn_to_stat(attr, &st);
  /* `fuse_add_direntry` answers how much room the entry takes — a NULL
   * buffer just measures; grow until it fits or the request's `size`
   * cap would be exceeded. */
  for (;;) {
    size_t room = stream->capacity - stream->length;
    char *tail = room ? stream->buffer + stream->length : NULL;
    size_t need = fuse_add_direntry((fuse_req_t)req, tail, room, name, &st,
                                    (off_t)next_offset);
    if (stream->length + need > max_size) {
      return 0;
    }
    if (need <= stream->capacity - stream->length) {
      stream->length += need;
      return 1;
    }
    if (cairn_dirents_grow(stream, need) != 0) {
      return 0;
    }
  }
}

void cairn_fuse_dirents_reply(cairn_fuse_dirents_t stream, cairn_fuse_request_t req) {
  if (!stream) {
    fuse_reply_err((fuse_req_t)req, ENOMEM);
    return;
  }
  fuse_reply_buf((fuse_req_t)req, stream->buffer, stream->length);
  cairn_fuse_dirents_free(stream);
}

void cairn_fuse_dirents_free(cairn_fuse_dirents_t stream) {
  if (!stream) {
    return;
  }
  free(stream->buffer);
  free(stream);
}

/* ---------------------------------------------------------------------------
 * Mount / unmount
 * ------------------------------------------------------------------------ */

static void *cairn_fuse_worker(void *argument) {
  struct cairn_fuse_session *session = argument;
  /* Each worker runs the public receive/process pair — the same split
   * `fuse_session_loop_mt`'s own workers run — so `threads` maps 1:1
   * onto fuser's `config.n_threads` and requests dispatch in parallel.
   * (`fuse_session_loop` itself is documented as a per-session,
   * single-threaded loop.) */
  struct fuse_buf buffer;
  memset(&buffer, 0, sizeof(buffer));
  while (!fuse_session_exited(session->session)) {
    int result = fuse_session_receive_buf(session->session, &buffer);
    if (result == -EINTR) {
      continue;
    }
    if (result <= 0) {
      break;
    }
    fuse_session_process_buf(session->session, &buffer);
  }
  /* `fuse_session_receive_buf` gives callers a malloc()ed scratch buffer
   * to free — the internal `fuse_buf_free` would mis-free it. */
  free(buffer.mem);
  return NULL;
}

cairn_fuse_session_t cairn_fuse_mount(const cairn_fuse_ops *ops, void *context,
                                      const char *mountpoint, int32_t threads) {
  if (threads < 1) {
    threads = 1;
  }
  struct cairn_fuse_session *session =
      calloc(1, sizeof(*session) + (size_t)threads * sizeof(pthread_t));
  if (!session) {
    return NULL;
  }
  session->ops = *ops;
  session->context = context;
  session->worker_count = 0;

  session->args = (struct fuse_args)FUSE_ARGS_INIT(0, NULL);
  fuse_opt_add_arg(&session->args, "cairn");
  fuse_opt_add_arg(&session->args, "-o");
  fuse_opt_add_arg(&session->args,
                   "fsname=cairn,subtype=cairn,default_permissions");

  struct fuse_lowlevel_ops lowlevel;
  memset(&lowlevel, 0, sizeof(lowlevel));
  lowlevel.lookup = cairn_ll_lookup;
  lowlevel.getattr = cairn_ll_getattr;
  lowlevel.setattr = cairn_ll_setattr;
  lowlevel.readlink = cairn_ll_readlink;
  lowlevel.mkdir = cairn_ll_mkdir;
  lowlevel.unlink = cairn_ll_unlink;
  lowlevel.rmdir = cairn_ll_rmdir;
  lowlevel.symlink = cairn_ll_symlink;
  lowlevel.rename = cairn_ll_rename;
  lowlevel.open = cairn_ll_open;
  lowlevel.read = cairn_ll_read;
  lowlevel.write = cairn_ll_write;
  lowlevel.flush = cairn_ll_flush;
  lowlevel.fsync = cairn_ll_fsync;
  lowlevel.readdir = cairn_ll_readdir;
  lowlevel.create = cairn_ll_create;
  lowlevel.release = cairn_ll_release;
  lowlevel.forget = cairn_ll_forget;
  lowlevel.forget_multi = cairn_ll_forget_multi;

  session->session =
      fuse_session_new(&session->args, &lowlevel, sizeof(lowlevel), session);
  if (!session->session) {
    fuse_opt_free_args(&session->args);
    free(session);
    return NULL;
  }
  if (fuse_set_signal_handlers(session->session) != 0) {
    fuse_session_destroy(session->session);
    fuse_opt_free_args(&session->args);
    free(session);
    return NULL;
  }
  if (fuse_session_mount(session->session, mountpoint) != 0) {
    fuse_remove_signal_handlers(session->session);
    fuse_session_destroy(session->session);
    fuse_opt_free_args(&session->args);
    free(session);
    return NULL;
  }
  /* `config.n_threads` — each worker receives and dispatches requests,
   * the way fuser's session spawns them. */
  for (int32_t index = 0; index < threads; index++) {
    if (pthread_create(&session->workers[index], NULL, cairn_fuse_worker, session) !=
        0) {
      break;
    }
    session->worker_count += 1;
  }
  if (session->worker_count == 0) {
    fuse_session_unmount(session->session);
    fuse_remove_signal_handlers(session->session);
    fuse_session_destroy(session->session);
    fuse_opt_free_args(&session->args);
    free(session);
    return NULL;
  }
  return session;
}

void cairn_fuse_shutdown(cairn_fuse_session_t session) {
  if (!session) {
    return;
  }
  fuse_session_unmount(session->session);
  for (int32_t index = 0; index < session->worker_count; index++) {
    pthread_join(session->workers[index], NULL);
  }
  fuse_remove_signal_handlers(session->session);
}

void cairn_fuse_destroy(cairn_fuse_session_t session) {
  if (!session) {
    return;
  }
  fuse_session_destroy(session->session);
  fuse_opt_free_args(&session->args);
  free(session);
}

int cairn_linux_reserve_space(int descriptor, off_t offset, off_t length) {
  return fallocate(descriptor, FALLOC_FL_KEEP_SIZE, offset, length);
}

ssize_t cairn_linux_getxattr(const char *path, const char *name, void *value,
                             size_t size) {
  return getxattr(path, name, value, size);
}

ssize_t cairn_linux_listxattr(const char *path, void *list, size_t size) {
  return listxattr(path, (char *)list, size);
}

int cairn_linux_setxattr(const char *path, const char *name, const void *value,
                         size_t size, int flags) {
  return setxattr(path, name, value, size, flags);
}

int cairn_linux_removexattr(const char *path, const char *name) {
  return removexattr(path, name);
}
