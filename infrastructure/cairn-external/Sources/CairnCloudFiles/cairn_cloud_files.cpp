// CairnCloudFiles — the `cfapi.h` side of the Windows projection.
//
// `cloud.rs` in the Rust client drove `CfConnectSyncRoot`'s callbacks
// under `catch_unwind`; here the same bodies run in Swift. The shim keeps
// the sync-root plumbing: registration, connect/disconnect, `CfExecute`
// transfers, and a heap copy of every callback's `CF_CALLBACK_INFO`
// fields so a transfer may finish after the callback returned — the
// correlation vector and file identity must outlive the callback.

#include <windows.h>

#include <cfapi.h>

#include <new>
#include <vector>

#include "CairnCloudFiles.h"

/* The cfapi entry points live in `CldApi.dll`; nothing else asks the
 * linker for its import library. */
#pragma comment(lib, "CldApi.lib")

/* Cairn's provider id, the same for every workspace. */
static const GUID CAIRN_PROVIDER_ID = {
    0x6f3c2a1e, 0x8b4d, 0x4c7a,
    {0x9e, 0x21, 0xc4, 0x1a, 0x0a, 0x11, 0xca, 0x17}};

/* The `cairn_cf_connection_t` of the header, made complete: the
 * connection key plus the ops-table copy and context pointer handed to
 * `CfConnectSyncRoot`'s `CallbackContext`. It must sit at global scope —
 * the opaque typedef names this exact struct. */
struct cairn_cf_connection {
  CF_CONNECTION_KEY key;
  cairn_cf_ops ops;
  void *context;
};

namespace {

/* The heap block behind a `cairn_cf_callback`: the keys and vectors
 * `CF_OPERATION_INFO` needs after the callback frame is gone. The public
 * struct is a member so the whole callback is heap-kept — transfers run
 * after the callback returned — and `op` points back here so one
 * `cairn_cf_callback_release` frees everything. */
struct CallbackOperation {
  cairn_cf_callback callback;
  CF_CONNECTION_KEY connection_key;
  LARGE_INTEGER transfer_key;
  LARGE_INTEGER request_key;
  CORRELATION_VECTOR correlation;
  std::vector<BYTE> file_identity;
};

CF_FS_METADATA to_cf_metadata(const cairn_cf_fs_metadata *meta) {
  CF_FS_METADATA out;
  out.BasicInfo.CreationTime.QuadPart = meta->creation_time;
  out.BasicInfo.LastAccessTime.QuadPart = meta->last_access_time;
  out.BasicInfo.LastWriteTime.QuadPart = meta->last_write_time;
  out.BasicInfo.ChangeTime.QuadPart = meta->change_time;
  out.BasicInfo.FileAttributes = meta->file_attributes;
  out.FileSize.QuadPart = meta->file_size;
  return out;
}

/* `CF_CALLBACK_INFO` memory is only valid for the callback's scope, so
 * every piece `CfExecute` needs later is copied into a heap block: the
 * keys by value, the correlation vector by value, the file identity into
 * `op`'s vector. Returns nullptr when the block cannot be allocated. */
const cairn_cf_callback *fill_callback(const CF_CALLBACK_INFO *info,
                                       const CF_CALLBACK_PARAMETERS *params,
                                       int32_t type) {
  CallbackOperation *op = new (std::nothrow) CallbackOperation();
  if (!op) {
    return nullptr;
  }
  op->connection_key = info->ConnectionKey;
  op->transfer_key = info->TransferKey;
  op->request_key = info->RequestKey;
  ZeroMemory(&op->correlation, sizeof(op->correlation));
  if (info->CorrelationVector) {
    op->correlation = *info->CorrelationVector;
  }
  if (info->FileIdentity && info->FileIdentityLength > 0) {
    const BYTE *bytes = static_cast<const BYTE *>(info->FileIdentity);
    op->file_identity.assign(bytes, bytes + info->FileIdentityLength);
  }
  cairn_cf_callback *callback = &op->callback;
  callback->op = op;
  callback->type = type;
  callback->file_identity =
      op->file_identity.empty() ? nullptr : op->file_identity.data();
  callback->file_identity_length = (DWORD)op->file_identity.size();
  callback->required_offset = 0;
  callback->required_length = 0;
  if (type == CAIRN_CF_CALLBACK_FETCH_DATA && params) {
    callback->required_offset = params->FetchData.RequiredFileOffset.QuadPart;
    callback->required_length = params->FetchData.RequiredLength.QuadPart;
  }
  return callback;
}

/* `CF_OPERATION_INFO` from the live `CF_CALLBACK_INFO` — usable only
 * while the callback still runs, for answering when the heap copy could
 * not be made. */
void op_info_for(const CF_CALLBACK_INFO *info, CF_OPERATION_TYPE type,
                 CF_OPERATION_INFO *out) {
  out->StructSize = sizeof(*out);
  out->Type = type;
  out->ConnectionKey = info->ConnectionKey;
  out->TransferKey = info->TransferKey;
  out->CorrelationVector = info->CorrelationVector;
  out->SyncStatus = nullptr;
  out->RequestKey = info->RequestKey;
}

/* A fetch whose callback context could not be allocated still answers
 * Windows with a failure — `STATUS_UNSUCCESSFUL`, as the Swift error
 * paths do — or the request waits forever. */
void fail_transfer(const CF_CALLBACK_INFO *info,
                   const CF_CALLBACK_PARAMETERS *callback_params,
                   CF_OPERATION_TYPE type) {
  CF_OPERATION_INFO operation;
  op_info_for(info, type, &operation);
  CF_OPERATION_PARAMETERS params;
  ZeroMemory(&params, sizeof(params));
  params.ParamSize = sizeof(params);
  const NTSTATUS unsuccessful = (NTSTATUS)0xC0000001;
  if (type == CF_OPERATION_TYPE_TRANSFER_DATA) {
    params.TransferData.CompletionStatus = unsuccessful;
    if (callback_params) {
      params.TransferData.Offset =
          callback_params->FetchData.RequiredFileOffset;
      params.TransferData.Length = callback_params->FetchData.RequiredLength;
    }
  } else if (type == CF_OPERATION_TYPE_TRANSFER_PLACEHOLDERS) {
    params.TransferPlaceholders.CompletionStatus = unsuccessful;
  } else {
    return;
  }
  CfExecute(&operation, &params);
}

void CALLBACK on_fetch_data(const CF_CALLBACK_INFO *info,
                            const CF_CALLBACK_PARAMETERS *params) {
  cairn_cf_connection *connection =
      static_cast<cairn_cf_connection *>(info->CallbackContext);
  if (!connection->ops.on_fetch_data) {
    return;
  }
  try {
    const cairn_cf_callback *callback =
        fill_callback(info, params, CAIRN_CF_CALLBACK_FETCH_DATA);
    if (!callback) {
      fail_transfer(info, params, CF_OPERATION_TYPE_TRANSFER_DATA);
      return;
    }
    connection->ops.on_fetch_data(connection->context, callback);
  } catch (...) {
    /* A callback may never unwind into Windows. */
  }
}

void CALLBACK on_fetch_placeholders(const CF_CALLBACK_INFO *info,
                                    const CF_CALLBACK_PARAMETERS *params) {
  cairn_cf_connection *connection =
      static_cast<cairn_cf_connection *>(info->CallbackContext);
  if (!connection->ops.on_fetch_placeholders) {
    return;
  }
  try {
    const cairn_cf_callback *callback =
        fill_callback(info, params, CAIRN_CF_CALLBACK_FETCH_PLACEHOLDERS);
    if (!callback) {
      fail_transfer(info, params, CF_OPERATION_TYPE_TRANSFER_PLACEHOLDERS);
      return;
    }
    connection->ops.on_fetch_placeholders(connection->context, callback);
  } catch (...) {
  }
}

void CALLBACK on_cancel(const CF_CALLBACK_INFO *info,
                        const CF_CALLBACK_PARAMETERS *params) {
  cairn_cf_connection *connection =
      static_cast<cairn_cf_connection *>(info->CallbackContext);
  if (!connection->ops.on_cancel) {
    return;
  }
  try {
    const cairn_cf_callback *callback =
        fill_callback(info, params, CAIRN_CF_CALLBACK_CANCEL_FETCH_DATA);
    if (!callback) {
      return;
    }
    connection->ops.on_cancel(connection->context, callback);
  } catch (...) {
  }
}

/* `op_info`: the `CF_OPERATION_INFO` for an operation answered later. */
void op_info(const cairn_cf_callback *callback, CF_OPERATION_TYPE type,
             CF_OPERATION_INFO *out) {
  const CallbackOperation *op =
      static_cast<const CallbackOperation *>(callback->op);
  out->StructSize = sizeof(*out);
  out->Type = type;
  out->ConnectionKey = op->connection_key;
  out->TransferKey = op->transfer_key;
  out->CorrelationVector = &op->correlation;
  out->SyncStatus = nullptr;
  out->RequestKey = op->request_key;
}

HRESULT build_placeholder_array(const uint16_t *names,
                                const uint32_t *name_offsets,
                                const uint8_t *identities,
                                const uint32_t *identity_offsets,
                                const cairn_cf_fs_metadata *metas,
                                uint32_t count,
                                CF_PLACEHOLDER_CREATE_INFO **out) {
  CF_PLACEHOLDER_CREATE_INFO *infos =
      new (std::nothrow) CF_PLACEHOLDER_CREATE_INFO[count ? count : 1];
  if (!infos) {
    return E_OUTOFMEMORY;
  }
  for (uint32_t i = 0; i < count; i++) {
    infos[i].RelativeFileName = (LPCWSTR)(names + name_offsets[i]);
    infos[i].FsMetadata = to_cf_metadata(&metas[i]);
    infos[i].FileIdentity = identities + identity_offsets[i];
    /* An identity runs to the next offset; the offsets array carries one
     * sentinel past the last entry — the blob's end. */
    infos[i].FileIdentityLength =
        identity_offsets[i + 1] - identity_offsets[i];
    infos[i].Flags = CF_PLACEHOLDER_CREATE_FLAG_MARK_IN_SYNC;
    infos[i].Result = S_OK;
  }
  *out = infos;
  return S_OK;
}

} // namespace

extern "C" {

int32_t cairn_cf_register_sync_root(const uint16_t *root,
                                    const uint16_t *provider_name,
                                    const uint16_t *provider_version,
                                    const uint8_t *sync_root_identity,
                                    uint32_t sync_root_identity_length,
                                    const uint8_t *file_identity,
                                    uint32_t file_identity_length) {
  CF_SYNC_REGISTRATION registration;
  ZeroMemory(&registration, sizeof(registration));
  registration.StructSize = sizeof(registration);
  registration.ProviderName = (PCWSTR)provider_name;
  registration.ProviderVersion = (PCWSTR)provider_version;
  registration.SyncRootIdentity = sync_root_identity;
  registration.SyncRootIdentityLength = sync_root_identity_length;
  registration.FileIdentity = file_identity;
  registration.FileIdentityLength = file_identity_length;
  registration.ProviderId = CAIRN_PROVIDER_ID;

  CF_SYNC_POLICIES policies;
  ZeroMemory(&policies, sizeof(policies));
  policies.StructSize = sizeof(policies);
  policies.Hydration.Primary = CF_HYDRATION_POLICY_FULL;
  policies.Hydration.Modifier = CF_HYDRATION_POLICY_MODIFIER_NONE;
  policies.Population.Primary = CF_POPULATION_POLICY_FULL;
  policies.Population.Modifier = CF_POPULATION_POLICY_MODIFIER_NONE;
  policies.InSync = CF_INSYNC_POLICY_TRACK_ALL;
  policies.HardLink = CF_HARDLINK_POLICY_NONE;
  policies.PlaceholderManagement = CF_PLACEHOLDER_MANAGEMENT_POLICY_DEFAULT;

  return CfRegisterSyncRoot((PCWSTR)root, &registration, &policies,
                            CF_REGISTER_FLAG_NONE);
}

int32_t cairn_cf_unregister_sync_root(const uint16_t *root) {
  return CfUnregisterSyncRoot((PCWSTR)root);
}

int32_t cairn_cf_connect(const uint16_t *root, const cairn_cf_ops *ops,
                         void *context, cairn_cf_connection_t *out) {
  cairn_cf_connection *connection =
      new (std::nothrow) cairn_cf_connection();
  if (!connection) {
    return E_OUTOFMEMORY;
  }
  connection->ops = *ops;
  connection->context = context;
  /* The table must stay stable while connected — leak like cloud.rs's
   * `Box::leak`, released with the connection. */
  CF_CALLBACK_REGISTRATION *table =
      new (std::nothrow) CF_CALLBACK_REGISTRATION[4];
  if (!table) {
    delete connection;
    return E_OUTOFMEMORY;
  }
  table[0] = {CF_CALLBACK_TYPE_FETCH_DATA, on_fetch_data};
  table[1] = {CF_CALLBACK_TYPE_FETCH_PLACEHOLDERS, on_fetch_placeholders};
  table[2] = {CF_CALLBACK_TYPE_CANCEL_FETCH_DATA, on_cancel};
  table[3] = {CF_CALLBACK_TYPE_NONE, nullptr};

  HRESULT status =
      CfConnectSyncRoot((PCWSTR)root, table, connection, CF_CONNECT_FLAG_NONE,
                        &connection->key);
  if (FAILED(status)) {
    delete[] table;
    delete connection;
    return status;
  }
  /* The registration table stays leaked for the connection's lifetime —
   * `Box::leak` in cloud.rs, which never frees it either. */
  *out = connection;
  return S_OK;
}

int32_t cairn_cf_disconnect(cairn_cf_connection_t connection) {
  if (!connection) {
    return E_INVALIDARG;
  }
  HRESULT status = CfDisconnectSyncRoot(connection->key);
  delete connection;
  return status;
}

int32_t cairn_cf_create_placeholders(const uint16_t *dir,
                                     const uint16_t *names,
                                     const uint32_t *name_offsets,
                                     const uint8_t *identities,
                                     const uint32_t *identity_offsets,
                                     const cairn_cf_fs_metadata *metas,
                                     uint32_t count, uint32_t *done) {
  if (!dir || count == 0) {
    return S_OK;
  }
  CF_PLACEHOLDER_CREATE_INFO *infos = nullptr;
  HRESULT status = build_placeholder_array(
      names, name_offsets, identities, identity_offsets, metas, count, &infos);
  if (FAILED(status)) {
    return status;
  }
  status = CfCreatePlaceholders((PCWSTR)dir, infos, count,
                                CF_CREATE_FLAG_NONE, (PDWORD)done);
  delete[] infos;
  return status;
}

int32_t cairn_cf_disable_on_demand_population(const uint16_t *dir) {
  HANDLE protected_handle = nullptr;
  HRESULT status = CfOpenFileWithOplock((PCWSTR)dir, CF_OPEN_FILE_FLAG_NONE,
                                      &protected_handle);
  if (FAILED(status)) {
    return status;
  }
  HANDLE handle = CfGetWin32HandleFromProtectedHandle(protected_handle);
  status = CfUpdatePlaceholder(
      handle, nullptr, nullptr, 0, nullptr, 0,
      CF_UPDATE_FLAG_DISABLE_ON_DEMAND_POPULATION, nullptr, nullptr);
  CfCloseHandle(protected_handle);
  return status;
}

int32_t cairn_cf_update_placeholder(const uint16_t *path,
                                    const cairn_cf_fs_metadata *meta,
                                    const uint8_t *file_identity,
                                    uint32_t file_identity_length) {
  CF_FS_METADATA metadata = to_cf_metadata(meta);
  HANDLE protected_handle = nullptr;
  HRESULT status = CfOpenFileWithOplock(
      (PCWSTR)path, CF_OPEN_FILE_FLAG_WRITE_ACCESS | CF_OPEN_FILE_FLAG_EXCLUSIVE,
      &protected_handle);
  if (FAILED(status)) {
    return status;
  }
  HANDLE handle = CfGetWin32HandleFromProtectedHandle(protected_handle);
  status = CfUpdatePlaceholder(handle, &metadata, file_identity,
                               file_identity_length, nullptr, 0,
                               CF_UPDATE_FLAG_DEHYDRATE |
                                   CF_UPDATE_FLAG_MARK_IN_SYNC,
                               nullptr, nullptr);
  CfCloseHandle(protected_handle);
  return status;
}

int32_t cairn_cf_is_dehydrated(const uint16_t *path) {
  WIN32_FILE_ATTRIBUTE_DATA data;
  if (!GetFileAttributesExW((LPCWSTR)path, GetFileExInfoStandard, &data)) {
    return HRESULT_FROM_WIN32(GetLastError());
  }
  return (data.dwFileAttributes & (FILE_ATTRIBUTE_RECALL_ON_DATA_ACCESS |
                                   FILE_ATTRIBUTE_RECALL_ON_OPEN))
             ? 1
             : 0;
}

int32_t cairn_cf_transfer_data(const cairn_cf_callback *callback,
                               int32_t completion_status, const void *data,
                               int64_t offset, int64_t length) {
  if (!callback || !callback->op) {
    return E_INVALIDARG;
  }
  CF_OPERATION_INFO info;
  op_info(callback, CF_OPERATION_TYPE_TRANSFER_DATA, &info);
  CF_OPERATION_PARAMETERS params;
  ZeroMemory(&params, sizeof(params));
  params.ParamSize = sizeof(params);
  params.TransferData.Flags = CF_OPERATION_TRANSFER_DATA_FLAG_NONE;
  params.TransferData.CompletionStatus = completion_status;
  params.TransferData.Buffer = data;
  params.TransferData.Offset.QuadPart = offset;
  params.TransferData.Length.QuadPart = length;
  return CfExecute(&info, &params);
}

int32_t cairn_cf_transfer_placeholders(const cairn_cf_callback *callback,
                                       int32_t completion_status,
                                       const uint16_t *names,
                                       const uint32_t *name_offsets,
                                       const uint8_t *identities,
                                       const uint32_t *identity_offsets,
                                       const cairn_cf_fs_metadata *metas,
                                       uint32_t count, int64_t total_count,
                                       int32_t last_batch, int32_t *results) {
  if (!callback || !callback->op) {
    return E_INVALIDARG;
  }
  CF_PLACEHOLDER_CREATE_INFO *infos = nullptr;
  HRESULT status = build_placeholder_array(
      names, name_offsets, identities, identity_offsets, metas, count, &infos);
  if (FAILED(status)) {
    return status;
  }
  CF_OPERATION_INFO info;
  op_info(callback, CF_OPERATION_TYPE_TRANSFER_PLACEHOLDERS, &info);
  CF_OPERATION_PARAMETERS params;
  ZeroMemory(&params, sizeof(params));
  params.ParamSize = sizeof(params);
  params.TransferPlaceholders.Flags =
      last_batch ? CF_OPERATION_TRANSFER_PLACEHOLDERS_FLAG_DISABLE_ON_DEMAND_POPULATION
                 : CF_OPERATION_TRANSFER_PLACEHOLDERS_FLAG_NONE;
  params.TransferPlaceholders.CompletionStatus = completion_status;
  params.TransferPlaceholders.PlaceholderTotalCount.QuadPart = total_count;
  params.TransferPlaceholders.PlaceholderArray = infos;
  params.TransferPlaceholders.PlaceholderCount = count;
  params.TransferPlaceholders.EntriesProcessed = 0;
  status = CfExecute(&info, &params);
  if (results) {
    for (uint32_t i = 0; i < count; i++) {
      results[i] = infos[i].Result;
    }
  }
  delete[] infos;
  return status;
}

void cairn_cf_callback_release(const cairn_cf_callback *callback) {
  if (!callback) {
    return;
  }
  delete static_cast<const CallbackOperation *>(callback->op);
}

} // extern "C"
