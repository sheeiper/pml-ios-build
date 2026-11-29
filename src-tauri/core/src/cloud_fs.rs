use crate::offline_download::{
    cd2_ensure_folder, cd2_grpc_call, cd2_login, encode_string_field, get_offline_download_config,
    now_ts, resolve_cd2_grpc_credentials,
};
use crate::AppHandle;
use percent_encoding::{utf8_percent_encode, AsciiSet, CONTROLS};
use rusqlite::params;
use serde_json::{json, Value};
use std::collections::HashSet;
use std::time::Duration;

const PATH_SEGMENT_ENCODE_SET: &AsciiSet = &CONTROLS
    .add(b' ')
    .add(b'"')
    .add(b'#')
    .add(b'%')
    .add(b'&')
    .add(b'+')
    .add(b'/')
    .add(b'<')
    .add(b'>')
    .add(b'?')
    .add(b'`')
    .add(b'{')
    .add(b'}')
    .add(b'\\');

fn clean_path(p: &str) -> String {
    let replaced = p.trim().replace('\\', "/");
    let mut parts: Vec<&str> = Vec::new();
    for seg in replaced.split('/') {
        if seg.is_empty() || seg == "." {
            continue;
        }
        parts.push(seg);
    }
    if parts.is_empty() {
        "/".to_string()
    } else {
        format!("/{}", parts.join("/"))
    }
}

fn parent_dir_of(path: &str) -> String {
    let c = clean_path(path);
    match c.rsplit_once('/') {
        Some(("", _)) | None => "/".to_string(),
        Some((parent, _)) => parent.to_string(),
    }
}

fn base_name_of(path: &str) -> String {
    let c = clean_path(path);
    c.rsplit('/').next().unwrap_or("").to_string()
}

fn encode_dav_path(remote_path: &str) -> String {
    let c = clean_path(remote_path);
    c.split('/')
        .map(|seg| utf8_percent_encode(seg, PATH_SEGMENT_ENCODE_SET).to_string())
        .collect::<Vec<_>>()
        .join("/")
}

fn creds(app: &AppHandle) -> Result<(String, String, String), String> {
    let c = crate::v2_config::open(app)?;
    resolve_cd2_grpc_credentials(&c)
}

fn invalidate_dir_cache(app: &AppHandle, dir_path: &str) {
    let clean = clean_path(dir_path);
    if let Ok(conn) = crate::v2_config::open(app) {
        let _ = conn.execute(
            "DELETE FROM provider_directory_entries WHERE path = ?1 OR parent_path = ?1",
            params![clean],
        );
    }
}

fn update_assets_after_rename_or_move(app: &AppHandle, old_path: &str, new_path: &str) {
    let old = clean_path(old_path);
    let new = clean_path(new_path);
    let new_parent = parent_dir_of(&new);
    let new_name = base_name_of(&new);
    let old_prefix = format!("{old}/");
    if let Ok(conn) = crate::v2_config::open(app) {
        let _ = conn.execute(
            "UPDATE assets
             SET remote_path = CASE
                     WHEN remote_path = ?1 THEN ?2
                     ELSE ?2 || substr(remote_path, length(?1) + 1)
                 END,
                 parent_path = CASE
                     WHEN remote_path = ?1 THEN ?3
                     WHEN parent_path = ?1 THEN ?2
                     WHEN substr(parent_path, 1, length(?5)) = ?5 THEN ?2 || substr(parent_path, length(?1) + 1)
                     ELSE parent_path
                 END,
                 file_name = CASE
                     WHEN remote_path = ?1 THEN ?4
                     ELSE file_name
                 END
             WHERE remote_path = ?1 OR substr(remote_path, 1, length(?5)) = ?5",
            params![old, new, new_parent, new_name, old_prefix],
        );
    }
}

fn purge_assets_after_delete(app: &AppHandle, deleted_path: &str) {
    let clean = clean_path(deleted_path);
    let prefix = format!("{clean}/");
    if let Ok(conn) = crate::v2_config::open(app) {
        let _ = conn.execute(
            "DELETE FROM assets WHERE remote_path = ?1 OR substr(remote_path, 1, length(?2)) = ?2",
            params![clean, prefix],
        );
    }
}

pub async fn upload_bytes_to_cloud(
    app: &AppHandle,
    target_dir: &str,
    file_name: &str,
    bytes: Vec<u8>,
) -> Result<String, String> {
    upload_file_bytes_to_cloud(app, target_dir, file_name, bytes).await
}

pub async fn upload_file_bytes_to_cloud(
    app: &AppHandle,
    target_dir: &str,
    file_name: &str,
    bytes: Vec<u8>,
) -> Result<String, String> {
    let clean_name = file_name.trim().replace(['/', '\\'], "_");
    if clean_name.is_empty() || clean_name == "." || clean_name == ".." {
        return Err("上传文件名无效".to_string());
    }
    let dir = clean_path(target_dir);
    if dir == "/" {
        return Err("不能直接上传到根目录".to_string());
    }
    let (origin, user, pass) = creds(app)?;
    let client = reqwest::Client::builder()
        .timeout(Duration::from_secs(300))
        .connect_timeout(Duration::from_secs(10))
        .build()
        .map_err(|e| format!("初始化上传客户端失败：{e}"))?;
    let token = cd2_login(&client, &origin, &user, &pass).await?;
    cd2_ensure_folder(&client, &origin, &token, &dir).await?;
    let remote = format!("{}/{}", dir.trim_end_matches('/'), clean_name);
    let url = format!("{}/dav{}", origin.trim_end_matches('/'), encode_dav_path(&remote));
    let res = client
        .put(&url)
        .basic_auth(&user, Some(&pass))
        .body(bytes)
        .send()
        .await
        .map_err(|e| format!("WebDAV 上传连接失败：{e}"))?;
    if !res.status().is_success() {
        let status = res.status();
        let body = res.text().await.unwrap_or_default();
        return Err(format!(
            "WebDAV 上传失败（HTTP {}）：{}",
            status.as_u16(),
            body.chars().take(180).collect::<String>()
        ));
    }
    invalidate_dir_cache(app, &dir);
    Ok(remote)
}

pub fn fs_mkdir(app: &AppHandle, parent_path: &str, name: &str) -> Result<Value, String> {
    let parent = clean_path(parent_path);
    let clean_name = name.trim();
    if parent == "/" {
        return Err("不支持在根挂载点直接创建文件夹".to_string());
    }
    if clean_name.is_empty()
        || clean_name == "."
        || clean_name == ".."
        || clean_name.contains('/')
        || clean_name.contains('\\')
    {
        return Err("文件夹名称无效".to_string());
    }
    let (origin, user, pass) = creds(app)?;
    let created = format!("{}/{}", parent.trim_end_matches('/'), clean_name);
    let created_clone = created.clone();
    let app_clone = app.clone();
    let parent_clone = parent.clone();
    let name_owned = clean_name.to_string();

    crate::rt::block_on(async move {
        let client = reqwest::Client::builder()
            .timeout(Duration::from_secs(20))
            .connect_timeout(Duration::from_secs(6))
            .build()
            .map_err(|e| e.to_string())?;
        let token = cd2_login(&client, &origin, &user, &pass).await?;
        let mut payload = Vec::new();
        encode_string_field(1, &parent_clone, &mut payload);
        encode_string_field(2, &name_owned, &mut payload);
        let res = cd2_grpc_call(&client, &origin, "CreateFolder", &payload, Some(&token)).await?;
        if res.grpc_status != 0 {
            return Err(format!("创建文件夹失败：{}", res.grpc_message));
        }
        invalidate_dir_cache(&app_clone, &parent_clone);
        Ok(json!({
            "ok": true,
            "path": created_clone,
            "createdPath": created_clone,
            "name": name_owned,
            "message": format!("已创建文件夹「{name_owned}」")
        }))
    })
}

pub fn fs_rename(app: &AppHandle, path: &str, new_name: &str) -> Result<Value, String> {
    let old = clean_path(path);
    let nn = new_name.trim();
    if old == "/" || old.split('/').filter(|s| !s.is_empty()).count() < 2 {
        return Err("安全拦截：禁止重命名根挂载目录".to_string());
    }
    if nn.is_empty() || nn == "." || nn == ".." || nn.contains('/') || nn.contains('\\') {
        return Err("新名称无效".to_string());
    }
    let parent = parent_dir_of(&old);
    let new = format!("{}/{}", parent.trim_end_matches('/'), nn);
    let (origin, user, pass) = creds(app)?;
    let app_clone = app.clone();
    let nn_owned = nn.to_string();

    crate::rt::block_on(async move {
        let client = reqwest::Client::builder()
            .timeout(Duration::from_secs(20))
            .connect_timeout(Duration::from_secs(6))
            .build()
            .map_err(|e| e.to_string())?;
        let token = cd2_login(&client, &origin, &user, &pass).await?;
        let mut payload = Vec::new();
        encode_string_field(1, &old, &mut payload);
        encode_string_field(2, &nn_owned, &mut payload);
        let res = cd2_grpc_call(&client, &origin, "RenameFile", &payload, Some(&token)).await?;
        if res.grpc_status != 0 {
            return Err(format!("重命名失败：{}", res.grpc_message));
        }
        update_assets_after_rename_or_move(&app_clone, &old, &new);
        invalidate_dir_cache(&app_clone, &parent);
        invalidate_dir_cache(&app_clone, &old);
        Ok(json!({
            "ok": true,
            "path": new,
            "newPath": new,
            "oldPath": old,
            "name": nn_owned,
            "message": format!("已重命名为「{nn_owned}」")
        }))
    })
}

pub fn fs_move(app: &AppHandle, paths: Vec<String>, target_dir: &str) -> Result<Value, String> {
    if paths.is_empty() {
        return Err("请选择要移动的文件或文件夹".to_string());
    }
    let target = clean_path(target_dir);
    if target == "/" {
        return Err("目标目录不能为根目录".to_string());
    }
    let (origin, user, pass) = creds(app)?;
    let app_clone = app.clone();

    crate::rt::block_on(async move {
        let client = reqwest::Client::builder()
            .timeout(Duration::from_secs(30))
            .connect_timeout(Duration::from_secs(6))
            .build()
            .map_err(|e| e.to_string())?;
        let token = cd2_login(&client, &origin, &user, &pass).await?;
        cd2_ensure_folder(&client, &origin, &token, &target).await?;

        let mut succeeded = 0usize;
        let mut errors: Vec<String> = Vec::new();
        let mut touched_dirs: HashSet<String> = HashSet::new();
        touched_dirs.insert(target.clone());

        for (idx, raw_path) in paths.iter().enumerate() {
            let src = clean_path(raw_path);
            if src == "/" || src == target || target.starts_with(&format!("{src}/")) {
                errors.push(format!("无法移动 {src} 到自身或子目录"));
                continue;
            }
            if idx > 0 {
                tokio::time::sleep(Duration::from_millis(300)).await;
            }
            let mut payload = Vec::new();
            encode_string_field(1, &src, &mut payload);
            encode_string_field(2, &target, &mut payload);
            match cd2_grpc_call(&client, &origin, "MoveFile", &payload, Some(&token)).await {
                Ok(res) if res.grpc_status == 0 => {
                    succeeded += 1;
                    let src_parent = parent_dir_of(&src);
                    touched_dirs.insert(src_parent);
                    let dest_path = format!("{}/{}", target.trim_end_matches('/'), base_name_of(&src));
                    update_assets_after_rename_or_move(&app_clone, &src, &dest_path);
                }
                Ok(res) => errors.push(format!("{src}: {}", res.grpc_message)),
                Err(e) => errors.push(format!("{src}: {e}")),
            }
        }

        for d in touched_dirs {
            invalidate_dir_cache(&app_clone, &d);
        }

        let failed_count = errors.len();
        let message = if failed_count == 0 {
            format!("已移动 {succeeded} 项至 {target}")
        } else {
            format!("移动完成：成功 {succeeded} 项，失败 {failed_count} 项")
        };

        Ok(json!({
            "ok": failed_count == 0,
            "succeeded": succeeded,
            "failed": failed_count,
            "movedCount": succeeded,
            "targetDir": target,
            "errors": errors,
            "message": message
        }))
    })
}

pub fn fs_delete(app: &AppHandle, paths: Vec<String>, permanent: bool) -> Result<Value, String> {
    if paths.is_empty() {
        return Err("请选择要删除的文件或文件夹".to_string());
    }
    let cfg = get_offline_download_config(app)?;
    let trash_batch_dir = format!("{}/FileManager/{}", cfg.trash_path.trim_end_matches('/'), now_ts());
    let (origin, user, pass) = creds(app)?;
    let app_clone = app.clone();

    crate::rt::block_on(async move {
        let client = reqwest::Client::builder()
            .timeout(Duration::from_secs(30))
            .connect_timeout(Duration::from_secs(6))
            .build()
            .map_err(|e| e.to_string())?;
        let token = cd2_login(&client, &origin, &user, &pass).await?;
        if !permanent {
            cd2_ensure_folder(&client, &origin, &token, &trash_batch_dir).await?;
        }

        let mut succeeded = 0usize;
        let mut errors: Vec<String> = Vec::new();
        let mut touched_dirs: HashSet<String> = HashSet::new();

        for (idx, raw_path) in paths.iter().enumerate() {
            let src = clean_path(raw_path);
            if src == "/" || src.split('/').filter(|s| !s.is_empty()).count() < 2 {
                errors.push(format!("安全拦截：禁止删除根挂载目录 {src}"));
                continue;
            }
            if idx > 0 {
                tokio::time::sleep(Duration::from_millis(300)).await;
            }
            if permanent {
                let mut payload = Vec::new();
                encode_string_field(1, &src, &mut payload);
                let grpc_ok = match cd2_grpc_call(&client, &origin, "DeleteFile", &payload, Some(&token)).await {
                    Ok(res) if res.grpc_status == 0 => true,
                    _ => false,
                };
                if grpc_ok {
                    succeeded += 1;
                    touched_dirs.insert(parent_dir_of(&src));
                    purge_assets_after_delete(&app_clone, &src);
                } else {
                    // Fallback to WebDAV DELETE
                    let dav_url = format!("{}/dav{}", origin.trim_end_matches('/'), encode_dav_path(&src));
                    match client.delete(&dav_url).basic_auth(&user, Some(&pass)).send().await {
                        Ok(resp) if resp.status().is_success() || resp.status().as_u16() == 404 => {
                            succeeded += 1;
                            touched_dirs.insert(parent_dir_of(&src));
                            purge_assets_after_delete(&app_clone, &src);
                        }
                        Ok(resp) => errors.push(format!("{src}: HTTP {}", resp.status().as_u16())),
                        Err(e) => errors.push(format!("{src}: {e}")),
                    }
                }
            } else {
                let mut payload = Vec::new();
                encode_string_field(1, &src, &mut payload);
                encode_string_field(2, &trash_batch_dir, &mut payload);
                match cd2_grpc_call(&client, &origin, "MoveFile", &payload, Some(&token)).await {
                    Ok(res) if res.grpc_status == 0 => {
                        succeeded += 1;
                        touched_dirs.insert(parent_dir_of(&src));
                        purge_assets_after_delete(&app_clone, &src);
                    }
                    Ok(res) => errors.push(format!("{src}: {}", res.grpc_message)),
                    Err(e) => errors.push(format!("{src}: {e}")),
                }
            }
        }

        for d in touched_dirs {
            invalidate_dir_cache(&app_clone, &d);
        }

        let failed_count = errors.len();
        let message = if permanent {
            if failed_count == 0 {
                format!("已彻底删除 {succeeded} 项")
            } else {
                format!("删除完成：成功 {succeeded} 项，失败 {failed_count} 项")
            }
        } else if failed_count == 0 {
            format!("已移入回收站 {succeeded} 项（可在离线整理 → 垃圾箱还原）")
        } else {
            format!("移入回收站：成功 {succeeded} 项，失败 {failed_count} 项")
        };

        Ok(json!({
            "ok": failed_count == 0,
            "succeeded": succeeded,
            "failed": failed_count,
            "deletedCount": succeeded,
            "trashed": !permanent,
            "movedToTrash": !permanent,
            "errors": errors,
            "message": message
        }))
    })
}
