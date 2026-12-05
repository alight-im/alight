/* CairnCloudFiles — the Windows Cloud Files (`cfapi.h`) side of the
 * projection: `client/src/cloud.rs` ported so sync-root registration,
 * `CfConnectSyncRoot`/`CfDisconnectSyncRoot` and `CfExecute` stay C while
 * every callback body is Swift.
 *
 * All functions return an `HRESULT` (>= 0 is success). Callbacks are
 * invoked with a heap-kept `cairn_cf_callback` — it holds the
 * `CF_CALLBACK_INFO` pieces `CfExecute`'s `CF_OPERATION_INFO` needs, so a
 * transfer may complete after the callback returned. It must be freed
 * exactly once with `cairn_cf_callback_release`, after the last transfer.
 */
#ifndef CAIRN_CLOUD_FILES_H
#define CAIRN_CLOUD_FILES_H

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/* `CF_FS_METADATA` flattened. */
typedef struct {
  uint32_t file_attributes;
  int64_t creation_time;
  int64_t last_access_time;
  int64_t last_write_time;
  int64_t change_time;
  int64_t file_size;
} cairn_cf_fs_metadata;

/* A `CF_CALLBACK_TYPE` request waiting on Swift. `file_identity` points
 * into the heap block `op` names — it stays valid until release. */
typedef struct {
  const void *op;
  /* CAIRN_CF_CALLBACK_* */
  int32_t type;
  const uint8_t *file_identity;
  uint32_t file_identity_length;
  /* `CF_CALLBACK_PARAMETERS.FetchData` */
  int64_t required_offset;
  int64_t required_length;
} cairn_cf_callback;

#define CAIRN_CF_CALLBACK_FETCH_DATA 0
#define CAIRN_CF_CALLBACK_FETCH_PLACEHOLDERS 1
#define CAIRN_CF_CALLBACK_CANCEL_FETCH_DATA 2

/* The `CF_CALLBACK_REGISTRATION` table. `context` is the pointer
 * `cairn_cf_connect` was given (`CallbackContext`). */
typedef struct {
  void (*on_fetch_data)(void *context, const cairn_cf_callback *callback);
  void (*on_fetch_placeholders)(void *context, const cairn_cf_callback *callback);
  void (*on_cancel)(void *context, const cairn_cf_callback *callback);
} cairn_cf_ops;

/* `CfRegisterSyncRoot` with `cloud.rs`'s registration: TRACK_ALL insync,
 * FULL hydration/population, NONE hardlink, default placeholder
 * management, and Cairn's provider id. Paths and names are wide. */
int32_t cairn_cf_register_sync_root(const uint16_t *root,
                                    const uint16_t *provider_name,
                                    const uint16_t *provider_version,
                                    const uint8_t *sync_root_identity,
                                    uint32_t sync_root_identity_length,
                                    const uint8_t *file_identity,
                                    uint32_t file_identity_length);

/* `CfUnregisterSyncRoot`. */
int32_t cairn_cf_unregister_sync_root(const uint16_t *root);

typedef struct cairn_cf_connection *cairn_cf_connection_t;

/* `CfConnectSyncRoot` for `root` with the fetch/fetch-placeholders/cancel
 * table; `ops` is copied. */
int32_t cairn_cf_connect(const uint16_t *root, const cairn_cf_ops *ops,
                         void *context, cairn_cf_connection_t *out);

/* `CfDisconnectSyncRoot` and the connection's release. */
int32_t cairn_cf_disconnect(cairn_cf_connection_t connection);

/* `CfCreatePlaceholders`: `names` is one blob of NUL-terminated wide
 * names, `name_offsets[i]` its offset of entry `i`; `identities` the
 * same, and `identity_offsets` carries `count + 1` slots — one sentinel
 * past the last, the blob's length. `done` receives entries processed
 * when non-NULL. */
int32_t cairn_cf_create_placeholders(const uint16_t *dir,
                                     const uint16_t *names,
                                     const uint32_t *name_offsets,
                                     const uint8_t *identities,
                                     const uint32_t *identity_offsets,
                                     const cairn_cf_fs_metadata *metas,
                                     uint32_t count, uint32_t *done);

/* `CfUpdatePlaceholder(DISABLE_ON_DEMAND_POPULATION)` on a folder —
 * `fill_dir`'s "Windows need not ask for it again". */
int32_t cairn_cf_disable_on_demand_population(const uint16_t *dir);

/* `CfUpdatePlaceholder(DEHYDRATE | MARK_IN_SYNC)` — `update_file`. */
int32_t cairn_cf_update_placeholder(const uint16_t *path,
                                    const cairn_cf_fs_metadata *meta,
                                    const uint8_t *file_identity,
                                    uint32_t file_identity_length);

/* `is_dehydrated`: 1 when `path` carries RECALL_ON_DATA_ACCESS or
 * RECALL_ON_OPEN, 0 when it does not, < 0 when it cannot be looked at. */
int32_t cairn_cf_is_dehydrated(const uint16_t *path);

/* `CfExecute(TRANSFER_DATA)` — `transfer` in cloud.rs. */
int32_t cairn_cf_transfer_data(const cairn_cf_callback *callback,
                               int32_t completion_status, const void *data,
                               int64_t offset, int64_t length);

/* `CfExecute(TRANSFER_PLACEHOLDERS)` for a batch — the same flat blob
 * shape as `cairn_cf_create_placeholders`. `last_batch` sets
 * DISABLE_ON_DEMAND_POPULATION on the transfer; `results` receives each
 * placeholder's `Result` when non-NULL. */
int32_t cairn_cf_transfer_placeholders(const cairn_cf_callback *callback,
                                       int32_t completion_status,
                                       const uint16_t *names,
                                       const uint32_t *name_offsets,
                                       const uint8_t *identities,
                                       const uint32_t *identity_offsets,
                                       const cairn_cf_fs_metadata *metas,
                                       uint32_t count, int64_t total_count,
                                       int32_t last_batch, int32_t *results);

/* Frees a callback's heap context — once, after the last transfer
 * (transfers are synchronous inside, so after the final reply). */
void cairn_cf_callback_release(const cairn_cf_callback *callback);

#ifdef __cplusplus
}
#endif

#endif /* CAIRN_CLOUD_FILES_H */
