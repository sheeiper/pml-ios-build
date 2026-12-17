//! Provider scanning and module directory snapshots.
use rusqlite::{params, Connection, OptionalExtension};
use serde::{Deserialize, Serialize};
use std::{
    collections::{HashMap, HashSet},
    sync::{Mutex as StdMutex, OnceLock},
    time::{SystemTime, UNIX_EPOCH},
};

use crate::{library_db, library_modules, media_library, AppHandle, State};

#[derive(Clone, Debug, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct MovieDbSyncProgress {
    pub running: bool,
    pub mode: String,
    pub phase: String,
    pub scanned_dirs: usize,
    pub discovered_dirs: usize,
    pub skipped_dirs: usize,
    pub found_files: usize,
    pub current_dir: Option<String>,
    pub started_at: Option<i64>,
    pub finished_at: Option<i64>,
    pub error: Option<String>,
    pub diff: Option<crate::jav_scraper::MovieSyncDiffSummary>,
}

impl Default for MovieDbSyncProgress {
    fn default() -> Self {
        Self {
            running: false,
            mode: "incremental".to_string(),
            phase: "idle".to_string(),
            scanned_dirs: 0,
            discovered_dirs: 0,
            skipped_dirs: 0,
            found_files: 0,
            current_dir: None,
            started_at: None,
            finished_at: None,
            error: None,
            diff: None,
        }
    }
}

static MOVIE_DB_SYNC_PROGRESS: OnceLock<StdMutex<MovieDbSyncProgress>> = OnceLock::new();

fn sync_progress_lock() -> &'static StdMutex<MovieDbSyncProgress> {
    MOVIE_DB_SYNC_PROGRESS.get_or_init(|| StdMutex::new(MovieDbSyncProgress::default()))
}

pub fn get_movie_db_sync_progress() -> MovieDbSyncProgress {
    sync_progress_lock()
        .lock()
        .map(|g| g.clone())
        .unwrap_or_default()
}

pub fn start_movie_db_sync_progress(mode: &str) -> MovieDbSyncProgress {
    let ts = now();
    if let Ok(mut g) = sync_progress_lock().lock() {
        *g = MovieDbSyncProgress {
            running: true,
            mode: mode.to_string(),
            phase: "scanning".to_string(),
            scanned_dirs: 0,
            discovered_dirs: 1,
            skipped_dirs: 0,
            found_files: 0,
            current_dir: None,
            started_at: Some(ts),
            finished_at: None,
            error: None,
            diff: None,
        };
        return g.clone();
    }
    MovieDbSyncProgress::default()
}

pub fn set_movie_db_sync_phase(phase: &str) {
    if let Ok(mut g) = sync_progress_lock().lock() {
        if g.running {
            g.phase = phase.to_string();
        }
    }
}

pub fn finish_movie_db_sync_progress(diff: crate::jav_scraper::MovieSyncDiffSummary) {
    let ts = now();
    if let Ok(mut g) = sync_progress_lock().lock() {
        g.running = false;
        g.phase = "done".to_string();
        if g.discovered_dirs < g.scanned_dirs {
            g.discovered_dirs = g.scanned_dirs;
        }
        g.current_dir = None;
        g.finished_at = Some(ts);
        g.error = None;
        g.diff = Some(diff);
    }
}

pub fn fail_movie_db_sync_progress(err: String) {
    let ts = now();
    if let Ok(mut g) = sync_progress_lock().lock() {
        g.running = false;
        g.phase = "error".to_string();
        g.current_dir = None;
        g.finished_at = Some(ts);
        g.error = Some(err);
    }
}

fn note_sync_dir_progress(
    current_dir: &str,
    added_dirs: usize,
    skipped: usize,
    found_files_delta: usize,
) {
    if let Ok(mut g) = sync_progress_lock().lock() {
        if !g.running {
            return;
        }
        g.phase = "scanning".to_string();
        g.scanned_dirs += 1;
        g.discovered_dirs = (g.discovered_dirs + added_dirs).max(g.scanned_dirs);
        g.skipped_dirs += skipped;
        g.found_files += found_files_delta;
        g.current_dir = Some(current_dir.to_string());
    }
}

#[derive(Clone, Debug, Default, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct ScanSummary {
    pub module_id: String,
    pub scan_id: String,
    pub scanned: i64,
    pub added: i64,
    pub updated: i64,
    pub missing: i64,
    pub deleted: i64,
}

fn now() -> i64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap_or_default()
        .as_secs() as i64
}

fn stable_id(prefix: &str, value: &str) -> String {
    let mut hash: u64 = 0xcbf29ce484222325;
    for byte in value.as_bytes() {
        hash ^= *byte as u64;
        hash = hash.wrapping_mul(0x100000001b3);
    }
    format!("{prefix}-{hash:016x}")
}

pub async fn sync_movie_paths(
    app: AppHandle,
    state: State<'_, media_library::MediaLibraryState>,
    paths: &[String],
    recursive: bool,
    incremental: bool,
) -> Result<(usize, i64, i64, i64), String> {
    let modules =
        library_modules::module_paths(&library_db::open(&app)?, true).map_err(|e| e.to_string())?;
    let mut targets = Vec::<(String, String)>::new();
    for module in modules.iter().filter(|m| m.kind == "movies") {
        for root in &module.paths {
            if paths.is_empty() && recursive {
                targets.push((module.id.clone(), root.clone()));
            }
            for path in paths.iter().map(|p| p.trim().trim_end_matches('/')) {
                if path.is_empty() {
                    continue;
                }
                if library_modules::path_under(path, root) {
                    if library_modules::resolve_path(&modules, path)
                        .is_some_and(|m| m.id == module.id)
                    {
                        targets.push((module.id.clone(), path.to_owned()));
                    }
                } else if recursive && library_modules::path_under(root, path) {
                    targets.push((module.id.clone(), root.clone()));
                }
            }
        }
    }
    targets.sort();
    targets.dedup();
    let mut totals = (0, 0, 0, 0);
    for (id, target) in targets {
        let result = scan_provider_tree(
            app.clone(),
            state.clone(),
            &id,
            "movies",
            &target,
            recursive,
            incremental,
        )
        .await?;
        totals.0 += 1;
        totals.1 += result.added;
        totals.2 += result.updated;
        totals.3 += result.missing + result.deleted;
    }
    Ok(totals)
}

pub(crate) fn media_type_for_kind(module_kind: &str, path: &str) -> Option<&'static str> {
    let extension = path
        .rsplit_once('.')
        .map(|(_, extension)| extension.to_ascii_lowercase())
        .unwrap_or_default();
    if module_kind == "comics" {
        return match extension.as_str() {
            "zip" | "cbz" | "rar" | "cbr" | "7z" | "pdf" => Some("comicArchive"),
            "jpg" | "jpeg" | "png" | "webp" | "gif" | "heic" | "heif" | "avif" | "bmp" | "tif"
            | "tiff" | "jxl" | "svg" => Some("comicPage"),
            _ => None,
        };
    }
    match extension.as_str() {
        "jpg" | "jpeg" | "png" | "webp" | "gif" | "heic" | "heif" | "avif" | "bmp" | "tif"
        | "tiff" | "jxl" | "svg" => Some("image"),
        "mp4" | "mkv" | "mov" | "avi" | "wmv" | "flv" | "rmvb" | "rm" | "mpg" | "mpeg" | "vob"
        | "asf" | "3gp" | "f4v" | "webm" | "m4v" | "ts" | "m2ts" | "mts" | "m4s" => Some("video"),
        "zip" | "cbz" | "rar" | "cbr" | "7z" | "pdf" => Some("comicArchive"),
        _ => None,
    }
}

fn load_prunable_leaf_subdirs(
    connection: &Connection,
    module_id: &str,
) -> Result<HashMap<String, (Option<String>, Option<String>)>, String> {
    // 115 / CloudDrive2 仅在直接父目录增删项时更新该目录自身的 modified_at / etag，
    // 不会向上冒泡更新祖先目录。因此增量扫描只允许剪枝上次快照中不含子目录的“叶子目录”。
    let mut stmt = connection
        .prepare(
            "SELECT e.remote_path, e.modified_at, e.etag
             FROM provider_directory_entries e
             JOIN provider_directory_snapshots s
               ON s.module_id = e.module_id AND s.parent_path = e.remote_path
             WHERE e.module_id = ?1 AND e.is_directory = 1
               AND NOT EXISTS (
                   SELECT 1 FROM provider_directory_entries child
                   WHERE child.module_id = e.module_id
                     AND child.parent_path = e.remote_path
                     AND child.is_directory = 1
               )",
        )
        .map_err(|e| e.to_string())?;
    let rows = stmt
        .query_map(params![module_id], |row| {
            Ok((
                row.get::<_, String>(0)?,
                (
                    row.get::<_, Option<String>>(1)?,
                    row.get::<_, Option<String>>(2)?,
                ),
            ))
        })
        .map_err(|e| e.to_string())?;
    Ok(rows.filter_map(Result::ok).collect())
}

fn should_prune_incremental_subdir(
    entry: &media_library::ProviderEntry,
    cached_leaf_subdirs: &HashMap<String, (Option<String>, Option<String>)>,
) -> bool {
    if !entry.is_directory {
        return false;
    }
    let Some((cached_mod, cached_etag)) = cached_leaf_subdirs.get(&entry.path) else {
        return false;
    };
    let has_validator = entry.modified_at.is_some() || entry.etag.is_some();
    has_validator && entry.modified_at == *cached_mod && entry.etag == *cached_etag
}

pub(crate) async fn scan_provider_tree(
    app: AppHandle,
    state: State<'_, media_library::MediaLibraryState>,
    module_id: &str,
    module_kind: &str,
    folder_path: &str,
    recursive: bool,
    incremental: bool,
) -> Result<ScanSummary, String> {
    let modules = library_modules::module_paths(&library_db::open(&app)?, false)
        .map_err(|e| e.to_string())?;
    let start_path = media_library::normalize_remote_path(folder_path)?;
    let owner = library_modules::resolve_path(&modules, &start_path);
    if !owner.is_some_and(|owner| owner.id == module_id && owner.kind == module_kind) {
        return Err(format!("目录不属于模块 {module_id}：{start_path}"));
    }
    let scan_id = format!(
        "scan-path-{}-{}",
        module_id,
        SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .unwrap_or_default()
            .as_nanos()
    );
    {
        let connection = library_db::open(&app)?;
        connection
            .execute(
                "INSERT INTO scan_runs(id,module_id,status,started_at) VALUES(?1,?2,'running',?3)",
                params![scan_id, module_id, now()],
            )
            .map_err(|error| error.to_string())?;
    }

    // 增量扫描剪枝缓存：仅预加载已完成快照且无子目录的叶子目录（非叶子目录始终向下遍历，防止深层变动漏扫）
    let cached_subdirs: HashMap<String, (Option<String>, Option<String>)> =
        if incremental && recursive {
            let connection = library_db::open(&app)?;
            load_prunable_leaf_subdirs(&connection, module_id)?
        } else {
            HashMap::new()
        };

    let mut queue = std::collections::VecDeque::from([start_path.clone()]);
    let mut visited = HashSet::new();
    let mut files: Vec<(
        String,
        String,
        String,
        Option<String>,
        String,
        i64,
        Option<String>,
        Option<String>,
    )> = Vec::new();
    let mut listings = Vec::new();
    let fetched: Result<(), String> = async {
        const DIR_CONCURRENCY: usize = 4;
        while !queue.is_empty() {
            let mut batch = Vec::with_capacity(DIR_CONCURRENCY);
            while batch.len() < DIR_CONCURRENCY {
                let Some(directory) = queue.pop_front() else {
                    break;
                };
                if visited.insert(directory.clone()) {
                    batch.push(directory);
                }
            }
            if batch.is_empty() {
                break;
            }
            let futures = batch.into_iter().map(|directory| {
                let state_ref = state.clone();
                async move {
                    let res = media_library::list_provider_entries(state_ref, directory.clone())
                        .await
                        .map_err(|error| format!("目录读取失败 {directory}: {error}"));
                    (directory, res)
                }
            });
            let results = futures_util::future::join_all(futures).await;
            for (directory, res) in results {
                let entries = res?;
                validate_provider_listing(&directory, &entries)?;
                listings.push((directory.clone(), entries.clone()));
                let mut dir_queued = 0usize;
                let mut dir_skipped = 0usize;
                let mut dir_files = 0usize;
                for entry in entries {
                    if entry.is_directory {
                        if recursive
                            && library_modules::resolve_path(&modules, &entry.path)
                                .is_some_and(|m| m.id == module_id)
                        {
                            if incremental
                                && should_prune_incremental_subdir(&entry, &cached_subdirs)
                            {
                                // 叶子目录的修改时间与 etag 均未变化，且历史快照完整，安全跳过
                                dir_skipped += 1;
                                continue;
                            }
                            dir_queued += 1;
                            queue.push_back(entry.path);
                        }
                    } else if let Some(media_type) = media_type_for_kind(module_kind, &entry.path) {
                        let name = entry.name.clone();
                        let parent = parent_path(&entry.path);
                        dir_files += 1;
                        files.push((
                            entry.path,
                            name,
                            parent,
                            entry.etag,
                            media_type.to_owned(),
                            entry.size_bytes,
                            entry.modified_at,
                            None,
                        ));
                        if files.len() > 250_000 {
                            return Err("目录超过 250000 项".into());
                        }
                    }
                }
                note_sync_dir_progress(&directory, dir_queued, dir_skipped, dir_files);
            }
        }

        Ok(())
    }
    .await;
    if let Err(error) = fetched {
        let connection = library_db::open(&app)?;
        connection
            .execute(
                "UPDATE scan_runs SET status='failed',finished_at=?1,error=?2 WHERE id=?3",
                params![now(), error, scan_id],
            )
            .map_err(|error| error.to_string())?;
        return Err(error);
    }

    set_movie_db_sync_phase("writing");
    let connection = library_db::open(&app)?;
    let tx = connection
        .unchecked_transaction()
        .map_err(|error| error.to_string())?;
    let mut missing = 0i64;
    let mut deleted = 0i64;
    for (directory, entries) in &listings {
        let counts = reconcile_directory_snapshot(&tx, module_id, directory, entries)?;
        missing += counts.0;
        deleted += counts.1;
    }
    let mut added = 0i64;
    let mut updated = 0i64;
    for (remote_path, file_name, parent, etag, media_type, size_bytes, modified_at, _) in &files {
        let existing: Option<String> = tx
            .query_row(
                "SELECT id FROM assets WHERE module_id=?1 AND remote_path=?2",
                params![module_id, remote_path],
                |row| row.get(0),
            )
            .optional()
            .map_err(|error| error.to_string())?;
        let was_present = existing.is_some();
        let mut id =
            existing.unwrap_or_else(|| stable_id("asset", &format!("{module_id}|{remote_path}")));
        // The original ID can still belong to an asset moved elsewhere, with its history intact.
        if !was_present
            && tx
                .query_row(
                    "SELECT EXISTS(SELECT 1 FROM assets WHERE id=?1)",
                    [&id],
                    |r| r.get::<_, bool>(0),
                )
                .map_err(|e| e.to_string())?
        {
            id = stable_id("asset", &format!("{module_id}|{remote_path}|{scan_id}"));
        }
        tx.execute(
            "INSERT INTO assets(
                id,module_id,remote_path,file_name,parent_path,media_type,size_bytes,
                etag,content_hash,thumbnail_asset_id,duration_seconds,modified_at,missing,
                missing_since,missing_scan_count,first_seen_at,last_seen_at,last_scan_id
             ) VALUES(?1,?2,?3,?4,?5,?6,?7,?8,NULL,NULL,NULL,?9,0,NULL,0,?10,?10,?11)
             ON CONFLICT(id) DO UPDATE SET module_id=excluded.module_id,
                remote_path=excluded.remote_path, file_name=excluded.file_name,
                parent_path=excluded.parent_path, media_type=excluded.media_type,
                content_hash=CASE WHEN assets.size_bytes IS NOT excluded.size_bytes OR assets.etag IS NOT excluded.etag OR assets.modified_at IS NOT excluded.modified_at THEN NULL ELSE assets.content_hash END,
                 thumbnail_asset_id=CASE WHEN assets.size_bytes IS NOT excluded.size_bytes OR assets.etag IS NOT excluded.etag OR assets.modified_at IS NOT excluded.modified_at THEN NULL ELSE assets.thumbnail_asset_id END,
                 duration_seconds=CASE WHEN assets.size_bytes IS NOT excluded.size_bytes OR assets.etag IS NOT excluded.etag OR assets.modified_at IS NOT excluded.modified_at THEN NULL ELSE assets.duration_seconds END,
                 size_bytes=excluded.size_bytes, etag=excluded.etag, modified_at=excluded.modified_at,
                missing=0, missing_since=NULL, missing_scan_count=0,
                last_seen_at=excluded.last_seen_at, last_scan_id=excluded.last_scan_id",
            params![
                &id,
                module_id,
                remote_path,
                file_name,
                parent,
                media_type,
                size_bytes,
                etag,
                modified_at,
                now(),
                scan_id
            ],
        )
        .map_err(|error| error.to_string())?;
        if was_present {
            updated += 1;
        } else {
            added += 1;
        }
        if module_kind == "comics" && media_type == "comicArchive" {
            tx.execute(
                "INSERT INTO comic_archives(asset_id,page_count,updated_at) VALUES(?1,0,?2)
                 ON CONFLICT(asset_id) DO NOTHING",
                params![&id, now()],
            )
            .map_err(|error| error.to_string())?;
        }
    }

    tx.execute(
        "UPDATE scan_runs SET status='success', finished_at=?1, scanned_count=?2,
            added_count=?3, updated_count=?4, missing_count=?5, deleted_count=?6 WHERE id=?7",
        params![
            now(),
            files.len() as i64,
            added,
            updated,
            missing,
            deleted,
            scan_id
        ],
    )
    .map_err(|error| error.to_string())?;
    tx.commit().map_err(|error| error.to_string())?;
    Ok(ScanSummary {
        module_id: module_id.to_owned(),
        scan_id,
        scanned: files.len() as i64,
        added,
        updated,
        missing,
        deleted,
    })
}

/// Case-insensitive, numeric-aware name order: "第2集" sorts before "第10集".
/// Chinese characters are compared by code point here; clients that can use a
/// locale collator (pinyin) still re-sort locally for display.
fn natural_name_cmp(left: &str, right: &str) -> std::cmp::Ordering {
    let left: Vec<char> = left.to_lowercase().chars().collect();
    let right: Vec<char> = right.to_lowercase().chars().collect();
    let (mut i, mut j) = (0usize, 0usize);
    while i < left.len() && j < right.len() {
        if left[i].is_ascii_digit() && right[j].is_ascii_digit() {
            let start_left = i;
            while i < left.len() && left[i].is_ascii_digit() {
                i += 1;
            }
            let start_right = j;
            while j < right.len() && right[j].is_ascii_digit() {
                j += 1;
            }
            let a: String = left[start_left..i].iter().collect();
            let b: String = right[start_right..j].iter().collect();
            let a = a.trim_start_matches('0');
            let b = b.trim_start_matches('0');
            let ordering = a.len().cmp(&b.len()).then_with(|| a.cmp(b));
            if ordering != std::cmp::Ordering::Equal {
                return ordering;
            }
        } else {
            if left[i] != right[j] {
                return left[i].cmp(&right[j]);
            }
            i += 1;
            j += 1;
        }
    }
    (left.len() - i).cmp(&(right.len() - j))
}

fn validate_provider_listing(
    parent: &str,
    entries: &[media_library::ProviderEntry],
) -> Result<(), String> {
    let mut seen = HashSet::new();
    for entry in entries {
        if parent_path(&entry.path) != parent
            || entry.path.ends_with('/')
            || matches!(entry.path.rsplit('/').next(), Some("" | "." | ".."))
            || !seen.insert(&entry.path)
        {
            return Err(format!("目录返回了无效或重复的直接子项: {}", entry.path));
        }
    }
    Ok(())
}

pub(crate) fn has_directory_snapshot(
    connection: &Connection,
    module_id: &str,
    parent: &str,
) -> Result<bool, String> {
    connection
        .query_row(
            "SELECT 1 FROM provider_directory_snapshots WHERE module_id=?1 AND parent_path=?2",
            params![module_id, parent],
            |_| Ok(true),
        )
        .optional()
        .map(|value| value.unwrap_or(false))
        .map_err(|error| error.to_string())
}

fn prefix_range_bounds(parent: &str) -> (String, String) {
    // '/' is ASCII 47, '0' is ASCII 48, so [parent + "/", parent + "0") matches
    // every descendant path while allowing SQLite to use B-Tree index range seeks.
    let parent=parent.trim_end_matches('/');
    (format!("{parent}/"), format!("{parent}0"))
}

// Called only with a successful, complete direct listing, inside the asset transaction.
fn reconcile_directory_snapshot(
    tx: &rusqlite::Transaction,
    module_id: &str,
    parent: &str,
    entries: &[media_library::ProviderEntry],
) -> Result<(i64, i64), String> {
    validate_provider_listing(parent, entries)?;
    let (prefix, prefix_end) = prefix_range_bounds(parent);
    let mut candidates = HashSet::new();
    let mut old_dirs = HashSet::new();
    // Include inferred old children as well: databases predating snapshots still
    // need to reconcile removed folders, without assuming present folders empty.
    {
        let mut stmt_assets = tx.prepare_cached(
            "SELECT remote_path FROM assets WHERE module_id=?1 AND remote_path>=?2 AND remote_path<?3"
        ).map_err(|error| error.to_string())?;
        let rows = stmt_assets
            .query_map(params![module_id, &prefix, &prefix_end], |row| {
                row.get::<_, String>(0)
            })
            .map_err(|error| error.to_string())?;
        for row in rows {
            let path = row.map_err(|error| error.to_string())?;
            if let Some(relative) = path.strip_prefix(&prefix) {
                let mut parts = relative.splitn(2, '/');
                let child = parts.next().unwrap_or("");
                if !child.is_empty() {
                    let child_path = format!("{prefix}{child}");
                    if parts.next().is_some() {
                        old_dirs.insert(child_path.clone());
                    }
                    candidates.insert(child_path);
                }
            }
        }
    }
    {
        let mut stmt_entries = tx
            .prepare_cached(
                "SELECT remote_path, is_directory FROM provider_directory_entries
             WHERE module_id=?1 AND parent_path=?2",
            )
            .map_err(|error| error.to_string())?;
        let rows = stmt_entries
            .query_map(params![module_id, parent], |row| {
                Ok((row.get::<_, String>(0)?, row.get::<_, i64>(1)? != 0))
            })
            .map_err(|error| error.to_string())?;
        for row in rows {
            let (path, is_dir) = row.map_err(|error| error.to_string())?;
            if is_dir {
                old_dirs.insert(path.clone());
            }
            candidates.insert(path);
        }
    }

    let present: HashMap<&str, bool> = entries
        .iter()
        .map(|entry| (entry.path.as_str(), entry.is_directory))
        .collect();
    let mut missing = 0;
    let mut deleted = 0;
    let ts = now();
    let stale_cutoff = ts - 86400;
    for path in candidates {
        let kind = present.get(path.as_str()).copied();
        // Fast path: unchanged directory, or unchanged file that was never a directory.
        // Skip all invalidation SQL so full-library writes stay O(N) instead of O(N^2).
        if kind == Some(true) || (kind == Some(false) && !old_dirs.contains(&path)) {
            continue;
        }
        let (sub_start, sub_end) = prefix_range_bounds(&path);
        let absent = kind.is_none();
        // A file replacing a directory also invalidates its former descendants;
        // an absent entry invalidates both the exact file and any descendants.
        if absent {
            missing += tx.execute(
                "UPDATE assets SET missing=1,missing_since=COALESCE(missing_since,?1),missing_scan_count=missing_scan_count+1
                 WHERE module_id=?2 AND (remote_path=?3 OR (remote_path>=?4 AND remote_path<?5))",
                params![ts, module_id, &path, &sub_start, &sub_end],
            ).map_err(|error| error.to_string())? as i64;
            deleted += tx
                .execute(
                    "DELETE FROM assets WHERE module_id=?1 AND missing=1
                 AND (remote_path=?2 OR (remote_path>=?3 AND remote_path<?4))
                 AND (missing_scan_count>=2 OR missing_since<=?5)",
                    params![module_id, &path, &sub_start, &sub_end, stale_cutoff],
                )
                .map_err(|error| error.to_string())? as i64;
        } else {
            // File replaced a former directory: invalidate descendants only.
            missing += tx.execute(
                "UPDATE assets SET missing=1,missing_since=COALESCE(missing_since,?1),missing_scan_count=missing_scan_count+1
                 WHERE module_id=?2 AND remote_path>=?3 AND remote_path<?4",
                params![ts, module_id, &sub_start, &sub_end],
            ).map_err(|error| error.to_string())? as i64;
            deleted += tx
                .execute(
                    "DELETE FROM assets WHERE module_id=?1 AND missing=1
                 AND remote_path>=?2 AND remote_path<?3
                 AND (missing_scan_count>=2 OR missing_since<=?4)",
                    params![module_id, &sub_start, &sub_end, stale_cutoff],
                )
                .map_err(|error| error.to_string())? as i64;
        }
        tx.execute(
            "DELETE FROM provider_directory_snapshots WHERE module_id=?1
             AND (parent_path=?2 OR (parent_path>=?3 AND parent_path<?4))",
            params![module_id, &path, &sub_start, &sub_end],
        )
        .map_err(|error| error.to_string())?;
        tx.execute(
            "DELETE FROM provider_directory_entries WHERE module_id=?1
             AND (parent_path=?2 OR (parent_path>=?3 AND parent_path<?4))",
            params![module_id, &path, &sub_start, &sub_end],
        )
        .map_err(|error| error.to_string())?;
    }
    tx.execute(
        "DELETE FROM provider_directory_entries WHERE module_id=?1 AND parent_path=?2",
        params![module_id, parent],
    )
    .map_err(|error| error.to_string())?;
    for entry in entries {
        tx.execute(
            "INSERT INTO provider_directory_entries
            (module_id,parent_path,remote_path,name,is_directory,size_bytes,modified_at,etag)
            VALUES(?1,?2,?3,?4,?5,?6,?7,?8)",
            params![
                module_id,
                parent,
                entry.path,
                entry.name,
                entry.is_directory,
                entry.size_bytes,
                entry.modified_at,
                entry.etag
            ],
        )
        .map_err(|error| error.to_string())?;
    }
    tx.execute("INSERT INTO provider_directory_snapshots(module_id,parent_path,completed_at)
        VALUES(?1,?2,?3) ON CONFLICT(module_id,parent_path) DO UPDATE SET completed_at=excluded.completed_at",
        params![module_id, parent, ts]).map_err(|error| error.to_string())?;
    Ok((missing, deleted))
}

pub(crate) async fn list_children(
    app: &AppHandle,
    state: State<'_, media_library::MediaLibraryState>,
    path: &str,
    refresh: bool,
    sort: &str,
) -> Result<
    (
        Vec<media_library::RemoteBrowserEntry>,
        Option<ScanSummary>,
        bool,
    ),
    String,
> {
    let module = {
        let connection = library_db::open(app)?;
        let modules =
            library_modules::module_paths(&connection, false).map_err(|e| e.to_string())?;
        library_modules::resolve_path(&modules, path).cloned()
    };
    let (mut items, summary, from_cache) = if let Some(module) = module {
        let snapshot = has_directory_snapshot(&library_db::open(app)?, &module.id, path)?;
        let summary = if refresh || !snapshot {
            Some(
                scan_provider_tree(
                    app.clone(),
                    state,
                    &module.id,
                    &module.kind,
                    path,
                    false,
                    false,
                )
                .await?,
            )
        } else {
            None
        };
        (
            cached_children(app, &module, path)?,
            summary,
            snapshot && !refresh,
        )
    } else {
        (
            media_library::list_provider_entries(state, path.to_owned())
                .await?
                .into_iter()
                .map(|entry| live_entry(entry, ""))
                .collect(),
            None,
            false,
        )
    };
    items.sort_by(|left, right| {
        right.is_directory.cmp(&left.is_directory).then_with(|| {
            match sort {
                "newest" => right.modified_at.cmp(&left.modified_at),
                "size" => right.size_bytes.cmp(&left.size_bytes),
                _ => std::cmp::Ordering::Equal,
            }
            .then_with(|| natural_name_cmp(&left.name, &right.name))
            .then_with(|| left.path.cmp(&right.path))
        })
    });
    Ok((items, summary, from_cache))
}

pub(crate) fn live_entry(
    entry: media_library::ProviderEntry,
    kind: &str,
) -> media_library::RemoteBrowserEntry {
    let media_type = if entry.is_directory {
        None
    } else {
        media_type_for_kind(kind, &entry.path).map(str::to_owned)
    };
    media_library::RemoteBrowserEntry {
        path: entry.path,
        name: entry.name,
        is_directory: entry.is_directory,
        size_bytes: entry.size_bytes,
        modified_at: entry.modified_at,
        etag: entry.etag,
        media_type,
        asset_id: None,
        thumbnail_source: None,
        thumbnail_url: None,
        cover_asset_id: None,
        duration_seconds: None,
        progress_seconds: None,
        favorite: false,
        thumbnail_asset_id: None,
    }
}

fn cached_children(
    app: &AppHandle,
    module: &library_modules::ModulePaths,
    path: &str,
) -> Result<Vec<media_library::RemoteBrowserEntry>, String> {
    let db = library_db::open(app)?;
    let mut stmt = db.prepare(
        "SELECT e.remote_path,e.name,e.is_directory,e.size_bytes,e.modified_at,e.etag,
                a.id,a.media_type,a.duration_seconds,s.progress_seconds,coalesce(s.favorite,0),
                CASE WHEN e.is_directory<>0 THEN coalesce(d.cover_asset_id,(
                    SELECT child.id FROM assets child
                    WHERE child.module_id=e.module_id AND child.missing=0
                      AND child.remote_path>=e.remote_path||'/' AND child.remote_path<e.remote_path||'0'
                    ORDER BY CASE WHEN child.media_type IN ('image','comicPage') THEN 0 ELSE 1 END,
                             child.remote_path LIMIT 1
                )) END,a.thumbnail_asset_id
         FROM provider_directory_entries e
         LEFT JOIN assets a ON a.module_id=e.module_id AND a.remote_path=e.remote_path AND a.missing=0
         LEFT JOIN asset_state s ON s.asset_id=a.id
         LEFT JOIN directory_sync_state d ON d.module_id=e.module_id AND d.remote_path=e.remote_path
         WHERE e.module_id=?1 AND e.parent_path=?2",
    ).map_err(|err| err.to_string())?;
    let rows = stmt
        .query_map(params![module.id, path], |row| {
            let entry = media_library::ProviderEntry {
                path: row.get(0)?,
                name: row.get(1)?,
                is_directory: row.get(2)?,
                size_bytes: row.get(3)?,
                modified_at: row.get(4)?,
                etag: row.get(5)?,
            };
            let mut item = live_entry(entry, &module.kind);
            item.asset_id = row.get(6)?;
            item.media_type = row.get::<_, Option<String>>(7)?.or(item.media_type);
            item.duration_seconds = row.get(8)?;
            item.progress_seconds = row.get::<_, Option<f64>>(9)?.filter(|p| p.is_finite());
            item.favorite = row.get(10)?;
            item.cover_asset_id = row.get(11)?;
            item.thumbnail_asset_id = row.get(12)?;
            if let Some(id) = item.asset_id.as_ref().or(item.cover_asset_id.as_ref()) {
                item.thumbnail_source =
                    media_library::cached_asset_cover_url_with_conn(app, &db, id);
            }
            Ok(item)
        })
        .map_err(|err| err.to_string())?;
    rows.collect::<Result<_, _>>()
        .map_err(|err| err.to_string())
}

fn parent_path(path: &str) -> String {
    path.rsplit_once('/')
        .map(|(parent, _)| parent.to_owned())
        .unwrap_or_else(|| "/".to_owned())
}

pub(crate) fn search_cached(
    app: &AppHandle,
    db: &Connection,
    module: &library_modules::ModulePaths,
    path: &str,
    keywords: &str,
    offset: i64,
    limit: i64,
) -> Result<(Vec<media_library::RemoteBrowserEntry>, i64), String> {
    // A snapshot covers directories and non-media files. Include indexed files
    // whose parent has yet to be listed in the current provider cache.
    let source = "WITH entries AS (
        SELECT e.remote_path,e.name,e.is_directory,e.size_bytes,e.modified_at,e.etag
        FROM provider_directory_entries e JOIN provider_directory_snapshots snap
          ON snap.module_id=e.module_id AND snap.parent_path=e.parent_path
        WHERE e.module_id=?1 AND e.remote_path>=?2 AND e.remote_path<?3
        UNION ALL
        SELECT a.remote_path,a.file_name,0,a.size_bytes,a.modified_at,a.etag FROM assets a
        WHERE a.module_id=?1 AND a.missing=0 AND a.remote_path>=?2 AND a.remote_path<?3
          AND NOT EXISTS(SELECT 1 FROM provider_directory_snapshots snap
              WHERE snap.module_id=a.module_id AND snap.parent_path=a.parent_path)
    )";
    let (start, end) = if path == "/" {
        ("/".to_owned(), "0".to_owned())
    } else {
        prefix_range_bounds(path)
    };
    let total = db
        .query_row(
            &format!(
                "{source}
        SELECT count(*) FROM entries WHERE instr(lower(name),lower(?4))>0"
            ),
            params![module.id, start, end, keywords],
            |row| row.get(0),
        )
        .map_err(|err| err.to_string())?;
    let mut stmt = db.prepare(&format!("{source}
        SELECT e.remote_path,e.name,e.is_directory,e.size_bytes,e.modified_at,e.etag,
            a.id,a.media_type,a.duration_seconds,s.progress_seconds,coalesce(s.favorite,0),a.thumbnail_asset_id,d.cover_asset_id
        FROM entries e LEFT JOIN assets a ON a.module_id=?1 AND a.remote_path=e.remote_path AND a.missing=0
        LEFT JOIN asset_state s ON s.asset_id=a.id
        LEFT JOIN directory_sync_state d ON d.module_id=?1 AND d.remote_path=e.remote_path AND e.is_directory<>0
        WHERE instr(lower(e.name),lower(?4))>0
        ORDER BY e.is_directory DESC,e.name COLLATE NOCASE,e.remote_path LIMIT ?5 OFFSET ?6"
    )).map_err(|err| err.to_string())?;
    let rows = stmt
        .query_map(
            params![module.id, start, end, keywords, limit, offset],
            |row| {
                let entry = media_library::ProviderEntry {
                    path: row.get(0)?,
                    name: row.get(1)?,
                    is_directory: row.get(2)?,
                    size_bytes: row.get(3)?,
                    modified_at: row.get(4)?,
                    etag: row.get(5)?,
                };
                let mut item = live_entry(entry, &module.kind);
                item.asset_id = row.get(6)?;
                item.media_type = row.get::<_, Option<String>>(7)?.or(item.media_type);
                item.duration_seconds = row.get(8)?;
                item.progress_seconds = row.get::<_, Option<f64>>(9)?.filter(|p| p.is_finite());
                item.favorite = row.get(10)?;
                item.thumbnail_asset_id = row.get(11)?;
                item.cover_asset_id = row.get(12)?;
                if let Some(id) = item.asset_id.as_ref().or(item.cover_asset_id.as_ref()) {
                    item.thumbnail_source =
                        media_library::cached_asset_cover_url_with_conn(app, db, id);
                }
                Ok(item)
            },
        )
        .map_err(|err| err.to_string())?;
    let items = rows
        .collect::<Result<_, _>>()
        .map_err(|err| err.to_string())?;
    Ok((items, total))
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn empty_and_nonempty_directory_snapshots_are_module_scoped() {
        let mut db = library_db::test_db();
        let tx = db.transaction().unwrap();
        let entry = media_library::ProviderEntry {
            path: "/a/b.jpg".into(),
            name: "b.jpg".into(),
            is_directory: false,
            size_bytes: 1,
            modified_at: None,
            etag: None,
        };
        reconcile_directory_snapshot(&tx, "comics", "/a", &[entry]).unwrap();
        assert!(has_directory_snapshot(&tx, "comics", "/a").unwrap());
        assert!(!has_directory_snapshot(&tx, "creators", "/a").unwrap());
        reconcile_directory_snapshot(&tx, "comics", "/a", &[]).unwrap();
        assert!(has_directory_snapshot(&tx, "comics", "/a").unwrap());
        assert_eq!(
            tx.query_row("SELECT count(*) FROM provider_directory_entries", [], |r| r
                .get::<_, i64>(0))
                .unwrap(),
            0
        );
        assert_eq!(media_type_for_kind("comics", "/a/b.jpg"), Some("comicPage"));
        assert_eq!(media_type_for_kind("galleries", "/a/b.jpg"), Some("image"));
    }
}
