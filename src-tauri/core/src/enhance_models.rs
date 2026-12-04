use std::io::{Cursor, Read};
use std::path::{Path, PathBuf};
use std::time::Duration;

use serde::Serialize;

/// Static catalog of optional iOS CoreML super-resolution / restoration `.mlpackage` models
/// hosted on the server for on-demand download (zero server CPU inference).
#[derive(Debug, Clone, Copy)]
pub struct EnhanceModelSpec {
    pub id: &'static str,
    pub name: &'static str,
    pub description: &'static str,
    pub scene: &'static str,
    pub scale: u32,
    pub tile_size: u32,
    pub upstream_url: &'static str,
}

pub const ENHANCE_MODELS: &[EnhanceModelSpec] = &[
    EnhanceModelSpec {
        id: "manga_restore",
        name: "漫画去噪修复 (MangaJPEGLQ)",
        description: "专为压缩漫画与黑白扫描漫优化：消除 JPEG 块与蚊虫噪点，保留网点与锐利线条",
        scene: "manga",
        scale: 1,
        tile_size: 256,
        upstream_url: "https://huggingface.co/VincentGOURBIN/RealESRGAN-CoreML/resolve/main/ESRGAN-MangaJPEGLQ.mlpackage.zip",
    },
    EnhanceModelSpec {
        id: "photo_sr",
        name: "高清超分去噪 (Real-ESRGAN v3)",
        description: "轻量 Compact 神经超分，低清漫画与写真 2× 真重建，发丝、睫毛与纹理清晰自然",
        scene: "photo",
        scale: 4,
        tile_size: 256,
        upstream_url: "https://huggingface.co/VincentGOURBIN/RealESRGAN-CoreML/resolve/main/RealESRGAN-x4v3-denoise.mlpackage.zip",
    },
];

pub const REQUIRED_MLPACKAGE_FILES: &[&str] = &[
    "Manifest.json",
    "Data/com.apple.CoreML/model.mlmodel",
    "Data/com.apple.CoreML/weights/weight.bin",
];

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct EnhanceModelFileInfo {
    pub rel_path: String,
    pub size_bytes: u64,
    pub url: String,
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct EnhanceModelInfo {
    pub id: String,
    pub name: String,
    pub description: String,
    pub scene: String,
    pub scale: u32,
    pub tile_size: u32,
    pub ready: bool,
    pub total_bytes: u64,
    pub files: Vec<EnhanceModelFileInfo>,
}

pub fn models_root_dir() -> PathBuf {
    if let Ok(explicit) = std::env::var("PML_MODELS_DIR") {
        let trimmed = explicit.trim();
        if !trimmed.is_empty() {
            return PathBuf::from(trimmed);
        }
    }
    let data_dir = std::env::var("PML_DATA_DIR")
        .ok()
        .map(|s| s.trim().to_string())
        .filter(|s| !s.is_empty())
        .unwrap_or_else(|| "/data".to_string());
    PathBuf::from(data_dir).join("models")
}

pub fn find_spec(id: &str) -> Option<&'static EnhanceModelSpec> {
    ENHANCE_MODELS.iter().find(|s| s.id == id)
}

pub fn list_models() -> Vec<EnhanceModelInfo> {
    list_models_in_dir(&models_root_dir())
}

pub fn list_models_in_dir(root: &Path) -> Vec<EnhanceModelInfo> {
    ENHANCE_MODELS
        .iter()
        .map(|spec| inspect_spec_in_dir(root, spec))
        .collect()
}

fn inspect_spec_in_dir(root: &Path, spec: &EnhanceModelSpec) -> EnhanceModelInfo {
    let model_dir = root.join(spec.id);
    let mut files = Vec::with_capacity(REQUIRED_MLPACKAGE_FILES.len());
    let mut all_present = true;
    let mut total_bytes: u64 = 0;

    for rel in REQUIRED_MLPACKAGE_FILES {
        let path = model_dir.join(rel);
        let size = std::fs::metadata(&path)
            .ok()
            .filter(|m| m.is_file() && m.len() > 0)
            .map(|m| m.len())
            .unwrap_or(0);
        if size == 0 {
            all_present = false;
        }
        total_bytes = total_bytes.saturating_add(size);
        files.push(EnhanceModelFileInfo {
            rel_path: (*rel).to_string(),
            size_bytes: size,
            url: format!("/api/enhance-models/{}/file/{}", spec.id, rel),
        });
    }

    EnhanceModelInfo {
        id: spec.id.to_string(),
        name: spec.name.to_string(),
        description: spec.description.to_string(),
        scene: spec.scene.to_string(),
        scale: spec.scale,
        tile_size: spec.tile_size,
        ready: all_present,
        total_bytes,
        files,
    }
}

/// Strictly resolve a model file against the model catalog and 3-file allowlist (prevents path traversal).
pub fn resolve_model_file(id: &str, rel_path: &str) -> Result<PathBuf, String> {
    resolve_model_file_in_dir(&models_root_dir(), id, rel_path)
}

pub fn resolve_model_file_in_dir(
    root: &Path,
    id: &str,
    rel_path: &str,
) -> Result<PathBuf, String> {
    let spec = find_spec(id).ok_or_else(|| format!("未知增强模型：{id}"))?;
    let clean_rel = rel_path.trim().trim_start_matches('/');
    let matched_rel = REQUIRED_MLPACKAGE_FILES
        .iter()
        .copied()
        .find(|allowed| *allowed == clean_rel)
        .ok_or_else(|| format!("不允许访问的模型文件路径：{clean_rel}"))?;

    let target = root.join(spec.id).join(matched_rel);
    if !target.is_file() {
        return Err(format!("模型文件尚未就绪：{}/{}", spec.id, matched_rel));
    }
    Ok(target)
}

/// Extract the 3 required `.mlpackage` files from a zipped archive into `{root}/{id}/`.
pub fn unpack_mlpackage_zip_bytes_in_dir(
    root: &Path,
    id: &str,
    zip_bytes: &[u8],
) -> Result<EnhanceModelInfo, String> {
    let spec = find_spec(id).ok_or_else(|| format!("未知增强模型：{id}"))?;
    std::fs::create_dir_all(root).map_err(|e| format!("创建模型根目录失败：{e}"))?;

    let tmp_dir = root.join(format!(".{id}.tmp-{}", std::process::id()));
    let _ = std::fs::remove_dir_all(&tmp_dir);
    std::fs::create_dir_all(&tmp_dir).map_err(|e| format!("创建临时目录失败：{e}"))?;

    let result = (|| -> Result<(), String> {
        let mut archive = zip::ZipArchive::new(Cursor::new(zip_bytes))
            .map_err(|e| format!("解析模型 ZIP 失败：{e}"))?;
        let mut extracted_count = 0usize;

        for idx in 0..archive.len() {
            let mut file = archive
                .by_index(idx)
                .map_err(|e| format!("读取压缩包条目失败：{e}"))?;
            if file.is_dir() {
                continue;
            }
            let entry_name = file
                .name()
                .map_err(|e| format!("读取条目文件名失败：{e}"))?
                .replace('\\', "/");
            let Some(matched_rel) = REQUIRED_MLPACKAGE_FILES.iter().copied().find(|allowed| {
                entry_name == *allowed || entry_name.ends_with(&format!("/{allowed}"))
            }) else {
                continue;
            };

            let dest = tmp_dir.join(matched_rel);
            if let Some(parent) = dest.parent() {
                std::fs::create_dir_all(parent)
                    .map_err(|e| format!("创建模型子目录失败：{e}"))?;
            }
            let mut buf = Vec::with_capacity(file.size().min(64 * 1024 * 1024) as usize);
            file.read_to_end(&mut buf)
                .map_err(|e| format!("解压模型文件失败：{e}"))?;
            std::fs::write(&dest, &buf)
                .map_err(|e| format!("写入模型文件失败：{e}"))?;
            extracted_count += 1;
        }

        if extracted_count < REQUIRED_MLPACKAGE_FILES.len() {
            return Err(format!(
                "模型包缺少必要文件（仅找到 {extracted_count}/{}）",
                REQUIRED_MLPACKAGE_FILES.len()
            ));
        }

        let final_dir = root.join(spec.id);
        let _ = std::fs::remove_dir_all(&final_dir);
        std::fs::rename(&tmp_dir, &final_dir)
            .map_err(|e| format!("保存模型目录失败：{e}"))?;
        Ok(())
    })();

    if result.is_err() {
        let _ = std::fs::remove_dir_all(&tmp_dir);
    }
    result?;

    Ok(inspect_spec_in_dir(root, spec))
}

/// Ensure a server-hosted CoreML model exists in `{models_dir}/{id}/`, fetching from upstream if absent.
pub async fn ensure_model_downloaded(id: &str) -> Result<EnhanceModelInfo, String> {
    let spec = find_spec(id).ok_or_else(|| format!("未知增强模型：{id}"))?;
    let root = models_root_dir();
    let current = inspect_spec_in_dir(&root, spec);
    if current.ready {
        return Ok(current);
    }

    let client = reqwest::Client::builder()
        .timeout(Duration::from_secs(180))
        .connect_timeout(Duration::from_secs(15))
        .build()
        .map_err(|e| format!("初始化下载客户端失败：{e}"))?;

    let resp = client
        .get(spec.upstream_url)
        .send()
        .await
        .map_err(|e| format!("拉取模型 {} 失败：{e}", spec.id))?;
    if !resp.status().is_success() {
        return Err(format!("上游返回状态 {}", resp.status()));
    }
    let bytes = resp
        .bytes()
        .await
        .map_err(|e| format!("下载模型数据失败：{e}"))?;

    tokio::task::spawn_blocking(move || unpack_mlpackage_zip_bytes_in_dir(&root, spec.id, &bytes))
        .await
        .map_err(|e| format!("解压模型任务失败：{e}"))?
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::io::Write;
    use zip::write::SimpleFileOptions;

    #[test]
    fn rejects_path_traversal_and_unknown_models() {
        let dir = std::env::temp_dir().join(format!("pml-models-sec-{}", rand::random::<u64>()));
        assert!(resolve_model_file_in_dir(&dir, "../etc", "Manifest.json").is_err());
        assert!(resolve_model_file_in_dir(&dir, "manga_restore", "../secret").is_err());
        assert!(resolve_model_file_in_dir(&dir, "manga_restore", "Data/other.bin").is_err());
        assert!(resolve_model_file_in_dir(&dir, "unknown", "Manifest.json").is_err());
    }

    #[test]
    fn unpacks_mlpackage_zip_and_resolves_required_files() {
        let dir = std::env::temp_dir().join(format!("pml-models-unpack-{}", rand::random::<u64>()));
        let _ = std::fs::remove_dir_all(&dir);

        // Build minimal synthetic .mlpackage zip
        let mut cursor = Cursor::new(Vec::new());
        {
            let mut zw = zip::ZipWriter::new(&mut cursor);
            let opt = SimpleFileOptions::default();
            zw.start_file("ESRGAN-MangaJPEGLQ.mlpackage/Manifest.json", opt).unwrap();
            zw.write_all(br#"{"rootModelIdentifier":"ok"}"#).unwrap();
            zw.start_file("ESRGAN-MangaJPEGLQ.mlpackage/Data/com.apple.CoreML/model.mlmodel", opt).unwrap();
            zw.write_all(b"mlmodel-bytes").unwrap();
            zw.start_file("ESRGAN-MangaJPEGLQ.mlpackage/Data/com.apple.CoreML/weights/weight.bin", opt).unwrap();
            zw.write_all(b"weights-bytes").unwrap();
            zw.finish().unwrap();
        }

        let info = unpack_mlpackage_zip_bytes_in_dir(&dir, "manga_restore", cursor.get_ref()).unwrap();
        assert!(info.ready);
        assert_eq!(info.files.len(), 3);
        assert_eq!(info.total_bytes, 28 + 13 + 13);

        let manifest_path = resolve_model_file_in_dir(&dir, "manga_restore", "Manifest.json").unwrap();
        assert!(manifest_path.is_file());
        let weights_path = resolve_model_file_in_dir(&dir, "manga_restore", "Data/com.apple.CoreML/weights/weight.bin").unwrap();
        assert!(weights_path.is_file());

        let all = list_models_in_dir(&dir);
        assert!(all.iter().find(|m| m.id == "manga_restore").unwrap().ready);
        assert!(!all.iter().find(|m| m.id == "photo_sr").unwrap().ready);

        let _ = std::fs::remove_dir_all(&dir);
    }
}
