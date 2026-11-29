use axum::{
    body::Body,
    extract::{Path, Json},
    http::{header::{CACHE_CONTROL, CONTENT_TYPE}, HeaderMap, HeaderValue, StatusCode},
    response::{IntoResponse, Response},
    Json as AxumJson,
};
use base64::{engine::general_purpose::{STANDARD, URL_SAFE_NO_PAD}, Engine};
use chrono::{DateTime, Utc};
use futures_util::StreamExt;
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use sha2::{Digest, Sha256};
use std::{
    collections::{HashMap, HashSet},
    fs::{self, File, OpenOptions},
    io::{self, Write},
    path::{Path as FsPath, PathBuf},
    sync::{LazyLock, Mutex},
    time::UNIX_EPOCH,
};

const MAX_UPLOAD_BYTES: u64 = 512 * 1024 * 1024;
const RELEASE_EXTENSIONS: [&str; 10] = [
    ".exe", ".msi", ".ipa", ".zip", ".dmg", ".apk", ".deb", ".appimage", ".7z", ".tar.gz",
];

static MANIFEST_LOCK: LazyLock<Mutex<()>> = LazyLock::new(|| Mutex::new(()));
static HASH_CACHE: LazyLock<Mutex<HashMap<(String, u64, i64), String>>> =
    LazyLock::new(|| Mutex::new(HashMap::new()));

#[derive(Clone, Debug, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ReleaseItem {
    pub id: String,
    pub platform: String,
    pub arch: Option<String>,
    pub version: String,
    pub file_name: String,
    pub download_url: String,
    pub latest_alias_url: Option<String>,
    pub size_bytes: u64,
    pub sha256: String,
    pub notes: String,
    pub signature: Option<String>,
    pub uploaded_at: i64,
    pub is_latest: bool,
    pub managed: bool,
}

#[derive(Clone, Debug, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ReleasesListResponse {
    pub items: Vec<ReleaseItem>,
    pub latest_by_platform: HashMap<String, ReleaseItem>,
    pub updater_manifest_url: Option<String>,
}

#[derive(Debug, Deserialize)]
#[serde(rename_all = "camelCase")]
struct UploadMeta {
    file_name: String,
    platform: String,
    arch: Option<String>,
    version: String,
    notes: Option<String>,
    signature: Option<String>,
    set_latest: Option<bool>,
    origin: Option<String>,
}

#[derive(Debug, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct SetLatestRequest {
    pub id: String,
    pub origin: Option<String>,
}

fn download_dir() -> PathBuf {
    PathBuf::from(std::env::var("PML_DOWNLOAD_DIR").unwrap_or_else(|_| "/data/downloads".to_owned()))
}

fn manifest_path(dir: &FsPath) -> PathBuf { dir.join("releases.json") }
fn static_manifest_path(dir: &FsPath) -> PathBuf { dir.join("latest.json") }

fn json_response(status: StatusCode, value: Value) -> Response {
    (status, [(CONTENT_TYPE, "application/json; charset=utf-8")], AxumJson(value)).into_response()
}

fn json_error(status: StatusCode, message: impl Into<String>) -> Response {
    json_response(status, json!({ "error": message.into() }))
}

fn cache_response(response: Response) -> Response {
    let mut response = response;
    response.headers_mut().insert(CACHE_CONTROL, HeaderValue::from_static("no-cache, no-store, must-revalidate"));
    response
}

fn encoded_file_name(file_name: &str) -> String {
    let mut output = String::new();
    for byte in file_name.as_bytes() {
        if byte.is_ascii_alphanumeric() || matches!(byte, b'-' | b'_' | b'.' | b'~') {
            output.push(*byte as char);
        } else {
            output.push('%');
            output.push_str(&format!("{:02X}", byte));
        }
    }
    output
}

fn download_url(file_name: &str) -> String {
    format!("/downloads/{}", encoded_file_name(file_name))
}

fn extension(file_name: &str) -> Option<&'static str> {
    let lower = file_name.to_ascii_lowercase();
    RELEASE_EXTENSIONS.iter().copied().find(|ext| lower.ends_with(ext))
}

fn split_extension(file_name: &str) -> (&str, &str) {
    let lower = file_name.to_ascii_lowercase();
    for ext in RELEASE_EXTENSIONS {
        if lower.ends_with(ext) {
            return (&file_name[..file_name.len() - ext.len()], &file_name[file_name.len() - ext.len()..]);
        }
    }
    file_name.rsplit_once('.').map(|(stem, _ext)| (stem, &file_name[stem.len()..])).unwrap_or((file_name, ""))
}

fn validate_platform(platform: &str) -> bool {
    matches!(platform, "windows" | "ios" | "macos" | "android" | "other")
}

fn is_reserved_name(file_name: &str) -> bool {
    let lower = file_name.to_ascii_lowercase();
    lower == "releases.json" || lower == "latest.json" || lower == "pml.ipa" || lower.starts_with("pml-win-latest.")
}

pub fn sanitize_file_name(value: &str) -> Result<String, String> {
    if value.is_empty() || value.chars().count() > 180 || value.starts_with('.') || value.contains("..")
        || value.contains('/') || value.contains('\\') || value.chars().any(char::is_control)
        || is_reserved_name(value) {
        return Err("文件名不合法".into());
    }
    let ext = extension(value).ok_or_else(|| "文件扩展名不受支持".to_owned())?;
    let ext_start = value.len() - ext.len();
    let stem = &value[..ext_start];
    let mut sanitized = String::with_capacity(value.len());
    for character in stem.chars() {
        if character.is_ascii_alphanumeric() || matches!(character, '.' | '_' | '-') {
            sanitized.push(character);
        } else {
            sanitized.push('_');
        }
    }
    if sanitized.is_empty() || sanitized == "." || sanitized == ".." {
        return Err("文件名不合法".into());
    }
    sanitized.push_str(&value[ext_start..]);
    if is_reserved_name(&sanitized) { return Err("文件名不允许使用保留名称".into()); }
    Ok(sanitized)
}

fn safe_disk_file_name(value: &str) -> Result<(), String> {
    if value.is_empty() || value == "." || value == ".." || value.contains("..") || value.contains('/')
        || value.contains('\\') || value.starts_with('.') || value.chars().any(char::is_control)
        || value.eq_ignore_ascii_case("releases.json") || value.eq_ignore_ascii_case("latest.json")
        || extension(value).is_none() {
        return Err("文件名不合法".into());
    }
    Ok(())
}

fn read_items(dir: &FsPath) -> Vec<ReleaseItem> {
    fs::read(manifest_path(dir))
        .ok()
        .and_then(|bytes| serde_json::from_slice::<Vec<ReleaseItem>>(&bytes).ok())
        .unwrap_or_default()
        .into_iter()
        .filter(|item| dir.join(&item.file_name).is_file())
        .collect()
}

fn modified_secs(path: &FsPath) -> i64 {
    fs::metadata(path).ok()
        .and_then(|meta| meta.modified().ok())
        .and_then(|time| time.duration_since(UNIX_EPOCH).ok())
        .map(|duration| duration.as_secs() as i64)
        .unwrap_or(0)
}

fn hash_file_cached(path: &FsPath, file_name: &str) -> io::Result<String> {
    let metadata = fs::metadata(path)?;
    let key = (file_name.to_owned(), metadata.len(), modified_secs(path));
    if let Some(value) = HASH_CACHE.lock().ok().and_then(|cache| cache.get(&key).cloned()) { return Ok(value); }
    let mut file = File::open(path)?;
    let mut hasher = Sha256::new();
    let mut sink = HashWriter(&mut hasher);
    io::copy(&mut file, &mut sink)?;
    let value = format!("{:x}", hasher.finalize());
    if let Ok(mut cache) = HASH_CACHE.lock() { cache.insert(key, value.clone()); }
    Ok(value)
}

struct HashWriter<'a>(&'a mut Sha256);
impl Write for HashWriter<'_> {
    fn write(&mut self, bytes: &[u8]) -> io::Result<usize> { self.0.update(bytes); Ok(bytes.len()) }
    fn flush(&mut self) -> io::Result<()> { Ok(()) }
}

fn untracked_item(path: &FsPath, file_name: &str) -> Option<ReleaseItem> {
    let lower = file_name.to_ascii_lowercase();
    if lower == "releases.json" || lower == "latest.json" || file_name.starts_with('.')
        || lower.ends_with(".tmp") || lower.ends_with(".pending") || lower.ends_with(".sig")
        || lower.starts_with("pml-win-latest.") || extension(file_name).is_none() {
        return None;
    }
    let metadata = fs::metadata(path).ok()?;
    let platform = if lower.ends_with(".ipa") { "ios" }
        else if lower.ends_with(".exe") || lower.ends_with(".msi") { "windows" }
        else if lower.ends_with(".apk") { "android" }
        else if lower.ends_with(".dmg") { "macos" }
        else { "other" };
    let is_pml_ipa = file_name.eq_ignore_ascii_case("pml.ipa");
    let version = if is_pml_ipa { "latest".to_owned() } else {
        let stem = split_extension(file_name).0;
        if lower.ends_with(".ipa") { stem.strip_prefix("pml-").unwrap_or(stem).to_owned() } else { stem.to_owned() }
    };
    Some(ReleaseItem {
        id: format!("disk:{file_name}"), platform: platform.to_owned(), arch: None, version,
        file_name: file_name.to_owned(), download_url: download_url(file_name),
        latest_alias_url: is_pml_ipa.then(|| "/downloads/pml.ipa".to_owned()), size_bytes: metadata.len(),
        sha256: hash_file_cached(path, file_name).unwrap_or_default(), notes: String::new(), signature: None,
        uploaded_at: modified_secs(path), is_latest: is_pml_ipa, managed: false,
    })
}

fn list_items() -> ReleasesListResponse {
    let _guard = MANIFEST_LOCK.lock().unwrap_or_else(|poisoned| poisoned.into_inner());
    let dir = download_dir();
    let _ = fs::create_dir_all(&dir);
    let managed = read_items(&dir);
    let managed_names: HashSet<String> = managed.iter().map(|item| item.file_name.to_ascii_lowercase()).collect();
    let has_managed_ios_latest = managed.iter().any(|item| item.platform == "ios" && item.is_latest);
    let mut items = managed;
    if let Ok(entries) = fs::read_dir(&dir) {
        for entry in entries.flatten() {
            let path = entry.path();
            let Some(name) = entry.file_name().to_str().map(str::to_owned) else { continue };
            if managed_names.contains(&name.to_ascii_lowercase()) { continue; }
            if name.eq_ignore_ascii_case("pml.ipa") && has_managed_ios_latest { continue; }
            if let Some(item) = untracked_item(&path, &name) { items.push(item); }
        }
    }
    items.sort_by(|a, b| b.is_latest.cmp(&a.is_latest).then_with(|| b.uploaded_at.cmp(&a.uploaded_at)));
    let mut latest_by_platform = HashMap::new();
    for item in &items {
        latest_by_platform.entry(item.platform.clone()).and_modify(|existing: &mut ReleaseItem| {
            if (!existing.is_latest && item.is_latest) || (existing.is_latest == item.is_latest && item.uploaded_at > existing.uploaded_at) {
                *existing = item.clone();
            }
        }).or_insert_with(|| item.clone());
    }
    let updater_manifest_url = items.iter().any(|item| item.platform == "windows" && item.signature.as_deref().is_some_and(|s| !s.trim().is_empty()))
        .then(|| "/api/releases/updater-latest.json".to_owned());
    ReleasesListResponse { items, latest_by_platform, updater_manifest_url }
}

pub async fn list() -> Response { cache_response(AxumJson(list_items()).into_response()) }

fn latest_signed_windows(items: &[ReleaseItem]) -> Option<ReleaseItem> {
    let mut candidates: Vec<ReleaseItem> = items.iter().filter(|item| item.platform == "windows" && item.signature.as_deref().is_some_and(|s| !s.trim().is_empty())).cloned().collect();
    candidates.sort_by(|a, b| b.is_latest.cmp(&a.is_latest).then_with(|| b.uploaded_at.cmp(&a.uploaded_at)));
    candidates.into_iter().next()
}

fn absolute_origin(headers: &HeaderMap) -> String {
    let proto = headers.get("x-forwarded-proto").and_then(|v| v.to_str().ok()).and_then(|v| v.split(',').next()).map(str::trim).filter(|v| *v == "http" || *v == "https").unwrap_or("http");
    let host = headers
        .get("host")
        .and_then(|v| v.to_str().ok())
        .map(str::trim)
        .filter(|v| !v.is_empty() && !v.chars().any(|c| c.is_control() || c.is_whitespace() || c == '/'))
        .unwrap_or("127.0.0.1:18080");
    format!("{proto}://{host}")
}

fn normalize_origin(origin: &str) -> String {
    let trimmed = origin.trim().trim_end_matches('/');
    match url::Url::parse(trimmed) {
        Ok(parsed) if matches!(parsed.scheme(), "http" | "https") && parsed.host().is_some() => {
            parsed.origin().ascii_serialization()
        }
        _ => String::new(),
    }
}

fn updater_json(item: &ReleaseItem, origin: &str) -> Value {
    json!({
        "version": item.version,
        "notes": item.notes,
        "pub_date": DateTime::<Utc>::from_timestamp(item.uploaded_at, 0).unwrap_or_else(|| Utc::now()).to_rfc3339(),
        "platforms": { "windows-x86_64": {
            "signature": item.signature.as_deref().unwrap_or_default().trim(),
            "url": format!("{}/downloads/{}", normalize_origin(origin), encoded_file_name(&item.file_name)),
        }}
    })
}

pub async fn updater_latest(headers: HeaderMap) -> Response {
    let _guard = MANIFEST_LOCK.lock().unwrap_or_else(|poisoned| poisoned.into_inner());
    let dir = download_dir();
    let item = latest_signed_windows(&read_items(&dir));
    let Some(item) = item else { return cache_response(json_error(StatusCode::NOT_FOUND, "暂无可用的 Windows 自动更新版本")); };
    cache_response(json_response(StatusCode::OK, updater_json(&item, &absolute_origin(&headers))))
}

fn atomic_write(path: &FsPath, bytes: &[u8]) -> io::Result<()> {
    let temporary = path.with_extension(format!("{}.tmp", path.extension().and_then(|v| v.to_str()).unwrap_or("")));
    let _ = fs::remove_file(&temporary);
    let result = (|| {
        let mut file = OpenOptions::new().write(true).create_new(true).open(&temporary)?;
        file.write_all(bytes)?;
        file.sync_all()?;
        drop(file);
        match fs::rename(&temporary, path) {
            Ok(()) => Ok(()),
            Err(first_error) if path.exists() => {
                fs::remove_file(path)?;
                fs::rename(&temporary, path).map_err(|_| first_error)
            }
            Err(error) => Err(error),
        }
    })();
    let _ = fs::remove_file(&temporary);
    result
}

fn save_items(dir: &FsPath, items: &[ReleaseItem]) -> io::Result<()> {
    atomic_write(&manifest_path(dir), serde_json::to_vec_pretty(items).map_err(io::Error::other)?.as_slice())
}

fn copy_alias(source: &FsPath, alias: &FsPath) -> io::Result<()> {
    let pending = alias.with_extension(format!("{}.pending", alias.extension().and_then(|v| v.to_str()).unwrap_or("")));
    let result = (|| {
        fs::copy(source, &pending)?;
        match fs::rename(&pending, alias) {
            Ok(()) => Ok(()),
            Err(first_error) if alias.exists() => {
                fs::remove_file(alias)?;
                fs::rename(&pending, alias).map_err(|_| first_error)
            }
            Err(error) => Err(error),
        }
    })();
    let _ = fs::remove_file(&pending);
    result
}

fn clear_aliases(dir: &FsPath, platform: &str) {
    if platform == "ios" { let _ = fs::remove_file(dir.join("pml.ipa")); }
    if platform == "windows" {
        for ext in ["exe", "msi"] { let _ = fs::remove_file(dir.join(format!("pml-win-latest.{ext}"))); }
    }
}

fn update_alias_for_item(dir: &FsPath, item: &mut ReleaseItem) -> io::Result<()> {
    clear_aliases(dir, &item.platform);
    if item.platform == "ios" && extension(&item.file_name) == Some(".ipa") {
        copy_alias(&dir.join(&item.file_name), &dir.join("pml.ipa"))?;
        item.latest_alias_url = Some("/downloads/pml.ipa".to_owned());
    } else if item.platform == "windows" {
        if let Some(ext) = extension(&item.file_name).filter(|ext| *ext == ".exe" || *ext == ".msi") {
            let alias = format!("pml-win-latest{ext}");
            copy_alias(&dir.join(&item.file_name), &dir.join(&alias))?;
            item.latest_alias_url = Some(format!("/downloads/{alias}"));
        }
    }
    Ok(())
}

fn update_static_manifest(dir: &FsPath, items: &[ReleaseItem], origin: &str) -> io::Result<bool> {
    if let Some(item) = latest_signed_windows(items) {
        atomic_write(&static_manifest_path(dir), serde_json::to_vec(&updater_json(&item, origin)).map_err(io::Error::other)?.as_slice())?;
        Ok(true)
    } else {
        let removed = static_manifest_path(dir).exists();
        let _ = fs::remove_file(static_manifest_path(dir));
        Ok(removed)
    }
}

fn decode_meta(value: &str) -> Result<UploadMeta, String> {
    let bytes = STANDARD.decode(value).or_else(|_| URL_SAFE_NO_PAD.decode(value)).map_err(|_| "X-Release-Meta 编码无效".to_owned())?;
    serde_json::from_slice(&bytes).map_err(|_| "X-Release-Meta JSON 无效".to_owned())
}

fn unique_file_name(dir: &FsPath, file_name: &str, short_id: &str) -> String {
    if !dir.join(file_name).exists() { return file_name.to_owned(); }
    let (stem, ext) = split_extension(file_name);
    let mut candidate = format!("{}-{}{}", stem, short_id, ext);
    while dir.join(&candidate).exists() {
        candidate = format!("{}-{:08x}{}", stem, rand::random::<u32>(), ext);
    }
    candidate
}

pub async fn upload(headers: HeaderMap, body: Body) -> Response {
    let meta_header = match headers.get("x-release-meta").and_then(|v| v.to_str().ok()) {
        Some(value) => value,
        None => return json_error(StatusCode::BAD_REQUEST, "缺少 X-Release-Meta"),
    };
    let meta = match decode_meta(meta_header) { Ok(meta) => meta, Err(error) => return json_error(StatusCode::BAD_REQUEST, error) };
    let file_name = match sanitize_file_name(meta.file_name.trim()) { Ok(value) => value, Err(error) => return json_error(StatusCode::BAD_REQUEST, error) };
    if !validate_platform(meta.platform.trim()) { return json_error(StatusCode::BAD_REQUEST, "平台不合法"); }
    let platform = meta.platform.trim().to_owned();
    let version = meta.version.trim().to_owned();
    if version.is_empty() || version.chars().count() > 64 { return json_error(StatusCode::BAD_REQUEST, "版本号不合法"); }
    let dir = download_dir();
    if let Err(error) = fs::create_dir_all(&dir) { return json_error(StatusCode::INTERNAL_SERVER_ERROR, error.to_string()); }
    let upload_id = format!("{:016x}", rand::random::<u64>());
    let temporary = dir.join(format!(".upload-{upload_id}.tmp"));
    let mut file = match OpenOptions::new().write(true).create_new(true).open(&temporary) { Ok(file) => file, Err(error) => return json_error(StatusCode::INTERNAL_SERVER_ERROR, error.to_string()) };
    let mut hasher = Sha256::new();
    let mut total = 0u64;
    let stream_result: Result<(), String> = async {
        let mut stream = body.into_data_stream();
        while let Some(chunk) = stream.next().await {
            let chunk = chunk.map_err(|error| error.to_string())?;
            total = total.saturating_add(chunk.len() as u64);
            if total > MAX_UPLOAD_BYTES { return Err("上传文件超过 512 MiB 限制".into()); }
            file.write_all(&chunk).map_err(|error| error.to_string())?;
            hasher.update(&chunk);
        }
        file.sync_all().map_err(|error| error.to_string())?;
        Ok(())
    }.await;
    drop(file);
    if let Err(error) = stream_result { let _ = fs::remove_file(&temporary); return json_error(StatusCode::BAD_REQUEST, error); }
    if total == 0 { let _ = fs::remove_file(&temporary); return json_error(StatusCode::BAD_REQUEST, "上传文件不能为空"); }
    let _guard = MANIFEST_LOCK.lock().unwrap_or_else(|poisoned| poisoned.into_inner());
    let stored_file_name = unique_file_name(&dir, &file_name, &upload_id[..8]);
    let destination = dir.join(&stored_file_name);
    if let Err(error) = fs::rename(&temporary, &destination) { let _ = fs::remove_file(&temporary); return json_error(StatusCode::INTERNAL_SERVER_ERROR, error.to_string()); }
    let mut items = read_items(&dir);
    let set_latest = meta.set_latest.unwrap_or(true);
    if set_latest {
        for existing in items.iter_mut().filter(|item| item.platform == platform) { existing.is_latest = false; existing.latest_alias_url = None; }
        clear_aliases(&dir, &platform);
    }
    let item = ReleaseItem {
        id: format!("release:{upload_id}"), platform, arch: meta.arch,
        version: version.to_owned(), file_name: stored_file_name.clone(), download_url: download_url(&stored_file_name),
        latest_alias_url: None, size_bytes: total, sha256: format!("{:x}", hasher.finalize()), notes: meta.notes.unwrap_or_default(),
        signature: meta.signature.filter(|value| !value.trim().is_empty()), uploaded_at: Utc::now().timestamp(),
        is_latest: set_latest, managed: true,
    };
    items.push(item.clone());
    let mut current = item.clone();
    if set_latest { if let Err(error) = update_alias_for_item(&dir, &mut current) { return json_error(StatusCode::INTERNAL_SERVER_ERROR, error.to_string()); } if let Some(saved) = items.iter_mut().find(|saved| saved.id == current.id) { *saved = current.clone(); } }
    let origin = meta.origin.as_deref().map(normalize_origin).filter(|value| !value.is_empty()).unwrap_or_else(|| absolute_origin(&headers));
    let updater_updated = match update_static_manifest(&dir, &items, &origin) {
        Ok(value) => {
            if let Err(error) = save_items(&dir, &items) { return json_error(StatusCode::INTERNAL_SERVER_ERROR, error.to_string()); }
            value && current.platform == "windows" && current.signature.is_some()
        }
        Err(error) => return json_error(StatusCode::INTERNAL_SERVER_ERROR, error.to_string()),
    };
    json_response(StatusCode::OK, json!({ "ok": true, "item": current, "updaterManifestUpdated": updater_updated }))
}

pub async fn set_latest(headers: HeaderMap, Json(payload): Json<SetLatestRequest>) -> Response {
    let dir = download_dir();
    let _guard = MANIFEST_LOCK.lock().unwrap_or_else(|poisoned| poisoned.into_inner());
    let mut items = read_items(&dir);
    let Some(index) = items.iter().position(|item| item.id == payload.id && item.managed) else { return json_error(StatusCode::NOT_FOUND, "发布版本不存在"); };
    let platform = items[index].platform.clone();
    for item in items.iter_mut().filter(|item| item.platform == platform) { item.is_latest = false; item.latest_alias_url = None; }
    clear_aliases(&dir, &platform);
    items[index].is_latest = true;
    let mut current = items[index].clone();
    if let Err(error) = update_alias_for_item(&dir, &mut current) { return json_error(StatusCode::INTERNAL_SERVER_ERROR, error.to_string()); }
    items[index] = current.clone();
    let origin = payload.origin.as_deref().map(normalize_origin).filter(|value| !value.is_empty()).unwrap_or_else(|| absolute_origin(&headers));
    if let Err(error) = update_static_manifest(&dir, &items, &origin).and_then(|_| save_items(&dir, &items)) { return json_error(StatusCode::INTERNAL_SERVER_ERROR, error.to_string()); }
    json_response(StatusCode::OK, json!({ "ok": true, "item": current }))
}

pub async fn delete(headers: HeaderMap, Path(id): Path<String>) -> Response {
    let dir = download_dir();
    let _guard = MANIFEST_LOCK.lock().unwrap_or_else(|poisoned| poisoned.into_inner());
    let mut items = read_items(&dir);
    if let Some(index) = items.iter().position(|item| item.id == id && item.managed) {
        let removed = items.remove(index);
        let _ = fs::remove_file(dir.join(&removed.file_name));
        if removed.is_latest {
            clear_aliases(&dir, &removed.platform);
            if let Some(next_index) = items.iter().enumerate().filter(|(_, item)| item.platform == removed.platform && item.managed).max_by_key(|(_, item)| item.uploaded_at).map(|(index, _)| index) {
                items[next_index].is_latest = true;
                let mut promoted = items[next_index].clone();
                if update_alias_for_item(&dir, &mut promoted).is_ok() { items[next_index] = promoted; }
            }
        }
        if let Err(error) = update_static_manifest(&dir, &items, &absolute_origin(&headers)).and_then(|_| save_items(&dir, &items)) { return json_error(StatusCode::INTERNAL_SERVER_ERROR, error.to_string()); }
        return json_response(StatusCode::OK, json!({ "ok": true }));
    }
    let Some(file_name) = id.strip_prefix("disk:") else { return json_error(StatusCode::NOT_FOUND, "发布版本不存在"); };
    if let Err(error) = safe_disk_file_name(file_name) { return json_error(StatusCode::BAD_REQUEST, error); }
    let path = dir.join(file_name);
    let is_regular = fs::symlink_metadata(&path).map(|m| m.is_file()).unwrap_or(false);
    if !is_regular { return json_error(StatusCode::NOT_FOUND, "文件不存在"); }
    if let Err(error) = fs::remove_file(path) { return json_error(StatusCode::INTERNAL_SERVER_ERROR, error.to_string()); }
    json_response(StatusCode::OK, json!({ "ok": true }))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn sanitizes_names_and_rejects_traversal() {
        assert_eq!(sanitize_file_name("my app!.exe").unwrap(), "my_app_.exe");
        assert!(sanitize_file_name("../evil.exe").is_err());
        assert!(sanitize_file_name(".hidden.exe").is_err());
        assert!(sanitize_file_name("releases.json").is_err());
    }

    #[test]
    fn persists_manifest_atomically() {
        let dir = std::env::temp_dir().join(format!("pml-release-test-{}", rand::random::<u64>()));
        fs::create_dir_all(&dir).unwrap();
        let item = ReleaseItem { id: "release:test".into(), platform: "windows".into(), arch: Some("x86_64".into()), version: "1".into(), file_name: "pml.exe".into(), download_url: "/downloads/pml.exe".into(), latest_alias_url: None, size_bytes: 1, sha256: "abc".into(), notes: "n".into(), signature: Some("sig".into()), uploaded_at: 1, is_latest: true, managed: true };
        fs::write(dir.join("pml.exe"), b"x").unwrap();
        save_items(&dir, std::slice::from_ref(&item)).unwrap();
        assert_eq!(read_items(&dir)[0].id, item.id);
        fs::remove_dir_all(dir).unwrap();
    }

    #[test]
    fn generates_tauri_updater_json() {
        let item = ReleaseItem { id: "x".into(), platform: "windows".into(), arch: None, version: "1.2.3".into(), file_name: "pml win.exe".into(), download_url: String::new(), latest_alias_url: None, size_bytes: 0, sha256: String::new(), notes: "notes".into(), signature: Some(" sig ".into()), uploaded_at: 0, is_latest: true, managed: true };
        let value = updater_json(&item, "https://example.com/");
        assert_eq!(value["version"], "1.2.3");
        assert_eq!(value["platforms"]["windows-x86_64"]["signature"], "sig");
        assert_eq!(value["platforms"]["windows-x86_64"]["url"], "https://example.com/downloads/pml%20win.exe");
    }
}
