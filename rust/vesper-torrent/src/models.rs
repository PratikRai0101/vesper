use serde::{Deserialize, Serialize};

/// Configuration passed from Swift as JSON to `vesper_engine_start`.
///
/// All fields are optional; `bind_port == 0` asks the OS for an ephemeral
/// localhost HTTP port, and `listen_port == 0` asks for an ephemeral peer port.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(default, rename_all = "camelCase")]
pub struct EngineConfig {
    /// Default directory where torrent data is written when a torrent is
    /// added without an explicit output directory.
    pub download_dir: Option<String>,
    /// Port for the localhost HTTP Range server (`127.0.0.1`). `0` = ephemeral.
    pub bind_port: u16,
    /// Port for incoming peer connections. `0` = ephemeral.
    pub listen_port: u16,
    pub disable_dht: bool,
    pub disable_trackers: bool,
    pub ipv4_only: bool,
    pub peer_limit: Option<usize>,
    pub concurrent_init_limit: Option<usize>,
    /// Directory for librqbit's JSON session persistence and fastresume state.
    pub session_dir: Option<String>,
    /// File used to persist the DHT routing table across launches.
    pub dht_state_file: Option<String>,
    /// How often the DHT routing table is dumped, in seconds.
    pub dht_dump_interval_secs: Option<u64>,
    /// Current app container home directory, used to remap stale paths in
    /// persisted session state after iOS moves the container.
    pub home_dir: Option<String>,
    /// Optional initial peers (host:port) for local-seeder tests.
    pub initial_peers: Option<Vec<String>>,
}

impl Default for EngineConfig {
    fn default() -> Self {
        Self {
            download_dir: None,
            bind_port: 0,
            listen_port: 0,
            disable_dht: false,
            disable_trackers: false,
            ipv4_only: false,
            peer_limit: Some(80),
            concurrent_init_limit: Some(6),
            session_dir: None,
            dht_state_file: None,
            dht_dump_interval_secs: None,
            home_dir: None,
            initial_peers: None,
        }
    }
}

/// One file inside a torrent, as exposed to Swift.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct TorrentFileDto {
    pub index: usize,
    pub name: String,
    pub length: u64,
    pub included: bool,
}

/// Snapshot of a managed torrent's state, stats, and files.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct TorrentStatusDto {
    pub id: usize,
    pub info_hash: String,
    pub name: Option<String>,
    /// One of `initializing`, `live`, `paused`, or `error`.
    pub state: String,
    pub paused: bool,
    pub finished: bool,
    pub progress_bytes: u64,
    pub total_bytes: u64,
    pub uploaded_bytes: u64,
    pub download_speed_bps: u64,
    pub upload_speed_bps: u64,
    #[serde(default)]
    pub live_peers: u64,
    #[serde(default)]
    pub seen_peers: u64,
    pub error: Option<String>,
    pub output_folder: String,
    pub files: Vec<TorrentFileDto>,
}

/// One merged span of verified bytes inside a file, as 0...1 fractions.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct CachedRangeDto {
    pub start: f64,
    pub end: f64,
}

/// Response shape for `vesper_engine_list`.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct TorrentListDto {
    pub torrents: Vec<TorrentStatusDto>,
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn engine_config_defaults_and_round_trip() {
        let config = EngineConfig::default();
        assert_eq!(config.bind_port, 0);
        assert_eq!(config.listen_port, 0);
        assert_eq!(config.peer_limit, Some(80));
        assert_eq!(config.concurrent_init_limit, Some(6));

        let json = r#"{"downloadDir":"/tmp/vesper","bindPort":0,"listenPort":6881,"disableDht":true,"disableTrackers":false,"ipv4Only":true,"peerLimit":40,"concurrentInitLimit":2}"#;
        let decoded: EngineConfig = serde_json::from_str(json).unwrap();
        assert_eq!(decoded.download_dir.as_deref(), Some("/tmp/vesper"));
        assert_eq!(decoded.listen_port, 6881);
        assert!(decoded.disable_dht);
        assert_eq!(decoded.peer_limit, Some(40));
        assert_eq!(decoded.concurrent_init_limit, Some(2));

        let encoded = serde_json::to_string(&decoded).unwrap();
        let round_trip: EngineConfig = serde_json::from_str(&encoded).unwrap();
        assert_eq!(round_trip, decoded);
    }

    #[test]
    fn engine_config_accepts_empty_object() {
        let decoded: EngineConfig = serde_json::from_str("{}").unwrap();
        assert_eq!(decoded, EngineConfig::default());
    }

    #[test]
    fn torrent_status_round_trip() {
        let status = TorrentStatusDto {
            id: 7,
            info_hash: "0123456789abcdef0123456789abcdef01234567".to_string(),
            name: Some("Example.Title.2024".to_string()),
            state: "live".to_string(),
            paused: false,
            finished: false,
            progress_bytes: 1_048_576,
            total_bytes: 4_194_304,
            uploaded_bytes: 2048,
            download_speed_bps: 512_000,
            upload_speed_bps: 1024,
            live_peers: 3,
            seen_peers: 12,
            error: None,
            output_folder: "/tmp/vesper".to_string(),
            files: vec![
                TorrentFileDto {
                    index: 0,
                    name: "video.mkv".to_string(),
                    length: 4_194_304,
                    included: true,
                },
                TorrentFileDto {
                    index: 1,
                    name: "sample.txt".to_string(),
                    length: 0,
                    included: false,
                },
            ],
        };

        let json = serde_json::to_string(&status).unwrap();
        assert!(json.contains("\"downloadSpeedBps\":512000"));
        assert!(json.contains("\"livePeers\":3"));
        assert!(json.contains("\"seenPeers\":12"));
        assert!(json.contains("\"infoHash\""));
        let decoded: TorrentStatusDto = serde_json::from_str(&json).unwrap();
        assert_eq!(decoded, status);

        // Older payloads without peer fields decode to zero.
        let legacy = r#"{"id":1,"infoHash":"aa","state":"paused","paused":true,"finished":false,"progressBytes":0,"totalBytes":0,"uploadedBytes":0,"downloadSpeedBps":0,"uploadSpeedBps":0,"outputFolder":"/tmp","files":[]}"#;
        let legacy_decoded: TorrentStatusDto = serde_json::from_str(legacy).unwrap();
        assert_eq!(legacy_decoded.live_peers, 0);
        assert_eq!(legacy_decoded.seen_peers, 0);
    }

    #[test]
    fn torrent_list_round_trip() {
        let list = TorrentListDto {
            torrents: vec![TorrentStatusDto {
                id: 1,
                info_hash: "aa".repeat(20),
                name: None,
                state: "paused".to_string(),
                paused: true,
                finished: false,
                progress_bytes: 0,
                total_bytes: 0,
                uploaded_bytes: 0,
                download_speed_bps: 0,
                upload_speed_bps: 0,
                live_peers: 0,
                seen_peers: 0,
                error: None,
                output_folder: "/tmp".to_string(),
                files: vec![],
            }],
        };
        let json = serde_json::to_string(&list).unwrap();
        let decoded: TorrentListDto = serde_json::from_str(&json).unwrap();
        assert_eq!(decoded, list);
    }
}
