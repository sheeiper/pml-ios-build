//! Folder-level duplicate rate & ad/promo audit over the V2 SQLite catalog.
//!
//! Purely read-only against cloud storage: zero remote file downloads and zero
//! cloud write operations. Users inspect folder overlap %, diff lists, and
//! ad suspects, then handle deletions/merges manually inside the 115 client.

use std::cmp::Ordering;
use std::collections::{HashMap, HashSet};
use std::time::{SystemTime, UNIX_EPOCH};

use rusqlite::{params, Connection};
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};

use crate::{four_domains, AppHandle};

#[derive(Debug, Clone, Deserialize)]
#[serde(rename_all = "camelCase", default)]
pub struct FolderDuplicateQuery {
    /// "all" | "vault" | "pending_vs_vault" | "movies" | "creators" | "collections" | "galleries" | "comics"
    pub scope: String,
    /// "leaf" (business folder) | "top" (creator/album/top entity under module root)
    pub granularity: String,
    pub min_overlap_pct: f64,
    pub min_files: usize,
    pub min_single_size_mb: u64,
    pub include_ignored: bool,
    /// "reclaimable" | "overlap" | "files"
    pub sort_by: String,
    pub limit: usize,
}

impl Default for FolderDuplicateQuery {
    fn default() -> Self {
        Self {
            scope: "all".to_string(),
            granularity: "leaf".to_string(),
            min_overlap_pct: 50.0,
            min_files: 2,
            min_single_size_mb: 50,
            include_ignored: false,
            sort_by: "reclaimable".to_string(),
            limit: 100,
        }
    }
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct FolderDuplicateFileItem {
    pub asset_id: String,
    pub file_name: String,
    pub remote_path: String,
    pub media_type: String,
    pub size_bytes: i64,
    pub match_reason: String,
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct FolderDuplicateSummary {
    pub folder_path: String,
    pub display_name: String,
    pub domain: String,
    pub module_id: String,
    pub file_count: usize,
    pub total_bytes: i64,
    pub is_recommended_keep: bool,
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct FolderDuplicatePair {
    pub pair_key: String,
    pub relation: String,
    pub relation_label: String,
    pub coverage_pct: f64,
    pub size_coverage_pct: f64,
    pub jaccard_pct: f64,
    pub overlap_files: usize,
    pub overlap_bytes: i64,
    pub reclaimable_bytes: i64,
    pub ignored: bool,
    pub folder_a: FolderDuplicateSummary,
    pub folder_b: FolderDuplicateSummary,
    pub shared_files: Vec<FolderDuplicateFileItem>,
    pub only_in_a: Vec<FolderDuplicateFileItem>,
    pub only_in_b: Vec<FolderDuplicateFileItem>,
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct AdSuspectItem {
    pub asset_id: String,
    pub file_name: String,
    pub remote_path: String,
    pub parent_path: String,
    pub media_type: String,
    pub size_bytes: i64,
    pub domain: String,
    pub module_id: String,
    pub reason: String,
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct FolderDuplicateReport {
    pub analyzed_folders: usize,
    pub analyzed_assets: usize,
    pub total_pairs: usize,
    pub ignored_pairs_count: usize,
    pub total_reclaimable_bytes: i64,
    pub pairs: Vec<FolderDuplicatePair>,
    pub ad_suspects_total: usize,
    pub ad_suspects_bytes: i64,
    pub ad_suspects: Vec<AdSuspectItem>,
}

#[derive(Debug, Clone)]
struct ModuleRootRow {
    id: String,
    kind: String,
    remote_path: String,
}

#[derive(Debug, Clone)]
struct RawAssetRow {
    id: String,
    domain: String,
    remote_path: String,
    parent_path: String,
    file_name: String,
    media_type: String,
    size_bytes: i64,
    etag: Option<String>,
}

#[derive(Debug, Clone, Hash, PartialEq, Eq)]
enum FileFingerprint {
    Etag(i64, String),
    LargeSize(i64),
    SizeAndName(i64, String),
}

impl FileFingerprint {
    fn reason(&self) -> &'static str {
        match self {
            FileFingerprint::Etag(_, _) => "etag",
            FileFingerprint::LargeSize(_) => "exact_size",
            FileFingerprint::SizeAndName(_, _) => "size_and_name",
        }
    }
}

#[derive(Debug, Clone)]
struct FolderBucket {
    folder_path: String,
    display_name: String,
    domain: String,
    module_id: String,
    file_count: usize,
    total_bytes: i64,
    max_single_bytes: i64,
    /// Deduped fingerprints for this folder -> representative asset
    unique_fps: HashMap<FileFingerprint, usize>,
    assets: Vec<RawAssetRow>,
}

fn now_ts() -> i64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_secs() as i64)
        .unwrap_or(0)
}

fn database(app: &AppHandle) -> Result<Connection, String> {
    four_domains::ensure_v2(app)?;
    let conn = four_domains::open_v2(app)?;
    ensure_schema(&conn)?;
    Ok(conn)
}

pub(crate) fn ensure_schema(conn: &Connection) -> Result<(), String> {
    conn.execute_batch(
        "CREATE TABLE IF NOT EXISTS folder_duplicate_ignores (
            pair_key TEXT PRIMARY KEY,
            folder_a TEXT NOT NULL,
            folder_b TEXT NOT NULL,
            created_at INTEGER NOT NULL
        );",
    )
    .map_err(|e| format!("初始化文件夹查重表失败: {e}"))
}

fn strip_brackets(raw: &str) -> String {
    let mut s = raw.trim().to_string();
    loop {
        let t = s.trim();
        let next = if let Some(inner) = t.strip_prefix('【').and_then(|v| v.strip_suffix('】')) {
            inner
        } else if let Some(inner) = t.strip_prefix('[').and_then(|v| v.strip_suffix(']')) {
            inner
        } else if let Some(inner) = t.strip_prefix('「').and_then(|v| v.strip_suffix('」')) {
            inner
        } else if let Some(inner) = t.strip_prefix('『').and_then(|v| v.strip_suffix('』')) {
            inner
        } else if let Some(inner) = t.strip_prefix('{').and_then(|v| v.strip_suffix('}')) {
            inner
        } else {
            break;
        };
        let cleaned = next.trim();
        if cleaned.is_empty() || cleaned == s {
            break;
        }
        s = cleaned.to_string();
    }
    s.trim().to_string()
}

fn is_noise_wrapper_segment(seg: &str) -> bool {
    let clean = strip_brackets(seg).to_ascii_lowercase();
    matches!(
        clean.as_str(),
        "p" | "v"
            | "图片"
            | "视频"
            | "视图"
            | "video"
            | "videos"
            | "image"
            | "images"
            | "pic"
            | "pics"
            | "photo"
            | "photos"
            | "mp4"
            | "jpg"
            | "raw"
            | "media"
    )
}

fn normalize_path(path: &str) -> String {
    let trimmed = path.trim().trim_end_matches('/');
    if trimmed.is_empty() {
        "/".to_string()
    } else if trimmed.starts_with('/') {
        trimmed.to_string()
    } else {
        format!("/{trimmed}")
    }
}

/// Strip trailing noise wrapper directories (`v`, `p`, `视频`, `图片`, `视图`, ...)
fn fold_noise_parent(parent_path: &str) -> String {
    let mut parts: Vec<&str> = parent_path
        .trim_matches('/')
        .split('/')
        .filter(|s| !s.is_empty())
        .collect();
    while parts.len() > 2 {
        if let Some(last) = parts.last() {
            if is_noise_wrapper_segment(last) {
                parts.pop();
                continue;
            }
        }
        break;
    }
    if parts.is_empty() {
        "/".to_string()
    } else {
        format!("/{}", parts.join("/"))
    }
}

fn resolve_module<'a>(
    remote_path: &str,
    domain: &str,
    modules: &'a [ModuleRootRow],
) -> (String, Option<&'a ModuleRootRow>) {
    let mut best: Option<&ModuleRootRow> = None;
    for m in modules {
        let root = m.remote_path.trim_end_matches('/');
        if !root.is_empty()
            && (remote_path == root || remote_path.starts_with(&format!("{root}/")))
        {
            if best.map_or(true, |cur| root.len() > cur.remote_path.len()) {
                best = Some(m);
            }
        }
    }
    let module_id = match best {
        Some(m) => m.kind.clone(),
        None => domain.to_string(),
    };
    (module_id, best)
}

/// Collapse a folder to its top entity directory when `granularity == "top"`.
fn collapse_to_top_folder(
    folded_parent: &str,
    domain: &str,
    module_id: &str,
    matched_module: Option<&ModuleRootRow>,
) -> String {
    if domain == "pending" {
        return folded_parent.to_string();
    }
    let Some(m) = matched_module else {
        return folded_parent.to_string();
    };
    let root = normalize_path(&m.remote_path);
    let root_segs: Vec<&str> = root.split('/').filter(|s| !s.is_empty()).collect();
    let cur_segs: Vec<&str> = folded_parent.split('/').filter(|s| !s.is_empty()).collect();
    if cur_segs.len() <= root_segs.len() {
        return folded_parent.to_string();
    }
    let entity_offset = match module_id {
        "galleries" => 1, // /图集/{模特}
        _ => 2,           // /创作者/{厂牌}/{作者}, /合集/{频道}/{合集}, /漫画/{分类}/{作品}, /媒体库/{分类}/{影片}
    };
    let keep_len = (root_segs.len() + entity_offset).min(cur_segs.len());
    format!("/{}", cur_segs[..keep_len].join("/"))
}

fn normalize_file_stem(file_name: &str) -> String {
    let stem = file_name
        .rsplit_once('.')
        .map(|(s, _)| s)
        .unwrap_or(file_name)
        .trim()
        .to_ascii_lowercase();
    stem.chars()
        .filter(|c| !matches!(c, ' ' | '_' | '-' | '.' | '【' | '】' | '[' | ']' | '(' | ')' | '（' | '）'))
        .collect()
}

fn make_fingerprint(asset: &RawAssetRow) -> Option<FileFingerprint> {
    if asset.size_bytes <= 0 {
        return None;
    }
    if let Some(etag) = asset.etag.as_deref().map(str::trim).filter(|s| !s.is_empty()) {
        // Ignore trivial placeholder etags if any
        if etag.len() >= 6 {
            return Some(FileFingerprint::Etag(asset.size_bytes, etag.to_string()));
        }
    }
    if asset.size_bytes >= 10 * 1024 * 1024 {
        return Some(FileFingerprint::LargeSize(asset.size_bytes));
    }
    if asset.size_bytes >= 100 * 1024 {
        let norm = normalize_file_stem(&asset.file_name);
        if norm.len() >= 4 {
            return Some(FileFingerprint::SizeAndName(asset.size_bytes, norm));
        }
    }
    None
}

fn make_pair_key(path_a: &str, path_b: &str) -> String {
    let (first, second) = if path_a <= path_b {
        (path_a, path_b)
    } else {
        (path_b, path_a)
    };
    let mut hasher = Sha256::new();
    hasher.update(first.as_bytes());
    hasher.update(b"\n");
    hasher.update(second.as_bytes());
    format!("{:x}", hasher.finalize())
}

fn is_ancestor_or_same(a: &str, b: &str) -> bool {
    if a == b {
        return true;
    }
    let a_clean = a.trim_end_matches('/');
    let b_clean = b.trim_end_matches('/');
    b_clean.starts_with(&format!("{a_clean}/")) || a_clean.starts_with(&format!("{b_clean}/"))
}

fn detect_ad_reason(asset: &RawAssetRow) -> Option<String> {
    let name_lower = asset.file_name.trim().to_ascii_lowercase();
    let path_lower = asset.remote_path.trim().to_ascii_lowercase();
    let ext = name_lower
        .rsplit_once('.')
        .map(|(_, e)| e)
        .unwrap_or("");

    if matches!(ext, "url" | "lnk" | "html" | "htm" | "apk" | "exe" | "bat" | "cmd" | "scr") {
        return Some(format!("可疑外链/安装包文件 (.{ext})"));
    }

    const AD_KEYWORDS: [&str; 28] = [
        "赌博", "博彩", "澳门", "葡京", "威尼斯人", "太阳城", "开云", "皇冠",
        "官方网址", "最新地址", "永久地址", "回家地址", "防屏蔽", "扫码", "宣传片",
        "广告", "裸聊", "棋牌", "彩票", "同城约", "约炮群", "加微信", "联系客服",
        "免费看片", "福利群", "app下载", "2048", "sehuatang",
    ];
    for kw in AD_KEYWORDS {
        if name_lower.contains(kw) || path_lower.contains(kw) {
            return Some(format!("命中广告/推广关键词「{kw}」"));
        }
    }

    if ext == "txt" && asset.size_bytes < 512 * 1024 {
        for kw in ["地址", "网址", "官网", "http", "解压密码", "vx", "qq", "tg", "电报"] {
            if name_lower.contains(kw) {
                return Some("疑似引流/地址文本".to_string());
            }
        }
    }

    if asset.media_type == "video" && asset.size_bytes > 0 && asset.size_bytes < 5 * 1024 * 1024 {
        for domain_hint in [".com", ".net", ".cc", ".tv", ".xyz", ".vip", ".top", ".org", "www.", "http"] {
            if name_lower.contains(domain_hint) {
                return Some(format!("超小广告视频 (<5MB 且含域名「{domain_hint}」)"));
            }
        }
    }

    None
}

fn matches_scope_pair(a: &FolderBucket, b: &FolderBucket, scope: &str) -> bool {
    match scope {
        "vault" => a.domain != "pending" && b.domain != "pending",
        "pending_vs_vault" => {
            (a.domain == "pending" && b.domain != "pending")
                || (b.domain == "pending" && a.domain != "pending")
        }
        "movies" | "creators" | "collections" | "galleries" | "comics" => {
            a.module_id == scope || b.module_id == scope
        }
        _ => true,
    }
}

fn matches_scope_single(domain: &str, module_id: &str, scope: &str) -> bool {
    match scope {
        "vault" => domain != "pending",
        "pending_vs_vault" => true,
        "movies" | "creators" | "collections" | "galleries" | "comics" => module_id == scope,
        _ => true,
    }
}

fn to_file_item(asset: &RawAssetRow, reason: &str) -> FolderDuplicateFileItem {
    FolderDuplicateFileItem {
        asset_id: asset.id.clone(),
        file_name: asset.file_name.clone(),
        remote_path: asset.remote_path.clone(),
        media_type: asset.media_type.clone(),
        size_bytes: asset.size_bytes,
        match_reason: reason.to_string(),
    }
}

fn folder_display_name(path: &str) -> String {
    path.trim_end_matches('/')
        .rsplit('/')
        .next()
        .filter(|s| !s.is_empty())
        .unwrap_or(path)
        .to_string()
}

pub fn analyze_folder_duplicates(
    app: &AppHandle,
    query: FolderDuplicateQuery,
) -> Result<FolderDuplicateReport, String> {
    let conn = database(app)?;
    analyze_from_connection(&conn, &query)
}

pub(crate) fn analyze_from_connection(
    conn: &Connection,
    query: &FolderDuplicateQuery,
) -> Result<FolderDuplicateReport, String> {
    ensure_schema(conn)?;

    let mut modules: Vec<ModuleRootRow> = Vec::new();
    {
        let mut stmt = conn
            .prepare("SELECT id, kind, remote_path FROM library_modules WHERE enabled = 1")
            .map_err(|e| format!("读取功能模块失败: {e}"))?;
        let rows = stmt
            .query_map([], |r| {
                Ok(ModuleRootRow {
                    id: r.get(0)?,
                    kind: r.get(1)?,
                    remote_path: normalize_path(&r.get::<_, String>(2)?),
                })
            })
            .map_err(|e| format!("读取功能模块失败: {e}"))?;
        for row in rows {
            if let Ok(m) = row {
                if m.id == m.kind || modules.iter().all(|x| x.kind != m.kind || x.remote_path != m.remote_path) {
                    modules.push(m);
                }
            }
        }
    }

    let mut ignored_keys = HashSet::new();
    {
        let mut stmt = conn
            .prepare("SELECT pair_key FROM folder_duplicate_ignores")
            .map_err(|e| format!("读取忽略列表失败: {e}"))?;
        let rows = stmt
            .query_map([], |r| r.get::<_, String>(0))
            .map_err(|e| format!("读取忽略列表失败: {e}"))?;
        for row in rows.flatten() {
            ignored_keys.insert(row);
        }
    }

    let mut assets: Vec<RawAssetRow> = Vec::new();
    {
        let mut stmt = conn
            .prepare(
                "SELECT id, domain, remote_path, parent_path, file_name, media_type, size_bytes, etag
                 FROM assets
                 WHERE missing = 0 AND size_bytes > 0",
            )
            .map_err(|e| format!("读取媒体资产失败: {e}"))?;
        let rows = stmt
            .query_map([], |r| {
                Ok(RawAssetRow {
                    id: r.get(0)?,
                    domain: r.get(1)?,
                    remote_path: normalize_path(&r.get::<_, String>(2)?),
                    parent_path: normalize_path(&r.get::<_, String>(3)?),
                    file_name: r.get(4)?,
                    media_type: r.get(5)?,
                    size_bytes: r.get(6)?,
                    etag: r.get(7)?,
                })
            })
            .map_err(|e| format!("读取媒体资产失败: {e}"))?;
        for row in rows {
            if let Ok(a) = row {
                assets.push(a);
            }
        }
    }

    let analyzed_assets = assets.len();
    let scope = query.scope.trim().to_ascii_lowercase();
    let granularity = if query.granularity == "top" { "top" } else { "leaf" };

    // 1. Ad/Promo scan + Folder bucketing in one pass
    let mut ad_suspects_all: Vec<AdSuspectItem> = Vec::new();
    let mut buckets_map: HashMap<String, FolderBucket> = HashMap::new();

    for asset in assets {
        let (module_id, matched_mod) = resolve_module(&asset.remote_path, &asset.domain, &modules);

        if matches_scope_single(&asset.domain, &module_id, &scope) {
            if let Some(reason) = detect_ad_reason(&asset) {
                ad_suspects_all.push(AdSuspectItem {
                    asset_id: asset.id.clone(),
                    file_name: asset.file_name.clone(),
                    remote_path: asset.remote_path.clone(),
                    parent_path: asset.parent_path.clone(),
                    media_type: asset.media_type.clone(),
                    size_bytes: asset.size_bytes,
                    domain: asset.domain.clone(),
                    module_id: module_id.clone(),
                    reason,
                });
            }
        }

        let folded = fold_noise_parent(&asset.parent_path);
        let folder_path = if granularity == "top" {
            collapse_to_top_folder(&folded, &asset.domain, &module_id, matched_mod)
        } else {
            folded
        };

        let bucket = buckets_map.entry(folder_path.clone()).or_insert_with(|| FolderBucket {
            display_name: folder_display_name(&folder_path),
            folder_path: folder_path.clone(),
            domain: asset.domain.clone(),
            module_id: module_id.clone(),
            file_count: 0,
            total_bytes: 0,
            max_single_bytes: 0,
            unique_fps: HashMap::new(),
            assets: Vec::new(),
        });

        let asset_idx = bucket.assets.len();
        bucket.file_count += 1;
        bucket.total_bytes += asset.size_bytes;
        if asset.size_bytes > bucket.max_single_bytes {
            bucket.max_single_bytes = asset.size_bytes;
        }
        if let Some(fp) = make_fingerprint(&asset) {
            bucket.unique_fps.entry(fp).or_insert(asset_idx);
        }
        bucket.assets.push(asset);
    }

    ad_suspects_all.sort_by(|a, b| {
        b.size_bytes
            .cmp(&a.size_bytes)
            .then_with(|| a.file_name.cmp(&b.file_name))
    });
    let ad_suspects_total = ad_suspects_all.len();
    let ad_suspects_bytes: i64 = ad_suspects_all.iter().map(|a| a.size_bytes).sum();
    let ad_suspects = ad_suspects_all.into_iter().take(200).collect();

    // Filter folders by size/count threshold
    let min_single_bytes = (query.min_single_size_mb as i64).saturating_mul(1024 * 1024);
    let folders: Vec<FolderBucket> = buckets_map
        .into_values()
        .filter(|b| {
            !b.unique_fps.is_empty()
                && (query.min_files <= 1
                    || b.file_count >= query.min_files
                    || b.max_single_bytes >= min_single_bytes)
        })
        .collect();
    let analyzed_folders = folders.len();

    // 2. Inverted index on FileFingerprint -> list of (folder_idx, asset_idx)
    let mut inverted: HashMap<FileFingerprint, Vec<(usize, usize)>> = HashMap::new();
    for (f_idx, folder) in folders.iter().enumerate() {
        for (fp, &a_idx) in &folder.unique_fps {
            inverted.entry(fp.clone()).or_default().push((f_idx, a_idx));
        }
    }

    // 3. Accumulate matching pairs (ignoring global boilerplate > 40 folders & ancestor pairs)
    let mut pair_hits: HashMap<(usize, usize), Vec<(FileFingerprint, usize, usize)>> = HashMap::new();
    for (fp, occurrences) in inverted {
        if occurrences.len() < 2 || occurrences.len() > 40 {
            continue;
        }
        for i in 0..occurrences.len() {
            let (fi, ai) = occurrences[i];
            for j in (i + 1)..occurrences.len() {
                let (fj, aj) = occurrences[j];
                if fi == fj {
                    continue;
                }
                let (lo_f, lo_a, hi_f, hi_a) = if fi < fj {
                    (fi, ai, fj, aj)
                } else {
                    (fj, aj, fi, ai)
                };
                pair_hits
                    .entry((lo_f, hi_f))
                    .or_default()
                    .push((fp.clone(), lo_a, hi_a));
            }
        }
    }

    let min_pct = query.min_overlap_pct.clamp(1.0, 100.0);
    let mut ignored_pairs_count = 0usize;
    let mut pairs: Vec<FolderDuplicatePair> = Vec::new();

    for ((idx_a, idx_b), hits) in pair_hits {
        let fa = &folders[idx_a];
        let fb = &folders[idx_b];

        if is_ancestor_or_same(&fa.folder_path, &fb.folder_path) {
            continue;
        }
        if !matches_scope_pair(fa, fb, &scope) {
            continue;
        }

        let overlap_files = hits.len();
        let mut overlap_bytes: i64 = 0;
        let mut matched_a_idx: HashSet<usize> = HashSet::with_capacity(overlap_files);
        let mut matched_b_idx: HashSet<usize> = HashSet::with_capacity(overlap_files);
        let mut shared_files: Vec<FolderDuplicateFileItem> = Vec::new();

        for (fp, ai, bi) in &hits {
            matched_a_idx.insert(*ai);
            matched_b_idx.insert(*bi);
            let asset_a = &fa.assets[*ai];
            overlap_bytes += asset_a.size_bytes;
            if shared_files.len() < 30 {
                shared_files.push(to_file_item(asset_a, fp.reason()));
            }
        }
        shared_files.sort_by(|x, y| y.size_bytes.cmp(&x.size_bytes));

        let cov_a = (overlap_files as f64 / fa.file_count.max(1) as f64) * 100.0;
        let cov_b = (overlap_files as f64 / fb.file_count.max(1) as f64) * 100.0;
        let coverage_pct = cov_a.max(cov_b).min(100.0);

        let scov_a = (overlap_bytes as f64 / fa.total_bytes.max(1) as f64) * 100.0;
        let scov_b = (overlap_bytes as f64 / fb.total_bytes.max(1) as f64) * 100.0;
        let size_coverage_pct = scov_a.max(scov_b).min(100.0);

        let union_count = (fa.file_count + fb.file_count).saturating_sub(overlap_files).max(1);
        let jaccard_pct = ((overlap_files as f64 / union_count as f64) * 100.0).min(100.0);

        if coverage_pct.max(size_coverage_pct) < min_pct {
            continue;
        }

        let pair_key = make_pair_key(&fa.folder_path, &fb.folder_path);
        let ignored = ignored_keys.contains(&pair_key);
        if ignored {
            ignored_pairs_count += 1;
            if !query.include_ignored {
                continue;
            }
        }

        // Choose which folder is recommended to keep:
        // vault/non-pending > pending, more files > fewer, larger bytes > smaller, shorter path > longer
        let keep_a = (fa.domain != "pending", fa.file_count, fa.total_bytes, std::cmp::Reverse(fa.folder_path.len()))
            >= (fb.domain != "pending", fb.file_count, fb.total_bytes, std::cmp::Reverse(fb.folder_path.len()));

        let relation = if jaccard_pct >= 90.0 && size_coverage_pct >= 90.0 {
            "exact"
        } else if coverage_pct >= 70.0 || size_coverage_pct >= 70.0 {
            "contains"
        } else {
            "partial"
        };

        let relation_label = if relation == "exact" {
            "完全重复".to_string()
        } else if relation == "contains" {
            if cov_b >= cov_a {
                format!("左侧包含右侧 {:.0}%", cov_b.min(100.0))
            } else {
                format!("右侧包含左侧 {:.0}%", cov_a.min(100.0))
            }
        } else {
            format!("部分重叠 {:.0}%", coverage_pct)
        };

        let mut only_in_a: Vec<FolderDuplicateFileItem> = fa
            .assets
            .iter()
            .enumerate()
            .filter(|(i, _)| !matched_a_idx.contains(i))
            .take(30)
            .map(|(_, a)| to_file_item(a, "only_a"))
            .collect();
        only_in_a.sort_by(|x, y| y.size_bytes.cmp(&x.size_bytes));

        let mut only_in_b: Vec<FolderDuplicateFileItem> = fb
            .assets
            .iter()
            .enumerate()
            .filter(|(i, _)| !matched_b_idx.contains(i))
            .take(30)
            .map(|(_, a)| to_file_item(a, "only_b"))
            .collect();
        only_in_b.sort_by(|x, y| y.size_bytes.cmp(&x.size_bytes));

        let reclaimable_bytes = overlap_bytes.min(fa.total_bytes.min(fb.total_bytes));

        pairs.push(FolderDuplicatePair {
            pair_key,
            relation: relation.to_string(),
            relation_label,
            coverage_pct: (coverage_pct * 10.0).round() / 10.0,
            size_coverage_pct: (size_coverage_pct * 10.0).round() / 10.0,
            jaccard_pct: (jaccard_pct * 10.0).round() / 10.0,
            overlap_files,
            overlap_bytes,
            reclaimable_bytes,
            ignored,
            folder_a: FolderDuplicateSummary {
                folder_path: fa.folder_path.clone(),
                display_name: fa.display_name.clone(),
                domain: fa.domain.clone(),
                module_id: fa.module_id.clone(),
                file_count: fa.file_count,
                total_bytes: fa.total_bytes,
                is_recommended_keep: keep_a,
            },
            folder_b: FolderDuplicateSummary {
                folder_path: fb.folder_path.clone(),
                display_name: fb.display_name.clone(),
                domain: fb.domain.clone(),
                module_id: fb.module_id.clone(),
                file_count: fb.file_count,
                total_bytes: fb.total_bytes,
                is_recommended_keep: !keep_a,
            },
            shared_files,
            only_in_a,
            only_in_b,
        });
    }

    match query.sort_by.as_str() {
        "overlap" => pairs.sort_by(|a, b| {
            b.coverage_pct
                .partial_cmp(&a.coverage_pct)
                .unwrap_or(Ordering::Equal)
                .then_with(|| b.reclaimable_bytes.cmp(&a.reclaimable_bytes))
        }),
        "files" => pairs.sort_by(|a, b| {
            b.overlap_files
                .cmp(&a.overlap_files)
                .then_with(|| b.reclaimable_bytes.cmp(&a.reclaimable_bytes))
        }),
        _ => pairs.sort_by(|a, b| {
            b.reclaimable_bytes
                .cmp(&a.reclaimable_bytes)
                .then_with(|| {
                    b.coverage_pct
                        .partial_cmp(&a.coverage_pct)
                        .unwrap_or(Ordering::Equal)
                })
        }),
    }

    let total_pairs = pairs.len();
    let total_reclaimable_bytes: i64 = pairs
        .iter()
        .filter(|p| !p.ignored)
        .map(|p| p.reclaimable_bytes)
        .sum();
    let limit = query.limit.clamp(1, 500);
    pairs.truncate(limit);

    Ok(FolderDuplicateReport {
        analyzed_folders,
        analyzed_assets,
        total_pairs,
        ignored_pairs_count,
        total_reclaimable_bytes,
        pairs,
        ad_suspects_total,
        ad_suspects_bytes,
        ad_suspects,
    })
}

pub fn ignore_folder_duplicate_pair(
    app: &AppHandle,
    pair_key: String,
    folder_a: String,
    folder_b: String,
) -> Result<(), String> {
    let conn = database(app)?;
    conn.execute(
        "INSERT OR REPLACE INTO folder_duplicate_ignores(pair_key, folder_a, folder_b, created_at)
         VALUES (?1, ?2, ?3, ?4)",
        params![pair_key, folder_a, folder_b, now_ts()],
    )
    .map_err(|e| format!("保存忽略记录失败: {e}"))?;
    Ok(())
}

pub fn unignore_folder_duplicate_pair(app: &AppHandle, pair_key: String) -> Result<(), String> {
    let conn = database(app)?;
    conn.execute(
        "DELETE FROM folder_duplicate_ignores WHERE pair_key = ?1",
        params![pair_key],
    )
    .map_err(|e| format!("取消忽略失败: {e}"))?;
    Ok(())
}

pub fn clear_ignored_folder_duplicates(app: &AppHandle) -> Result<usize, String> {
    let conn = database(app)?;
    conn.execute("DELETE FROM folder_duplicate_ignores", [])
        .map_err(|e| format!("清空忽略列表失败: {e}"))
}

#[cfg(test)]
mod tests {
    use super::*;

    fn test_db() -> Connection {
        let conn = Connection::open_in_memory().unwrap();
        conn.execute_batch(
            "CREATE TABLE assets (
                id TEXT PRIMARY KEY,
                domain TEXT NOT NULL,
                root_id TEXT NOT NULL,
                remote_path TEXT NOT NULL,
                file_name TEXT NOT NULL,
                parent_path TEXT NOT NULL,
                media_type TEXT NOT NULL,
                size_bytes INTEGER NOT NULL,
                etag TEXT,
                missing INTEGER NOT NULL DEFAULT 0
            );
            CREATE TABLE library_modules (
                id TEXT PRIMARY KEY,
                kind TEXT NOT NULL,
                name TEXT NOT NULL,
                remote_path TEXT NOT NULL,
                enabled INTEGER NOT NULL DEFAULT 1
            );",
        )
        .unwrap();
        ensure_schema(&conn).unwrap();
        conn.execute(
            "INSERT INTO library_modules(id, kind, name, remote_path, enabled) VALUES
             ('creators', 'creators', '创作者', '/115open/文件/创作者', 1),
             ('collections', 'collections', '合集', '/115open/文件/合集', 1)",
            [],
        )
        .unwrap();
        conn
    }

    fn insert_asset(
        conn: &Connection,
        id: &str,
        domain: &str,
        parent: &str,
        file: &str,
        size: i64,
        etag: Option<&str>,
    ) {
        let remote = format!("{parent}/{file}");
        conn.execute(
            "INSERT INTO assets(id, domain, root_id, remote_path, file_name, parent_path, media_type, size_bytes, etag, missing)
             VALUES (?1, ?2, 'r1', ?3, ?4, ?5, 'video', ?6, ?7, 0)",
            params![id, domain, remote, file, parent, size, etag],
        )
        .unwrap();
    }

    #[test]
    fn folds_noise_wrappers_and_excludes_ancestors() {
        assert_eq!(
            fold_noise_parent("/115open/文件/创作者/推特/【A】/合集1/视频"),
            "/115open/文件/创作者/推特/【A】/合集1"
        );
        assert!(is_ancestor_or_same(
            "/115open/文件/创作者/推特/【A】",
            "/115open/文件/创作者/推特/【A】/合集1"
        ));
    }

    #[test]
    fn detects_containment_pending_vs_vault_ignore_and_ads() {
        let conn = test_db();
        let big = 120 * 1024 * 1024;
        // Pending folder A with 2 videos (inside noise wrapper /视频)
        insert_asset(&conn, "p1", "pending", "/115open/待整理/批次1/新合集/视频", "clip1.mp4", big, Some("etag_1"));
        insert_asset(&conn, "p2", "pending", "/115open/待整理/批次1/新合集/视频", "clip2.mp4", big + 1, Some("etag_2"));
        // Vault folder B contains those 2 plus 1 extra video
        insert_asset(&conn, "v1", "vault", "/115open/文件/合集/自拍/老合集", "clip1_old.mp4", big, Some("etag_1"));
        insert_asset(&conn, "v2", "vault", "/115open/文件/合集/自拍/老合集", "clip2_old.mp4", big + 1, Some("etag_2"));
        insert_asset(&conn, "v3", "vault", "/115open/文件/合集/自拍/老合集", "clip3_unique.mp4", big + 2, Some("etag_3"));
        // Ad suspect inside vault
        insert_asset(&conn, "ad1", "vault", "/115open/文件/合集/自拍/老合集", "澳门新葡京最新网址.url", 2048, None);

        let report = analyze_from_connection(
            &conn,
            &FolderDuplicateQuery {
                scope: "pending_vs_vault".to_string(),
                min_overlap_pct: 50.0,
                ..Default::default()
            },
        )
        .unwrap();

        assert_eq!(report.pairs.len(), 1);
        let pair = &report.pairs[0];
        assert_eq!(pair.relation, "contains");
        assert!((pair.coverage_pct - 100.0).abs() < 0.2);
        assert_eq!(pair.overlap_files, 2);
        // Vault side is recommended to keep
        if pair.folder_a.domain == "vault" {
            assert!(pair.folder_a.is_recommended_keep);
            assert!(!pair.folder_b.is_recommended_keep);
        } else {
            assert!(pair.folder_b.is_recommended_keep);
        }
        assert_eq!(report.ad_suspects_total, 1);

        // Ignore persistence
        conn.execute(
            "INSERT INTO folder_duplicate_ignores(pair_key, folder_a, folder_b, created_at) VALUES (?1, ?2, ?3, 1)",
            params![pair.pair_key, pair.folder_a.folder_path, pair.folder_b.folder_path],
        )
        .unwrap();
        let filtered = analyze_from_connection(&conn, &FolderDuplicateQuery::default()).unwrap();
        assert_eq!(filtered.pairs.len(), 0);
        assert_eq!(filtered.ignored_pairs_count, 1);
    }
}
