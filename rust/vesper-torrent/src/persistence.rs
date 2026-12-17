use std::collections::{HashMap, HashSet};
use std::fs;
use std::io::Write;
use std::path::{Path, PathBuf};
use std::sync::Mutex;

use anyhow::{Context, Result};
use serde::{Deserialize, Serialize};

const MANIFEST_FILE: &str = "fastresume_manifest.json";

#[derive(Debug, Clone, Serialize, Deserialize)]
struct ManifestEntry {
    file: String,
    length: usize,
    checksum: String,
}

#[derive(Debug, Clone, Default, Serialize, Deserialize)]
struct FastresumeManifest {
    #[serde(default)]
    entries: HashMap<String, ManifestEntry>,
}

/// Keeps an atomically-written, checksummed copy of each torrent's have-pieces
/// bitfield. librqbit writes `<hash>.bitv` in place; on the next start we
/// replace that file with the last verified snapshot instead of trusting bytes
/// that may have been torn by a crash or edited on disk. Every snapshot comes
/// from the in-memory chunk tracker, whose bits are only set after librqbit has
/// written and hash-checked the corresponding piece data.
pub struct FastresumeStore {
    dir: PathBuf,
    manifest: Mutex<FastresumeManifest>,
}

impl FastresumeStore {
    pub fn new(dir: PathBuf) -> Self {
        let manifest = load_manifest(&dir.join(MANIFEST_FILE)).unwrap_or_default();
        Self {
            dir,
            manifest: Mutex::new(manifest),
        }
    }


    pub fn update(&self, snapshots: &HashMap<String, Vec<u8>>, managed: &HashSet<String>) {
        let mut manifest = match self.manifest.lock() {
            Ok(guard) => guard,
            Err(_) => return,
        };
        let mut changed = false;
        let mut to_remove: Vec<PathBuf> = Vec::new();

        let stale_hashes: Vec<String> = manifest
            .entries
            .keys()
            .filter(|hash| !managed.contains(*hash))
            .cloned()
            .collect();
        for hash in stale_hashes {
            if let Some(entry) = manifest.entries.remove(&hash) {
                to_remove.push(self.dir.join(entry.file));
                changed = true;
            }
        }

        for (hash, bytes) in snapshots {
            if !managed.contains(hash) || !is_valid_hash(hash) {
                continue;
            }
            let checksum = checksum_hex(bytes);
            if let Some(existing) = manifest.entries.get(hash) {
                if existing.checksum == checksum
                    && existing.length == bytes.len()
                    && self.dir.join(&existing.file).is_file()
                {
                    continue;
                }
            }
            let file_name = format!("{hash}.{checksum}.fr");
            let path = self.dir.join(&file_name);
            if !path.is_file() {
                if let Err(err) = atomic_write(&path, bytes) {
                    eprintln!("vesper-torrent: failed to write fastresume snapshot: {err:#}");
                    continue;
                }
            }
            let previous = manifest.entries.insert(
                hash.clone(),
                ManifestEntry {
                    file: file_name,
                    length: bytes.len(),
                    checksum,
                },
            );
            if let Some(old) = previous {
                if !manifest.entries.values().any(|entry| entry.file == old.file) {
                    to_remove.push(self.dir.join(old.file));
                }
            }
            changed = true;
        }

        if changed {
            if let Err(err) = write_manifest(&self.dir, &manifest) {
                eprintln!("vesper-torrent: failed to write fastresume manifest: {err:#}");
            }
            for path in to_remove {
                let _ = fs::remove_file(path);
            }
        }
    }
}

/// Validates and rewrites librqbit's JSON session persistence before the
/// session starts:
/// - corrupt or missing state is quarantined and discarded (full check later),
/// - entries without a valid `.torrent` file are dropped so restoring a
///   magnet never starts peer discovery at launch,
/// - output folders from an old app container are remapped to `home_dir`,
/// - every restored torrent is forced paused so launch has zero announce traffic,
/// - canonical `.bitv` files are replaced with trusted, verified snapshots (or
///   removed so librqbit performs a full check).
pub fn prepare_session_state(session_dir: &Path, home_dir: Option<&str>) -> Result<()> {
    fs::create_dir_all(session_dir)
        .with_context(|| format!("failed to create session dir {session_dir:?}"))?;
    cleanup_stale_temp_files(session_dir);
    let manifest = load_manifest(&session_dir.join(MANIFEST_FILE)).unwrap_or_default();
    let session_path = session_dir.join("session.json");

    match fs::read(&session_path) {
        Ok(bytes) => match serde_json::from_slice::<serde_json::Value>(&bytes) {
            Ok(mut value) if value.get("torrents").is_some_and(|v| v.is_object()) => {
                let mut kept: HashMap<String, ManifestEntry> = HashMap::new();
                let mut dropped_hashes: HashSet<String> = HashSet::new();
                {
                    let torrents = value
                        .get_mut("torrents")
                        .and_then(|v| v.as_object_mut())
                        .expect("checked object above");
                    let mut drop_ids: Vec<String> = Vec::new();
                    for (id, entry) in torrents.iter_mut() {
                        let Some(obj) = entry.as_object_mut() else {
                            drop_ids.push(id.clone());
                            continue;
                        };
                        let Some(hash) = obj
                            .get("info_hash")
                            .and_then(|v| v.as_str())
                            .map(|h| h.trim().to_ascii_lowercase())
                            .filter(|h| is_valid_hash(h))
                        else {
                            drop_ids.push(id.clone());
                            continue;
                        };
                        let Some(output_folder) = obj
                            .get("output_folder")
                            .and_then(|v| v.as_str())
                            .map(|folder| remap_output_folder(folder, home_dir))
                        else {
                            drop_ids.push(id.clone());
                            dropped_hashes.insert(hash);
                            continue;
                        };

                        let Some(expected_bytes) =
                            torrent_bitfield_bytes(session_dir, &hash)
                        else {
                            drop_ids.push(id.clone());
                            dropped_hashes.insert(hash);
                            continue;
                        };

                        let canonical = session_dir.join(format!("{hash}.bitv"));
                        let trusted = manifest.entries.get(&hash).and_then(|candidate| {
                            if candidate.length != expected_bytes {
                                return None;
                            }
                            let good_path = session_dir.join(&candidate.file);
                            let good = fs::read(&good_path).ok()?;
                            if good.len() != candidate.length
                                || checksum_hex(&good) != candidate.checksum
                            {
                                return None;
                            }
                            Some((candidate.clone(), good))
                        });
                        match trusted {
                            Some((entry, bytes)) => {
                                if let Err(err) = atomic_write(&canonical, &bytes) {
                                    eprintln!(
                                        "vesper-torrent: failed to restore fastresume state for {hash}: {err:#}"
                                    );
                                    let _ = fs::remove_file(&canonical);
                                } else {
                                    kept.insert(hash.clone(), entry);
                                }
                            }
                            None => {
                                let _ = fs::remove_file(&canonical);
                            }
                        }

                        obj.insert("info_hash".into(), serde_json::Value::String(hash));
                        obj.insert(
                            "output_folder".into(),
                            serde_json::Value::String(output_folder),
                        );
                        obj.insert("is_paused".into(), serde_json::Value::Bool(true));
                    }
                    for id in drop_ids {
                        if let Some(removed) = torrents.remove(&id) {
                            if let Some(hash) = removed
                                .get("info_hash")
                                .and_then(|v| v.as_str())
                                .map(|h| h.trim().to_ascii_lowercase())
                            {
                                dropped_hashes.insert(hash);
                            }
                        }
                    }
                }
                for hash in dropped_hashes {
                    if !kept.contains_key(&hash) {
                        let _ = fs::remove_file(session_dir.join(format!("{hash}.bitv")));
                    }
                }
                remove_orphan_canonical_bitv_files(session_dir, &kept);
                let sanitized = serde_json::to_vec(&value)
                    .context("failed to serialize sanitized session state")?;
                atomic_write(&session_path, &sanitized)?;
                let cleaned = FastresumeManifest { entries: kept };
                write_manifest(session_dir, &cleaned)?;
                cleanup_trusted_files(session_dir, &cleaned);
            }
            _ => {
                quarantine_session_state(session_dir, &session_path)?;
            }
        },
        Err(err) if err.kind() == std::io::ErrorKind::NotFound => {
            remove_canonical_bitv_files(session_dir);
            let empty = FastresumeManifest::default();
            write_manifest(session_dir, &empty)?;
            cleanup_trusted_files(session_dir, &empty);
        }
        Err(_) => {
            quarantine_session_state(session_dir, &session_path)?;
        }
    }
    Ok(())
}

/// Best-effort reset used when librqbit still fails to start with persistence.
pub fn reset_session_state(session_dir: &Path) {
    let _ = quarantine_session_state(session_dir, &session_dir.join("session.json"));
}

fn cleanup_stale_temp_files(dir: &Path) {
    let Ok(entries) = fs::read_dir(dir) else {
        return;
    };
    for entry in entries.flatten() {
        let path = entry.path();
        if !path.is_file() {
            continue;
        }
        let Some(name) = path.file_name().and_then(|name| name.to_str()) else {
            continue;
        };
        // Our atomic writes use `.<name>.tmp-<pid>`; librqbit's session store
        // uses `<name>.tmp`. Neither can belong to a live writer at engine start.
        let is_our_temp = name.contains(".tmp-");
        let is_librqbit_temp = name.ends_with(".tmp");
        if is_our_temp || is_librqbit_temp {
            let _ = fs::remove_file(&path);
        }
    }
}

fn quarantine_session_state(session_dir: &Path, session_path: &Path) -> Result<()> {
    if session_path.exists() {
        let corrupt = session_dir.join("session.json.corrupt");
        let _ = fs::remove_file(&corrupt);
        let _ = fs::rename(session_path, &corrupt);
    }
    remove_canonical_bitv_files(session_dir);
    let empty = FastresumeManifest::default();
    write_manifest(session_dir, &empty)?;
    cleanup_trusted_files(session_dir, &empty);
    Ok(())
}

fn remove_orphan_canonical_bitv_files(session_dir: &Path, kept: &HashMap<String, ManifestEntry>) {
    let Ok(entries) = fs::read_dir(session_dir) else {
        return;
    };
    for entry in entries.flatten() {
        let path = entry.path();
        if path.extension().and_then(|e| e.to_str()) != Some("bitv") {
            continue;
        }
        let keep = path
            .file_stem()
            .and_then(|name| name.to_str())
            .is_some_and(|stem| kept.contains_key(stem));
        if !keep {
            let _ = fs::remove_file(path);
        }
    }
}

fn remove_canonical_bitv_files(session_dir: &Path) {
    let Ok(entries) = fs::read_dir(session_dir) else {
        return;
    };
    for entry in entries.flatten() {
        let path = entry.path();
        if path.extension().and_then(|e| e.to_str()) == Some("bitv") {
            let _ = fs::remove_file(path);
        }
    }
}

fn is_trusted_snapshot_file(path: &Path) -> bool {
    path.extension().and_then(|e| e.to_str()) == Some("fr")
}

fn cleanup_trusted_files(session_dir: &Path, manifest: &FastresumeManifest) {
    let referenced: HashSet<&str> = manifest
        .entries
        .values()
        .map(|entry| entry.file.as_str())
        .collect();
    let Ok(entries) = fs::read_dir(session_dir) else {
        return;
    };
    for entry in entries.flatten() {
        let path = entry.path();
        if !is_trusted_snapshot_file(&path) {
            continue;
        }
        let keep = path
            .file_name()
            .and_then(|name| name.to_str())
            .is_some_and(|name| referenced.contains(name));
        if !keep {
            let _ = fs::remove_file(path);
        }
    }
}

fn torrent_bitfield_bytes(session_dir: &Path, hash: &str) -> Option<usize> {
    let path = session_dir.join(format!("{hash}.torrent"));
    let bytes = fs::read(path).ok()?;
    let meta = librqbit::torrent_from_bytes(&bytes).ok()?;
    if meta.info_hash.as_string() != hash {
        return None;
    }
    let validated = meta.info.data.validate().ok()?;
    Some(validated.lengths().piece_bitfield_bytes())
}

fn remap_output_folder(path: &str, home_dir: Option<&str>) -> String {
    let trimmed = path.trim();
    if trimmed.is_empty() {
        return path.to_string();
    }
    if Path::new(trimmed).exists() {
        return trimmed.to_string();
    }
    let Some(home) = home_dir.map(str::trim).filter(|h| !h.is_empty()) else {
        return trimmed.to_string();
    };
    for marker in ["/Library/", "/Documents/", "/tmp/"] {
        if let Some(index) = trimmed.find(marker) {
            return format!("{}{}", home.trim_end_matches('/'), &trimmed[index..]);
        }
    }
    trimmed.to_string()
}

fn load_manifest(path: &Path) -> Option<FastresumeManifest> {
    let bytes = fs::read(path).ok()?;
    let manifest: FastresumeManifest = serde_json::from_slice(&bytes).ok()?;
    Some(manifest)
}

fn write_manifest(dir: &Path, manifest: &FastresumeManifest) -> Result<()> {
    let bytes = serde_json::to_vec(manifest).context("failed to serialize fastresume manifest")?;
    atomic_write(&dir.join(MANIFEST_FILE), &bytes)
}

pub fn atomic_write(path: &Path, bytes: &[u8]) -> Result<()> {
    if let Some(parent) = path.parent() {
        fs::create_dir_all(parent)
            .with_context(|| format!("failed to create directory {parent:?}"))?;
    }
    let file_name = path
        .file_name()
        .and_then(|name| name.to_str())
        .unwrap_or("state");
    let tmp = path.with_file_name(format!(".{file_name}.tmp-{}", std::process::id()));
    let result = (|| -> Result<()> {
        let mut file = fs::OpenOptions::new()
            .create(true)
            .truncate(true)
            .write(true)
            .open(&tmp)
            .with_context(|| format!("failed to open temp file {tmp:?}"))?;
        file.write_all(bytes)
            .with_context(|| format!("failed to write temp file {tmp:?}"))?;
        file.sync_all()
            .with_context(|| format!("failed to fsync temp file {tmp:?}"))?;
        drop(file);
        fs::rename(&tmp, path)
            .with_context(|| format!("failed to rename {tmp:?} to {path:?}"))?;
        Ok(())
    })();
    if result.is_err() {
        let _ = fs::remove_file(&tmp);
    }
    result
}

fn is_valid_hash(hash: &str) -> bool {
    hash.len() == 40 && hash.bytes().all(|b| b.is_ascii_hexdigit())
}

pub fn checksum_hex(bytes: &[u8]) -> String {
    // FNV-1a 64-bit: sufficient to detect accidental/torn snapshots without
    // adding a dependency.
    let mut hash: u64 = 0xcbf29ce484222325;
    for byte in bytes {
        hash ^= u64::from(*byte);
        hash = hash.wrapping_mul(0x100000001b3);
    }
    format!("{hash:016x}")
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn remaps_stale_container_paths_under_home() {
        let home = std::env::temp_dir().join(format!(
            "vesper-home-{}-{}",
            std::process::id(),
            std::time::SystemTime::now()
                .duration_since(std::time::UNIX_EPOCH)
                .unwrap()
                .as_nanos()
        ));
        fs::create_dir_all(&home).unwrap();
        let old = "/var/mobile/Containers/Data/Application/OLD-UUID/Library/Caches/Vesper/StreamCache/abc";
        let remapped = remap_output_folder(old, Some(home.to_string_lossy().as_ref()));
        assert_eq!(
            remapped,
            format!(
                "{}/Library/Caches/Vesper/StreamCache/abc",
                home.to_string_lossy().trim_end_matches('/')
            )
        );
        let _ = fs::remove_dir_all(&home);
    }

    #[test]
    fn corrupt_session_is_quarantined_and_bitv_removed() {
        let dir = std::env::temp_dir().join(format!(
            "vesper-persist-{}-{}",
            std::process::id(),
            std::time::SystemTime::now()
                .duration_since(std::time::UNIX_EPOCH)
                .unwrap()
                .as_nanos()
        ));
        fs::create_dir_all(&dir).unwrap();
        fs::write(dir.join("session.json"), b"{not json").unwrap();
        fs::write(dir.join("aa.bitv"), b"garbage").unwrap();
        prepare_session_state(&dir, None).unwrap();
        assert!(!dir.join("session.json").exists());
        assert!(dir.join("session.json.corrupt").exists());
        assert!(!dir.join("aa.bitv").exists());
        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn checksum_changes_with_content() {
        assert_ne!(checksum_hex(b"abc"), checksum_hex(b"abd"));
        assert_eq!(checksum_hex(b"abc"), checksum_hex(b"abc"));
    }

    #[test]
    fn stale_temp_files_are_removed_on_prepare() {
        let dir = std::env::temp_dir().join(format!(
            "vesper-temp-clean-{}-{}",
            std::process::id(),
            std::time::SystemTime::now()
                .duration_since(std::time::UNIX_EPOCH)
                .unwrap()
                .as_nanos()
        ));
        fs::create_dir_all(&dir).unwrap();
        fs::write(dir.join(".session.json.tmp-4242"), b"stale").unwrap();
        fs::write(dir.join(".fastresume_manifest.json.tmp-4242"), b"stale").unwrap();
        fs::write(dir.join("abc.fr.tmp-99"), b"stale").unwrap();
        fs::write(dir.join("session.json.tmp"), b"stale").unwrap();
        fs::write(dir.join("aabb.bitv.tmp"), b"stale").unwrap();
        fs::write(dir.join("keep.txt"), b"keep").unwrap();
        prepare_session_state(&dir, None).unwrap();
        assert!(!dir.join(".session.json.tmp-4242").exists());
        assert!(!dir.join(".fastresume_manifest.json.tmp-4242").exists());
        assert!(!dir.join("abc.fr.tmp-99").exists());
        assert!(!dir.join("session.json.tmp").exists());
        assert!(!dir.join("aabb.bitv.tmp").exists());
        assert!(dir.join("keep.txt").exists());
        let _ = fs::remove_dir_all(&dir);
    }
}
