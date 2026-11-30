use crate::AppHandle;
use regex::{Regex, RegexBuilder};
use rusqlite::{params, Connection, OptionalExtension, TransactionBehavior};
use serde::{Deserialize, Serialize};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Mutex, OnceLock};
use std::time::{Duration, SystemTime, UNIX_EPOCH};

const DEFAULT_INBOX_PATH: &str = "/115open/PML_Inbox";

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct OfflineDownloadConfig {
    pub inbox_path: String,
    pub trash_path: String,
    pub movie_dir: String,
    pub comic_dir: String,
    pub gallery_dir: String,
    pub creator_pending_dir: String,
    pub gallery_pending_dir: String,
    pub comic_pending_dir: String,
    pub collection_pending_dir: String,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct SubmitOfflineMagnetRequest {
    pub magnet: String,
    pub title: Option<String>,
    pub target_dir: Option<String>,
    pub category: Option<String>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct OfflineDownloadTask {
    pub id: String,
    pub info_hash: String,
    pub title: String,
    pub magnet: String,
    pub target_dir: String,
    pub category: String,
    pub status: String,
    pub message: Option<String>,
    pub created_at: i64,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct OfflineQuotaInfo {
    pub total: i64,
    pub used: i64,
    pub left: i64,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct CloudOfflineFile {
    pub name: String,
    pub size_bytes: u64,
    pub size_text: String,
    pub url: String,
    /// 0/1 = downloading, 2 = completed, other = failed
    pub status: i32,
    pub status_category: String,
    pub info_hash: String,
    pub file_id: String,
    pub add_time: i64,
    pub percent_done: f64,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct OfflineCloudStatusResponse {
    pub cloud_name: String,
    pub quota: OfflineQuotaInfo,
    pub page: i32,
    pub page_size: i32,
    pub page_count: i32,
    pub total_count: i64,
    pub items: Vec<CloudOfflineFile>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct BatchOfflineSubmitItemResult {
    pub input: String,
    pub ok: bool,
    pub message: String,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct BatchOfflineSubmitResponse {
    pub total: usize,
    pub succeeded: usize,
    pub failed: usize,
    pub target_dir: String,
    pub results: Vec<BatchOfflineSubmitItemResult>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct InboxFileEntry {
    pub name: String,
    pub full_path: String,
    pub size_bytes: u64,
    pub size_text: String,
    pub reason: String,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct InboxFileRename {
    pub full_path: String,
    pub old_name: String,
    pub new_name: String,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct InboxPlanItem {
    pub name: String,
    pub full_path: String,
    pub is_dir: bool,
    pub total_size_bytes: u64,
    pub total_size_text: String,
    pub suggested_name: String,
    pub suggested_category: String,
    #[serde(default)]
    pub preset_category: Option<String>,
    pub needs_clean: bool,
    pub flatten_source_dir: Option<String>,
    pub flatten_wrapper_dir: Option<String>,
    pub flatten_levels: usize,
    pub kept_files: Vec<InboxFileEntry>,
    pub junk_files: Vec<InboxFileEntry>,
    pub file_renames: Vec<InboxFileRename>,
    #[serde(default)]
    pub sub_dirs: Vec<InboxFileEntry>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct InboxScanResponse {
    pub inbox_path: String,
    pub trash_path: String,
    pub config: OfflineDownloadConfig,
    pub items: Vec<InboxPlanItem>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct CleanInboxItemRequest {
    pub item_path: String,
    pub trash_paths: Vec<String>,
    pub file_renames: Option<Vec<InboxFileRename>>,
    pub flatten_source_dir: Option<String>,
    pub flatten_wrapper_dir: Option<String>,
    #[serde(default)]
    pub flatten_all_to_root: bool,
    pub new_name: Option<String>,
    #[serde(default)]
    pub category: Option<String>,
    #[serde(default)]
    pub archive_after_clean: Option<bool>,
    #[serde(default)]
    pub archive_target_dir: Option<String>,
}

pub fn category_inbox_subdir(cat: &str) -> Option<&'static str> {
    match cat {
        "movie" => Some("_movie"),
        "comic" => Some("_comic"),
        "gallery" => Some("_gallery"),
        "creator" => Some("_creator"),
        "collection" => Some("_collection"),
        _ => None,
    }
}

pub fn inbox_subdir_to_category(dir_name: &str) -> Option<&'static str> {
    match dir_name {
        "_movie" => Some("movie"),
        "_comic" => Some("comic"),
        "_gallery" => Some("gallery"),
        "_creator" => Some("creator"),
        "_collection" => Some("collection"),
        _ => None,
    }
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct CleanInboxItemResponse {
    pub ok: bool,
    pub moved_trash_count: usize,
    pub new_path: String,
    pub message: String,
}

#[derive(Debug, Clone, Serialize, Deserialize, Default)]
#[serde(rename_all = "camelCase")]
pub struct InboxScanProgress {
    pub running: bool,
    pub scanned_items: usize,
    pub total_items: usize,
    pub current_name: String,
    pub started_at: Option<i64>,
    pub finished_at: Option<i64>,
    pub last_error: Option<String>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct InboxCleanJob {
    pub id: String,
    pub batch_id: String,
    pub item_path: String,
    pub item_name: String,
    pub status: String,
    pub stage: String,
    pub progress_done: usize,
    pub progress_total: usize,
    pub moved_trash_count: usize,
    pub renamed_files_count: usize,
    pub new_path: String,
    pub message: String,
    pub error: String,
    pub created_at: i64,
    pub updated_at: i64,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct InboxOrganizeState {
    pub inbox_path: String,
    pub trash_path: String,
    pub config: OfflineDownloadConfig,
    pub has_snapshot: bool,
    pub scanned_at: Option<i64>,
    pub updated_at: Option<i64>,
    pub items: Vec<InboxPlanItem>,
    pub scan: InboxScanProgress,
    pub clean_jobs: Vec<InboxCleanJob>,
    pub active_clean_count: usize,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ArchiveInboxItemRequest {
    pub item_path: String,
    pub category: String,
    pub target_dir: Option<String>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct InboxCleanRule {
    pub id: String,
    pub name: String,
    pub rule_type: String,
    pub pattern: String,
    pub replacement: String,
    pub is_regex: bool,
    pub max_size_mb: Option<u64>,
    pub enabled: bool,
    pub note: String,
    pub created_at: i64,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct SaveInboxCleanRuleRequest {
    pub id: Option<String>,
    #[serde(default)]
    pub name: String,
    pub rule_type: String,
    pub pattern: String,
    pub replacement: Option<String>,
    pub is_regex: Option<bool>,
    pub max_size_mb: Option<u64>,
    pub enabled: Option<bool>,
    #[serde(default)]
    pub note: String,
}

pub fn get_online_comic_cbz_default_dir(app: &AppHandle) -> Result<String, String> {
    let conn = crate::v2_config::open(app)?;
    ensure_schema(&conn)?;
    if let Some(v) = get_setting(&conn, "online_comic_cbz_target_dir") {
        if !v.trim().is_empty() {
            return Ok(v);
        }
    }
    let cfg = get_offline_download_config(app)?;
    Ok(if !cfg.comic_dir.trim().is_empty() {
        cfg.comic_dir
    } else if !cfg.comic_pending_dir.trim().is_empty() {
        cfg.comic_pending_dir
    } else {
        "/115open/漫画".into()
    })
}

pub fn save_online_comic_cbz_default_dir(app: &AppHandle, dir: &str) -> Result<(), String> {
    let conn = crate::v2_config::open(app)?;
    ensure_schema(&conn)?;
    set_setting(&conn, "online_comic_cbz_target_dir", dir.trim())
}

fn ensure_rules_schema(conn: &Connection) -> Result<(), String> {
    conn.execute_batch(
        "CREATE TABLE IF NOT EXISTS inbox_clean_rules (
            id TEXT PRIMARY KEY,
            name TEXT NOT NULL DEFAULT '',
            rule_type TEXT NOT NULL,
            pattern TEXT NOT NULL,
            replacement TEXT NOT NULL DEFAULT '',
            is_regex INTEGER NOT NULL DEFAULT 0,
            max_size_mb INTEGER,
            enabled INTEGER NOT NULL DEFAULT 1,
            note TEXT NOT NULL DEFAULT '',
            created_at INTEGER NOT NULL
        );",
    )
    .map_err(|e| e.to_string())?;
    let _ = conn.execute("ALTER TABLE inbox_clean_rules ADD COLUMN note TEXT NOT NULL DEFAULT ''", []);
    Ok(())
}

pub fn list_inbox_clean_rules(app: &AppHandle) -> Result<Vec<InboxCleanRule>, String> {
    let c = crate::v2_config::open(app)?;
    ensure_rules_schema(&c)?;
    let mut st = c
        .prepare(
            "SELECT id, name, rule_type, pattern, replacement, is_regex, max_size_mb, enabled, note, created_at
             FROM inbox_clean_rules
             ORDER BY created_at DESC",
        )
        .map_err(|e| e.to_string())?;
    let rows = st
        .query_map([], |r| {
            let name: String = r.get(1)?;
            let note: String = r.get(8)?;
            Ok(InboxCleanRule {
                id: r.get(0)?,
                name: if name.is_empty() { note.clone() } else { name },
                rule_type: r.get(2)?,
                pattern: r.get(3)?,
                replacement: r.get(4)?,
                is_regex: r.get::<_, i64>(5)? != 0,
                max_size_mb: r.get::<_, Option<i64>>(6)?.map(|v| v as u64),
                enabled: r.get::<_, i64>(7)? != 0,
                note,
                created_at: r.get(9)?,
            })
        })
        .map_err(|e| e.to_string())?;
    rows.collect::<Result<Vec<_>, _>>().map_err(|e| e.to_string())
}

pub fn save_inbox_clean_rule(
    app: &AppHandle,
    req: SaveInboxCleanRuleRequest,
) -> Result<InboxCleanRule, String> {
    let pattern = req.pattern.trim().to_string();
    if pattern.is_empty() {
        return Err("匹配关键词/规则内容不能为空".into());
    }
    if !matches!(
        req.rule_type.as_str(),
        "junk_delete" | "keep_whitelist" | "rename_strip" | "rename_protect"
    ) {
        return Err("规则类型无效".into());
    }
    let is_regex = req.is_regex.unwrap_or(false);
    if is_regex {
        RegexBuilder::new(&pattern)
            .case_insensitive(true)
            .build()
            .map_err(|err| format!("正则表达式语法无效：{err}"))?;
    }
    let note = req.note.trim().to_string();
    let display_name = if !req.name.trim().is_empty() {
        req.name.trim().to_string()
    } else if !note.is_empty() {
        note.clone()
    } else {
        pattern.clone()
    };
    let c = crate::v2_config::open(app)?;
    ensure_rules_schema(&c)?;
    let created = now_ts();
    let id = req
        .id
        .filter(|v| !v.trim().is_empty())
        .unwrap_or_else(|| format!("rule-{created}-{:04x}", rand::random::<u16>()));
    c.execute(
        "INSERT INTO inbox_clean_rules(id, name, rule_type, pattern, replacement, is_regex, max_size_mb, enabled, note, created_at)
         VALUES(?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10)
         ON CONFLICT(id) DO UPDATE SET
            name = excluded.name,
            rule_type = excluded.rule_type,
            pattern = excluded.pattern,
            replacement = excluded.replacement,
            is_regex = excluded.is_regex,
            max_size_mb = excluded.max_size_mb,
            enabled = excluded.enabled,
            note = excluded.note",
        params![
            id,
            display_name,
            req.rule_type,
            pattern,
            req.replacement.unwrap_or_default(),
            is_regex,
            req.max_size_mb.map(|v| v as i64),
            if req.enabled.unwrap_or(true) { 1 } else { 0 },
            note,
            created
        ],
    )
    .map_err(|e| e.to_string())?;
    let saved = list_inbox_clean_rules(app)?
        .into_iter()
        .find(|r| r.id == id)
        .ok_or_else(|| "保存规则失败".to_string())?;
    let _ = recompute_inbox_plan(app);
    Ok(saved)
}

pub fn delete_inbox_clean_rule(app: &AppHandle, id: &str) -> Result<serde_json::Value, String> {
    let c = crate::v2_config::open(app)?;
    ensure_rules_schema(&c)?;
    let n = c
        .execute("DELETE FROM inbox_clean_rules WHERE id = ?1", params![id])
        .map_err(|e| e.to_string())?;
    let _ = recompute_inbox_plan(app);
    Ok(serde_json::json!({ "ok": true, "deleted": n > 0 }))
}

struct PreparedCleanRule<'a> {
    rule: &'a InboxCleanRule,
    pattern: &'a str,
    regex: Option<Regex>,
}

fn prepare_clean_rules(rules: &[InboxCleanRule]) -> Vec<PreparedCleanRule<'_>> {
    rules.iter().filter(|rule| rule.enabled).filter_map(|rule| {
        let pattern = rule.pattern.trim();
        if pattern.is_empty() {
            return None;
        }
        let regex = if rule.is_regex {
            Some(RegexBuilder::new(pattern).case_insensitive(true).build().ok()?)
        } else {
            None
        };
        Some(PreparedCleanRule { rule, pattern, regex })
    }).collect()
}

fn rule_matches_name(rule: &PreparedCleanRule<'_>, name: &str) -> bool {
    match &rule.regex {
        Some(regex) => regex.is_match(name),
        None => name.to_lowercase().contains(&rule.pattern.to_lowercase()),
    }
}

fn replace_case_insensitive(input: &str, pattern: &str, replacement: &str) -> String {
    if pattern.is_empty() {
        return input.to_string();
    }
    let lower_in = input.to_lowercase();
    let lower_pat = pattern.to_lowercase();
    if lower_in.len() != input.len() {
        // Unicode multi-byte case change fallback: char-based scan
        let in_chars: Vec<char> = input.chars().collect();
        let pat_chars: Vec<char> = lower_pat.chars().collect();
        if pat_chars.is_empty() {
            return input.to_string();
        }
        let mut out = String::with_capacity(input.len());
        let mut i = 0;
        while i < in_chars.len() {
            if i + pat_chars.len() <= in_chars.len()
                && in_chars[i..i + pat_chars.len()]
                    .iter()
                    .zip(pat_chars.iter())
                    .all(|(a, b)| a.to_lowercase().eq(b.to_lowercase()))
            {
                out.push_str(replacement);
                i += pat_chars.len();
            } else {
                out.push(in_chars[i]);
                i += 1;
            }
        }
        return out;
    }
    let mut out = String::with_capacity(input.len());
    let mut cursor = 0usize;
    while let Some(pos) = lower_in[cursor..].find(&lower_pat) {
        let abs = cursor + pos;
        out.push_str(&input[cursor..abs]);
        out.push_str(replacement);
        cursor = abs + lower_pat.len();
    }
    out.push_str(&input[cursor..]);
    out
}

fn apply_rename_strip_rules(input: &str, rules: &[PreparedCleanRule<'_>]) -> String {
    let mut cur = input.to_string();
    for rule in rules.iter().filter(|r| r.rule.rule_type == "rename_strip") {
        cur = match &rule.regex {
            Some(regex) => regex.replace_all(&cur, rule.rule.replacement.as_str()).into_owned(),
            None => replace_case_insensitive(&cur, rule.pattern, &rule.rule.replacement),
        };
    }
    cur.trim_matches(|c: char| c == '-' || c == '_' || c.is_whitespace())
        .to_string()
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ArchiveInboxItemResponse {
    pub ok: bool,
    pub dest_dir: String,
    pub message: String,
}

pub(crate) fn now_ts() -> i64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_secs() as i64)
        .unwrap_or(0)
}

fn normalize_cloud_path(raw: &str, fallback: &str) -> String {
    let trimmed = raw.trim().replace('\\', "/");
    if trimmed.is_empty() {
        return fallback.to_string();
    }
    let with_slash = if trimmed.starts_with('/') {
        trimmed
    } else {
        format!("/{trimmed}")
    };
    let clean = with_slash.trim_end_matches('/');
    if clean.is_empty() {
        "/".to_string()
    } else {
        clean.to_string()
    }
}

fn join_cloud_path(dir: &str, name: &str) -> String {
    format!("{}/{name}", dir.trim_end_matches('/'))
}

fn parent_dir_of(path: &str) -> &str {
    match path.rsplit_once('/') {
        Some((parent, _)) if !parent.is_empty() => parent,
        _ => "/",
    }
}

fn is_cloud_descendant(path: &str, dir: &str) -> bool {
    path.strip_prefix(dir.trim_end_matches('/'))
        .and_then(|rest| rest.strip_prefix('/'))
        .is_some_and(|rel| {
            !rel.is_empty()
                && !rel.contains('\\')
                && rel.split('/').all(|part| !matches!(part, "." | ".."))
        })
}

fn ensure_valid_inbox_item_path(item_path: &str, cfg: &OfflineDownloadConfig) -> Result<(), String> {
    if !is_cloud_descendant(item_path, &cfg.inbox_path) {
        return Err("仅允许清理收件箱内的条目".to_string());
    }
    if item_path == cfg.trash_path || is_cloud_descendant(item_path, &cfg.trash_path) {
        return Err("安全拦截：不允许清理回收站内的条目".to_string());
    }
    if parent_dir_of(item_path) == cfg.inbox_path
        && item_path
            .rsplit('/')
            .next()
            .and_then(inbox_subdir_to_category)
            .is_some()
    {
        return Err("安全拦截：不允许直接清理分类容器目录".to_string());
    }
    Ok(())
}

fn ensure_schema(conn: &Connection) -> Result<(), String> {
    conn.execute_batch(
        "CREATE TABLE IF NOT EXISTS offline_download_tasks (
            id TEXT PRIMARY KEY,
            info_hash TEXT NOT NULL DEFAULT '',
            title TEXT NOT NULL DEFAULT '',
            magnet TEXT NOT NULL,
            target_dir TEXT NOT NULL,
            category TEXT NOT NULL DEFAULT 'auto',
            status TEXT NOT NULL DEFAULT 'submitted',
            message TEXT,
            created_at INTEGER NOT NULL
        );
        CREATE INDEX IF NOT EXISTS idx_offline_tasks_created ON offline_download_tasks(created_at DESC);",
    )
    .map_err(|e| format!("初始化离线下载表失败：{e}"))
}

fn get_setting(conn: &Connection, key: &str) -> Option<String> {
    conn.query_row("SELECT value FROM settings WHERE key = ?1", params![key], |r| r.get::<_, String>(0))
        .ok()
        .map(|s| s.trim().to_string())
        .filter(|s| !s.is_empty())
}

fn set_setting(conn: &Connection, key: &str, val: &str) -> Result<(), String> {
    conn.execute(
        "INSERT INTO settings(key, value) VALUES (?1, ?2)
         ON CONFLICT(key) DO UPDATE SET value = excluded.value",
        params![key, val.trim()],
    )
    .map_err(|e| format!("保存配置失败：{e}"))?;
    Ok(())
}

fn configured_inbox_path(conn: &Connection) -> String {
    normalize_cloud_path(
        &get_setting(conn, "offline_inbox_path").unwrap_or_default(),
        DEFAULT_INBOX_PATH,
    )
}

pub fn get_offline_download_config(app: &AppHandle) -> Result<OfflineDownloadConfig, String> {
    let conn = crate::v2_config::open(app)?;
    ensure_schema(&conn)?;
    let inbox_path = configured_inbox_path(&conn);
    let trash_path = join_cloud_path(&inbox_path, "_Trash");
    let movie_dir = get_setting(&conn, "offline_movie_dir").unwrap_or_default();
    let comic_dir = get_setting(&conn, "offline_comic_dir").unwrap_or_default();
    let gallery_dir = get_setting(&conn, "offline_gallery_dir").unwrap_or_default();
    let creator_pending_dir = get_setting(&conn, "offline_creator_pending_dir").unwrap_or_default();
    let gallery_pending_dir = get_setting(&conn, "offline_gallery_pending_dir").unwrap_or_else(|| gallery_dir.clone());
    let comic_pending_dir = get_setting(&conn, "offline_comic_pending_dir").unwrap_or_else(|| comic_dir.clone());
    let collection_pending_dir = get_setting(&conn, "offline_collection_pending_dir").unwrap_or_default();
    Ok(OfflineDownloadConfig {
        inbox_path,
        trash_path,
        movie_dir,
        comic_dir,
        gallery_dir,
        creator_pending_dir,
        gallery_pending_dir,
        comic_pending_dir,
        collection_pending_dir,
    })
}

pub fn save_offline_download_config(
    app: &AppHandle,
    inbox_path: &str,
    movie_dir: Option<&str>,
    comic_dir: Option<&str>,
    gallery_dir: Option<&str>,
    creator_pending_dir: Option<&str>,
    gallery_pending_dir: Option<&str>,
    comic_pending_dir: Option<&str>,
    collection_pending_dir: Option<&str>,
) -> Result<OfflineDownloadConfig, String> {
    let mut conn = crate::v2_config::open(app)?;
    ensure_organize_schema(&conn)?;
    let tx = conn.transaction_with_behavior(TransactionBehavior::Immediate)
        .map_err(|err| err.to_string())?;
    let clean_inbox = normalize_cloud_path(inbox_path, DEFAULT_INBOX_PATH);
    if configured_inbox_path(&tx) != clean_inbox {
        tx.execute("DELETE FROM inbox_scan_snapshot", [])
            .map_err(|err| format!("清理旧收件箱扫描快照失败：{err}"))?;
    }
    set_setting(&tx, "offline_inbox_path", &clean_inbox)?;
    if let Some(m) = movie_dir {
        set_setting(&tx, "offline_movie_dir", m.trim())?;
    }
    if let Some(c) = comic_dir {
        set_setting(&tx, "offline_comic_dir", c.trim())?;
    }
    if let Some(g) = gallery_dir {
        set_setting(&tx, "offline_gallery_dir", g.trim())?;
    }
    if let Some(v) = creator_pending_dir {
        set_setting(&tx, "offline_creator_pending_dir", v.trim())?;
    }
    if let Some(v) = gallery_pending_dir {
        set_setting(&tx, "offline_gallery_pending_dir", v.trim())?;
        if gallery_dir.is_none() {
            set_setting(&tx, "offline_gallery_dir", v.trim())?;
        }
    }
    if let Some(v) = comic_pending_dir {
        set_setting(&tx, "offline_comic_pending_dir", v.trim())?;
    }
    if let Some(v) = collection_pending_dir {
        set_setting(&tx, "offline_collection_pending_dir", v.trim())?;
    }
    tx.commit().map_err(|err| err.to_string())?;
    get_offline_download_config(app)
}

pub(crate) fn resolve_cd2_grpc_credentials(conn: &Connection) -> Result<(String, String, String), String> {
    let raw_ep = get_setting(conn, "cd2_endpoint")
        .or_else(|| std::env::var("PML_CD2_URL").ok())
        .or_else(|| std::env::var("PML_CD2_ENDPOINT").ok())
        .unwrap_or_else(|| "http://127.0.0.1:19798".to_string());

    // Strip any /dav suffix to keep pure origin (e.g. http://127.0.0.1:19798)
    let origin = if let Ok(parsed) = reqwest::Url::parse(raw_ep.trim()) {
        let scheme = parsed.scheme();
        let host = parsed.host_str().unwrap_or("127.0.0.1");
        if let Some(port) = parsed.port() {
            format!("{scheme}://{host}:{port}")
        } else {
            format!("{scheme}://{host}")
        }
    } else {
        "http://127.0.0.1:19798".to_string()
    };

    let user = get_setting(conn, "cd2_user")
        .or_else(|| std::env::var("PML_CD2_USER").ok())
        .or_else(|| std::env::var("PML_WEBDAV_USER").ok())
        .unwrap_or_default()
        .trim()
        .to_string();
    let pass = get_setting(conn, "cd2_password")
        .or_else(|| std::env::var("PML_CD2_PASSWORD").ok())
        .or_else(|| std::env::var("PML_WEBDAV_PASSWORD").ok())
        .unwrap_or_default()
        .trim()
        .to_string();

    if user.is_empty() || pass.is_empty() {
        return Err("未检测到 CloudDrive2 账号密码（PML_CD2_USER / PML_CD2_PASSWORD）".to_string());
    }
    Ok((origin, user, pass))
}

// --- Minimal Zero-Dep Protobuf + gRPC-Web Helpers ---

pub(crate) fn encode_varint(mut n: u64, out: &mut Vec<u8>) {
    loop {
        let mut b = (n & 0x7f) as u8;
        n >>= 7;
        if n != 0 {
            b |= 0x80;
            out.push(b);
        } else {
            out.push(b);
            break;
        }
    }
}

pub(crate) fn encode_string_field(field_num: u32, s: &str, out: &mut Vec<u8>) {
    let bytes = s.as_bytes();
    encode_varint(((field_num as u64) << 3) | 2, out);
    encode_varint(bytes.len() as u64, out);
    out.extend_from_slice(bytes);
}

pub(crate) fn grpc_web_frame(payload: &[u8]) -> Vec<u8> {
    let mut frame = Vec::with_capacity(5 + payload.len());
    frame.push(0u8);
    frame.extend_from_slice(&(payload.len() as u32).to_be_bytes());
    frame.extend_from_slice(payload);
    frame
}

pub(crate) struct GrpcWebResponse {
    pub(crate) message: Vec<u8>,
    pub(crate) grpc_status: i32,
    pub(crate) grpc_message: String,
}

fn parse_grpc_web_body(body: &[u8], hdr_status: Option<i32>, hdr_msg: Option<String>) -> GrpcWebResponse {
    let mut message = Vec::new();
    let mut grpc_status = hdr_status.unwrap_or(0);
    let mut grpc_message = hdr_msg.unwrap_or_default();

    let mut pos = 0usize;
    while pos + 5 <= body.len() {
        let flag = body[pos];
        let len = u32::from_be_bytes([body[pos + 1], body[pos + 2], body[pos + 3], body[pos + 4]]) as usize;
        pos += 5;
        if pos + len > body.len() {
            break;
        }
        let slice = &body[pos..pos + len];
        pos += len;
        if (flag & 0x80) != 0 {
            // Trailer frame (ASCII HTTP headers separated by \r\n)
            if let Ok(txt) = std::str::from_utf8(slice) {
                for line in txt.lines() {
                    if let Some((k, v)) = line.split_once(':') {
                        let kl = k.trim().to_ascii_lowercase();
                        let val = v.trim();
                        if kl == "grpc-status" {
                            if let Ok(code) = val.parse::<i32>() {
                                grpc_status = code;
                            }
                        } else if kl == "grpc-message" && !val.is_empty() {
                            grpc_message = percent_encoding::percent_decode_str(val)
                                .decode_utf8_lossy()
                                .to_string();
                        }
                    }
                }
            }
        } else if message.is_empty() {
            message.extend_from_slice(slice);
        }
    }

    GrpcWebResponse {
        message,
        grpc_status,
        grpc_message,
    }
}

fn extract_pb_string_field(msg: &[u8], target_field: u32) -> Option<String> {
    let mut i = 0usize;
    while i < msg.len() {
        let (tag, next) = read_varint(msg, i)?;
        i = next;
        let field_num = (tag >> 3) as u32;
        let wire_type = tag & 7;
        match wire_type {
            0 => {
                let (_, n2) = read_varint(msg, i)?;
                i = n2;
            }
            2 => {
                let (len, n2) = read_varint(msg, i)?;
                i = n2;
                let end = i.checked_add(len as usize)?;
                if end > msg.len() {
                    return None;
                }
                if field_num == target_field {
                    return Some(String::from_utf8_lossy(&msg[i..end]).to_string());
                }
                i = end;
            }
            1 => i = i.checked_add(8)?,
            5 => i = i.checked_add(4)?,
            _ => return None,
        }
    }
    None
}

fn extract_pb_bool_field(msg: &[u8], target_field: u32) -> Option<bool> {
    let mut i = 0usize;
    while i < msg.len() {
        let (tag, next) = read_varint(msg, i)?;
        i = next;
        let field_num = (tag >> 3) as u32;
        let wire_type = tag & 7;
        match wire_type {
            0 => {
                let (val, n2) = read_varint(msg, i)?;
                if field_num == target_field {
                    return Some(val != 0);
                }
                i = n2;
            }
            2 => {
                let (len, n2) = read_varint(msg, i)?;
                i = n2.checked_add(len as usize)?;
            }
            1 => i = i.checked_add(8)?,
            5 => i = i.checked_add(4)?,
            _ => return None,
        }
    }
    None
}

fn read_varint(buf: &[u8], mut pos: usize) -> Option<(u64, usize)> {
    let mut val = 0u64;
    let mut shift = 0u32;
    while pos < buf.len() && shift < 64 {
        let b = buf[pos];
        pos += 1;
        val |= ((b & 0x7f) as u64) << shift;
        if (b & 0x80) == 0 {
            return Some((val, pos));
        }
        shift += 7;
    }
    None
}

pub(crate) async fn cd2_grpc_call(
    client: &reqwest::Client,
    origin: &str,
    method: &str,
    payload: &[u8],
    token: Option<&str>,
) -> Result<GrpcWebResponse, String> {
    let url = format!("{origin}/clouddrive.CloudDriveFileSrv/{method}");
    let mut req = client
        .post(&url)
        .header("Content-Type", "application/grpc-web+proto")
        .header("X-Grpc-Web", "1")
        .body(grpc_web_frame(payload));
    if let Some(t) = token {
        req = req.header("Authorization", format!("Bearer {t}"));
    }
    let resp = req
        .send()
        .await
        .map_err(|e| format!("连接 CloudDrive2 ({origin}) 失败：{e}"))?;
    let status = resp.status();
    let hdr_status = resp
        .headers()
        .get("grpc-status")
        .and_then(|v| v.to_str().ok())
        .and_then(|s| s.parse::<i32>().ok());
    let hdr_msg = resp
        .headers()
        .get("grpc-message")
        .and_then(|v| v.to_str().ok())
        .map(|s| percent_encoding::percent_decode_str(s).decode_utf8_lossy().to_string());
    let bytes = resp.bytes().await.map_err(|e| format!("读取 CloudDrive2 响应失败：{e}"))?;
    if !status.is_success() {
        return Err(format!("CloudDrive2 返回 HTTP {status}"));
    }
    Ok(parse_grpc_web_body(&bytes, hdr_status, hdr_msg))
}

pub(crate) async fn cd2_login(client: &reqwest::Client, origin: &str, user: &str, pass: &str) -> Result<String, String> {
    let mut payload = Vec::new();
    encode_string_field(1, user, &mut payload);
    encode_string_field(2, pass, &mut payload);
    let res = cd2_grpc_call(client, origin, "GetToken", &payload, None).await?;
    if res.grpc_status != 0 {
        return Err(format!("CloudDrive2 登录失败：{}", res.grpc_message));
    }
    let ok = extract_pb_bool_field(&res.message, 1).unwrap_or(false);
    if !ok {
        let err = extract_pb_string_field(&res.message, 2).unwrap_or_else(|| "账号或密码错误".to_string());
        return Err(format!("CloudDrive2 鉴权失败：{err}"));
    }
    extract_pb_string_field(&res.message, 3)
        .filter(|s| !s.is_empty())
        .ok_or_else(|| "CloudDrive2 未返回有效 Token".to_string())
}

pub(crate) async fn cd2_ensure_folder(
    client: &reqwest::Client,
    origin: &str,
    token: &str,
    folder_path: &str,
) -> Result<(), String> {
    // Split e.g. /115open/PML_Inbox -> parent="/115open", name="PML_Inbox"
    let clean = folder_path.trim_end_matches('/');
    let parts: Vec<&str> = clean.split('/').filter(|s| !s.is_empty()).collect();
    if parts.len() < 2 {
        return Ok(());
    }
    // Create step by step from depth 2 (never touch root cloud mount)
    let mut current_parent = format!("/{}", parts[0]);
    for segment in &parts[1..] {
        let mut payload = Vec::new();
        encode_string_field(1, &current_parent, &mut payload);
        encode_string_field(2, segment, &mut payload);
        // CreateFolder is idempotent (returns error or already exists if present)
        let _ = cd2_grpc_call(client, origin, "CreateFolder", &payload, Some(token)).await;
        current_parent = format!("{current_parent}/{segment}");
    }
    Ok(())
}

fn normalize_magnet_url(raw: &str) -> Result<(String, String), String> {
    let s = raw.trim();
    if s.is_empty() {
        return Err("请输入磁力链接或资源地址".to_string());
    }
    if s.to_ascii_lowercase().starts_with("magnet:?") {
        let hash = extract_btih(s);
        return Ok((s.to_string(), hash));
    }
    if s.to_ascii_lowercase().starts_with("ed2k://")
        || s.to_ascii_lowercase().starts_with("thunder://")
        || s.to_ascii_lowercase().starts_with("http://")
        || s.to_ascii_lowercase().starts_with("https://")
    {
        return Ok((s.to_string(), String::new()));
    }
    // Bare 32-40 char infoHash
    if (s.len() == 40 || s.len() == 32) && s.chars().all(|c| c.is_ascii_alphanumeric()) {
        let lower = s.to_ascii_lowercase();
        return Ok((format!("magnet:?xt=urn:btih:{lower}"), lower));
    }
    Err("链接格式不支持，请粘贴 magnet:? 开头链接或 40 位 InfoHash".to_string())
}

fn extract_btih(magnet: &str) -> String {
    let lower = magnet.to_ascii_lowercase();
    if let Some(pos) = lower.find("btih:") {
        let tail = &lower[pos + 5..];
        let hash: String = tail.chars().take_while(|c| c.is_ascii_alphanumeric()).collect();
        return hash;
    }
    String::new()
}

fn offline_submit_target(inbox_path: &str, target_dir: Option<&str>, category: &str) -> String {
    let target = normalize_cloud_path(target_dir.unwrap_or_default(), inbox_path);
    match category_inbox_subdir(category) {
        Some(subdir) if target == inbox_path => join_cloud_path(inbox_path, subdir),
        _ => target,
    }
}

pub fn submit_offline_magnet(
    app: &AppHandle,
    req: SubmitOfflineMagnetRequest,
) -> Result<OfflineDownloadTask, String> {
    let (magnet_url, info_hash) = normalize_magnet_url(&req.magnet)?;
    let cfg = get_offline_download_config(app)?;
    let category = req
        .category
        .as_deref()
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .unwrap_or("auto")
        .to_string();
    let target_dir = offline_submit_target(&cfg.inbox_path, req.target_dir.as_deref(), &category);
    let title = req
        .title
        .as_deref()
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .map(str::to_string)
        .unwrap_or_else(|| {
            if !info_hash.is_empty() {
                format!("磁力任务 {}", &info_hash[..info_hash.len().min(10)])
            } else {
                "离线下载任务".to_string()
            }
        });

    let (origin, user, pass) = {
        let conn = crate::v2_config::open(app)?;
        resolve_cd2_grpc_credentials(&conn)?
    };

    let magnet_clone = magnet_url.clone();
    let target_clone = target_dir.clone();
    let submit_res: Result<String, String> = crate::rt::block_on(async move {
        let client = reqwest::Client::builder()
            .timeout(Duration::from_secs(20))
            .connect_timeout(Duration::from_secs(6))
            .build()
            .map_err(|e| format!("初始化 HTTP 客户端失败：{e}"))?;

        let token = cd2_login(&client, &origin, &user, &pass).await?;
        cd2_ensure_folder(&client, &origin, &token, &target_clone).await?;

        let mut payload = Vec::new();
        encode_string_field(1, &magnet_clone, &mut payload);
        encode_string_field(2, &target_clone, &mut payload);
        let res = cd2_grpc_call(&client, &origin, "AddOfflineFiles", &payload, Some(&token)).await?;
        if res.grpc_status != 0 {
            let detail = if res.grpc_message.is_empty() {
                format!("gRPC 错误码 {}", res.grpc_status)
            } else {
                res.grpc_message
            };
            return Err(format!("提交离线下载失败：{detail}"));
        }
        // FileOperationResult: field 1 = success (bool), field 2 = errorMessage (string)
        let op_ok = extract_pb_bool_field(&res.message, 1).unwrap_or(true);
        let op_msg = extract_pb_string_field(&res.message, 2).unwrap_or_default();
        if !op_ok && !op_msg.is_empty() {
            return Err(format!("网盘拒绝离线任务：{op_msg}"));
        }
        Ok(if op_msg.is_empty() {
            "已提交到 115 网盘离线队列".to_string()
        } else {
            op_msg
        })
    });

    let msg = submit_res?;
    let created_at = now_ts();
    let id = format!("off-{created_at}-{}", &info_hash[..info_hash.len().min(8)]);
    let task = OfflineDownloadTask {
        id: id.clone(),
        info_hash: info_hash.clone(),
        title: title.clone(),
        magnet: magnet_url.clone(),
        target_dir: target_dir.clone(),
        category: category.clone(),
        status: "submitted".to_string(),
        message: Some(msg.clone()),
        created_at,
    };

    let conn = crate::v2_config::open(app)?;
    ensure_schema(&conn)?;
    conn.execute(
        "INSERT INTO offline_download_tasks(id, info_hash, title, magnet, target_dir, category, status, message, created_at)
         VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9)",
        params![id, info_hash, title, magnet_url, target_dir, category, "submitted", msg, created_at],
    )
    .map_err(|e| format!("记录离线任务失败：{e}"))?;

    record_offlined_signature_in_cache(&info_hash, &magnet_url);

    Ok(task)
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct OfflinedSignatures {
    pub hashes: Vec<String>,
    pub urls: Vec<String>,
    pub cloud_synced_at: i64,
}

fn offlined_cloud_cache() -> &'static std::sync::Mutex<(i64, Vec<String>, Vec<String>)> {
    static CELL: std::sync::OnceLock<std::sync::Mutex<(i64, Vec<String>, Vec<String>)>> = std::sync::OnceLock::new();
    CELL.get_or_init(|| std::sync::Mutex::new((0, Vec::new(), Vec::new())))
}

fn record_offlined_signature_in_cache(info_hash: &str, url: &str) {
    if let Ok(mut guard) = offlined_cloud_cache().lock() {
        let h = info_hash.trim().to_ascii_lowercase();
        if !h.is_empty() && !guard.1.contains(&h) {
            guard.1.push(h);
        }
        let u = url.trim().to_ascii_lowercase();
        if !u.is_empty() && !guard.2.contains(&u) {
            guard.2.push(u);
        }
    }
}

pub fn list_offlined_signatures(app: &AppHandle) -> Result<OfflinedSignatures, String> {
    let conn = crate::v2_config::open(app)?;
    ensure_schema(&conn)?;
    let mut hash_set: std::collections::BTreeSet<String> = std::collections::BTreeSet::new();
    let mut url_set: std::collections::BTreeSet<String> = std::collections::BTreeSet::new();

    if let Ok(mut stmt) = conn.prepare(
        "SELECT info_hash, magnet FROM offline_download_tasks ORDER BY created_at DESC LIMIT 5000",
    ) {
        if let Ok(rows) = stmt.query_map([], |r| Ok((r.get::<_, String>(0)?, r.get::<_, String>(1)?))) {
            for row in rows.flatten() {
                let h = row.0.trim().to_ascii_lowercase();
                if !h.is_empty() {
                    hash_set.insert(h);
                }
                let u = row.1.trim().to_ascii_lowercase();
                if !u.is_empty() {
                    let extracted = extract_btih(&u);
                    if !extracted.is_empty() {
                        hash_set.insert(extracted);
                    }
                    url_set.insert(u);
                }
            }
        }
    }

    let now = now_ts();
    let (cached_ts, cached_hashes, cached_urls) = offlined_cloud_cache()
        .lock()
        .map(|g| g.clone())
        .unwrap_or((0, Vec::new(), Vec::new()));

    let cloud_synced_at = if now - cached_ts < 90 && cached_ts > 0 {
        for h in cached_hashes {
            hash_set.insert(h);
        }
        for u in cached_urls {
            url_set.insert(u);
        }
        cached_ts
    } else {
        let cfg = get_offline_download_config(app).ok();
        let creds = resolve_cd2_grpc_credentials(&conn).ok();
        if let (Some(cfg), Some((origin, user, pass))) = (cfg, creds) {
            let inbox_path = cfg.inbox_path.clone();
            let fetched: Result<(Vec<String>, Vec<String>), String> = crate::rt::block_on(async move {
                let client = reqwest::Client::builder()
                    .timeout(Duration::from_secs(12))
                    .connect_timeout(Duration::from_secs(5))
                    .build()
                    .map_err(|e| e.to_string())?;
                let token = cd2_login(&client, &origin, &user, &pass).await?;
                let (cloud_name, cloud_acct) = cd2_detect_cloud_account(&client, &origin, &token, &inbox_path).await?;
                let mut c_hashes = Vec::new();
                let mut c_urls = Vec::new();
                for page_num in 1..=3u64 {
                    let mut l_payload = Vec::new();
                    encode_string_field(1, &cloud_name, &mut l_payload);
                    encode_string_field(2, &cloud_acct, &mut l_payload);
                    pb_int(3, page_num, &mut l_payload);
                    let l_res = cd2_grpc_call(&client, &origin, "ListAllOfflineFiles", &l_payload, Some(&token)).await?;
                    if l_res.grpc_status != 0 {
                        break;
                    }
                    let mut page_count = 1u64;
                    for (fn_num, val) in parse_pb_fields(&l_res.message) {
                        match (fn_num, val) {
                            (3, PbVal::Varint(v)) => page_count = v.max(1),
                            (6, PbVal::Bytes(entry_bytes)) => {
                                let mut url = String::new();
                                let mut ih = String::new();
                                for (efn, eval) in parse_pb_fields(entry_bytes) {
                                    match (efn, eval) {
                                        (3, PbVal::Bytes(b)) => url = String::from_utf8_lossy(b).to_string(),
                                        (5, PbVal::Bytes(b)) => ih = String::from_utf8_lossy(b).to_string(),
                                        _ => {}
                                    }
                                }
                                let hl = ih.trim().to_ascii_lowercase();
                                if !hl.is_empty() {
                                    c_hashes.push(hl);
                                }
                                let ul = url.trim().to_ascii_lowercase();
                                if !ul.is_empty() {
                                    let ex = extract_btih(&ul);
                                    if !ex.is_empty() {
                                        c_hashes.push(ex);
                                    }
                                    c_urls.push(ul);
                                }
                            }
                            _ => {}
                        }
                    }
                    if page_num >= page_count {
                        break;
                    }
                }
                Ok((c_hashes, c_urls))
            });
            match fetched {
                Ok((c_hashes, c_urls)) => {
                    for h in &c_hashes {
                        hash_set.insert(h.clone());
                    }
                    for u in &c_urls {
                        url_set.insert(u.clone());
                    }
                    if let Ok(mut guard) = offlined_cloud_cache().lock() {
                        *guard = (now, c_hashes, c_urls);
                    }
                    now
                }
                Err(_) => {
                    for h in cached_hashes {
                        hash_set.insert(h);
                    }
                    for u in cached_urls {
                        url_set.insert(u);
                    }
                    cached_ts
                }
            }
        } else {
            cached_ts
        }
    };

    Ok(OfflinedSignatures {
        hashes: hash_set.into_iter().collect(),
        urls: url_set.into_iter().collect(),
        cloud_synced_at,
    })
}

pub fn list_offline_download_tasks(app: &AppHandle, limit: i64) -> Result<Vec<OfflineDownloadTask>, String> {
    let conn = crate::v2_config::open(app)?;
    ensure_schema(&conn)?;
    let lim = limit.clamp(1, 100);
    let mut stmt = conn
        .prepare(
            "SELECT id, info_hash, title, magnet, target_dir, category, status, message, created_at
             FROM offline_download_tasks
             ORDER BY created_at DESC
             LIMIT ?1",
        )
        .map_err(|e| e.to_string())?;
    let rows = stmt
        .query_map(params![lim], |r| {
            Ok(OfflineDownloadTask {
                id: r.get(0)?,
                info_hash: r.get(1)?,
                title: r.get(2)?,
                magnet: r.get(3)?,
                target_dir: r.get(4)?,
                category: r.get(5)?,
                status: r.get(6)?,
                message: r.get(7)?,
                created_at: r.get(8)?,
            })
        })
        .map_err(|e| e.to_string())?;
    let mut out = Vec::new();
    for r in rows.flatten() {
        out.push(r);
    }
    Ok(out)
}

pub fn delete_offline_download_task(app: &AppHandle, id: &str) -> Result<(), String> {
    let conn = crate::v2_config::open(app)?;
    ensure_schema(&conn)?;
    conn.execute("DELETE FROM offline_download_tasks WHERE id = ?1", params![id])
        .map_err(|e| e.to_string())?;
    Ok(())
}

fn pb_int(field_num: u32, val: u64, out: &mut Vec<u8>) {
    encode_varint((field_num as u64) << 3, out);
    encode_varint(val, out);
}

#[derive(Debug)]
enum PbVal<'a> {
    Varint(u64),
    Bytes(&'a [u8]),
    F64(f64),
    F32(f32),
}

fn parse_pb_fields(buf: &[u8]) -> Vec<(u32, PbVal<'_>)> {
    let mut out = Vec::new();
    let mut i = 0usize;
    while i < buf.len() {
        let Some((tag, next)) = read_varint(buf, i) else { break };
        i = next;
        let field_num = (tag >> 3) as u32;
        let wire_type = tag & 7;
        match wire_type {
            0 => {
                let Some((v, n2)) = read_varint(buf, i) else { break };
                out.push((field_num, PbVal::Varint(v)));
                i = n2;
            }
            2 => {
                let Some((len, n2)) = read_varint(buf, i) else { break };
                i = n2;
                let Some(end) = i.checked_add(len as usize) else { break };
                if end > buf.len() { break; }
                out.push((field_num, PbVal::Bytes(&buf[i..end])));
                i = end;
            }
            1 => {
                if i + 8 > buf.len() { break; }
                let arr: [u8; 8] = buf[i..i + 8].try_into().unwrap();
                out.push((field_num, PbVal::F64(f64::from_le_bytes(arr))));
                i += 8;
            }
            5 => {
                if i + 4 > buf.len() { break; }
                let arr: [u8; 4] = buf[i..i + 4].try_into().unwrap();
                out.push((field_num, PbVal::F32(f32::from_le_bytes(arr))));
                i += 4;
            }
            _ => break,
        }
    }
    out
}

fn format_size_bytes(bytes: u64) -> String {
    if bytes == 0 {
        return "—".to_string();
    }
    const UNITS: [&str; 5] = ["B", "KB", "MB", "GB", "TB"];
    let mut val = bytes as f64;
    let mut idx = 0usize;
    while val >= 1024.0 && idx < UNITS.len() - 1 {
        val /= 1024.0;
        idx += 1;
    }
    if idx == 0 {
        format!("{bytes} B")
    } else {
        format!("{val:.2} {}", UNITS[idx])
    }
}

async fn cd2_detect_cloud_account(
    client: &reqwest::Client,
    origin: &str,
    token: &str,
    preferred_mount: &str,
) -> Result<(String, String), String> {
    let mut payload = Vec::new();
    encode_string_field(1, "/", &mut payload);
    let res = cd2_grpc_call(client, origin, "GetSubFiles", &payload, Some(token)).await?;
    if res.grpc_status != 0 {
        return Err(format!("读取 CloudDrive2 挂载失败：{}", res.grpc_message));
    }
    let want_prefix = preferred_mount
        .trim_start_matches('/')
        .split('/')
        .next()
        .unwrap_or("")
        .to_lowercase();
    let mut first_found: Option<(String, String)> = None;
    for (_, val) in parse_pb_fields(&res.message) {
        if let PbVal::Bytes(entry_bytes) = val {
            let mut mount_name = String::new();
            let mut cloud_name = String::new();
            let mut cloud_acct = String::new();
            for (sfn, sval) in parse_pb_fields(entry_bytes) {
                match (sfn, sval) {
                    (2, PbVal::Bytes(b)) => mount_name = String::from_utf8_lossy(b).to_string(),
                    (9, PbVal::Bytes(api_bytes)) => {
                        for (cfn, cval) in parse_pb_fields(api_bytes) {
                            match (cfn, cval) {
                                (1, PbVal::Bytes(b)) => cloud_name = String::from_utf8_lossy(b).to_string(),
                                (2, PbVal::Bytes(b)) => cloud_acct = String::from_utf8_lossy(b).to_string(),
                                _ => {}
                            }
                        }
                    }
                    _ => {}
                }
            }
            if !cloud_name.is_empty() && !cloud_acct.is_empty() {
                if !want_prefix.is_empty() && mount_name.to_lowercase() == want_prefix {
                    return Ok((cloud_name, cloud_acct));
                }
                if first_found.is_none() {
                    first_found = Some((cloud_name, cloud_acct));
                }
            }
        }
    }
    first_found.ok_or_else(|| "未在 CloudDrive2 中找到已挂载的云盘账号".to_string())
}

pub fn get_offline_cloud_status(app: &AppHandle, page: i32) -> Result<OfflineCloudStatusResponse, String> {
    let cfg = get_offline_download_config(app)?;
    let (origin, user, pass) = {
        let conn = crate::v2_config::open(app)?;
        resolve_cd2_grpc_credentials(&conn)?
    };
    let page_num = page.max(1) as u64;
    let inbox_path = cfg.inbox_path.clone();

    crate::rt::block_on(async move {
        let client = reqwest::Client::builder()
            .timeout(Duration::from_secs(18))
            .connect_timeout(Duration::from_secs(6))
            .build()
            .map_err(|e| format!("初始化 HTTP 客户端失败：{e}"))?;

        let token = cd2_login(&client, &origin, &user, &pass).await?;
        let (cloud_name, cloud_acct) = cd2_detect_cloud_account(&client, &origin, &token, &inbox_path).await?;

        // 1. Quota
        let mut q_payload = Vec::new();
        encode_string_field(1, &cloud_name, &mut q_payload);
        encode_string_field(2, &cloud_acct, &mut q_payload);
        let q_res = cd2_grpc_call(&client, &origin, "GetOfflineQuotaInfo", &q_payload, Some(&token)).await?;
        let mut quota = OfflineQuotaInfo { total: 0, used: 0, left: 0 };
        if q_res.grpc_status == 0 {
            for (fn_num, val) in parse_pb_fields(&q_res.message) {
                if let PbVal::Varint(v) = val {
                    match fn_num {
                        1 => quota.total = v as i64,
                        2 => quota.used = v as i64,
                        3 => quota.left = v as i64,
                        _ => {}
                    }
                }
            }
        }

        // 2. Paginated offline tasks
        let mut l_payload = Vec::new();
        encode_string_field(1, &cloud_name, &mut l_payload);
        encode_string_field(2, &cloud_acct, &mut l_payload);
        pb_int(3, page_num, &mut l_payload);
        let l_res = cd2_grpc_call(&client, &origin, "ListAllOfflineFiles", &l_payload, Some(&token)).await?;
        if l_res.grpc_status != 0 {
            return Err(format!("读取云下载任务失败：{}", l_res.grpc_message));
        }

        let mut resp_page = page_num as i32;
        let mut page_size = 30i32;
        let mut page_count = 1i32;
        let mut total_count = 0i64;
        let mut items = Vec::new();

        for (fn_num, val) in parse_pb_fields(&l_res.message) {
            match (fn_num, val) {
                (1, PbVal::Varint(v)) => resp_page = v as i32,
                (2, PbVal::Varint(v)) => page_size = v as i32,
                (3, PbVal::Varint(v)) => page_count = v as i32,
                (4, PbVal::Varint(v)) => total_count = v as i64,
                (6, PbVal::Bytes(entry_bytes)) => {
                    let mut name = String::new();
                    let mut size_bytes = 0u64;
                    let mut url = String::new();
                    let mut status = 0i32;
                    let mut info_hash = String::new();
                    let mut file_id = String::new();
                    let mut add_time = 0i64;
                    let mut percent_done = 0.0f64;

                    for (efn, eval) in parse_pb_fields(entry_bytes) {
                        match (efn, eval) {
                            (1, PbVal::Bytes(b)) => name = String::from_utf8_lossy(b).to_string(),
                            (2, PbVal::Varint(v)) => size_bytes = v,
                            (3, PbVal::Bytes(b)) => url = String::from_utf8_lossy(b).to_string(),
                            (4, PbVal::Varint(v)) => status = v as i32,
                            (5, PbVal::Bytes(b)) => info_hash = String::from_utf8_lossy(b).to_string(),
                            (6, PbVal::Bytes(b)) => file_id = String::from_utf8_lossy(b).to_string(),
                            (7, PbVal::Varint(v)) => add_time = v as i64,
                            (9, PbVal::F64(f)) => percent_done = f,
                            (9, PbVal::F32(f)) => percent_done = f as f64,
                            _ => {}
                        }
                    }
                    let status_category = match status {
                        2 => "completed",
                        0 | 1 => "downloading",
                        _ => "failed",
                    }
                    .to_string();
                    items.push(CloudOfflineFile {
                        name: if name.is_empty() { info_hash.clone() } else { name },
                        size_bytes,
                        size_text: format_size_bytes(size_bytes),
                        url,
                        status,
                        status_category,
                        info_hash,
                        file_id,
                        add_time,
                        percent_done: percent_done.clamp(0.0, 100.0),
                    });
                }
                _ => {}
            }
        }

        Ok(OfflineCloudStatusResponse {
            cloud_name,
            quota,
            page: resp_page,
            page_size,
            page_count,
            total_count,
            items,
        })
    })
}

pub fn submit_offline_magnets_batch(
    app: &AppHandle,
    urls_text: &str,
    target_dir: Option<&str>,
    category: Option<String>,
) -> Result<BatchOfflineSubmitResponse, String> {
    let cfg = get_offline_download_config(app)?;
    let category = category.as_deref().map(str::trim).filter(|s| !s.is_empty()).unwrap_or("auto");
    let clean_target = offline_submit_target(&cfg.inbox_path, target_dir, category);

    let mut lines: Vec<String> = Vec::new();
    let mut seen = std::collections::HashSet::new();
    for raw_line in urls_text.lines() {
        let s = raw_line.trim();
        if s.is_empty() {
            continue;
        }
        if seen.insert(s.to_ascii_lowercase()) {
            lines.push(s.to_string());
        }
    }
    if lines.is_empty() {
        return Err("请至少粘贴一条磁力链接或资源地址".to_string());
    }
    if lines.len() > 20 {
        return Err("为防止触发 115 风控，单次批量提交上限为 20 条链接".to_string());
    }

    let mut results = Vec::new();
    let mut succeeded = 0usize;
    let mut failed = 0usize;

    for (idx, line) in lines.iter().enumerate() {
        if idx > 0 {
            // Anti-risk serial pacing: 550ms between each submission
            std::thread::sleep(Duration::from_millis(550));
        }
        match submit_offline_magnet(
            app,
            SubmitOfflineMagnetRequest {
                magnet: line.clone(),
                title: None,
                target_dir: Some(clean_target.clone()),
                category: Some(category.to_string()),
            },
        ) {
            Ok(task) => {
                succeeded += 1;
                results.push(BatchOfflineSubmitItemResult {
                    input: line.clone(),
                    ok: true,
                    message: task.message.unwrap_or_else(|| "已提交".to_string()),
                });
            }
            Err(err) => {
                failed += 1;
                let rate_limited = err.contains("频繁") || err.contains("风控") || err.contains("验证") || err.contains("429");
                results.push(BatchOfflineSubmitItemResult {
                    input: line.clone(),
                    ok: false,
                    message: err,
                });
                if rate_limited {
                    // Circuit breaker: stop immediately on rate limit
                    break;
                }
            }
        }
    }

    Ok(BatchOfflineSubmitResponse {
        total: lines.len(),
        succeeded,
        failed,
        target_dir: clean_target,
        results,
    })
}

// --- Inbox Scan, Safe Serial Clean (_Trash) & Archive ---

#[derive(Debug, Clone, Serialize, Deserialize)]
struct Cd2Entry {
    name: String,
    full_path: String,
    size_bytes: u64,
    is_dir: bool,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
struct CollectedTopEntry {
    entry: Cd2Entry,
    #[serde(default)]
    preset_category: Option<String>,
    all_files: Vec<Cd2Entry>,
    ad_dirs: Vec<Cd2Entry>,
    non_ad_dirs: Vec<Cd2Entry>,
    dir_children: std::collections::HashMap<String, Vec<Cd2Entry>>,
}

async fn cd2_list_sub_files(
    client: &reqwest::Client,
    origin: &str,
    token: &str,
    dir_path: &str,
) -> Result<Vec<Cd2Entry>, String> {
    let mut payload = Vec::new();
    encode_string_field(1, dir_path, &mut payload);
    let res = cd2_grpc_call(client, origin, "GetSubFiles", &payload, Some(token)).await?;
    if res.grpc_status != 0 {
        return Err(format!("读取目录 {dir_path} 失败：{}", res.grpc_message));
    }
    let mut out = Vec::new();
    for (_, val) in parse_pb_fields(&res.message) {
        if let PbVal::Bytes(entry_bytes) = val {
            let mut name = String::new();
            let mut full_path = String::new();
            let mut size_bytes = 0u64;
            let mut file_type = 0u64;
            let mut is_dir_flag = false;
            for (efn, eval) in parse_pb_fields(entry_bytes) {
                match (efn, eval) {
                    (2, PbVal::Bytes(b)) => name = String::from_utf8_lossy(b).to_string(),
                    (3, PbVal::Bytes(b)) => full_path = String::from_utf8_lossy(b).to_string(),
                    (4, PbVal::Varint(v)) => size_bytes = v,
                    (5, PbVal::Varint(v)) => file_type = v,
                    (30, PbVal::Varint(v)) => is_dir_flag = v != 0,
                    _ => {}
                }
            }
            if !name.is_empty() && !full_path.is_empty() {
                out.push(Cd2Entry {
                    name,
                    full_path,
                    size_bytes,
                    is_dir: is_dir_flag || file_type == 0,
                });
            }
        }
    }
    Ok(out)
}

fn file_ext_lower(name: &str) -> String {
    name.rsplit('.').next().unwrap_or("").to_ascii_lowercase()
}

fn is_video_ext(ext: &str) -> bool {
    matches!(ext, "mp4" | "mkv" | "avi" | "wmv" | "mov" | "ts" | "m4v" | "flv" | "rmvb" | "webm")
}

fn is_image_ext(ext: &str) -> bool {
    matches!(ext, "jpg" | "jpeg" | "png" | "webp" | "gif" | "avif" | "bmp")
}

fn is_archive_ext(ext: &str) -> bool {
    matches!(ext, "zip" | "cbz" | "rar" | "cbr" | "7z")
}

fn looks_like_multipart_video(name: &str) -> bool {
    let lower = name.to_ascii_lowercase();
    if lower.contains("part")
        || lower.contains("cd1")
        || lower.contains("cd2")
        || lower.contains("cd3")
        || lower.contains("ep")
        || lower.contains("v(")
        || lower.contains(" (1)")
        || lower.contains(" (2)")
        || lower.contains(" (3)")
        || lower.contains(" (4)")
        || lower.contains("(1).")
        || lower.contains("(2).")
        || lower.contains("(3).")
        || lower.contains("(4).")
    {
        return true;
    }
    false
}

fn is_ad_dir_name(dir_name: &str) -> bool {
    let trimmed = dir_name.trim();
    let lower = trimmed.to_ascii_lowercase();
    const EXACT_AD_DIRS: &[&str] = &[
        "2048", "1024", "98t", "t66y", "sis001", "sehuatang", "ads", "ad",
    ];
    if EXACT_AD_DIRS.iter().any(|k| lower == *k) {
        return true;
    }
    const AD_DIR_KEYWORDS: &[&str] = &[
        "约炮", "約炮", "同城上门", "同城上門", "同城约", "同城約", "同城交友",
        "全国可飞", "全國可飛", "品茶", "广告", "廣告", "宣传", "宣傳",
        "防走失", "最新地址", "永久地址", "备用地址", "備用地址", "发布器", "發布器",
        "2048社区", "2048社區", "2048核", "2048地址", "1024社区", "1024社區",
        "色花堂", "98堂", "杏吧", "核工厂", "核工廠", "草榴",
        "美女直播", "美女主播", "推广", "推廣", "二维码", "二維碼",
        "扫码", "掃碼", "地址发布", "地址發布",
    ];
    AD_DIR_KEYWORDS.iter().any(|k| lower.contains(k))
}

fn normalize_similarity_token(raw: &str) -> String {
    let mut s = raw.to_ascii_lowercase();
    // Strip trailing part/volume counters like (2V), (3P), (1), [2V]
    for (open, close) in [('(', ')'), ('[', ']'), ('（', '）'), ('【', '】')] {
        loop {
            let trimmed = s.trim_end();
            if trimmed.ends_with(close) {
                if let Some(idx) = trimmed.rfind(open) {
                    let inner = trimmed[idx + open.len_utf8()..trimmed.len() - close.len_utf8()].trim();
                    let is_count_tag = inner.len() <= 6
                        && inner.chars().all(|c| c.is_ascii_alphanumeric() || c == '+' || c == ' ');
                    if is_count_tag {
                        s = trimmed[..idx].to_string();
                        continue;
                    }
                }
            }
            break;
        }
    }
    s.chars()
        .filter(|c| c.is_ascii_alphanumeric() || ('\u{4e00}'..='\u{9fff}').contains(c))
        .collect()
}

/// Returns true if `sub_name` is a redundant wrapper folder of `parent_name`
/// (e.g. `推特裸舞小美女【yum707玉米】8月VIP裸舞福利-3❤️最受不了乳摇了(2V)` inside `推特裸舞小美女【yum707玉米】8月VIP裸舞福利-3 最受不了乳摇了`).
fn is_redundant_same_named_subdir(parent_name: &str, sub_name: &str) -> bool {
    let a = normalize_similarity_token(&strip_site_watermarks(parent_name, false));
    let b = normalize_similarity_token(&strip_site_watermarks(sub_name, false));
    if a.chars().count() < 6 || b.chars().count() < 6 {
        return false;
    }
    if a == b || a.contains(&b) || b.contains(&a) {
        return true;
    }
    // Check shared prefix ratio (>= 70% of shorter normalized string)
    let min_len = a.chars().count().min(b.chars().count());
    let shared_prefix = a
        .chars()
        .zip(b.chars())
        .take_while(|(ca, cb)| ca == cb)
        .count();
    shared_prefix * 10 >= min_len * 7
}

fn stem_overlaps_folder(stem: &str, folder_core: &str) -> bool {
    let s = normalize_similarity_token(stem);
    let f = normalize_similarity_token(folder_core);
    if s.chars().count() < 4 || f.chars().count() < 4 {
        return false;
    }
    if s.contains(&f) || f.contains(&s) {
        return true;
    }
    let min_len = s.chars().count().min(f.chars().count());
    let shared_prefix = s
        .chars()
        .zip(f.chars())
        .take_while(|(ca, cb)| ca == cb)
        .count();
    shared_prefix >= 6 && shared_prefix * 2 >= min_len
}

fn extract_explicit_jav_number(raw: &str) -> Option<String> {
    let stripped = strip_site_watermarks(raw, false);
    let lower = stripped.to_ascii_lowercase();
    const NON_JAV_KEYWORDS: &[&str] = &[
        "推特", "twitter", "onlyfans", "fansly", "patreon", "网红", "網紅", "博主", "福利姬",
        "定制", "私拍", "裸舞", "微密", "秀人", "写真", "寫真", "套图", "套圖", "合集", "同人", "汉化", "漢化",
        "漫画", "漫畫", "图集", "圖集",
    ];
    if NON_JAV_KEYWORDS.iter().any(|k| lower.contains(k)) {
        return None;
    }
    let num = crate::jav_scraper::extract_jav_number(&stripped)?;
    // Require the explicit hyphenated code to actually appear in the source name
    // (prevents creator IDs like "yum707" from being misread as "YUM-707").
    if stripped.to_ascii_uppercase().contains(&num) {
        Some(num)
    } else {
        None
    }
}

fn split_stem_ext(raw: &str) -> (String, Option<String>) {
    match raw.rsplit_once('.') {
        Some((st, ex)) if !ex.is_empty() && ex.len() <= 6 && ex.chars().all(|c| c.is_ascii_alphanumeric()) => {
            (st.to_string(), Some(ex.to_string()))
        }
        _ => (raw.to_string(), None),
    }
}

fn has_embedded_domain_token(text: &str) -> bool {
    let l = text.to_ascii_lowercase();
    const TLDS: &[&str] = &[
        ".com", ".net", ".org", ".la", ".cc", ".me", ".xyz", ".top", ".vip", ".tv", ".club", ".info", ".pro", ".io", ".cn",
    ];
    if l.contains("www.") || l.contains("http://") || l.contains("https://") {
        return true;
    }
    for tld in TLDS {
        let mut rest = l.as_str();
        while let Some(idx) = rest.find(tld) {
            let before = &rest[..idx];
            let after = &rest[idx + tld.len()..];
            let has_host_char = before
                .chars()
                .next_back()
                .map(|c| c.is_ascii_alphanumeric() || c == '-')
                .unwrap_or(false);
            let boundary_after = after
                .chars()
                .next()
                .map(|c| !c.is_ascii_alphanumeric())
                .unwrap_or(true);
            if has_host_char && boundary_after {
                return true;
            }
            rest = &rest[idx + tld.len()..];
        }
    }
    false
}

fn junk_reason_for_file(
    name: &str,
    full_path: &str,
    root_path: &str,
    size_bytes: u64,
    jav_code: Option<&str>,
    folder_has_jav_movies: bool,
    has_large_movie: bool,
    max_video_bytes: u64,
    has_any_real_video: bool,
    folder_core_name: &str,
    is_cross_folder_dup: bool,
) -> Option<&'static str> {
    let lower = name.to_ascii_lowercase();
    let compact: String = lower.chars().filter(|c| !c.is_whitespace()).collect();
    let (stem_raw, ext_opt) = split_stem_ext(name);
    let ext = ext_opt.as_deref().unwrap_or("").to_ascii_lowercase();

    if matches!(
        ext.as_str(),
        "txt" | "url" | "html" | "htm" | "mht" | "lnk" | "nfo" | "apk" | "exe" | "bat" | "chm" | "torrent"
    ) || lower == ".ds_store"
        || lower == "thumbs.db"
    {
        return Some("广告/说明文档");
    }

    // Check if file is nested inside an obvious ad subdirectory (e.g. "全国各地约炮 同城上门做爱/" or "2048/")
    if let Some(rel) = full_path.strip_prefix(root_path).map(|s| s.trim_start_matches('/')) {
        if let Some((parent_rel, _)) = rel.rsplit_once('/') {
            if parent_rel.split('/').any(is_ad_dir_name) {
                return Some("广告目录内文件");
            }
        }
    }

    const AD_KEYWORDS: &[&str] = &[
        "扫码", "掃碼", "扫描访问", "掃描訪問", "二维码", "二維碼", "qr码", "qr碼", "2048qr",
        "约炮", "約炮", "品茶", "同城上门", "同城上門", "同城约", "同城約", "同城交友", "同城一", "yq交友",
        "全国可飞", "全國可飛", "网址", "網址", "宣传", "宣傳", "广告", "廣告",
        "发布器", "發布器", "地址发布", "地址發布", "发布页", "發布頁",
        "最新地址", "最新位址", "永久地址", "备用地址", "備用地址", "防走失", "防屏蔽", "免责", "免責",
        "点关注", "點關注", "不迷路", "杏吧", "工口mh",
        "最新情报", "最新情報", "决胜负", "決勝負", "苍老师", "蒼老師", "强力推荐", "強力推薦", "三上悠亚", "三上悠亞",
        "18禁手游", "18禁手遊", "免费18禁", "免費18禁", "h手游", "h手遊",
        "成人色情", "色情游戏", "色情遊戲", "成人游戏", "成人遊戲", "18禁游戏", "18禁遊戲",
        "核工厂", "核工廠", "色中色", "痴汉俱乐部", "痴漢俱樂部", "公仔箱",
        "草榴", "t66y", "1024社区", "1024社區", "2048社区", "2048社區", "2048地址", "sehuatang", "色花堂", "98堂",
        "uu直播", "美少女直播", "美女直播", "美女主播", "妹妹直播", "指挥表演", "指揮表演",
        "真人直播", "裸体直播", "裸體直播", "色播", "黄播", "黃播", "约妹", "約妹",
        "美女聊天", "线上美女", "線上美女", "台妹子", "花式表演", "聚合全网", "聚合全網",
        "信誉保证", "信譽保證", "20年信誉", "20年信譽", "服务全球", "服務全球", "等你来选", "等你來選",
        "激情随时看", "激情隨時看", "点击进入", "點擊進入", "有惊喜", "有驚喜",
        "点击访问", "點擊訪問", "免费看", "免費看", "一手资源", "一手資源", "每日更新", "最新最快",
        "ai脱衣", "ai脫衣", "一键脱衣", "一鍵脫衣", "ai换脸", "ai換臉", "视频换脸", "視頻換臉",
        "脱光衣服", "脫光衣服", "ai创作网站", "脱光心仪", "黃果短劇", "黄果短剧", "每日更新万部",
        "91porn", "a8uu.com", "a8nn.com", "xuu92", "98t.la", "sis001",
        "澳门", "澳門", "威尼斯人", "新葡京", "赌场", "賭場", "在线荷官", "在線荷官", "荷官", "博彩", "棋牌", "娱乐城", "娛樂城",
        "福利机置", "体育电竞", "體育電競",
        "裸聊", "一夜情", "加qq", "加微信", "微信号", "微信號", "电报群", "電報群", "飞机群", "飛機群",
        "精品资源免费下载", "免费下载", "免費下載", "资源免费", "資源免費",
    ];
    if name.contains("★★★") || AD_KEYWORDS.iter().any(|k| lower.contains(k) || compact.contains(k)) {
        return Some("疑似广告文件");
    }

    let stripped_file = strip_site_watermarks(name, true);
    let (stripped_stem, _) = split_stem_ext(&stripped_file);
    let matches_folder = stem_overlaps_folder(&stripped_stem, folder_core_name)
        || stem_overlaps_folder(&stem_raw, folder_core_name);

    // Embedded domain inside filename (e.g. "xxx suu37.com.mp4", "xxx auu32.com.gif") after removing legitimate leading site prefix
    if !matches_folder && has_embedded_domain_token(&stripped_stem) {
        let is_small_media = (is_video_ext(&ext) && size_bytes < 47_185_920)
            || ext == "gif"
            || (is_image_ext(&ext) && size_bytes < 5_242_880)
            || (is_archive_ext(&ext) && size_bytes < 10_485_760);
        if is_small_media {
            return Some("含推广域名的广告文件");
        }
    }

    // Small leading-domain promo files bundled inside real video folders (e.g. "22HY.CC成人色情遊戲.mp4")
    if has_any_real_video
        && !matches_folder
        && extract_explicit_jav_number(name).is_none()
        && has_embedded_domain_token(&stem_raw)
    {
        let is_small_media = (is_video_ext(&ext) && size_bytes < 47_185_920)
            || ext == "gif"
            || (is_image_ext(&ext) && size_bytes < 5_242_880)
            || (is_archive_ext(&ext) && size_bytes < 10_485_760);
        if is_small_media {
            return Some("含推广域名的广告文件");
        }
    }

    // Small launcher / ad archives bundled inside video folders (e.g. _1024社区发布器 10.1版.zip, 2048地址发布器PC版.rar)
    if has_any_real_video && is_archive_ext(&ext) && size_bytes > 0 && size_bytes < 5_242_880 && !matches_folder {
        const ARCHIVE_AD_TOKENS: &[&str] = &[
            "发布", "發布", "地址", "社区", "社區", "pc版", "手机版", "手機版", "安卓", "1024", "2048", "app", "说明", "說明", "防走失", "网址", "網址",
        ];
        if ARCHIVE_AD_TOKENS.iter().any(|k| lower.contains(k)) {
            return Some("推广发布器压缩包");
        }
    }

    // Promo .gif banners inside video folders
    if has_any_real_video && ext == "gif" && size_bytes > 0 && size_bytes < 10_485_760 && !matches_folder {
        return Some("疑似推广动图广告");
    }

    // Cross-folder identical boilerplate spam across multiple inbox folders
    if is_cross_folder_dup
        && size_bytes > 0
        && size_bytes < 47_185_920
        && !looks_like_multipart_video(name)
        && !matches_folder
    {
        return Some("多目录重复推广文件");
    }

    // Unrelated intro/promo clips inside single-JAV or multi-JAV movie folders
    let file_has_jav_code = extract_explicit_jav_number(name).is_some();
    let matches_folder_code = jav_code
        .map(|code| name.to_ascii_uppercase().contains(code))
        .unwrap_or(false);
    if (jav_code.is_some() || folder_has_jav_movies)
        && has_large_movie
        && is_video_ext(&ext)
        && size_bytes > 0
        && !looks_like_multipart_video(name)
        && !matches_folder
        && !matches_folder_code
        && !file_has_jav_code
        && (size_bytes < 26_214_400
            || (size_bytes < 125_829_120 && size_bytes.saturating_mul(8) <= max_video_bytes))
    {
        return Some("疑似片头广告切片");
    }

    None
}

const DOMAIN_TLDS: &[&str] = &[
    ".info", ".club", ".com", ".net", ".org", ".xyz", ".top", ".vip", ".pro", ".la", ".cc", ".me", ".tv", ".io", ".cn",
];

fn looks_like_site_token(inner: &str) -> bool {
    let l = inner.to_ascii_lowercase();
    l.contains("www.") || l.contains("http") || DOMAIN_TLDS.iter().any(|t| l.contains(t))
}

/// Strictly match a hostname token whose suffix IS a domain TLD (never matches `.me` inside `4k2.meblk`).
fn is_domain_tld_suffix(candidate: &str) -> bool {
    let l = candidate.trim().to_ascii_lowercase();
    if l.starts_with("www.") || l.starts_with("http://") || l.starts_with("https://") {
        return DOMAIN_TLDS.iter().any(|t| l.contains(t));
    }
    for tld in DOMAIN_TLDS {
        if let Some(host) = l.strip_suffix(tld) {
            if host.len() >= 2
                && host.chars().all(|c| c.is_ascii_alphanumeric() || c == '-' || c == '.')
                && host.chars().any(|c| c.is_ascii_alphanumeric())
            {
                return true;
            }
        }
    }
    false
}

/// Strip a glued leading domain such as `4k2.meblk-673` -> `blk-673` or `4k2.me-blk-673` -> `blk-673`
/// without letting the delimiter scan eat past `.me`.
fn strip_glued_leading_domain(s: &str) -> Option<String> {
    let l = s.to_ascii_lowercase();
    let after_www = l.strip_prefix("www.").unwrap_or(&l);
    let offset_base = if l.starts_with("www.") { 4usize } else { 0usize };
    let dot_rel = after_www.find('.')?;
    if dot_rel < 2 || dot_rel > 24 {
        return None;
    }
    let host_part = &after_www[..dot_rel];
    if !host_part.chars().all(|c| c.is_ascii_alphanumeric() || c == '-') {
        return None;
    }
    let after_dot_offset = offset_base + dot_rel;
    let rest_lower = &l[after_dot_offset..];
    for tld in DOMAIN_TLDS {
        if rest_lower.starts_with(tld) {
            let tld_end = after_dot_offset + tld.len();
            if tld_end >= s.len() {
                return None;
            }
            let tail = &s[tld_end..];
            let next_ch = tail.chars().next()?;
            let is_sep = matches!(next_ch, '@' | '-' | '_' | '+' | ' ' | '.' | '[' | '【' | '(');
            let host_has_digit_or_www = offset_base > 0 || host_part.chars().any(|c| c.is_ascii_digit());
            let starts_cjk_or_non_ascii = !next_ch.is_ascii();
            let starts_jav = crate::jav_scraper::extract_jav_number(tail)
                .map(|n| tail.to_ascii_uppercase().starts_with(&n))
                .unwrap_or(false);
            if is_sep || (host_has_digit_or_www && (starts_jav || starts_cjk_or_non_ascii)) {
                let cleaned = tail
                    .trim_start_matches(|c: char| matches!(c, '@' | '-' | '_' | '+' | ' '))
                    .to_string();
                if !cleaned.is_empty() {
                    return Some(cleaned);
                }
            }
            break;
        }
    }
    None
}

fn strip_site_watermarks(raw: &str, is_file: bool) -> String {
    let (stem_orig, ext_opt) = if is_file {
        split_stem_ext(raw)
    } else {
        (raw.to_string(), None)
    };

    let mut s = stem_orig.trim().to_string();

    // 1. Strip bracketed site watermarks anywhere first: 【mitaocang.com】, [www.98T.la], (xxx.com)
    // Running this before leading domain stripping ensures "【98t.la】www.demo.com_title"
    // and "2048.vip-【98t.la】www.demo.com_title" strip both bracketed and unbracketed domains cleanly.
    for (open, close) in [('【', '】'), ('[', ']'), ('(', ')')] {
        let mut out = String::new();
        let mut rest = s.as_str();
        while let Some(o_idx) = rest.find(open) {
            out.push_str(&rest[..o_idx]);
            let after_open = &rest[o_idx + open.len_utf8()..];
            if let Some(c_idx) = after_open.find(close) {
                let inside = &after_open[..c_idx];
                if !looks_like_site_token(inside) {
                    out.push(open);
                    out.push_str(inside);
                    out.push(close);
                }
                rest = &after_open[c_idx + close.len_utf8()..];
            } else {
                out.push(open);
                rest = after_open;
                break;
            }
        }
        out.push_str(rest);
        s = out;
    }
    s = s
        .trim_start_matches(|c: char| c.is_whitespace() || matches!(c, '-' | '_' | '@' | '+'))
        .to_string();

    // 2. Strip leading glued/delimited domain prefixes separated by '@', '-', '_', '+', or whitespace
    // e.g. "2048.vip-推特..." -> "推特...", "hhd800.com@ABP-123" -> "ABP-123", "4k2.meblk-673" -> "blk-673"
    loop {
        if let Some(glued_stripped) = strip_glued_leading_domain(&s) {
            s = glued_stripped;
            continue;
        }
        let mut stripped_prefix = false;
        let bytes = s.as_bytes();
        let mut sep_pos: Option<(usize, usize)> = None;
        for (idx, ch) in s.char_indices() {
            if idx > 36 {
                break;
            }
            if matches!(ch, '@' | '-' | '_' | '+' | ' ') {
                let candidate = &s[..idx];
                if is_domain_tld_suffix(candidate) {
                    let mut end = idx + ch.len_utf8();
                    while end < bytes.len() && matches!(bytes[end] as char, ' ' | '-' | '_' | '@' | '+') {
                        end += 1;
                    }
                    if end < s.len() {
                        sep_pos = Some((idx, end));
                    }
                }
                break;
            }
        }
        if let Some((_, after)) = sep_pos {
            let remainder = s[after..].trim().to_string();
            if !remainder.is_empty() {
                s = remainder;
                stripped_prefix = true;
            }
        }
        if !stripped_prefix {
            break;
        }
    }

    // 3. Clean stray leading/trailing punctuation and collapse double spaces
    let cleaned = s
        .trim_matches(|c: char| c == '$' || c == '-' || c == '_' || c.is_whitespace())
        .split_whitespace()
        .collect::<Vec<_>>()
        .join(" ");

    let final_stem = if cleaned.is_empty() { stem_orig } else { cleaned };
    match ext_opt {
        Some(ext) => format!("{final_stem}.{ext}"),
        None => final_stem,
    }
}

static INBOX_SCAN_RUNNING: AtomicBool = AtomicBool::new(false);
static INBOX_CLEAN_WORKER_RUNNING: AtomicBool = AtomicBool::new(false);
static INBOX_BOOT_RECOVERED: AtomicBool = AtomicBool::new(false);

fn inbox_scan_progress_cell() -> &'static Mutex<InboxScanProgress> {
    static CELL: OnceLock<Mutex<InboxScanProgress>> = OnceLock::new();
    CELL.get_or_init(|| Mutex::new(InboxScanProgress::default()))
}

fn ensure_organize_schema(conn: &Connection) -> Result<(), String> {
    conn.execute_batch(
        "CREATE TABLE IF NOT EXISTS inbox_scan_snapshot (
            id TEXT PRIMARY KEY,
            inbox_path TEXT NOT NULL,
            raw_tree_json TEXT NOT NULL,
            plan_json TEXT NOT NULL,
            scanned_at INTEGER NOT NULL,
            updated_at INTEGER NOT NULL
        );
        CREATE TABLE IF NOT EXISTS inbox_clean_jobs (
            id TEXT PRIMARY KEY,
            batch_id TEXT NOT NULL,
            item_path TEXT NOT NULL,
            item_name TEXT NOT NULL,
            request_json TEXT NOT NULL,
            status TEXT NOT NULL,
            stage TEXT NOT NULL DEFAULT '',
            progress_done INTEGER NOT NULL DEFAULT 0,
            progress_total INTEGER NOT NULL DEFAULT 0,
            moved_trash_count INTEGER NOT NULL DEFAULT 0,
            renamed_files_count INTEGER NOT NULL DEFAULT 0,
            new_path TEXT NOT NULL DEFAULT '',
            message TEXT NOT NULL DEFAULT '',
            error TEXT NOT NULL DEFAULT '',
            created_at INTEGER NOT NULL,
            updated_at INTEGER NOT NULL
        );
        CREATE INDEX IF NOT EXISTS idx_inbox_clean_jobs_status_created
            ON inbox_clean_jobs(status, created_at ASC);",
    )
    .map_err(|e| format!("初始化收件箱后台整理表失败：{e}"))
}

fn recover_stale_clean_jobs_once(app: &AppHandle) {
    if INBOX_BOOT_RECOVERED.swap(true, Ordering::SeqCst) {
        return;
    }
    let has_queued = {
        let Ok(conn) = crate::v2_config::open(app) else { return };
        if ensure_organize_schema(&conn).is_err() {
            return;
        }
        let now = now_ts();
        let _ = conn.execute(
            "UPDATE inbox_clean_jobs
             SET status = 'failed',
                 stage = '服务重启中断',
                 error = '服务重启导致后台清洗中断，请确认状态后重新提交',
                 updated_at = ?1
             WHERE status = 'running'",
            params![now],
        );
        conn.query_row(
            "SELECT COUNT(1) FROM inbox_clean_jobs WHERE status = 'queued'",
            [],
            |r| r.get::<_, i64>(0),
        )
        .unwrap_or(0)
            > 0
    };
    if has_queued {
        ensure_clean_worker_running(app.clone());
    }
}

fn save_inbox_snapshot(
    app: &AppHandle,
    inbox_path: &str,
    collected: &[CollectedTopEntry],
    plan: &InboxScanResponse,
    scanned_at: i64,
) -> Result<(), String> {
    let mut conn = crate::v2_config::open(app)?;
    ensure_organize_schema(&conn)?;
    let tx = conn.transaction_with_behavior(TransactionBehavior::Immediate)
        .map_err(|err| err.to_string())?;
    if configured_inbox_path(&tx) != inbox_path {
        return Err("收件箱路径已变更，请重新扫描".into());
    }
    write_inbox_snapshot(&tx, inbox_path, collected, plan, scanned_at)?;
    tx.commit().map_err(|err| err.to_string())
}

fn write_inbox_snapshot(
    conn: &Connection,
    inbox_path: &str,
    collected: &[CollectedTopEntry],
    plan: &InboxScanResponse,
    scanned_at: i64,
) -> Result<(), String> {
    let raw_json = serde_json::to_string(collected).map_err(|e| e.to_string())?;
    let plan_json = serde_json::to_string(plan).map_err(|e| e.to_string())?;
    let now = now_ts();
    conn.execute(
        "INSERT INTO inbox_scan_snapshot(id, inbox_path, raw_tree_json, plan_json, scanned_at, updated_at)
         VALUES ('latest', ?1, ?2, ?3, ?4, ?5)
         ON CONFLICT(id) DO UPDATE SET
            inbox_path = excluded.inbox_path,
            raw_tree_json = excluded.raw_tree_json,
            plan_json = excluded.plan_json,
            scanned_at = excluded.scanned_at,
            updated_at = excluded.updated_at",
        params![inbox_path, raw_json, plan_json, scanned_at, now],
    )
    .map_err(|e| format!("保存收件箱扫描快照失败：{e}"))?;
    Ok(())
}

type InboxSnapshot = (String, i64, i64, Vec<CollectedTopEntry>, InboxScanResponse);

fn load_inbox_snapshot(app: &AppHandle) -> Result<Option<InboxSnapshot>, String> {
    let conn = crate::v2_config::open(app)?;
    ensure_organize_schema(&conn)?;
    read_inbox_snapshot(&conn)
}

fn read_inbox_snapshot(conn: &Connection) -> Result<Option<InboxSnapshot>, String> {
    let row = conn.query_row(
        "SELECT inbox_path, raw_tree_json, plan_json, scanned_at, updated_at
         FROM inbox_scan_snapshot WHERE id = 'latest'",
        [],
        |r| {
            Ok((
                r.get::<_, String>(0)?,
                r.get::<_, String>(1)?,
                r.get::<_, String>(2)?,
                r.get::<_, i64>(3)?,
                r.get::<_, i64>(4)?,
            ))
        },
    ).optional().map_err(|err| err.to_string())?;
    let Some((inbox_path, raw_json, plan_json, scanned_at, updated_at)) = row else {
        return Ok(None);
    };
    let collected: Vec<CollectedTopEntry> = serde_json::from_str(&raw_json).unwrap_or_default();
    let Ok(plan) = serde_json::from_str::<InboxScanResponse>(&plan_json) else {
        return Ok(None);
    };
    Ok(Some((inbox_path, scanned_at, updated_at, collected, plan)))
}

fn list_recent_clean_jobs(conn: &Connection) -> Result<Vec<InboxCleanJob>, String> {
    let mut stmt = conn
        .prepare(
            "SELECT id, batch_id, item_path, item_name, status, stage,
                    progress_done, progress_total, moved_trash_count, renamed_files_count,
                    new_path, message, error, created_at, updated_at
             FROM (
                 SELECT * FROM inbox_clean_jobs WHERE status IN ('running', 'queued')
                 UNION ALL
                 SELECT * FROM (
                     SELECT * FROM inbox_clean_jobs
                     WHERE status IN ('done', 'failed')
                     ORDER BY updated_at DESC
                     LIMIT 24
                 )
             )
             ORDER BY
                CASE status WHEN 'running' THEN 0 WHEN 'queued' THEN 1 ELSE 2 END ASC,
                created_at DESC",
        )
        .map_err(|e| e.to_string())?;
    let rows = stmt
        .query_map([], |r| {
            Ok(InboxCleanJob {
                id: r.get(0)?,
                batch_id: r.get(1)?,
                item_path: r.get(2)?,
                item_name: r.get(3)?,
                status: r.get(4)?,
                stage: r.get(5)?,
                progress_done: r.get::<_, i64>(6)?.max(0) as usize,
                progress_total: r.get::<_, i64>(7)?.max(0) as usize,
                moved_trash_count: r.get::<_, i64>(8)?.max(0) as usize,
                renamed_files_count: r.get::<_, i64>(9)?.max(0) as usize,
                new_path: r.get(10)?,
                message: r.get(11)?,
                error: r.get(12)?,
                created_at: r.get(13)?,
                updated_at: r.get(14)?,
            })
        })
        .map_err(|e| e.to_string())?;
    let mut out = Vec::new();
    for r in rows.flatten() {
        out.push(r);
    }
    Ok(out)
}

fn update_clean_job_progress(
    app: &AppHandle,
    job_id: &str,
    stage: &str,
    done: usize,
    total: usize,
    moved: usize,
    renamed: usize,
) {
    if let Ok(conn) = crate::v2_config::open(app) {
        let _ = conn.execute(
            "UPDATE inbox_clean_jobs
             SET stage = ?1,
                 progress_done = ?2,
                 progress_total = ?3,
                 moved_trash_count = ?4,
                 renamed_files_count = ?5,
                 updated_at = ?6
             WHERE id = ?7",
            params![stage, done as i64, total as i64, moved as i64, renamed as i64, now_ts(), job_id],
        );
    }
}

fn is_cd2_missing_error(msg: &str) -> bool {
    let lower = msg.to_ascii_lowercase();
    lower.contains("not found")
        || lower.contains("no such")
        || lower.contains("not exist")
        || lower.contains("does not exist")
        || msg.contains("不存在")
        || msg.contains("找不到")
}

fn rewrite_path_prefix(path: &str, old_prefix: &str, new_prefix: &str) -> String {
    if path == old_prefix {
        return new_prefix.to_string();
    }
    let old_with_slash = format!("{}/", old_prefix.trim_end_matches('/'));
    if let Some(rest) = path.strip_prefix(&old_with_slash) {
        return format!("{}/{}", new_prefix.trim_end_matches('/'), rest);
    }
    path.to_string()
}

fn apply_cleaned_item_to_snapshot(
    app: &AppHandle,
    old_path: &str,
    trash_paths: &[String],
    file_renames: &[InboxFileRename],
    flattened_moves: &[(String, String)],
    removed_wrappers: &[String],
    new_path: &str,
    needs_clean: bool,
) -> Result<(), String> {
    let rename_map: std::collections::HashMap<&str, &str> = file_renames.iter()
        .map(|rename| (rename.full_path.trim(), rename.new_name.trim()))
        .collect();
    let updated_path = |path: &str| {
        if trash_paths.iter().any(|p| p == path || is_cloud_descendant(path, p)) {
            return None;
        }
        if path == old_path {
            return Some(new_path.to_string());
        }
        let renamed = rename_map.get(path)
            .map(|name| join_cloud_path(parent_dir_of(path), name));
        let path = renamed.as_deref().unwrap_or(path);
        let moved = flattened_moves.iter()
            .find(|(source, _)| source == path || is_cloud_descendant(path, source))
            .map(|(source, dest)| rewrite_path_prefix(path, source, dest));
        let path = moved.as_deref().unwrap_or(path);
        if removed_wrappers.iter().any(|p| p == path || is_cloud_descendant(path, p)) {
            return None;
        }
        Some(rewrite_path_prefix(path, old_path, new_path))
    };
    let name_of = |path: &str| path.rsplit('/').next().unwrap_or_default().to_string();

    update_inbox_snapshot(app, |collected, plan| {
        if let Some(item) = plan.items.iter_mut().find(|item| item.full_path == old_path) {
            item.kept_files.retain_mut(|file| {
                let Some(path) = updated_path(&file.full_path) else { return false };
                file.name = name_of(&path);
                file.full_path = path;
                true
            });
            item.junk_files.retain_mut(|file| {
                let Some(path) = updated_path(&file.full_path) else { return false };
                file.full_path = path;
                true
            });
            item.sub_dirs.retain_mut(|dir| {
                let Some(path) = updated_path(&dir.full_path) else { return false };
                let rel = path.strip_prefix(new_path).unwrap_or(&path).trim_start_matches('/');
                dir.name = format!("{rel}/");
                dir.full_path = path;
                true
            });
            item.flatten_levels = 0;
            item.flatten_source_dir = None;
            item.flatten_wrapper_dir = None;
            item.file_renames.clear();
            item.full_path = new_path.to_string();
            item.name = name_of(new_path);
            item.suggested_name = item.name.clone();
            item.total_size_bytes = item.kept_files.iter().map(|file| file.size_bytes).sum();
            item.total_size_text = format_size_bytes(item.total_size_bytes);
            item.needs_clean = needs_clean;
        }

        if let Some(col) = collected.iter_mut().find(|item| item.entry.full_path == old_path) {
            let update_entry = |entry: &mut Cd2Entry| {
                let Some(path) = updated_path(&entry.full_path) else { return false };
                entry.name = name_of(&path);
                entry.full_path = path;
                true
            };
            col.entry.name = name_of(new_path);
            col.entry.full_path = new_path.to_string();
            col.all_files.retain_mut(update_entry);
            col.non_ad_dirs.retain_mut(update_entry);
            col.ad_dirs.retain_mut(update_entry);
            let mut next_children = std::collections::HashMap::<String, Vec<Cd2Entry>>::new();
            for (dir, children) in std::mem::take(&mut col.dir_children) {
                if let Some(path) = updated_path(&dir) {
                    next_children.entry(path).or_default();
                }
                for mut child in children {
                    if update_entry(&mut child) {
                        next_children.entry(parent_dir_of(&child.full_path).to_string())
                            .or_default().push(child);
                    }
                }
            }
            col.dir_children = next_children;
        }
    })
}

fn remove_archived_item_from_snapshot(app: &AppHandle, item_path: &str) -> Result<(), String> {
    update_inbox_snapshot(app, |collected, plan| {
        plan.items.retain(|item| item.full_path.trim_end_matches('/') != item_path);
        collected.retain(|item| item.entry.full_path.trim_end_matches('/') != item_path);
    })
}

fn update_inbox_snapshot(
    app: &AppHandle,
    update: impl FnOnce(&mut Vec<CollectedTopEntry>, &mut InboxScanResponse),
) -> Result<(), String> {
    let mut conn = crate::v2_config::open(app)?;
    ensure_organize_schema(&conn)?;
    let tx = conn.transaction_with_behavior(TransactionBehavior::Immediate)
        .map_err(|err| err.to_string())?;
    if let Some((inbox_path, scanned_at, _, mut collected, mut plan)) = read_inbox_snapshot(&tx)? {
        if configured_inbox_path(&tx) == inbox_path {
            update(&mut collected, &mut plan);
            write_inbox_snapshot(&tx, &inbox_path, &collected, &plan, scanned_at)?;
        }
    }
    tx.commit().map_err(|err| err.to_string())
}

async fn collect_inbox_tree_async(
    origin: &str,
    user: &str,
    pass: &str,
    inbox_path: &str,
    track_progress: bool,
) -> Result<Vec<CollectedTopEntry>, String> {
    let client = reqwest::Client::builder()
        .timeout(Duration::from_secs(20))
        .connect_timeout(Duration::from_secs(6))
        .build()
        .map_err(|e| format!("初始化 HTTP 客户端失败：{e}"))?;

    let token = cd2_login(&client, origin, user, pass).await?;
    cd2_ensure_folder(&client, origin, &token, inbox_path).await?;
    let mut top_entries = Vec::new();
    for entry in cd2_list_sub_files(&client, origin, &token, inbox_path).await? {
        if entry.name == "_Trash" || entry.name.starts_with('.') {
            continue;
        }
        if let Some(category) = inbox_subdir_to_category(&entry.name).filter(|_| entry.is_dir) {
            tokio::time::sleep(Duration::from_millis(120)).await;
            let children = cd2_list_sub_files(&client, origin, &token, &entry.full_path).await?;
            top_entries.extend(children.into_iter()
                .filter(|child| !child.name.starts_with('.'))
                .map(|child| (child, Some(category.to_string()))));
        } else {
            top_entries.push((entry, None));
        }
    }

    let total_top = top_entries.len();
    if track_progress {
        if let Ok(mut g) = inbox_scan_progress_cell().lock() {
            g.total_items = total_top;
            g.scanned_items = 0;
        }
    }

    let mut collected: Vec<CollectedTopEntry> = Vec::with_capacity(total_top);

    for (idx, (entry, preset_category)) in top_entries.into_iter().enumerate() {
        if track_progress {
            if let Ok(mut g) = inbox_scan_progress_cell().lock() {
                g.scanned_items = idx;
                g.current_name = entry.name.clone();
            }
        }

        let mut all_files: Vec<Cd2Entry> = Vec::new();
        let mut ad_dirs: Vec<Cd2Entry> = Vec::new();
        let mut non_ad_dirs: Vec<Cd2Entry> = Vec::new();
        let mut dir_children: std::collections::HashMap<String, Vec<Cd2Entry>> = std::collections::HashMap::new();
        if entry.is_dir {
            let mut queue: std::collections::VecDeque<(String, u8)> =
                std::collections::VecDeque::from([(entry.full_path.clone(), 0)]);
            let mut visited_dirs = 0usize;
            while let Some((dir, depth)) = queue.pop_front() {
                if depth > 6 || visited_dirs >= 40 || all_files.len() >= 300 {
                    continue;
                }
                visited_dirs += 1;
                tokio::time::sleep(Duration::from_millis(120)).await;
                if let Ok(children) = cd2_list_sub_files(&client, origin, &token, &dir).await {
                    for ch in &children {
                        if ch.is_dir {
                            if is_ad_dir_name(&ch.name) {
                                ad_dirs.push(ch.clone());
                            } else {
                                non_ad_dirs.push(ch.clone());
                                if depth < 6 {
                                    queue.push_back((ch.full_path.clone(), depth + 1));
                                }
                            }
                        } else if all_files.len() < 300 {
                            all_files.push(ch.clone());
                        }
                    }
                    dir_children.insert(dir, children);
                }
            }
        } else {
            all_files.push(entry.clone());
        }

        collected.push(CollectedTopEntry {
            entry,
            preset_category,
            all_files,
            ad_dirs,
            non_ad_dirs,
            dir_children,
        });

        if track_progress {
            if let Ok(mut g) = inbox_scan_progress_cell().lock() {
                g.scanned_items = idx + 1;
            }
        }
    }

    Ok(collected)
}

type InboxFileCounts = std::collections::HashMap<(String, u64), usize>;

fn count_inbox_files(collected: &[CollectedTopEntry]) -> InboxFileCounts {
    let mut counts = InboxFileCounts::new();
    for item in collected.iter().filter(|item| item.entry.is_dir) {
        let mut seen = std::collections::HashSet::new();
        for file in &item.all_files {
            let key = (file.name.to_ascii_lowercase(), file.size_bytes);
            if seen.insert(key.clone()) {
                *counts.entry(key).or_insert(0) += 1;
            }
        }
    }
    counts
}

fn is_numbered_gallery_image(name: &str) -> bool {
    if !is_image_ext(&file_ext_lower(name)) {
        return false;
    }
    let (stem, _) = split_stem_ext(name);
    stem.rsplit_once(['-', '_', '@', ' ']).is_some_and(|(prefix, number)| {
        is_domain_tld_suffix(prefix)
            && !number.is_empty()
            && number.bytes().all(|ch| ch.is_ascii_digit())
    })
}

fn build_inbox_plan_from_collected(
    collected: &[CollectedTopEntry],
    clean_rules: &[InboxCleanRule],
    cfg: &OfflineDownloadConfig,
) -> InboxScanResponse {
    let counts = count_inbox_files(collected);
    let rules = prepare_clean_rules(clean_rules);
    InboxScanResponse {
        inbox_path: cfg.inbox_path.clone(),
        trash_path: cfg.trash_path.clone(),
        config: cfg.clone(),
        items: collected.iter()
            .map(|item| build_single_inbox_plan_item(item, &rules, &counts, None))
            .collect(),
    }
}

fn build_single_inbox_plan_item(
    item: &CollectedTopEntry,
    clean_rules: &[PreparedCleanRule<'_>],
    cross_folder_counts: &InboxFileCounts,
    category_override: Option<&str>,
) -> InboxPlanItem {
    let entry = &item.entry;
    let all_files = &item.all_files;
    let dir_children = &item.dir_children;
    let preset_category = category_override.or(item.preset_category.as_deref()).map(str::to_string);

    let folder_core_name = strip_site_watermarks(&entry.name, !entry.is_dir);
    let max_video_bytes = all_files
        .iter()
        .filter(|f| is_video_ext(&file_ext_lower(&f.name)))
        .map(|f| f.size_bytes)
        .max()
        .unwrap_or(0);
    let has_main_video = max_video_bytes >= 52_428_800;
    let has_large_movie = max_video_bytes >= 314_572_800;
    let has_any_real_video = has_main_video || all_files.iter().any(|f| {
        is_video_ext(&file_ext_lower(&f.name))
            && (f.size_bytes >= 31_457_280
                || stem_overlaps_folder(&strip_site_watermarks(&f.name, true), &folder_core_name))
    });
    let explicit_jav_num = if preset_category.as_deref().is_none_or(|category| category == "movie") {
        extract_explicit_jav_number(&folder_core_name)
    } else {
        None
    };
    let folder_has_jav_movies = explicit_jav_num.is_some()
        || (preset_category.as_deref().is_none_or(|category| category == "movie")
            && all_files.iter().any(|f| {
                is_video_ext(&file_ext_lower(&f.name))
                    && f.size_bytes >= 314_572_800
                    && extract_explicit_jav_number(&f.name).is_some()
            }));

    let built_in_junk = |f: &Cd2Entry, category: &str| {
        if category == "comic"
            || (matches!(category, "gallery" | "creator" | "collection")
                && is_numbered_gallery_image(&f.name))
        {
            return None;
        }
        let movie_rules = matches!(category, "movie" | "auto");
        let is_duplicate = movie_rules
            && cross_folder_counts
                .get(&(f.name.to_ascii_lowercase(), f.size_bytes))
                .is_some_and(|&count| count >= 2);
        junk_reason_for_file(
            &f.name,
            &f.full_path,
            &entry.full_path,
            f.size_bytes,
            explicit_jav_num.as_deref().filter(|_| movie_rules),
            movie_rules && folder_has_jav_movies,
            movie_rules && has_large_movie,
            max_video_bytes,
            movie_rules && has_any_real_video,
            &folder_core_name,
            is_duplicate,
        )
    };
    let custom_junk = |f: &Cd2Entry| clean_rules.iter().find(|r| {
        r.rule.rule_type == "junk_delete"
            && r.rule.max_size_mb.is_none_or(|mb| f.size_bytes <= mb.saturating_mul(1024 * 1024))
            && rule_matches_name(r, &f.name)
    });
    let matches_rule = |rule_type: &str, name: &str| clean_rules.iter()
        .any(|r| r.rule.rule_type == rule_type && rule_matches_name(r, name));
    let suggested_category = preset_category.clone().unwrap_or_else(|| {
        let mut kept_videos = 0;
        let mut kept_images = 0;
        let mut largest_archive = None;
        for file in all_files {
            let ext = file_ext_lower(&file.name);
            if !(is_video_ext(&ext) || is_image_ext(&ext) || is_archive_ext(&ext)) {
                continue;
            }
            if !matches_rule("keep_whitelist", &file.name)
                && (built_in_junk(file, "auto").is_some() || custom_junk(file).is_some())
            {
                continue;
            }
            if is_video_ext(&ext) {
                kept_videos += 1;
            } else if is_image_ext(&ext) {
                kept_images += 1;
            } else {
                largest_archive = largest_archive.max(Some(file.size_bytes));
            }
        }
        let lower_name = entry.name.to_ascii_lowercase();
        let category = if folder_has_jav_movies && (has_main_video || kept_videos > 0) {
            "movie"
        } else if ["写真", "套图", "cos", "私房"].iter().any(|token| lower_name.contains(token)) {
            "gallery"
        } else if largest_archive.is_some_and(|size| kept_videos == 0 || size >= 2_097_152)
            || (kept_videos == 0 && kept_images >= 8)
        {
            "comic"
        } else if has_main_video || kept_videos > 0 {
            "creator"
        } else {
            "collection"
        };
        category.to_string()
    });

    let is_movie = suggested_category == "movie";
    let is_comic = suggested_category == "comic";
    let preserve_numbered_images = matches!(suggested_category.as_str(), "gallery" | "creator" | "collection");
    let mut kept_files = Vec::new();
    let mut junk_files = Vec::new();
    let mut junk_set = std::collections::HashSet::new();
    let mut total_size = 0u64;
    for f in all_files {
        total_size = total_size.saturating_add(f.size_bytes);
        let reason = if is_comic || matches_rule("keep_whitelist", &f.name) {
            None
        } else {
            built_in_junk(f, &suggested_category).map(str::to_string).or_else(|| {
                custom_junk(f).map(|rule| format!("自定义广告规则：{}", rule.rule.name))
            })
        };
        let is_junk = reason.is_some();
        let file = InboxFileEntry {
            name: f.name.clone(),
            full_path: f.full_path.clone(),
            size_bytes: f.size_bytes,
            size_text: format_size_bytes(f.size_bytes),
            reason: reason.unwrap_or_default(),
        };
        if is_junk {
            junk_set.insert(f.full_path.clone());
            junk_files.push(file);
        } else {
            kept_files.push(file);
        }
    }
    if !is_comic {
        for dir in &item.ad_dirs {
            junk_set.insert(dir.full_path.clone());
            junk_files.push(InboxFileEntry {
                name: format!("{}/", dir.name),
                full_path: dir.full_path.clone(),
                size_bytes: dir.size_bytes,
                size_text: "目录".to_string(),
                reason: "广告子目录".to_string(),
            });
        }
    }

    let mut flatten_source_dir = None;
    let mut flatten_wrapper_dir = None;
    let mut flatten_levels = 0;
    let multiple_comic_archives = is_comic && all_files.iter()
        .filter(|f| is_archive_ext(&file_ext_lower(&f.name)))
        .take(2).count() > 1;
    if entry.is_dir && !multiple_comic_archives {
        let mut current = entry;
        while let Some(children) = dir_children.get(&current.full_path) {
            let mut subdirs = children.iter().filter(|c| c.is_dir && !junk_set.contains(&c.full_path));
            let only_subdir = subdirs.next();
            let has_multiple_subdirs = subdirs.next().is_some();
            if is_comic && (has_multiple_subdirs || (only_subdir.is_some()
                && children.iter().any(|c| !c.is_dir)))
            {
                flatten_source_dir = None;
                flatten_wrapper_dir = None;
                flatten_levels = 0;
                break;
            }
            let Some(only_subdir) = only_subdir.filter(|_| !has_multiple_subdirs) else {
                break;
            };
            let Some(inner) = dir_children.get(&only_subdir.full_path) else {
                break;
            };
            let remaining_names: std::collections::HashSet<String> = children.iter()
                .filter(|c| !c.is_dir && !junk_set.contains(&c.full_path))
                .map(|c| c.name.to_ascii_lowercase())
                .collect();
            let redundant_same = is_movie && current.full_path == entry.full_path
                && is_redundant_same_named_subdir(&current.name, &only_subdir.name)
                && !inner.iter().any(|c| remaining_names.contains(&c.name.to_ascii_lowercase()));
            if !remaining_names.is_empty() && !redundant_same {
                break;
            }
            flatten_wrapper_dir.get_or_insert_with(|| only_subdir.full_path.clone());
            flatten_source_dir = Some(only_subdir.full_path.clone());
            flatten_levels += 1;
            current = only_subdir;
        }
    }

    let main_video = kept_files.iter()
        .filter(|f| is_video_ext(&file_ext_lower(&f.name)))
        .max_by_key(|f| f.size_bytes);
    let movie_code = if is_movie {
        explicit_jav_num.or_else(|| {
            let main = main_video?;
            (kept_files.iter().filter(|f| is_video_ext(&file_ext_lower(&f.name))).count() == 1)
                .then(|| extract_explicit_jav_number(&strip_site_watermarks(&main.name, true)))
                .flatten()
        })
    } else {
        None
    };
    let clean_name = |name: &str, is_file: bool, code: Option<&str>| {
        if matches_rule("rename_protect", name) {
            return name.to_string();
        }
        let stripped = if is_file && preserve_numbered_images && is_numbered_gallery_image(name) {
            name.to_string()
        } else {
            strip_site_watermarks(name, is_file)
        };
        let (stem, ext) = if is_file { split_stem_ext(&stripped) } else { (stripped, None) };
        let stem = code.unwrap_or(&stem);
        let custom = apply_rename_strip_rules(stem, clean_rules);
        let final_stem = if custom.is_empty() { stem } else { &custom };
        match ext {
            Some(ext) => format!("{final_stem}.{ext}"),
            None => final_stem.to_string(),
        }
    };
    let mut file_renames = Vec::new();
    if entry.is_dir {
        for file in &kept_files {
            let video_code = movie_code.as_deref().filter(|code| {
                main_video.is_some_and(|main| main.full_path == file.full_path)
                    && !looks_like_multipart_video(&file.name)
                    && !extract_explicit_jav_number(&file.name).is_some_and(|found| found != *code)
            });
            let cleaned = clean_name(&file.name, true, video_code);
            if cleaned != file.name && !cleaned.is_empty() {
                file_renames.push(InboxFileRename {
                    full_path: file.full_path.clone(),
                    old_name: file.name.clone(),
                    new_name: cleaned,
                });
            }
        }
    }
    let suggested_name = clean_name(&entry.name, !entry.is_dir, movie_code.as_deref());
    let needs_clean = !junk_files.is_empty() || !file_renames.is_empty()
        || flatten_levels > 0 || suggested_name != entry.name;
    let sub_dirs = item.non_ad_dirs.iter()
        .chain(item.ad_dirs.iter().filter(|_| is_comic))
        .map(|dir| {
            let prefix = join_cloud_path(&dir.full_path, "");
            let mut nested_count = 0;
            let mut nested_size = 0u64;
            for file in all_files.iter().filter(|f| f.full_path.starts_with(&prefix)) {
                nested_count += 1;
                nested_size = nested_size.saturating_add(file.size_bytes);
            }
            let rel = dir.full_path.strip_prefix(&entry.full_path)
                .map(|path| path.trim_start_matches('/'))
                .filter(|path| !path.is_empty())
                .unwrap_or(&dir.name);
            InboxFileEntry {
                name: format!("{rel}/"),
                full_path: dir.full_path.clone(),
                size_bytes: nested_size,
                size_text: format!("{nested_count} 个文件 · {}", format_size_bytes(nested_size)),
                reason: String::new(),
            }
        })
        .collect();

    InboxPlanItem {
        name: entry.name.clone(),
        full_path: entry.full_path.clone(),
        is_dir: entry.is_dir,
        total_size_bytes: total_size,
        total_size_text: format_size_bytes(total_size),
        suggested_name,
        suggested_category,
        preset_category,
        needs_clean,
        flatten_source_dir,
        flatten_wrapper_dir,
        flatten_levels,
        kept_files,
        junk_files,
        file_renames,
        sub_dirs,
    }
}

pub fn get_inbox_organize_state(app: &AppHandle) -> Result<InboxOrganizeState, String> {
    recover_stale_clean_jobs_once(app);
    let cfg = get_offline_download_config(app)?;
    let snap = load_inbox_snapshot(app)?;
    let (has_snapshot, scanned_at, updated_at, items) = match snap {
        Some((snap_inbox, sat, uat, _, plan)) if snap_inbox == cfg.inbox_path => {
            (true, Some(sat), Some(uat), plan.items)
        }
        _ => (false, None, None, Vec::new()),
    };
    let scan = inbox_scan_progress_cell()
        .lock()
        .map(|g| g.clone())
        .unwrap_or_default();
    let conn = crate::v2_config::open(app)?;
    ensure_organize_schema(&conn)?;
    let clean_jobs = list_recent_clean_jobs(&conn)?;
    let active_clean_count = clean_jobs
        .iter()
        .filter(|j| j.status == "queued" || j.status == "running")
        .count();
    Ok(InboxOrganizeState {
        inbox_path: cfg.inbox_path.clone(),
        trash_path: cfg.trash_path.clone(),
        config: cfg,
        has_snapshot,
        scanned_at,
        updated_at,
        items,
        scan,
        clean_jobs,
        active_clean_count,
    })
}

pub fn recompute_inbox_plan(app: &AppHandle) -> Result<InboxOrganizeState, String> {
    let cfg = get_offline_download_config(app)?;
    let clean_rules = list_inbox_clean_rules(app)?;
    let mut conn = crate::v2_config::open(app)?;
    ensure_organize_schema(&conn)?;
    let tx = conn.transaction_with_behavior(TransactionBehavior::Immediate)
        .map_err(|err| err.to_string())?;
    if let Some((snap_inbox, scanned_at, _, collected, _)) = read_inbox_snapshot(&tx)? {
        if snap_inbox == cfg.inbox_path && snap_inbox == configured_inbox_path(&tx) {
            let next_plan = build_inbox_plan_from_collected(&collected, &clean_rules, &cfg);
            write_inbox_snapshot(&tx, &snap_inbox, &collected, &next_plan, scanned_at)?;
        }
    }
    tx.commit().map_err(|err| err.to_string())?;
    get_inbox_organize_state(app)
}

pub fn recompute_inbox_item_category(
    app: &AppHandle,
    item_path: &str,
    category: &str,
) -> Result<InboxPlanItem, String> {
    let category = category.trim();
    if category_inbox_subdir(category).is_none() {
        return Err(format!("无效的收件箱分类：{category}"));
    }
    let item_path = item_path.trim().trim_end_matches('/');
    let clean_rules = list_inbox_clean_rules(app)?;
    let rules = prepare_clean_rules(&clean_rules);
    let mut conn = crate::v2_config::open(app)?;
    ensure_organize_schema(&conn)?;
    let tx = conn.transaction_with_behavior(TransactionBehavior::Immediate)
        .map_err(|err| err.to_string())?;
    let (inbox_path, scanned_at, _, mut collected, mut plan) = read_inbox_snapshot(&tx)?
        .filter(|snapshot| snapshot.0 == configured_inbox_path(&tx))
        .ok_or_else(|| "没有可用的收件箱扫描快照，请先扫描".to_string())?;
    let counts = count_inbox_files(&collected);
    let raw_item = collected.iter_mut()
        .find(|item| item.entry.full_path.trim_end_matches('/') == item_path)
        .ok_or_else(|| "扫描快照中没有找到该条目的原始目录树，请重新扫描".to_string())?;
    let plan_item = plan.items.iter_mut()
        .find(|item| item.full_path.trim_end_matches('/') == item_path)
        .ok_or_else(|| "扫描快照中没有找到该条目的清洗计划，请重新扫描".to_string())?;
    let updated = build_single_inbox_plan_item(raw_item, &rules, &counts, Some(category));
    raw_item.preset_category = updated.preset_category.clone();
    *plan_item = updated.clone();
    write_inbox_snapshot(&tx, &inbox_path, &collected, &plan, scanned_at)?;
    tx.commit().map_err(|err| err.to_string())?;
    Ok(updated)
}

pub fn start_inbox_scan_async(app: &AppHandle) -> Result<InboxOrganizeState, String> {
    recover_stale_clean_jobs_once(app);
    let cfg = get_offline_download_config(app)?;
    let (origin, user, pass) = {
        let conn = crate::v2_config::open(app)?;
        resolve_cd2_grpc_credentials(&conn)?
    };
    if INBOX_SCAN_RUNNING.swap(true, Ordering::SeqCst) {
        return get_inbox_organize_state(app);
    }
    let started_at = now_ts();
    if let Ok(mut g) = inbox_scan_progress_cell().lock() {
        *g = InboxScanProgress {
            running: true,
            scanned_items: 0,
            total_items: 0,
            current_name: "正在读取收件箱目录…".to_string(),
            started_at: Some(started_at),
            finished_at: None,
            last_error: None,
        };
    }

    let app_clone = app.clone();
    let inbox_path = cfg.inbox_path.clone();
    crate::rt::spawn(async move {
        struct ScanGuard;
        impl Drop for ScanGuard {
            fn drop(&mut self) {
                INBOX_SCAN_RUNNING.store(false, Ordering::SeqCst);
            }
        }
        let _guard = ScanGuard;

        match collect_inbox_tree_async(&origin, &user, &pass, &inbox_path, true).await {
            Ok(collected) => {
                let latest_cfg = get_offline_download_config(&app_clone)
                    .ok()
                    .filter(|latest| latest.inbox_path == inbox_path)
                    .unwrap_or(cfg);
                let clean_rules = list_inbox_clean_rules(&app_clone).unwrap_or_default();
                let plan = build_inbox_plan_from_collected(&collected, &clean_rules, &latest_cfg);
                let finished = now_ts();
                let save_res = save_inbox_snapshot(&app_clone, &inbox_path, &collected, &plan, finished);
                if let Ok(mut g) = inbox_scan_progress_cell().lock() {
                    g.running = false;
                    g.finished_at = Some(finished);
                    g.current_name.clear();
                    g.last_error = save_res.err();
                }
            }
            Err(err) => {
                if let Ok(mut g) = inbox_scan_progress_cell().lock() {
                    g.running = false;
                    g.finished_at = Some(now_ts());
                    g.current_name.clear();
                    g.last_error = Some(err);
                }
            }
        }
    });

    get_inbox_organize_state(app)
}

pub fn scan_offline_inbox(app: &AppHandle) -> Result<InboxScanResponse, String> {
    let cfg = get_offline_download_config(app)?;
    let (origin, user, pass) = {
        let conn = crate::v2_config::open(app)?;
        resolve_cd2_grpc_credentials(&conn)?
    };
    let inbox_path = cfg.inbox_path.clone();
    let clean_rules = list_inbox_clean_rules(app).unwrap_or_default();

    let collected = crate::rt::block_on(async move {
        collect_inbox_tree_async(&origin, &user, &pass, &inbox_path, false).await
    })?;
    let plan = build_inbox_plan_from_collected(&collected, &clean_rules, &cfg);
    save_inbox_snapshot(app, &cfg.inbox_path, &collected, &plan, now_ts())?;
    Ok(plan)
}

fn is_valid_cloud_name(name: &str) -> bool {
    !name.is_empty() && !name.contains(['/', '\\']) && !matches!(name, "." | "..")
}

fn comic_library_archive_dir(app: &AppHandle) -> Option<String> {
    let conn = crate::v2_config::open(app).ok()?;
    // The current module schema stores its primary root in remote_path.
    [
        "SELECT root_path FROM library_modules WHERE id = 'comics'",
        "SELECT remote_path FROM library_modules WHERE id = 'comics'",
    ].into_iter().find_map(|sql| {
        conn.query_row(sql, [], |row| row.get::<_, String>(0)).ok()
            .filter(|path| !path.trim().is_empty())
    })
}

fn clean_archive_target(
    app: &AppHandle,
    cfg: &OfflineDownloadConfig,
    category: &str,
    explicit: Option<&str>,
) -> Option<String> {
    if let Some(path) = explicit.filter(|path| !path.trim().is_empty()) {
        return Some(normalize_cloud_path(path, ""));
    }
    let path = match category {
        "movie" => &cfg.movie_dir,
        "comic" if !cfg.comic_dir.trim().is_empty() => &cfg.comic_dir,
        "comic" => {
            if let Some(path) = comic_library_archive_dir(app) {
                return Some(normalize_cloud_path(&path, ""));
            }
            &cfg.comic_pending_dir
        }
        "creator" => &cfg.creator_pending_dir,
        "gallery" if !cfg.gallery_pending_dir.trim().is_empty() => &cfg.gallery_pending_dir,
        "gallery" => &cfg.gallery_dir,
        "collection" => &cfg.collection_pending_dir,
        _ => return None,
    };
    (!path.trim().is_empty()).then(|| normalize_cloud_path(path, ""))
}

async fn move_inbox_item_to_archive(
    client: &reqwest::Client,
    origin: &str,
    token: &str,
    item_path: &str,
    dest_dir: &str,
) -> Result<String, String> {
    if dest_dir == parent_dir_of(item_path) || dest_dir == item_path
        || is_cloud_descendant(dest_dir, item_path)
    {
        return Err("归档目标不能是条目的当前父目录、条目本身或其子目录".into());
    }
    cd2_ensure_folder(client, origin, token, dest_dir).await?;
    tokio::time::sleep(Duration::from_millis(450)).await;
    let mut payload = Vec::new();
    encode_string_field(1, item_path, &mut payload);
    encode_string_field(2, dest_dir, &mut payload);
    let res = cd2_grpc_call(client, origin, "MoveFile", &payload, Some(token)).await?;
    if res.grpc_status != 0 {
        return Err(format!("归档移动失败：{}", res.grpc_message));
    }
    Ok(join_cloud_path(dest_dir, item_path.rsplit('/').next().unwrap_or_default()))
}

async fn list_flatten_shell_children(
    client: &reqwest::Client,
    origin: &str,
    token: &str,
    item_path: &str,
    source_dir: &str,
    comic: bool,
) -> Option<Vec<Cd2Entry>> {
    let mut current = source_dir;
    let mut result = Vec::new();
    let mut source_names = std::collections::HashSet::new();
    for _ in 0..=6 {
        tokio::time::sleep(Duration::from_millis(120)).await;
        let children = cd2_list_sub_files(client, origin, token, current).await.ok()?;
        if current == source_dir {
            if comic && (children.iter().any(|entry| entry.is_dir)
                || children.iter().filter(|entry| is_archive_ext(&file_ext_lower(&entry.name)))
                    .take(2).count() > 1)
            {
                return None;
            }
            source_names.extend(children.iter().map(|entry| entry.name.to_ascii_lowercase()));
            result = children;
        } else {
            let is_root = current == item_path;
            if children.iter().any(|entry| {
                if entry.is_dir && (source_dir == entry.full_path
                    || is_cloud_descendant(source_dir, &entry.full_path))
                {
                    return false;
                }
                !is_root || comic || source_names.contains(&entry.name.to_ascii_lowercase())
            }) {
                return None;
            }
            if is_root {
                return Some(result);
            }
        }
        current = parent_dir_of(current);
    }
    None
}

async fn run_single_inbox_clean_async(
    app: &AppHandle,
    cfg: &OfflineDownloadConfig,
    origin: &str,
    user: &str,
    pass: &str,
    mut req: CleanInboxItemRequest,
    job_id: Option<&str>,
) -> Result<(CleanInboxItemResponse, usize, bool), String> {
    let item_path = req.item_path.trim().trim_end_matches('/').to_string();
    ensure_valid_inbox_item_path(&item_path, cfg)?;
    req.flatten_source_dir = req.flatten_source_dir.take().map(|value| value.trim().trim_end_matches('/').to_string());
    req.flatten_wrapper_dir = req.flatten_wrapper_dir.take().map(|value| value.trim().trim_end_matches('/').to_string());
    let snapshot_item = load_inbox_snapshot(app)?
        .filter(|snapshot| snapshot.0 == cfg.inbox_path)
        .and_then(|snapshot| snapshot.4.items.into_iter().find(|item| item.full_path == item_path));
    let category = req.category.as_deref().map(str::trim).filter(|category| !category.is_empty())
        .or_else(|| snapshot_item.as_ref().map(|item| item.suggested_category.as_str()))
        .or_else(|| {
            let parent = parent_dir_of(&item_path);
            (parent_dir_of(parent) == cfg.inbox_path)
                .then(|| parent.rsplit('/').next().and_then(inbox_subdir_to_category))
                .flatten()
        })
        .unwrap_or("auto");
    let wants_archive = req.archive_after_clean == Some(true);
    let archive_target = wants_archive
        .then(|| clean_archive_target(app, cfg, category, req.archive_target_dir.as_deref()))
        .flatten();
    let flatten_all = category != "comic" && req.flatten_all_to_root;
    let wrapper = req.flatten_source_dir.as_deref().zip(req.flatten_wrapper_dir.as_deref());
    let wrapper = wrapper.filter(|(source, wrapper)| {
        is_cloud_descendant(source, &item_path)
            && parent_dir_of(wrapper) == item_path
            && (source == wrapper || is_cloud_descendant(source, wrapper))
            && (category != "comic" || snapshot_item.as_ref().is_some_and(|plan| {
                plan.flatten_source_dir.as_deref() == Some(*source)
                    && plan.flatten_wrapper_dir.as_deref() == Some(*wrapper)
            }))
    });
    let item_name = item_path.rsplit('/').next().unwrap_or("item").to_string();
    let trash_dir = join_cloud_path(&cfg.trash_path, &item_name);
    let renames_vec = req.file_renames.clone().unwrap_or_default();
    let total_steps = req.trash_paths.len()
        + renames_vec.len()
        + usize::from(flatten_all || wrapper.is_some())
        + usize::from(archive_target.is_some())
        + usize::from(
            req.new_name
                .as_deref()
                .map(str::trim)
                .filter(|s| !s.is_empty() && *s != item_name)
                .is_some(),
        );
    let total_steps = total_steps.max(1);
    let mut done_steps = 0usize;

    let client = reqwest::Client::builder()
        .timeout(Duration::from_secs(20))
        .connect_timeout(Duration::from_secs(6))
        .build()
        .map_err(|e| format!("初始化 HTTP 客户端失败：{e}"))?;

    if let Some(jid) = job_id {
        update_clean_job_progress(app, jid, "连接网盘中…", 0, total_steps, 0, 0);
    }
    let token = cd2_login(&client, origin, user, pass).await?;
    let mut moved = 0usize;
    let mut renamed_files = 0usize;
    let mut trashed_item = false;
    let mut effective_trash = Vec::new();
    let mut effective_renames = Vec::new();
    let mut flattened_moves = Vec::new();
    let mut removed_wrappers = Vec::new();
    let mut incomplete_stage = None;

    // 1. Move junk files into _Trash/<item_name> (ZERO permanent deletion, serial 450ms pacing)
    if !req.trash_paths.is_empty() {
        cd2_ensure_folder(&client, origin, &token, &trash_dir).await?;
        for (idx, p) in req.trash_paths.iter().enumerate() {
            let clean_p = p.trim().trim_end_matches('/');
            if clean_p != item_path && !is_cloud_descendant(clean_p, &item_path) {
                continue;
            }
            if let Some(jid) = job_id {
                update_clean_job_progress(
                    app,
                    jid,
                    &format!("移入回收站 {}/{}", idx + 1, req.trash_paths.len()),
                    done_steps,
                    total_steps,
                    moved,
                    renamed_files,
                );
            }
            tokio::time::sleep(Duration::from_millis(450)).await;
            let mut payload = Vec::new();
            encode_string_field(1, clean_p, &mut payload);
            encode_string_field(2, &trash_dir, &mut payload);
            let res = cd2_grpc_call(&client, origin, "MoveFile", &payload, Some(&token)).await?;
            if res.grpc_status != 0 {
                if !is_cd2_missing_error(&res.grpc_message) {
                    return Err(format!("移入回收站失败（已中止防风控）：{}", res.grpc_message));
                }
            } else {
                moved += 1;
            }
            if clean_p == item_path {
                trashed_item = true;
            }
            effective_trash.push(clean_p.to_string());
            done_steps += 1;
        }
    }

    // 2. Rename kept files to remove website watermarks
    if !trashed_item && !renames_vec.is_empty() {
        for (idx, r) in renames_vec.iter().enumerate() {
            if req.trash_paths.iter().any(|p| p.trim() == r.full_path.trim()) {
                done_steps += 1;
                continue;
            }
            let fp = r.full_path.trim();
            let nn = r.new_name.trim();
            if !is_valid_cloud_name(nn)
                || (fp != item_path && !is_cloud_descendant(fp, &item_path))
            {
                done_steps += 1;
                continue;
            }
            if let Some(jid) = job_id {
                update_clean_job_progress(
                    app,
                    jid,
                    &format!("文件改名 {}/{}", idx + 1, renames_vec.len()),
                    done_steps,
                    total_steps,
                    moved,
                    renamed_files,
                );
            }
            tokio::time::sleep(Duration::from_millis(450)).await;
            let mut payload = Vec::new();
            encode_string_field(1, fp, &mut payload);
            encode_string_field(2, nn, &mut payload);
            let res = cd2_grpc_call(&client, origin, "RenameFile", &payload, Some(&token)).await?;
            if res.grpc_status == 0 {
                renamed_files += 1;
                effective_renames.push(r.clone());
            } else {
                incomplete_stage.get_or_insert("文件重命名失败");
            }
            done_steps += 1;
        }
    }

    // 3. Flatten nested subfolders if requested
    let mut flattened = false;
    if !trashed_item && flatten_all {
        if let Some(jid) = job_id {
            update_clean_job_progress(app, jid, "扁平化整理子目录…", done_steps, total_steps, moved, renamed_files);
        }
        if let Ok(root_children) = cd2_list_sub_files(&client, origin, &token, &item_path).await {
            let mut existing_root_names: std::collections::HashSet<String> = root_children
                .iter()
                .filter(|c| !c.is_dir)
                .map(|c| c.name.to_ascii_lowercase())
                .collect();
            let top_sub_dirs: Vec<Cd2Entry> = root_children.into_iter().filter(|c| c.is_dir).collect();
            for top_dir in top_sub_dirs {
                let mut nested_files: Vec<Cd2Entry> = Vec::new();
                let mut walk_q: std::collections::VecDeque<(String, u8)> =
                    std::collections::VecDeque::from([(top_dir.full_path.clone(), 1)]);
                let mut visited = 0usize;
                let mut all_moved = true;
                while let Some((d, depth)) = walk_q.pop_front() {
                    if depth > 6 || visited >= 40 {
                        all_moved = false;
                        continue;
                    }
                    visited += 1;
                    tokio::time::sleep(Duration::from_millis(120)).await;
                    if let Ok(chs) = cd2_list_sub_files(&client, origin, &token, &d).await {
                        for ch in chs {
                            if ch.is_dir {
                                walk_q.push_back((ch.full_path, depth + 1));
                            } else {
                                nested_files.push(ch);
                            }
                        }
                    } else {
                        all_moved = false;
                    }
                }
                for nf in nested_files {
                    let key = nf.name.to_ascii_lowercase();
                    if existing_root_names.contains(&key) {
                        all_moved = false;
                        continue;
                    }
                    tokio::time::sleep(Duration::from_millis(450)).await;
                    let mut payload = Vec::new();
                    encode_string_field(1, &nf.full_path, &mut payload);
                    encode_string_field(2, &item_path, &mut payload);
                    match cd2_grpc_call(&client, origin, "MoveFile", &payload, Some(&token)).await {
                        Ok(res) if res.grpc_status == 0 => {
                            existing_root_names.insert(key);
                            flattened = true;
                            flattened_moves.push((nf.full_path, join_cloud_path(&item_path, &nf.name)));
                        }
                        _ => {
                            all_moved = false;
                        }
                    }
                }
                if all_moved {
                    cd2_ensure_folder(&client, origin, &token, &trash_dir).await?;
                    tokio::time::sleep(Duration::from_millis(450)).await;
                    let mut payload = Vec::new();
                    encode_string_field(1, &top_dir.full_path, &mut payload);
                    encode_string_field(2, &trash_dir, &mut payload);
                    all_moved = cd2_grpc_call(&client, origin, "MoveFile", &payload, Some(&token))
                        .await.is_ok_and(|res| res.grpc_status == 0);
                    if all_moved {
                        removed_wrappers.push(top_dir.full_path);
                    }
                }
                if !all_moved {
                    incomplete_stage.get_or_insert("部分子目录未能展平");
                }
            }
        } else {
            incomplete_stage.get_or_insert("读取待展平目录失败");
        }
        done_steps += 1;
    } else if let Some((src_dir, wrapper_dir)) = wrapper.filter(|_| !trashed_item) {
        if let Some(jid) = job_id {
            update_clean_job_progress(app, jid, "剥离空壳子目录…", done_steps, total_steps, moved, renamed_files);
        }
        if let Some(inner_children) = list_flatten_shell_children(
            &client, origin, &token, &item_path, src_dir, category == "comic",
        ).await {
            let mut all_moved = true;
            for ch in inner_children {
                tokio::time::sleep(Duration::from_millis(450)).await;
                let mut payload = Vec::new();
                encode_string_field(1, &ch.full_path, &mut payload);
                encode_string_field(2, &item_path, &mut payload);
                if cd2_grpc_call(&client, origin, "MoveFile", &payload, Some(&token)).await
                    .is_ok_and(|res| res.grpc_status == 0)
                {
                    flattened_moves.push((ch.full_path, join_cloud_path(&item_path, &ch.name)));
                    flattened = true;
                } else {
                    all_moved = false;
                }
            }
            if all_moved {
                cd2_ensure_folder(&client, origin, &token, &trash_dir).await?;
                tokio::time::sleep(Duration::from_millis(450)).await;
                let mut payload = Vec::new();
                encode_string_field(1, wrapper_dir, &mut payload);
                encode_string_field(2, &trash_dir, &mut payload);
                all_moved = cd2_grpc_call(&client, origin, "MoveFile", &payload, Some(&token))
                    .await.is_ok_and(|res| res.grpc_status == 0);
                if all_moved {
                    removed_wrappers.push(wrapper_dir.to_string());
                    flattened = true;
                }
            }
            if !all_moved {
                incomplete_stage.get_or_insert("外壳目录未能完全剥离");
            }
        } else {
            incomplete_stage.get_or_insert("外壳目录内容已变更或读取失败");
        }
        done_steps += 1;
    }

    // 4. Rename outer folder/file if requested
    let mut final_path = effective_renames.iter().find(|rename| rename.full_path.trim() == item_path)
        .map(|rename| join_cloud_path(parent_dir_of(&item_path), rename.new_name.trim()))
        .unwrap_or_else(|| item_path.clone());
    if let Some(new_name) = req.new_name.as_deref().map(str::trim)
        .filter(|name| !trashed_item && is_valid_cloud_name(name))
    {
        if final_path.rsplit('/').next() != Some(new_name) {
            if let Some(jid) = job_id {
                update_clean_job_progress(app, jid, "规范重命名目录…", done_steps, total_steps, moved, renamed_files);
            }
            tokio::time::sleep(Duration::from_millis(450)).await;
            let mut payload = Vec::new();
            encode_string_field(1, &final_path, &mut payload);
            encode_string_field(2, new_name, &mut payload);
            let res = cd2_grpc_call(&client, origin, "RenameFile", &payload, Some(&token)).await?;
            if res.grpc_status != 0 {
                return Err(format!("重命名失败：{}", res.grpc_message));
            }
            final_path = join_cloud_path(parent_dir_of(&item_path), new_name);
        }
    }

    let mut message = format!("已清洗完成，移入回收站 {moved} 项，重命名 {renamed_files} 个文件");
    let archive_result = if trashed_item {
        final_path = join_cloud_path(&trash_dir, &item_name);
        remove_archived_item_from_snapshot(app, &item_path)?;
        None
    } else if let Some(dest_dir) = archive_target.as_deref().filter(|_| incomplete_stage.is_none()) {
        if let Some(jid) = job_id {
            update_clean_job_progress(app, jid, "正在归档", done_steps, total_steps, moved, renamed_files);
        }
        Some(move_inbox_item_to_archive(&client, origin, &token, &final_path, dest_dir).await)
    } else {
        if let Some(stage) = incomplete_stage {
            message = format!("清洗部分完成，{stage}");
        } else if wants_archive {
            message = "已清洗完成，但未配置该分类归档目录".into();
        }
        None
    };
    match archive_result {
        Some(Ok(archived_path)) => {
            final_path = archived_path;
            remove_archived_item_from_snapshot(app, &item_path)?;
            message = format!("已清洗并归档至 {}", archive_target.as_deref().unwrap_or_default());
        }
        result if !trashed_item => {
            apply_cleaned_item_to_snapshot(
                app,
                &item_path,
                &effective_trash,
                &effective_renames,
                &flattened_moves,
                &removed_wrappers,
                &final_path,
                incomplete_stage.is_some(),
            )?;
            if let Some(stage) = incomplete_stage.filter(|_| wants_archive) {
                return Err(format!("清洗部分完成，{stage}，条目保留在 {final_path}"));
            }
            if let Some(Err(err)) = result {
                return Err(format!("已清洗至 {final_path}，但归档失败：{err}"));
            }
        }
        _ => {}
    }

    if let Some(jid) = job_id {
        update_clean_job_progress(app, jid, "已完成", total_steps, total_steps, moved, renamed_files);
    }

    Ok((
        CleanInboxItemResponse {
            ok: true,
            moved_trash_count: moved,
            new_path: final_path,
            message,
        },
        renamed_files,
        flattened,
    ))
}

fn ensure_clean_worker_running(app: AppHandle) {
    if INBOX_CLEAN_WORKER_RUNNING.swap(true, Ordering::SeqCst) {
        return;
    }
    crate::rt::spawn(async move {
        struct CleanWorkerGuard;
        impl Drop for CleanWorkerGuard {
            fn drop(&mut self) {
                INBOX_CLEAN_WORKER_RUNNING.store(false, Ordering::SeqCst);
            }
        }
        let _guard = CleanWorkerGuard;

        loop {
            let next_job: Option<(String, String)> = {
                let Ok(conn) = crate::v2_config::open(&app) else { break };
                if ensure_organize_schema(&conn).is_err() {
                    break;
                }
                let row = conn.query_row(
                    "SELECT id, request_json FROM inbox_clean_jobs
                     WHERE status = 'queued'
                     ORDER BY created_at ASC
                     LIMIT 1",
                    [],
                    |r| Ok((r.get::<_, String>(0)?, r.get::<_, String>(1)?)),
                );
                match row {
                    Ok((jid, req_json)) => {
                        let _ = conn.execute(
                            "UPDATE inbox_clean_jobs
                             SET status = 'running', stage = '准备执行…', updated_at = ?1
                             WHERE id = ?2",
                            params![now_ts(), jid],
                        );
                        Some((jid, req_json))
                    }
                    Err(_) => None,
                }
            };

            let Some((job_id, req_json)) = next_job else {
                break;
            };

            let req_parsed = serde_json::from_str::<CleanInboxItemRequest>(&req_json);
            let cfg_res = get_offline_download_config(&app);
            let creds_res = crate::v2_config::open(&app).and_then(|c| resolve_cd2_grpc_credentials(&c));

            let outcome: Result<(CleanInboxItemResponse, usize, bool), String> = match (req_parsed, cfg_res, creds_res) {
                (Ok(req), Ok(cfg), Ok((origin, user, pass))) => {
                    run_single_inbox_clean_async(&app, &cfg, &origin, &user, &pass, req, Some(&job_id)).await
                }
                (Err(e), _, _) => Err(format!("清洗参数损坏：{e}")),
                (_, Err(e), _) => Err(e),
                (_, _, Err(e)) => Err(e),
            };

            if let Ok(conn) = crate::v2_config::open(&app) {
                let now = now_ts();
                match outcome {
                    Ok((resp, renamed_files, _)) => {
                        let _ = conn.execute(
                            "UPDATE inbox_clean_jobs
                             SET status = 'done',
                                 stage = '已完成',
                                 moved_trash_count = ?1,
                                 renamed_files_count = ?2,
                                 new_path = ?3,
                                 message = ?4,
                                 error = '',
                                 updated_at = ?5
                             WHERE id = ?6",
                            params![
                                resp.moved_trash_count as i64,
                                renamed_files as i64,
                                resp.new_path,
                                resp.message,
                                now,
                                job_id
                            ],
                        );
                    }
                    Err(err) => {
                        let _ = conn.execute(
                            "UPDATE inbox_clean_jobs
                             SET status = 'failed',
                                 stage = '执行失败',
                                 error = ?1,
                                 message = '',
                                 updated_at = ?2
                             WHERE id = ?3",
                            params![err, now, job_id],
                        );
                    }
                }
            }
        }
    });
}

pub fn enqueue_inbox_clean_jobs(
    app: &AppHandle,
    items: Vec<CleanInboxItemRequest>,
) -> Result<InboxOrganizeState, String> {
    recover_stale_clean_jobs_once(app);
    if items.is_empty() {
        return get_inbox_organize_state(app);
    }
    let cfg = get_offline_download_config(app)?;
    let conn = crate::v2_config::open(app)?;
    ensure_organize_schema(&conn)?;
    let now = now_ts();
    let batch_id = format!("batch-{now}-{:04x}", rand::random::<u16>());

    for req in items {
        let item_path = req.item_path.trim().trim_end_matches('/').to_string();
        if ensure_valid_inbox_item_path(&item_path, &cfg).is_err() {
            continue;
        }
        let already_active: i64 = conn
            .query_row(
                "SELECT COUNT(1) FROM inbox_clean_jobs
                 WHERE item_path = ?1 AND status IN ('queued', 'running')",
                params![item_path],
                |r| r.get(0),
            )
            .unwrap_or(0);
        if already_active > 0 {
            continue;
        }
        let item_name = item_path.rsplit('/').next().unwrap_or("item").to_string();
        let total = (req.trash_paths.len()
            + req.file_renames.as_ref().map_or(0, Vec::len)
            + usize::from(req.flatten_all_to_root || req.flatten_source_dir.is_some())
            + usize::from(req.archive_after_clean == Some(true))
            + usize::from(
                req.new_name
                    .as_deref()
                    .map(str::trim)
                    .filter(|s| !s.is_empty() && *s != item_name)
                    .is_some(),
            ))
        .max(1);
        let req_json = serde_json::to_string(&req).map_err(|e| e.to_string())?;
        let job_id = format!("clean-{now}-{:06x}", rand::random::<u32>() & 0x00ff_ffff);
        conn.execute(
            "INSERT INTO inbox_clean_jobs(
                id, batch_id, item_path, item_name, request_json,
                status, stage, progress_done, progress_total,
                moved_trash_count, renamed_files_count,
                new_path, message, error, created_at, updated_at
             ) VALUES (?1, ?2, ?3, ?4, ?5, 'queued', '排队等待执行…', 0, ?6, 0, 0, '', '', '', ?7, ?7)",
            params![job_id, batch_id, item_path, item_name, req_json, total as i64, now],
        )
        .map_err(|e| format!("提交后台清洗任务失败：{e}"))?;
    }
    drop(conn);

    ensure_clean_worker_running(app.clone());
    get_inbox_organize_state(app)
}

pub fn clear_finished_inbox_clean_jobs(app: &AppHandle) -> Result<InboxOrganizeState, String> {
    let conn = crate::v2_config::open(app)?;
    ensure_organize_schema(&conn)?;
    conn.execute("DELETE FROM inbox_clean_jobs WHERE status IN ('done', 'failed')", [])
        .map_err(|e| e.to_string())?;
    drop(conn);
    get_inbox_organize_state(app)
}

pub fn execute_inbox_clean(
    app: &AppHandle,
    req: CleanInboxItemRequest,
) -> Result<CleanInboxItemResponse, String> {
    let cfg = get_offline_download_config(app)?;
    let (origin, user, pass) = {
        let conn = crate::v2_config::open(app)?;
        resolve_cd2_grpc_credentials(&conn)?
    };
    let app_clone = app.clone();
    let (resp, _, _) = crate::rt::block_on(async move {
        run_single_inbox_clean_async(&app_clone, &cfg, &origin, &user, &pass, req, None).await
    })?;
    Ok(resp)
}

pub fn archive_inbox_item(
    app: &AppHandle,
    req: ArchiveInboxItemRequest,
) -> Result<ArchiveInboxItemResponse, String> {
    let cfg = get_offline_download_config(app)?;
    let (origin, user, pass) = {
        let conn = crate::v2_config::open(app)?;
        resolve_cd2_grpc_credentials(&conn)?
    };
    let item_path = req.item_path.trim().trim_end_matches('/').to_string();
    ensure_valid_inbox_item_path(&item_path, &cfg)?;

    let raw_dest = req
        .target_dir
        .as_deref()
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .map(str::to_string)
        .unwrap_or_else(|| match req.category.as_str() {
            "movie" => cfg.movie_dir.clone(),
            "creator" => cfg.creator_pending_dir.clone(),
            "gallery" => cfg.gallery_pending_dir.clone(),
            "comic" => cfg.comic_pending_dir.clone(),
            "collection" => cfg.collection_pending_dir.clone(),
            _ => String::new(),
        });

    if raw_dest.trim().is_empty() {
        return Err("请先点击右上角「目标目录」配置该分类的网盘归档路径".to_string());
    }
    let dest_dir = normalize_cloud_path(&raw_dest, &raw_dest);

    let item_path_for_snap = item_path.clone();
    let resp = crate::rt::block_on(async move {
        let client = reqwest::Client::builder()
            .timeout(Duration::from_secs(20))
            .connect_timeout(Duration::from_secs(6))
            .build()
            .map_err(|e| format!("初始化 HTTP 客户端失败：{e}"))?;

        let token = cd2_login(&client, &origin, &user, &pass).await?;
        move_inbox_item_to_archive(&client, &origin, &token, &item_path, &dest_dir).await?;

        Ok::<_, String>(ArchiveInboxItemResponse {
            ok: true,
            dest_dir: dest_dir.clone(),
            message: format!("已归档至 {dest_dir}"),
        })
    })?;
    remove_archived_item_from_snapshot(app, &item_path_for_snap)?;
    Ok(resp)
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct InboxTrashItem {
    pub name: String,
    pub full_path: String,
    pub is_dir: bool,
    pub size_bytes: u64,
    pub size_text: String,
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct InboxTrashGroup {
    pub group_name: String,
    pub group_path: String,
    pub suggested_restore_dir: String,
    pub restore_dir_exists: bool,
    pub items: Vec<InboxTrashItem>,
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct InboxTrashResponse {
    pub trash_path: String,
    pub inbox_path: String,
    pub groups: Vec<InboxTrashGroup>,
    pub loose_items: Vec<InboxTrashItem>,
}

#[derive(Debug, Clone, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct RestoreInboxTrashRequest {
    pub paths: Vec<String>,
    pub target_dir: String,
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct RestoreInboxTrashResponse {
    pub ok: bool,
    pub restored_count: usize,
    pub target_dir: String,
    pub message: String,
}

pub fn list_inbox_trash(app: &AppHandle) -> Result<InboxTrashResponse, String> {
    let cfg = get_offline_download_config(app)?;
    let (origin, user, pass) = {
        let conn = crate::v2_config::open(app)?;
        resolve_cd2_grpc_credentials(&conn)?
    };
    let inbox_path = cfg.inbox_path.clone();
    let trash_path = cfg.trash_path.clone();

    crate::rt::block_on(async move {
        let client = reqwest::Client::builder()
            .timeout(Duration::from_secs(20))
            .connect_timeout(Duration::from_secs(6))
            .build()
            .map_err(|e| format!("初始化 HTTP 客户端失败：{e}"))?;

        let token = cd2_login(&client, &origin, &user, &pass).await?;
        cd2_ensure_folder(&client, &origin, &token, &trash_path).await?;

        let inbox_entries = cd2_list_sub_files(&client, &origin, &token, &inbox_path)
            .await
            .unwrap_or_default();
        let mut inbox_dirs: Vec<Cd2Entry> = Vec::new();
        for entry in inbox_entries {
            if !entry.is_dir || entry.name == "_Trash" || entry.name.starts_with('.') {
                continue;
            }
            if inbox_subdir_to_category(&entry.name).is_some() {
                tokio::time::sleep(Duration::from_millis(120)).await;
                let children = cd2_list_sub_files(&client, &origin, &token, &entry.full_path)
                    .await
                    .unwrap_or_default();
                inbox_dirs.extend(children.into_iter().filter(|child| !child.name.starts_with('.')));
            } else {
                inbox_dirs.push(entry);
            }
        }

        tokio::time::sleep(Duration::from_millis(120)).await;
        let trash_entries = cd2_list_sub_files(&client, &origin, &token, &trash_path).await?;

        let mut groups = Vec::new();
        let mut loose_items = Vec::new();

        for entry in trash_entries {
            if entry.name.starts_with('.') {
                continue;
            }
            if entry.is_dir {
                tokio::time::sleep(Duration::from_millis(120)).await;
                let children = cd2_list_sub_files(&client, &origin, &token, &entry.full_path)
                    .await
                    .unwrap_or_default();
                let items: Vec<InboxTrashItem> = children
                    .into_iter()
                    .filter(|c| !c.name.starts_with('.'))
                    .map(|c| InboxTrashItem {
                        name: c.name,
                        full_path: c.full_path,
                        is_dir: c.is_dir,
                        size_bytes: c.size_bytes,
                        size_text: if c.is_dir {
                            "目录".to_string()
                        } else {
                            format_size_bytes(c.size_bytes)
                        },
                    })
                    .collect();

                if items.is_empty() {
                    continue;
                }

                let stripped_group = strip_site_watermarks(&entry.name, false);
                let matched_dir = inbox_dirs
                    .iter()
                    .find(|d| d.name == entry.name)
                    .or_else(|| {
                        inbox_dirs
                            .iter()
                            .find(|d| strip_site_watermarks(&d.name, false) == stripped_group)
                    });

                let (suggested_restore_dir, restore_dir_exists) = match matched_dir {
                    Some(d) => (d.full_path.clone(), true),
                    None => (join_cloud_path(&inbox_path, &stripped_group), false),
                };

                groups.push(InboxTrashGroup {
                    group_name: entry.name,
                    group_path: entry.full_path,
                    suggested_restore_dir,
                    restore_dir_exists,
                    items,
                });
            } else {
                loose_items.push(InboxTrashItem {
                    name: entry.name,
                    full_path: entry.full_path,
                    is_dir: false,
                    size_bytes: entry.size_bytes,
                    size_text: format_size_bytes(entry.size_bytes),
                });
            }
        }

        Ok(InboxTrashResponse {
            trash_path,
            inbox_path,
            groups,
            loose_items,
        })
    })
}

pub fn restore_inbox_trash(
    app: &AppHandle,
    req: RestoreInboxTrashRequest,
) -> Result<RestoreInboxTrashResponse, String> {
    let cfg = get_offline_download_config(app)?;
    let (origin, user, pass) = {
        let conn = crate::v2_config::open(app)?;
        resolve_cd2_grpc_credentials(&conn)?
    };
    let target_dir = normalize_cloud_path(&req.target_dir, &cfg.inbox_path);
    if (target_dir != cfg.inbox_path && !is_cloud_descendant(&target_dir, &cfg.inbox_path))
        || target_dir == cfg.trash_path || is_cloud_descendant(&target_dir, &cfg.trash_path)
    {
        return Err("安全拦截：仅允许还原到收件箱有效目录内".to_string());
    }
    let valid_paths: Vec<String> = req
        .paths
        .into_iter()
        .map(|p| p.trim().to_string())
        .filter(|p| is_cloud_descendant(p, &cfg.trash_path))
        .collect();
    if valid_paths.is_empty() {
        return Err("请选择至少一个要还原的垃圾箱文件".to_string());
    }

    crate::rt::block_on(async move {
        let client = reqwest::Client::builder()
            .timeout(Duration::from_secs(20))
            .connect_timeout(Duration::from_secs(6))
            .build()
            .map_err(|e| format!("初始化 HTTP 客户端失败：{e}"))?;

        let token = cd2_login(&client, &origin, &user, &pass).await?;
        cd2_ensure_folder(&client, &origin, &token, &target_dir).await?;

        let mut restored = 0usize;
        for p in &valid_paths {
            tokio::time::sleep(Duration::from_millis(450)).await;
            let mut payload = Vec::new();
            encode_string_field(1, p, &mut payload);
            encode_string_field(2, &target_dir, &mut payload);
            let res = cd2_grpc_call(&client, &origin, "MoveFile", &payload, Some(&token)).await?;
            if res.grpc_status != 0 {
                return Err(format!("还原失败（已中止防风控）：{}", res.grpc_message));
            }
            restored += 1;
        }

        Ok(RestoreInboxTrashResponse {
            ok: true,
            restored_count: restored,
            target_dir: target_dir.clone(),
            message: format!("已安全还原 {restored} 项至 {target_dir}"),
        })
    })
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Cd2FolderEntry {
    pub name: String,
    pub full_path: String,
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Cd2FoldersResponse {
    pub current_path: String,
    pub parent_path: Option<String>,
    pub folders: Vec<Cd2FolderEntry>,
}

pub fn list_cd2_folders(app: &AppHandle, raw_path: Option<String>) -> Result<Cd2FoldersResponse, String> {
    let (origin, user, pass) = {
        let conn = crate::v2_config::open(app)?;
        resolve_cd2_grpc_credentials(&conn)?
    };
    let mut target = raw_path.unwrap_or_default().trim().to_string();
    if target.is_empty() {
        target = "/115open".to_string();
    } else if !target.starts_with('/') {
        target = format!("/{target}");
    }
    if target.len() > 1 {
        target = target.trim_end_matches('/').to_string();
    }

    crate::rt::block_on(async move {
        let client = reqwest::Client::builder()
            .timeout(Duration::from_secs(20))
            .connect_timeout(Duration::from_secs(6))
            .build()
            .map_err(|e| format!("初始化 HTTP 客户端失败：{e}"))?;

        let token = cd2_login(&client, &origin, &user, &pass).await?;
        let entries = cd2_list_sub_files(&client, &origin, &token, &target).await?;
        let mut folders: Vec<Cd2FolderEntry> = entries
            .into_iter()
            .filter(|e| e.is_dir && !e.name.starts_with('.'))
            .map(|e| Cd2FolderEntry {
                name: e.name,
                full_path: e.full_path,
            })
            .collect();
        folders.sort_by(|a, b| a.name.to_lowercase().cmp(&b.name.to_lowercase()));

        let parent_path = if target == "/" {
            None
        } else {
            match target.rsplit_once('/') {
                Some(("", _)) => Some("/".to_string()),
                Some((p, _)) => Some(p.to_string()),
                None => None,
            }
        };

        Ok(Cd2FoldersResponse {
            current_path: target,
            parent_path,
            folders,
        })
    })
}

pub fn create_cd2_folder(
    app: &AppHandle,
    parent_path: String,
    name: String,
) -> Result<Cd2FolderEntry, String> {
    let clean_name = name.trim().replace('/', "").replace('\\', "");
    if clean_name.is_empty() {
        return Err("文件夹名称不能为空".to_string());
    }
    let clean_parent = normalize_cloud_path(&parent_path, "/115open");
    let full_path = if clean_parent == "/" {
        format!("/{clean_name}")
    } else {
        format!("{clean_parent}/{clean_name}")
    };

    let (origin, user, pass) = {
        let conn = crate::v2_config::open(app)?;
        resolve_cd2_grpc_credentials(&conn)?
    };

    crate::rt::block_on(async move {
        let client = reqwest::Client::builder()
            .timeout(Duration::from_secs(20))
            .connect_timeout(Duration::from_secs(6))
            .build()
            .map_err(|e| format!("初始化 HTTP 客户端失败：{e}"))?;

        let token = cd2_login(&client, &origin, &user, &pass).await?;
        cd2_ensure_folder(&client, &origin, &token, &full_path).await?;
        Ok(Cd2FolderEntry {
            name: clean_name,
            full_path,
        })
    })
}


#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn regex_rules_support_anchors_classes_and_capture_replacement() {
        let rules = [InboxCleanRule {
            id: "rename".into(),
            name: "rename".into(),
            rule_type: "rename_strip".into(),
            pattern: r"^site[_-]+([a-z]{3}-\d{3})".into(),
            replacement: "$1".into(),
            is_regex: true,
            max_size_mb: None,
            enabled: true,
            note: String::new(),
            created_at: 0,
        }];
        let prepared = prepare_clean_rules(&rules);
        assert!(rule_matches_name(&prepared[0], "SITE-ABP-123"));
        assert!(!rule_matches_name(&prepared[0], "prefix SITE-ABP-123"));
        assert_eq!(apply_rename_strip_rules("SITE-ABP-123 extras", &prepared), "ABP-123 extras");
    }

    #[test]
    fn offline_target_uses_category_for_default_inbox_and_preserves_custom_path() {
        let inbox = normalize_cloud_path("/115open/Other Inbox///", DEFAULT_INBOX_PATH);
        assert_eq!(offline_submit_target(&inbox, Some("/115open/Other Inbox/"), "movie"),
                   "/115open/Other Inbox/_movie");
        assert_eq!(offline_submit_target(&inbox, Some(""), "comic"), "/115open/Other Inbox/_comic");
        assert_eq!(offline_submit_target(&inbox, Some("/115open/Custom/"), "comic"), "/115open/Custom");
        assert_eq!(offline_submit_target(&inbox, None, "auto"), inbox);
        assert_eq!(normalize_cloud_path("/", DEFAULT_INBOX_PATH), "/");
        assert_eq!(offline_submit_target("/", None, "gallery"), "/_gallery");
        assert_eq!(parent_dir_of("/115open/Other Inbox/_movie/item"), "/115open/Other Inbox/_movie");
    }

    #[test]
    fn category_override_replans_movie_and_preserves_comic_volumes_and_gallery_numbers() {
        let entry = |name: &str, parent: &str, is_dir: bool| Cd2Entry {
            name: name.into(),
            full_path: join_cloud_path(parent, name),
            size_bytes: 300_000,
            is_dir,
        };
        let root = entry("ABP-123 特典", "/115open/inbox/_comic", true);
        let wrapper = entry("wrapper", &root.full_path, true);
        let volume_1 = entry("Volume 1.cbz", &wrapper.full_path, false);
        let volume_2 = entry("Volume 2.cbz", &wrapper.full_path, false);
        let mut video = entry("ABP-123 sample title.mp4", &wrapper.full_path, false);
        video.size_bytes = 500_000_000;
        let image = entry("2048.vip-001.jpg", &wrapper.full_path, false);
        let children = vec![volume_1, volume_2, video.clone(), image.clone()];
        let item = CollectedTopEntry {
            entry: root.clone(),
            preset_category: Some("comic".into()),
            all_files: children.clone(),
            ad_dirs: vec![],
            non_ad_dirs: vec![wrapper.clone()],
            dir_children: [(root.full_path, vec![wrapper.clone()]), (wrapper.full_path, children)]
                .into_iter().collect(),
        };
        let counts = InboxFileCounts::new();
        let comic = build_single_inbox_plan_item(&item, &[], &counts, None);
        assert_eq!(comic.suggested_category, "comic");
        assert_eq!(comic.suggested_name, "ABP-123 特典");
        assert_eq!(comic.flatten_levels, 0);
        assert!(!comic.file_renames.iter().any(|r| r.full_path == video.full_path));
        let movie = build_single_inbox_plan_item(&item, &[], &counts, Some("movie"));
        assert_eq!(movie.preset_category.as_deref(), Some("movie"));
        assert_eq!(movie.suggested_name, "ABP-123");
        assert_eq!(movie.flatten_levels, 1);
        assert!(movie.file_renames.iter().any(|r| r.full_path == video.full_path && r.new_name == "ABP-123.mp4"));
        let gallery = build_single_inbox_plan_item(&item, &[], &counts, Some("gallery"));
        assert!(gallery.kept_files.iter().any(|file| file.full_path == image.full_path));
        assert!(!gallery.file_renames.iter().any(|r| r.full_path == image.full_path));
        assert_eq!(gallery.suggested_name, "ABP-123 特典");
    }

    #[test]
    fn strip_leading_domain_dash_and_brackets() {
        assert_eq!(
            strip_site_watermarks("2048.vip-推特裸舞小美女【yum707玉米】8月VIP裸舞福利-2 掰穴大桃包小桃.mp4", true),
            "推特裸舞小美女【yum707玉米】8月VIP裸舞福利-2 掰穴大桃包小桃.mp4"
        );
        assert_eq!(
            strip_site_watermarks("hhd800.com@ABP-123.mp4", true),
            "ABP-123.mp4"
        );
        assert_eq!(
            strip_site_watermarks("【98t.la】www.demo.com_测试视频.mkv", true),
            "测试视频.mkv"
        );
        assert_eq!(
            strip_site_watermarks("4k2.meblk-673.mp4", true),
            "blk-673.mp4"
        );
        assert_eq!(
            strip_site_watermarks("4k2.me-blk-673.mp4", true),
            "blk-673.mp4"
        );
        assert_eq!(
            strip_site_watermarks("home-video-01.mp4", true),
            "home-video-01.mp4"
        );
    }

    #[test]
    fn detects_real_inbox_ads_and_preserves_main_videos() {
        let folder = "推特裸舞小美女【yum707玉米】8月VIP裸舞福利-2 掰穴大桃包小桃";
        let root = format!("/115open/PML_Inbox/{folder}");

        assert!(junk_reason_for_file(
            "2048.vip-推特裸舞小美女【yum707玉米】8月VIP裸舞福利-2 掰穴大桃包小桃.mp4",
            &format!("{root}/2048.vip-推特裸舞小美女【yum707玉米】8月VIP裸舞福利-2 掰穴大桃包小桃.mp4"),
            &root,
            462_724_450,
            None,
            false,
            true,
            462_724_450,
            true,
            folder,
            false,
        ).is_none());

        assert!(junk_reason_for_file(
            "V (2).mp4",
            &format!("{root}/sub/V (2).mp4"),
            &root,
            234_967_469,
            None,
            false,
            false,
            462_724_450,
            true,
            folder,
            false,
        ).is_none());

        for ad in [
            ("2048QR二维码.png", 19_530u64),
            ("2048地址发布器PC版.rar", 17_515),
            ("_1024社区发布器 10.1版.zip", 1_209_011),
            ("UU直播 20年信誉保证拥有海量美女等你来选 suu37.com.mp4", 23_480_443),
            ("台湾uu美少女直播 20年信誉保证服务全球 suu28.com.mp4", 23_498_796),
            ("台灣UU線上美女聊天 suu27.com.mp4", 23_472_234),
            ("同城一YQ交友.gif", 239_252),
            ("找美女看美女来点击进入有惊喜auu32.com.gif", 3_406_956),
            ("激情隨時看 suu26.com.mp4", 23_485_588),
        ] {
            let reason = junk_reason_for_file(
                ad.0,
                &format!("{root}/{}", ad.0),
                &root,
                ad.1,
                None,
                false,
                false,
                462_724_450,
                true,
                folder,
                true,
            );
            assert!(reason.is_some(), "expected junk for {}", ad.0);
        }

        // JAV folder promo leftovers (spaced text, ★★★ mobile game promo, unrelated intro clip < 1/8 max)
        for (main_name, folder_name, code, main_size, ad_name, ad_size) in [
            ("390JAC-172-uncensored-nyap2p.com.mp4", "390JAC-172-uncensored-HD", "390JAC-172", 3_492_693_024u64, "★★★櫻境物語-免费18禁手游.mp4", 51_834_116u64),
            ("390JAC-172-uncensored-nyap2p.com.mp4", "390JAC-172-uncensored-HD", "390JAC-172", 3_492_693_024, "工口MH-扫描访问.png", 989_472),
            ("390JAC-172-uncensored-nyap2p.com.mp4", "390JAC-172-uncensored-HD", "390JAC-172", 3_492_693_024, "杏吧社区-点关注不迷路.jpg", 278_195),
            ("4k2.meblk-673.mp4", "blk-673", "BLK-673", 5_330_590_991, "苍 老 师 强 力 推 荐.mp4", 77_146_172),
            ("nima-007.mp4", "nima-007", "NIMA-007", 5_920_167_105, "uuv79.mp4", 55_272_407),
        ] {
            let r_dir = format!("/115open/PML_Inbox/{folder_name}");
            assert!(junk_reason_for_file(
                main_name,
                &format!("{r_dir}/{main_name}"),
                &r_dir,
                main_size,
                Some(code),
                true,
                true,
                main_size,
                true,
                folder_name,
                false,
            ).is_none(), "main movie must stay: {main_name}");
            assert!(junk_reason_for_file(
                ad_name,
                &format!("{r_dir}/{ad_name}"),
                &r_dir,
                ad_size,
                Some(code),
                true,
                true,
                main_size,
                true,
                folder_name,
                false,
            ).is_some(), "expected junk for {ad_name}");
        }
    }

    #[test]
    fn detects_jav_collection_ads_and_2048_ad_dir() {
        assert!(is_ad_dir_name("2048"));
        assert!(is_ad_dir_name("1024"));
        assert!(!is_ad_dir_name("8月VIP裸舞福利"));

        let folder = "ONED-蒼井そら2";
        let root = format!("/115open/PML_Inbox/{folder}");
        let max_video = 5_650_000_000u64;

        assert!(junk_reason_for_file(
            "ONED-104_Uncensored_ganim1.mp4",
            &format!("{root}/ONED-104_Uncensored_ganim1.mp4"),
            &root,
            5_310_000_000,
            None,
            true,
            true,
            max_video,
            true,
            folder,
            false,
        ).is_none());

        for (name, rel, size) in [
            ("22HY.CC成人色情遊戲.mp4", "22HY.CC成人色情遊戲.mp4", 9_050_000u64),
            ("台湾美女主播.jpg", "2048/台湾美女主播.jpg", 134_020),
            ("台湾美女主播.jpg", "台湾美女主播.jpg", 134_020),
            ("妹妹直播,可以指挥表演 A57X.mp4", "2048/妹妹直播,可以指挥表演 A57X.mp4", 19_950_000),
            ("妹妹直播,可以指挥表演 A57X.mp4", "妹妹直播,可以指挥表演 A57X.mp4", 19_950_000),
            ("99ab.cc随机测试片头.mp4", "99ab.cc随机测试片头.mp4", 12_000_000),
        ] {
            assert!(junk_reason_for_file(
                name,
                &format!("{root}/{rel}"),
                &root,
                size,
                None,
                true,
                true,
                max_video,
                true,
                folder,
                false,
            ).is_some(), "expected junk for {rel}");
        }

        // Gallery images carrying leading site prefixes inside non-video gallery folders must be kept
        let gallery_folder = "2048.vip-某女神写真合集";
        let gallery_root = format!("/115open/PML_Inbox/{gallery_folder}");
        assert!(junk_reason_for_file(
            "2048.vip-001.jpg",
            &format!("{gallery_root}/2048.vip-001.jpg"),
            &gallery_root,
            300_000,
            None,
            false,
            false,
            0,
            false,
            gallery_folder,
            false,
        ).is_none());
    }

    #[test]
    fn redundant_same_named_subfolder_matches_with_emoji_and_count() {
        assert!(is_redundant_same_named_subdir(
            "推特裸舞小美女【yum707玉米】8月VIP裸舞福利-3 最受不了乳摇了",
            "推特裸舞小美女【yum707玉米】8月VIP裸舞福利-3❤️最受不了乳摇了(2V)"
        ));
        assert!(is_redundant_same_named_subdir(
            "推特裸舞小美女【yum707玉米】8月VIP裸舞福利-2 掰穴大桃包小桃",
            "推特裸舞小美女【yum707玉米】8月VIP裸舞福利-2掰穴大桃包小桃"
        ));
        assert!(!is_redundant_same_named_subdir(
            "合集大包",
            "第一集"
        ));
    }
}






