#ifndef VESPER_TORRENT_H
#define VESPER_TORRENT_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/// Opaque handle to the embedded librqbit engine, its Tokio runtime, and its
/// localhost HTTP Range server.
typedef struct VesperEngineHandle VesperEngineHandle;

/// Starts the engine. `config_json` is a UTF-8 JSON object (may be NULL for
/// defaults) matching:
/// {"downloadDir": string|null, "bindPort": u16, "listenPort": u16,
///  "disableDht": bool, "disableTrackers": bool, "ipv4Only": bool,
///  "peerLimit": usize|null, "concurrentInitLimit": usize|null,
///  "sessionDir": string|null, "dhtStateFile": string|null,
///  "dhtDumpIntervalSecs": u64|null, "homeDir": string|null,
///  "initialPeers": [string]|null}
///
/// On failure returns NULL and, if `err_out` is non-NULL, writes an allocated
/// UTF-8 error message that must be freed with `vesper_string_free`.
VesperEngineHandle *vesper_engine_start(const char *config_json, char **err_out);

/// Returns the localhost HTTP port the Range server is listening on, or 0 if
/// `handle` is NULL.
uint16_t vesper_engine_http_port(const VesperEngineHandle *handle);

/// Stops the engine and frees `handle`. Safe to call with NULL.
void vesper_engine_stop(VesperEngineHandle *handle);

/// Adds a magnet URI. Returns an allocated UTF-8 JSON TorrentStatusDto on
/// success, or NULL with `err_out` set on failure.
char *vesper_engine_add_magnet(const VesperEngineHandle *handle,
                               const char *magnet_uri,
                               const char *output_dir,
                               bool paused,
                               char **err_out);

/// Adds a torrent from raw `.torrent` bytes. Returns an allocated UTF-8 JSON
/// TorrentStatusDto on success, or NULL with `err_out` set on failure.
char *vesper_engine_add_torrent_bytes(const VesperEngineHandle *handle,
                                      const uint8_t *data,
                                      size_t len,
                                      const char *output_dir,
                                      bool paused,
                                      char **err_out);

/// Returns an allocated `http://127.0.0.1:<port>/torrents/<id>/stream/<file>`
/// URL that accepts HTTP Range requests, or NULL with `err_out` set.
char *vesper_engine_stream_url(const VesperEngineHandle *handle,
                               size_t torrent_id,
                               size_t file_index,
                               char **err_out);

/// Restricts selecting/downloading to a single file inside the torrent. Returns
/// true on success, false with `err_out` set on failure.
bool vesper_engine_select_only_file(const VesperEngineHandle *handle,
                                    size_t torrent_id,
                                    size_t file_index,
                                    char **err_out);

/// Returns an allocated UTF-8 JSON TorrentStatusDto for one torrent, or NULL
/// with `err_out` set.
char *vesper_engine_status(const VesperEngineHandle *handle,
                           size_t torrent_id,
                           char **err_out);

/// Returns an allocated JSON array of cached spans for one file:
/// [{"start":0.0,"end":0.5},...] as 0...1 fractions. Returns [] while the
/// torrent is initializing, or NULL with `err_out` set on failure.
char *vesper_engine_cached_ranges(const VesperEngineHandle *handle,
                                  size_t torrent_id,
                                  size_t file_index,
                                  char **err_out);

/// Returns an allocated UTF-8 JSON TorrentListDto of all managed torrents, or
/// NULL with `err_out` set.
char *vesper_engine_list(const VesperEngineHandle *handle, char **err_out);

/// Pauses a torrent. Returns true on success, false with `err_out` set.
bool vesper_engine_pause(const VesperEngineHandle *handle,
                         size_t torrent_id,
                         char **err_out);

/// Resumes a torrent. Returns true on success, false with `err_out` set.
bool vesper_engine_resume(const VesperEngineHandle *handle,
                          size_t torrent_id,
                          char **err_out);

/// Removes a torrent, optionally deleting its files. Returns true on success,
/// false with `err_out` set.
bool vesper_engine_remove(const VesperEngineHandle *handle,
                          size_t torrent_id,
                          bool delete_files,
                          char **err_out);

/// Frees a string allocated by this library. Safe to call with NULL.
void vesper_string_free(char *ptr);

#ifdef __cplusplus
}
#endif

#endif /* VESPER_TORRENT_H */
