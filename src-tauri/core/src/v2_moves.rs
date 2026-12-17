//! Reconcile physical cloud moves and deletes with the module index.
use crate::{library_db, library_modules, media_library, AppHandle};
use rusqlite::{params, Connection, TransactionBehavior};

pub(crate) async fn reconcile(app: &AppHandle, source: &str, target: &str) -> Result<(), String> {
    let mut db = library_db::open(app)?;
    let source = media_library::normalize_remote_path(source)?;
    let target = media_library::normalize_remote_path(target)?;
    if source == target {
        return Ok(());
    }
    if source == "/" || target == "/" || library_modules::path_under(&target, &source) {
        return Err("Invalid move paths".into());
    }
    let modules = library_modules::module_paths(&db, false).map_err(error)?;
    let mut affected = relocate(&mut db, &modules, &source, &target)?;
    let mut refresh = Ok(());
    if let Some(module) = library_modules::resolve_path(&modules, &target) {
        affected.insert(module.id.clone());
        refresh = refresh_target(app, module, &target).await;
    }
    rebuild(&mut db, affected)?;
    refresh
}

async fn refresh_target(
    app: &AppHandle,
    module: &library_modules::ModulePaths,
    target: &str,
) -> Result<(), String> {
    let parent_path = parent(target);
    let is_dir = if module.paths.iter().any(|path| path == target) {
        true
    } else {
        crate::module_scan::scan_provider_tree(
            app.clone(),
            app.state::<media_library::MediaLibraryState>(),
            &module.id,
            &module.kind,
            parent_path,
            false,
            false,
        )
        .await?;
        library_db::open(app)?.query_row("SELECT is_directory FROM provider_directory_entries WHERE module_id=?1 AND parent_path=?2 AND remote_path=?3",
            params![module.id,parent_path,target],|row|row.get::<_,bool>(0)).optional().map_err(error)?
            .ok_or_else(||format!("云盘目录尚未列出 {target}"))?
    };
    if is_dir {
        crate::module_scan::scan_provider_tree(
            app.clone(),
            app.state::<media_library::MediaLibraryState>(),
            &module.id,
            &module.kind,
            target,
            true,
            false,
        )
        .await?;
    }
    Ok(())
}

fn rebuild(
    db: &mut Connection,
    affected: std::collections::BTreeSet<String>,
) -> Result<(), String> {
    let mut kinds = std::collections::HashSet::new();
    for module in library_modules::module_paths(db, false).map_err(error)? {
        if affected.contains(&module.id) && kinds.insert(module.kind.clone()) {
            library_modules::rebuild_module_index_with_conn(db, &module.id)?;
            if module.kind == "comics" {
                crate::comic_library::rebuild_comic_library_with_conn(db)?;
            }
        }
    }
    Ok(())
}

fn relocate(
    db: &mut Connection,
    modules: &[library_modules::ModulePaths],
    source: &str,
    target: &str,
) -> Result<std::collections::BTreeSet<String>, String> {
    let tx = db
        .transaction_with_behavior(TransactionBehavior::Immediate)
        .map_err(error)?;
    let source_assets = {
        let mut stmt = tx
            .prepare(
                "SELECT id,remote_path,module_id FROM assets
             WHERE remote_path=?1 OR (remote_path>=?1||'/' AND remote_path<?1||'0')
             ORDER BY missing,module_id,id",
            )
            .map_err(error)?;
        let rows = stmt
            .query_map([&source], |row| {
                Ok((
                    row.get::<_, String>(0)?,
                    row.get::<_, String>(1)?,
                    row.get::<_, String>(2)?,
                ))
            })
            .map_err(error)?;
        rows.collect::<Result<Vec<_>, _>>().map_err(error)?
    };
    let mut affected = std::collections::BTreeSet::new();
    for (id, path, old_module) in source_assets {
        affected.insert(old_module.clone());
        let mapped = format!("{target}{}", &path[source.len()..]);
        if let Some(module) = library_modules::resolve_path(&modules, &mapped) {
            if let Some(media_type) = crate::module_scan::media_type_for_kind(&module.kind, &mapped)
            {
                // Preserve the source ID on a successful move. A destination row may
                // be stale or may have been created by a scan after the cloud operation.
                let conflict: Option<String> = tx
                    .query_row(
                        "SELECT id FROM assets WHERE module_id=?1 AND remote_path=?2 AND id<>?3",
                        params![module.id, mapped, id],
                        |row| row.get(0),
                    )
                    .optional()
                    .map_err(error)?;
                if let Some(other) = conflict {
                    tx.execute_batch("CREATE TEMP TABLE v3_duplicates(old_id TEXT PRIMARY KEY,keep_id TEXT NOT NULL)").map_err(error)?;
                    tx.execute(
                        "INSERT INTO v3_duplicates VALUES(?1,?2)",
                        params![other, id],
                    )
                    .map_err(error)?;
                    library_db::merge_references(&tx, false).map_err(error)?;
                    tx.execute_batch("DROP TABLE v3_duplicates")
                        .map_err(error)?;
                    tx.execute("DELETE FROM assets WHERE id=?1", [&other])
                        .map_err(error)?;
                }
                let name = mapped.rsplit('/').next().unwrap_or("");
                tx.execute(
                    "UPDATE assets SET module_id=?2,remote_path=?3,parent_path=?4,file_name=?5,
                         media_type=?6,missing=0,missing_since=NULL,missing_scan_count=0,last_seen_at=unixepoch()
                     WHERE id=?1",
                    params![id,module.id,mapped,parent(&mapped),name,media_type],
                ).map_err(error)?;
                if old_module != module.id {
                    for table in ["author_assets", "collection_items", "gallery_items"] {
                        tx.execute(&format!("DELETE FROM {table} WHERE asset_id=?1"), [&id])
                            .map_err(error)?;
                    }
                }
                affected.insert(module.id.clone());
                continue;
            }
        }
        tx.execute("DELETE FROM assets WHERE id=?1", [&id])
            .map_err(error)?;
    }
    tx.execute("DELETE FROM directory_sync_state WHERE remote_path=?1 OR (remote_path>=?1||'/' AND remote_path<?1||'0')",[source]).map_err(error)?;
    invalidate(&tx, &source).map_err(error)?;
    invalidate(&tx, &target).map_err(error)?;
    tx.commit().map_err(error)?;
    Ok(affected)
}

use rusqlite::OptionalExtension;

pub(crate) fn purge(app: &AppHandle, path: &str) -> Result<usize, String> {
    let mut db = library_db::open(app)?;
    let path = media_library::normalize_remote_path(path)?;
    if path == "/" {
        return Err("Cannot purge the provider root".into());
    }
    let tx = db
        .transaction_with_behavior(TransactionBehavior::Immediate)
        .map_err(error)?;
    let affected = {
        let mut stmt=tx.prepare("SELECT DISTINCT module_id FROM assets WHERE remote_path=?1 OR (remote_path>=?1||'/' AND remote_path<?1||'0')").map_err(error)?;
        let rows = stmt.query_map([&path], |row| row.get(0)).map_err(error)?;
        rows.collect::<Result<_, _>>().map_err(error)?
    };
    let count = tx.execute(
        "DELETE FROM assets WHERE remote_path=?1 OR (remote_path>=?1||'/' AND remote_path<?1||'0')",
        [&path],
    ).map_err(error)?;
    invalidate(&tx, &path).map_err(error)?;
    tx.execute(
        "DELETE FROM directory_sync_state WHERE remote_path=?1
        OR (remote_path>=?1||'/' AND remote_path<?1||'0')",
        [&path],
    )
    .map_err(error)?;
    tx.commit().map_err(error)?;
    rebuild(&mut db, affected)?;
    Ok(count)
}

pub(crate) fn invalidate(db: &Connection, path: &str) -> rusqlite::Result<()> {
    for table in ["provider_directory_entries", "provider_directory_snapshots"] {
        db.execute(
            &format!(
                "DELETE FROM {table} WHERE parent_path=?1 OR parent_path=?2
              OR (parent_path>=?1||'/' AND parent_path<?1||'0')
              OR substr(?1,1,length(parent_path)+1)=parent_path||'/'"
            ),
            params![path, parent(path)],
        )?;
    }
    Ok(())
}

fn parent(path: &str) -> &str {
    path.rsplit_once('/')
        .map(|(parent, _)| parent)
        .filter(|part| !part.is_empty())
        .unwrap_or("/")
}

fn error(error: rusqlite::Error) -> String {
    format!("Module index reconciliation failed: {error}")
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn move_merges_stale_destination_then_purges_when_leaving_module() {
        let mut db = library_db::test_db();
        db.execute_batch("UPDATE library_modules SET remote_path='/'||id;
            INSERT INTO assets(id,module_id,remote_path,parent_path,file_name,media_type,first_seen_at,last_seen_at) VALUES
            ('src','creators','/creators/a.jpg','/creators','a.jpg','image',0,1),
            ('dst','comics','/comics/b.jpg','/comics','b.jpg','comicPage',0,0);
            INSERT INTO asset_state(asset_id,favorite,progress_seconds,updated_at) VALUES('src',0,20,3),('dst',1,NULL,1);
            INSERT INTO provider_directory_snapshots VALUES('creators','/creators',1),('comics','/comics',1);
        ").unwrap();
        let modules = library_modules::module_paths(&db, false).unwrap();
        let changed = relocate(&mut db, &modules, "/creators/a.jpg", "/comics/b.jpg").unwrap();
        assert_eq!(changed.len(), 2);
        assert!(db.query_row("SELECT favorite=1 AND progress_seconds=20 AND media_type='comicPage' AND module_id='comics'
            FROM assets a JOIN asset_state s ON s.asset_id=a.id WHERE a.id='src'",[],|r|r.get::<_,bool>(0)).unwrap());
        assert_eq!(
            db.query_row(
                "SELECT count(*) FROM provider_directory_snapshots",
                [],
                |r| r.get::<_, i64>(0)
            )
            .unwrap(),
            0
        );
        relocate(&mut db, &modules, "/comics/b.jpg", "/inbox/b.jpg").unwrap();
        assert_eq!(
            db.query_row("SELECT count(*) FROM asset_state", [], |r| r
                .get::<_, i64>(0))
                .unwrap(),
            0
        );
    }
}
