//! Catalog queries over the module index.
//! The response types remain owned by `media_library`.
use crate::media_library::{
    LibraryAsset, LibraryAuthor, LibraryOverview, LibraryRootKind, ShortVideoFeedPage,
};
use crate::{library_db, AppHandle};
use rusqlite::{params_from_iter, types::Value, Connection, Row};

fn database(app: &AppHandle) -> Result<Connection, String> {
    library_db::open(app)
}
fn error(e: rusqlite::Error) -> String {
    format!("Library catalog: {e}")
}

// Match the legacy persisted ordering, including arbitrary-length numeric runs
// and RFC2822 WebDAV dates. Source columns detect scanner edits on every sorted
// request; this is deliberately not a process-wide OnceLock migration.
fn natural_name_key(name: &str) -> String {
    let lower = name.to_lowercase();
    let mut chars = lower.chars().peekable();
    let mut key = String::new();
    while let Some(ch) = chars.next() {
        if ch.is_ascii_digit() {
            let mut digits = String::from(ch);
            while chars.peek().is_some_and(|c| c.is_ascii_digit()) {
                digits.push(chars.next().unwrap());
            }
            let value = digits.trim_start_matches('0');
            let value = if value.is_empty() { "0" } else { value };
            key.push_str(&format!("\u{1}{:010}:{}\u{2}", value.len(), value));
        } else {
            key.push(ch);
        }
    }
    key
}
fn modified_timestamp(value: Option<&str>) -> i64 {
    value
        .and_then(|v| {
            chrono::DateTime::parse_from_rfc3339(v)
                .or_else(|_| chrono::DateTime::parse_from_rfc2822(v))
                .ok()
        })
        .map(|v| v.timestamp_millis())
        .unwrap_or(i64::MIN)
}

/// Refresh derived sort keys only for new/changed names or dates. The write
/// transaction serializes concurrent schema initialization and scan updates.
/// Scanners may optionally maintain these four columns themselves; otherwise
/// lazy refresh preserves correctness without sorting the whole result in Rust.
pub(crate) fn refresh_sort_keys(connection: &Connection) -> Result<(), String> {
    let tx = connection.unchecked_transaction().map_err(error)?;
    // Acquire the writer lock before inspecting columns (avoids concurrent ALTER).
    tx.execute("UPDATE assets SET id=id WHERE 0", [])
        .map_err(error)?;
    let existing = {
        let mut statement = tx.prepare("PRAGMA table_info(assets)").map_err(error)?;
        let rows = statement
            .query_map([], |r| r.get::<_, String>(1))
            .map_err(error)?;
        rows.collect::<Result<Vec<_>, _>>().map_err(error)?
    };
    for (name, definition) in [
        ("name_sort", "TEXT NOT NULL DEFAULT ''"),
        (
            "modified_ts",
            "INTEGER NOT NULL DEFAULT -9223372036854775808",
        ),
        ("catalog_sort_file_name", "TEXT"),
        ("catalog_sort_modified_at", "TEXT"),
    ] {
        if !existing.iter().any(|column| column == name) {
            tx.execute_batch(&format!(
                "ALTER TABLE assets ADD COLUMN {name} {definition}"
            ))
            .map_err(error)?;
        }
    }
    let dirty = {
        let mut statement = tx.prepare("SELECT id,file_name,modified_at FROM assets
          WHERE catalog_sort_file_name IS NOT file_name OR catalog_sort_modified_at IS NOT modified_at").map_err(error)?;
        let rows = statement
            .query_map([], |r| {
                Ok((
                    r.get::<_, String>(0)?,
                    r.get::<_, String>(1)?,
                    r.get::<_, Option<String>>(2)?,
                ))
            })
            .map_err(error)?;
        rows.collect::<Result<Vec<_>, _>>().map_err(error)?
    };
    {
        let mut update = tx
            .prepare(
                "UPDATE assets SET name_sort=?1,modified_ts=?2,
          catalog_sort_file_name=?3,catalog_sort_modified_at=?4 WHERE id=?5",
            )
            .map_err(error)?;
        for (id, name, date) in dirty {
            update
                .execute(rusqlite::params![
                    natural_name_key(&name),
                    modified_timestamp(date.as_deref()),
                    name,
                    date,
                    id
                ])
                .map_err(error)?;
        }
    }
    tx.execute_batch("CREATE INDEX IF NOT EXISTS assets_catalog_recent ON assets(missing,modified_ts DESC,name_sort,id);
      CREATE INDEX IF NOT EXISTS assets_catalog_size ON assets(missing,size_bytes DESC,name_sort,id);").map_err(error)?;
    tx.commit().map_err(error)
}

const JOINS: &str = "FROM assets asset
 LEFT JOIN library_modules m ON m.id=asset.module_id
 LEFT JOIN author_assets aa ON aa.asset_id=asset.id
 LEFT JOIN authors author ON author.id=aa.author_id
 LEFT JOIN collection_items ci ON ci.asset_id=asset.id
 LEFT JOIN collection_albums collection ON collection.id=ci.album_id
 LEFT JOIN asset_state state ON state.asset_id=asset.id";
const COLUMNS: &str = "asset.id,asset.module_id,m.kind,asset.remote_path,
 asset.file_name,asset.parent_path,asset.media_type,asset.size_bytes,
 asset.duration_seconds,NULL,NULL,aa.author_id,
 author.name,ci.album_id,collection.name,NULL,
 asset.content_hash,asset.thumbnail_asset_id,state.progress_seconds,coalesce(state.favorite,0)";

fn asset_row(row: &Row<'_>) -> rusqlite::Result<LibraryAsset> {
    let kind: Option<String> = row.get(2)?;
    Ok(LibraryAsset {
        id: row.get(0)?,
        root_id: row.get(1)?,
        root_kind: if kind.as_deref() == Some("comics") {
            LibraryRootKind::Comics
        } else {
            LibraryRootKind::Media
        },
        remote_path: row.get(3)?,
        file_name: row.get(4)?,
        parent_path: row.get(5)?,
        media_type: row.get(6)?,
        size_bytes: row.get(7)?,
        duration_seconds: row.get(8)?,
        category_id: row.get(9)?,
        category_name: row.get(10)?,
        author_id: row.get(11)?,
        author_name: row.get(12)?,
        collection_id: row.get(13)?,
        collection_name: row.get(14)?,
        metadata_origin: row.get(15)?,
        content_hash: row.get(16)?,
        thumbnail_asset_id: row.get(17)?,
        progress_seconds: row.get(18)?,
        favorite: row.get(19)?,
    })
}
fn assets(
    connection: &Connection,
    clauses: &[String],
    values: Vec<Value>,
    order: &str,
) -> Result<Vec<LibraryAsset>, String> {
    let sql = format!(
        "SELECT {COLUMNS} {JOINS} WHERE {} {order}",
        clauses.join(" AND ")
    );
    let mut stmt = connection.prepare(&sql).map_err(error)?;
    let rows = stmt
        .query_map(params_from_iter(values), asset_row)
        .map_err(error)?;
    rows.collect::<Result<Vec<_>, _>>().map_err(error)
}
fn media_filter(filter: Option<&str>) -> Result<&'static str, String> {
    match filter.unwrap_or("all") {
        "all" => Ok("1=1"),
        "images" => Ok("m.kind != 'comics' AND asset.media_type = 'image'"),
        "shortVideos" => Ok("m.kind <> 'movies' AND asset.media_type = 'video'"),
        "videos" => Ok("m.kind != 'comics' AND asset.media_type = 'video'"),
        "comics" => Ok("m.kind = 'comics'"),
        _ => Err("不支持的媒体筛选条件".into()),
    }
}
pub fn list_library_assets(
    app: AppHandle,
    filter: Option<String>,
    query: Option<String>,
    author_id: Option<String>,
    collection_id: Option<String>,
    module_id: Option<String>,
    limit: Option<i64>,
    offset: Option<i64>,
    parent_path: Option<String>,
) -> Result<Vec<LibraryAsset>, String> {
    list_assets_sql(
        &database(&app)?,
        filter,
        query,
        author_id,
        collection_id,
        module_id,
        limit,
        offset,
        parent_path,
    )
}
fn list_assets_sql(
    connection: &Connection,
    filter: Option<String>,
    query: Option<String>,
    author_id: Option<String>,
    collection_id: Option<String>,
    module_id: Option<String>,
    limit: Option<i64>,
    offset: Option<i64>,
    parent_path: Option<String>,
) -> Result<Vec<LibraryAsset>, String> {
    let filter = filter.unwrap_or_else(|| "all".into());
    let mut clauses = vec!["asset.missing = 0".into()];
    let mut values = Vec::new();
    if let Some(path) = parent_path.filter(|v| !v.trim().is_empty()) {
        clauses.push("asset.parent_path = ?".into());
        values.push(path.into());
    }
    if let Some(id) = module_id.filter(|id| !id.trim().is_empty()) {
        clauses.push("asset.module_id = ?".into());
        values.push(id.into());
    }
    let predicate = match filter.as_str() {
        "all" | "images" | "videos" | "shortVideos" | "comics" => media_filter(Some(&filter))?,
        "recent" => "m.kind != 'comics'",
        "unplayed" => "m.kind != 'comics' AND state.progress_seconds IS NULL",
        "missingCovers" => "m.kind != 'comics' AND asset.media_type IN ('image','video') AND asset.thumbnail_asset_id IS NULL",
        "largeFiles" => "m.kind != 'comics' AND asset.size_bytes >= 104857600",
        "longVideos" => "m.kind != 'comics' AND asset.media_type = 'video' AND asset.duration_seconds >= 600",
        // A duplicate group requires both matching fingerprint and size.
        "duplicates" => "m.kind != 'comics' AND asset.content_hash IS NOT NULL AND EXISTS (SELECT 1 FROM assets duplicate WHERE duplicate.missing=0 AND duplicate.content_hash=asset.content_hash AND duplicate.size_bytes=asset.size_bytes AND duplicate.id<>asset.id)",
        _ => return Err("不支持的媒体筛选条件".into()),
    };
    clauses.push(predicate.into());
    if let Some(q) = query.filter(|v| !v.trim().is_empty()) {
        clauses.push("(asset.file_name LIKE ? OR asset.remote_path LIKE ? OR author.name LIKE ? OR collection.name LIKE ?)".into());
        for _ in 0..4 {
            values.push(format!("%{}%", q.trim()).into());
        }
    }
    if let Some(id) = author_id.filter(|v| !v.is_empty()) {
        if id == "unassigned" {
            clauses.push("aa.author_id IS NULL".into());
        } else {
            clauses.push("aa.author_id = ?".into());
            values.push(id.into());
        }
    }
    if let Some(id) = collection_id.filter(|v| !v.is_empty()) {
        if id == "unassigned" {
            clauses.push("ci.album_id IS NULL".into());
        } else {
            clauses.push("ci.album_id = ?".into());
            values.push(id.into());
        }
    }
    values.push(limit.unwrap_or(1000).clamp(1, 5000).into());
    values.push(offset.unwrap_or(0).max(0).into());
    if matches!(filter.as_str(), "recent" | "largeFiles" | "longVideos") {
        refresh_sort_keys(connection)?;
    }
    let order = match filter.as_str() {
        "recent" => "ORDER BY asset.modified_ts DESC, asset.name_sort, asset.id LIMIT ? OFFSET ?",
        "largeFiles" | "longVideos" => {
            "ORDER BY asset.size_bytes DESC, asset.name_sort, asset.id LIMIT ? OFFSET ?"
        }
        _ => "ORDER BY asset.file_name COLLATE NOCASE, asset.id LIMIT ? OFFSET ?",
    };
    assets(connection, &clauses, values, order)
}

/// Deterministic keyset pagination; the transport's cursor remains an opaque string.
/// Old v8 random tokens had no position, so they start a new traversal.
pub fn list_short_video_feed(
    app: AppHandle,
    cursor: Option<String>,
    limit: Option<i64>,
    author_id: Option<String>,
    max_duration_seconds: Option<i64>,
) -> Result<ShortVideoFeedPage, String> {
    feed_sql(
        &database(&app)?,
        cursor,
        limit,
        author_id,
        max_duration_seconds,
    )
}
fn feed_sql(
    connection: &Connection,
    cursor: Option<String>,
    limit: Option<i64>,
    author_id: Option<String>,
    max_duration_seconds: Option<i64>,
) -> Result<ShortVideoFeedPage, String> {
    let limit = limit.unwrap_or(24).clamp(1, 48) as usize;
    let mut clauses = vec![
        "asset.missing=0 AND asset.media_type='video'".into(),
        "coalesce(m.kind,'') <> 'movies'".into(),
    ];
    let mut values = Vec::new();
    if let Some(id) = author_id.filter(|v| !v.trim().is_empty()) {
        clauses.push("aa.author_id = ?".into());
        values.push(id.into());
    }
    if let Some(max) = max_duration_seconds.filter(|v| *v > 0) {
        clauses.push("(asset.duration_seconds IS NULL OR asset.duration_seconds <= ?)".into());
        values.push(max.into());
    }
    if let Some(cursor) = cursor {
        if let Some(id) = cursor.strip_prefix("v2catalog|") {
            clauses.push("asset.id > ?".into());
            values.push(id.to_string().into());
        } // Legacy v8 and other old tokens were ignored by the old implementation.
    }
    values.push(((limit + 1) as i64).into());
    let mut items = assets(connection, &clauses, values, "ORDER BY asset.id LIMIT ?")?;
    let has_more = items.len() > limit;
    items.truncate(limit);
    for item in &mut items {
        item.metadata_origin = None;
    }
    let next_cursor = if has_more {
        items.last().map(|a| format!("v2catalog|{}", a.id))
    } else {
        None
    };
    let stream_sources = if items.is_empty() {
        None
    } else {
        Some(
            items
                .iter()
                .map(|a| (a.id.clone(), format!("/media/{}", a.id)))
                .collect(),
        )
    };
    Ok(ShortVideoFeedPage {
        items,
        next_cursor,
        stream_sources,
    })
}

pub fn list_library_authors(
    app: AppHandle,
    module_id: Option<String>,
    filter: Option<String>,
    author_id: Option<String>,
) -> Result<Vec<LibraryAuthor>, String> {
    authors_sql(&database(&app)?, module_id, filter, author_id)
}

fn authors_sql(
    connection: &Connection,
    module_id: Option<String>,
    filter: Option<String>,
    author_id: Option<String>,
) -> Result<Vec<LibraryAuthor>, String> {
    let filter = media_filter(filter.as_deref())?;
    let sql = format!(
        "SELECT author.id,author.name,author.aliases_json,author.avatar_asset_id,
        author.banner_asset_id,COUNT(asset.id),(
            SELECT a.id FROM author_assets related JOIN assets a ON a.id=related.asset_id
            WHERE related.author_id=author.id AND a.missing=0 AND (?1 IS NULL OR a.module_id=?1)
            ORDER BY (a.media_type='image') DESC,a.last_seen_at DESC,a.id LIMIT 1
        )
        FROM authors author JOIN author_assets aa ON aa.author_id=author.id
        JOIN assets asset ON asset.id=aa.asset_id
        LEFT JOIN library_modules m ON m.id=asset.module_id
        WHERE asset.missing=0 AND (?1 IS NULL OR asset.module_id=?1)
            AND (?2 IS NULL OR author.id=?2) AND ({filter})
        GROUP BY author.id ORDER BY COUNT(asset.id) DESC,author.name COLLATE NOCASE"
    );
    let mut statement = connection.prepare(&sql).map_err(error)?;
    let rows = statement
        .query_map(rusqlite::params![module_id, author_id], |row| {
            let avatar: Option<String> = row.get(3)?;
            let fallback: Option<String> = row.get(6)?;
            let aliases: String = row.get(2)?;
            Ok(LibraryAuthor {
                id: row.get(0)?,
                name: row.get(1)?,
                aliases: serde_json::from_str(&aliases).unwrap_or_default(),
                media_count: row.get(5)?,
                collection_count: 0,
                avatar_asset_id: avatar.or_else(|| fallback.clone()),
                cover_asset_id: fallback,
                banner_asset_id: row.get(4)?,
            })
        })
        .map_err(error)?;
    rows.collect::<Result<_, _>>().map_err(error)
}

pub fn get_library_overview(app: AppHandle) -> Result<LibraryOverview, String> {
    overview_sql(&database(&app)?)
}
fn overview_sql(connection: &Connection) -> Result<LibraryOverview, String> {
    // State rows can exist for favorites only; only non-NULL progress means played.
    crate::comic_library::ensure_comic_library_schema(connection)?;
    crate::jav_scraper::ensure_scraper_schema(connection).map_err(error)?;
    // Directory snapshots record completed listings including empty folders.
    connection.query_row("SELECT (SELECT COUNT(*) FROM library_modules),COUNT(*),
      COALESCE(SUM(media_type='image'),0),COALESCE(SUM(media_type='video'),0),COALESCE(SUM(media_type='video' AND m.kind<>'movies'),0),
      (SELECT COUNT(*) FROM comic_works),
      (SELECT COUNT(*) FROM authors),(SELECT COUNT(*) FROM collection_albums),COALESCE(SUM(size_bytes),0),
      (SELECT COUNT(*) FROM provider_directory_snapshots),
      (SELECT COUNT(*) FROM assets a WHERE a.missing=0 AND NOT EXISTS(SELECT 1 FROM asset_state s WHERE s.asset_id=a.id AND s.progress_seconds IS NOT NULL)),
      COALESCE(SUM(media_type IN ('image','video') AND thumbnail_asset_id IS NULL),0),
      (SELECT MAX(completed_at) FROM provider_directory_snapshots),
      (SELECT COUNT(*) FROM (SELECT content_hash,size_bytes FROM assets WHERE missing=0 AND content_hash IS NOT NULL GROUP BY content_hash,size_bytes HAVING COUNT(*)>1))
      ,(SELECT COUNT(*) FROM gallery_sets),(SELECT COUNT(*) FROM movie_metadata)
      FROM assets LEFT JOIN library_modules m ON m.id=assets.module_id WHERE missing=0",[],|r|Ok(LibraryOverview {
        roots:r.get(0)?,assets:r.get(1)?,images:r.get(2)?,videos:r.get(3)?,short_videos:r.get(4)?,comics:r.get(5)?,authors:r.get(6)?,collections:r.get(7)?,total_bytes:r.get(8)?,directories:r.get(9)?,unplayed:r.get(10)?,missing_thumbnails:r.get(11)?,last_scan_time:r.get(12)?,duplicate_groups:r.get(13)?,gallery_sets:r.get(14)?,movies:r.get(15)?
    })).map_err(error)
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn module_catalog_feed_and_author_fallback() {
        let mut db = crate::library_db::test_db();
        db.execute_batch(r#"
            UPDATE library_modules SET remote_path='/first',extra_paths_json='["/extra"]' WHERE id='creators';
            INSERT INTO library_modules(id,kind,name,remote_path,created_at,updated_at)
                VALUES('second','creators','Other','/second',0,0);
            INSERT INTO assets(id,module_id,remote_path,parent_path,file_name,media_type,first_seen_at,last_seen_at) VALUES
                ('a','movies','/films/a.mp4','/films','a.mp4','video',1,1),
                ('b','creators','/extra/Jill/b.mp4','/extra/Jill','b.mp4','video',1,1),
                ('c','second','/second/Tom/c.mp4','/second/Tom','c.mp4','video',1,1),
                ('d','creators','/first/Jill/d.jpg','/first/Jill','d.jpg','image',1,1);
            INSERT INTO asset_state(asset_id,favorite,progress_seconds,updated_at) VALUES('b',1,10.5,1);
        "#).unwrap();
        crate::library_modules::rebuild_module_index_with_conn(&mut db, "creators").unwrap();
        let page = feed_sql(&db, None, Some(1), None, None).unwrap();
        assert_eq!(page.items[0].id, "b");
        assert!(page.items[0].favorite);
        assert_eq!(page.items[0].progress_seconds, Some(10.5));
        let more = feed_sql(&db, page.next_cursor, Some(1), None, None).unwrap();
        assert_eq!(more.items[0].id, "c");
        assert!(more.next_cursor.is_none());
        let authors = authors_sql(&db, Some("creators".into()), None, None).unwrap();
        assert_eq!(authors.len(), 1);
        assert_eq!(authors[0].avatar_asset_id.as_deref(), Some("d"));
        let rows = list_assets_sql(
            &db,
            Some("recent".into()),
            Some("Jill".into()),
            Some(authors[0].id.clone()),
            None,
            Some("creators".into()),
            Some(1),
            Some(0),
            Some("/extra/Jill".into()),
        )
        .unwrap();
        assert_eq!(rows[0].id, "b");
        let overview = overview_sql(&db).unwrap();
        assert_eq!(
            (overview.authors, overview.short_videos, overview.assets),
            (2, 2, 4)
        );
    }
}
