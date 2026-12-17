//! Module-first library database and the V2 to V3 migration.
use std::{fs, path::PathBuf};

use rusqlite::{params, Connection, TransactionBehavior};

use crate::{library_modules, AppHandle};

pub(crate) fn path(app: &AppHandle) -> Result<PathBuf, String> {
    let dir = if let Ok(value) = std::env::var("PML_DATA_DIR") {
        PathBuf::from(value)
    } else {
        app.path()
            .app_data_dir()
            .map_err(|error| error.to_string())?
    };
    fs::create_dir_all(&dir).map_err(|error| error.to_string())?;
    Ok(dir.join("personal-media-library-v2.sqlite3"))
}

pub(crate) fn open(app: &AppHandle) -> Result<Connection, String> {
    open_path(&path(app)?)
}

pub(crate) fn open_path(file: &std::path::Path) -> Result<Connection, String> {
    let mut db = Connection::open(file).map_err(|error| error.to_string())?;
    db.execute_batch(
        "PRAGMA busy_timeout=30000;
         PRAGMA foreign_keys=ON;
         PRAGMA journal_mode=WAL;
         PRAGMA synchronous=NORMAL;
         PRAGMA cache_size=-65536;
         PRAGMA mmap_size=268435456;",
    )
    .map_err(|error| error.to_string())?;
    initialize(&mut db)?;
    Ok(db)
}

fn schema_sql() -> &'static str {
    r#"
    CREATE TABLE IF NOT EXISTS schema_meta (
        key TEXT PRIMARY KEY,
        value TEXT NOT NULL
    );
    CREATE TABLE IF NOT EXISTS settings (key TEXT PRIMARY KEY, value TEXT NOT NULL);
    CREATE TABLE IF NOT EXISTS library_modules (
        id TEXT PRIMARY KEY,
        kind TEXT NOT NULL,
        name TEXT NOT NULL,
        remote_path TEXT NOT NULL,
        extra_paths_json TEXT NOT NULL DEFAULT '[]',
        enabled INTEGER NOT NULL DEFAULT 1,
        sort_order INTEGER NOT NULL DEFAULT 0,
        last_scanned_at INTEGER,
        created_at INTEGER NOT NULL,
        updated_at INTEGER NOT NULL
    );
    CREATE TABLE IF NOT EXISTS assets (
        id TEXT PRIMARY KEY,
        module_id TEXT NOT NULL REFERENCES library_modules(id) ON DELETE CASCADE,
        remote_path TEXT NOT NULL,
        file_name TEXT NOT NULL,
        parent_path TEXT NOT NULL,
        media_type TEXT NOT NULL,
        size_bytes INTEGER NOT NULL DEFAULT 0,
        etag TEXT,
        content_hash TEXT,
        thumbnail_asset_id TEXT,
        duration_seconds INTEGER,
        modified_at TEXT,
        missing INTEGER NOT NULL DEFAULT 0,
        missing_since INTEGER,
        missing_scan_count INTEGER NOT NULL DEFAULT 0,
        first_seen_at INTEGER NOT NULL,
        last_seen_at INTEGER NOT NULL,
        last_scan_id TEXT,
        UNIQUE(module_id, remote_path)
    );
    CREATE INDEX IF NOT EXISTS assets_module_parent ON assets(module_id, parent_path);
    CREATE INDEX IF NOT EXISTS assets_module_media ON assets(module_id, media_type, missing);
    CREATE INDEX IF NOT EXISTS assets_content_hash ON assets(content_hash, size_bytes);
    CREATE INDEX IF NOT EXISTS assets_remote_path ON assets(remote_path);
    CREATE INDEX IF NOT EXISTS idx_assets_media_missing ON assets(media_type, missing);

    -- Completion is recorded separately: an empty successful listing is authoritative too.
    CREATE TABLE IF NOT EXISTS directory_sync_state (
        module_id TEXT NOT NULL REFERENCES library_modules(id) ON DELETE CASCADE,
        remote_path TEXT NOT NULL,
        scanned_at INTEGER NOT NULL,
        revision TEXT,
        cover_asset_id TEXT,
        PRIMARY KEY(module_id, remote_path)
    );
    CREATE TABLE IF NOT EXISTS provider_directory_snapshots (
        module_id TEXT NOT NULL REFERENCES library_modules(id) ON DELETE CASCADE,
        parent_path TEXT NOT NULL,
        completed_at INTEGER NOT NULL,
        PRIMARY KEY(module_id, parent_path)
    );
    CREATE TABLE IF NOT EXISTS provider_directory_entries (
        module_id TEXT NOT NULL REFERENCES library_modules(id) ON DELETE CASCADE,
        parent_path TEXT NOT NULL,
        remote_path TEXT NOT NULL,
        name TEXT NOT NULL,
        is_directory INTEGER NOT NULL,
        size_bytes INTEGER NOT NULL,
        modified_at TEXT,
        etag TEXT,
        PRIMARY KEY(module_id, parent_path, remote_path)
    );

    CREATE TABLE IF NOT EXISTS comic_archives (
        asset_id TEXT PRIMARY KEY REFERENCES assets(id) ON DELETE CASCADE,
        page_count INTEGER NOT NULL DEFAULT 0,
        manifest_json TEXT,
        cover_asset_id TEXT,
        updated_at INTEGER NOT NULL
    );

    CREATE TABLE IF NOT EXISTS comic_pages (
        archive_asset_id TEXT NOT NULL REFERENCES comic_archives(asset_id) ON DELETE CASCADE,
        page_index INTEGER NOT NULL,
        entry_name TEXT NOT NULL,
        data_offset INTEGER,
        compressed_size INTEGER,
        uncompressed_size INTEGER,
        PRIMARY KEY(archive_asset_id, page_index)
    );

    CREATE TABLE IF NOT EXISTS authors (
        id TEXT PRIMARY KEY,
        name TEXT NOT NULL COLLATE NOCASE UNIQUE,
        aliases_json TEXT NOT NULL DEFAULT '[]',
        avatar_asset_id TEXT,
        banner_asset_id TEXT,
        origin TEXT NOT NULL,
        created_at INTEGER NOT NULL
    );

    CREATE TABLE IF NOT EXISTS asset_state (
        asset_id TEXT PRIMARY KEY REFERENCES assets(id) ON DELETE CASCADE,
        favorite INTEGER NOT NULL DEFAULT 0,
        progress_seconds REAL,
        reading_page INTEGER,
        favorite_at INTEGER,
        last_played_at INTEGER,
        last_opened_at INTEGER,
        updated_at INTEGER NOT NULL
    );

    CREATE TABLE IF NOT EXISTS scan_runs (
        id TEXT PRIMARY KEY,
        module_id TEXT NOT NULL REFERENCES library_modules(id) ON DELETE CASCADE,
        status TEXT NOT NULL,
        started_at INTEGER NOT NULL,
        finished_at INTEGER,
        scanned_count INTEGER,
        added_count INTEGER,
        updated_count INTEGER,
        missing_count INTEGER,
        deleted_count INTEGER,
        conflict_count INTEGER,
        error TEXT
    );
    CREATE INDEX IF NOT EXISTS scan_runs_module ON scan_runs(module_id, started_at DESC);

    "#
}

const OLD_TABLES: &[&str] = &[
    "domain_roots",
    "library_roots",
    "vault_items",
    "categories",
    "collections",
    "recent_items",
    "pending_projects",
    "pending_items",
    "move_conflicts",
    "scrape_whitelist",
];

const REBUILT_TABLES: &[&str] = &[
    "library_modules",
    "assets",
    "provider_directory_entries",
    "provider_directory_snapshots",
    "directory_sync_state",
    "scan_runs",
];

fn table_exists(db: &Connection, table: &str) -> rusqlite::Result<bool> {
    db.query_row(
        "SELECT EXISTS(SELECT 1 FROM sqlite_schema WHERE type='table' AND name=?1)",
        [table],
        |row| row.get(0),
    )
}

fn column_exists(db: &Connection, table: &str, column: &str) -> rusqlite::Result<bool> {
    db.query_row(
        "SELECT EXISTS(SELECT 1 FROM pragma_table_info(?1) WHERE name=?2)",
        params![table, column],
        |row| row.get(0),
    )
}

fn ready(db: &Connection) -> rusqlite::Result<bool> {
    Ok(table_exists(db, "schema_meta")?
        && db.query_row(
            "SELECT EXISTS(SELECT 1 FROM schema_meta WHERE key='module_first_v3' AND value='1')",
            [],
            |row| row.get(0),
        )?)
}

fn initialize(db: &mut Connection) -> Result<(), String> {
    initialize_inner(db).map_err(|error| format!("V3 database initialization failed: {error}"))
}

fn initialize_inner(db: &mut Connection) -> rusqlite::Result<()> {
    if ready(db)? {
        return Ok(());
    }
    // Keep references in child table declarations pointing at the final table names.
    db.execute_batch("PRAGMA foreign_keys=OFF; PRAGMA legacy_alter_table=ON;")?;
    let result = (|| -> rusqlite::Result<bool> {
        let tx = db.transaction_with_behavior(TransactionBehavior::Immediate)?;
        if ready(&tx)? {
            tx.commit()?;
            return Ok(false);
        }
        let legacy = table_exists(&tx, "assets")? && column_exists(&tx, "assets", "domain")?;
        if legacy {
            for table in REBUILT_TABLES {
                if table_exists(&tx, table)? {
                    tx.execute_batch(&format!("ALTER TABLE {table} RENAME TO old_{table};"))?;
                }
            }
        }
        tx.execute_batch(schema_sql())?;
        if legacy && table_exists(&tx, "old_library_modules")? {
            let extras = if column_exists(&tx, "old_library_modules", "extra_paths_json")? {
                "COALESCE(extra_paths_json,'[]')"
            } else {
                "'[]'"
            };
            tx.execute_batch(&format!(
                "INSERT INTO library_modules SELECT id,kind,name,remote_path,{extras},
                    enabled,sort_order,last_scanned_at,created_at,updated_at FROM old_library_modules;"
            ))?;
        }
        library_modules::seed_default_modules(&tx)?;
        if legacy {
            migrate_assets(&tx)?;
            migrate_directories(&tx)?;
            for table in REBUILT_TABLES {
                tx.execute_batch(&format!("DROP TABLE IF EXISTS old_{table};"))?;
            }
            // Index names from V2 can still be owned by the renamed tables until they are dropped.
            tx.execute_batch(schema_sql())?;
        }
        for table in OLD_TABLES {
            tx.execute_batch(&format!("DROP TABLE IF EXISTS {table};"))?;
        }

        tx.execute_batch(
            "INSERT INTO settings(key,value)
                 SELECT CASE key
                     WHEN 'offline_creator_pending_dir' THEN 'offline_creator_dir'
                     WHEN 'offline_collection_pending_dir' THEN 'offline_collection_dir'
                     WHEN 'offline_comic_pending_dir' THEN 'offline_comic_dir'
                     WHEN 'offline_gallery_pending_dir' THEN 'offline_gallery_dir'
                 END, value FROM settings
                 WHERE key IN ('offline_creator_pending_dir','offline_collection_pending_dir',
                               'offline_comic_pending_dir','offline_gallery_pending_dir')
                   AND trim(value)<>'' ON CONFLICT(key) DO UPDATE SET value=excluded.value WHERE trim(settings.value)='';
             INSERT OR IGNORE INTO settings(key,value)
                 SELECT 'curator_config',json_object('pendingPath',value,'filterWords',json('[]'))
                 FROM settings WHERE key='dir_pending' AND trim(value)<>'';
             UPDATE settings SET value=json_remove(value,'$.targetVaultRoot','$.manualAssignments')
                 WHERE key='curator_config' AND json_valid(value);
             DELETE FROM settings WHERE key IN ('dir_recent','dir_pending','dir_vault','dir_comics',
                 'offline_creator_pending_dir','offline_collection_pending_dir',
                 'offline_comic_pending_dir','offline_gallery_pending_dir');",
        )?;
        library_modules::ensure_module_schema(&tx)
            .map_err(rusqlite::Error::InvalidParameterName)?;
        crate::v2_state::prepare_state_schema(&tx)?;
        tx.execute_batch(
            "INSERT OR REPLACE INTO schema_meta(key,value)
             VALUES('schema_version','3'),('module_first_v3','1');",
        )?;
        if tx.query_row(
            "SELECT EXISTS(SELECT 1 FROM pragma_foreign_key_check)",
            [],
            |r| r.get::<_, bool>(0),
        )? {
            return Err(rusqlite::Error::SqliteFailure(
                rusqlite::ffi::Error::new(rusqlite::ffi::SQLITE_CONSTRAINT_FOREIGNKEY),
                Some("Foreign key violation after module migration".into()),
            ));
        }
        tx.commit()?;
        Ok(true)
    })();
    db.execute_batch("PRAGMA legacy_alter_table=OFF; PRAGMA foreign_keys=ON;")?;
    if result? {
        db.execute_batch("VACUUM; PRAGMA optimize;")?;
    }
    Ok(())
}

const RANK_REFERENCES: &[(&str, &str)] = &[
    ("comic_volumes", "asset_id"),
    ("movie_asset_bindings", "asset_id"),
    ("author_assets", "asset_id"),
    ("collection_items", "asset_id"),
    ("gallery_items", "asset_id"),
    ("asset_state", "asset_id"),
];

const ASSET_REFERENCES: &[(&str, &str, bool)] = &[
    ("asset_state", "asset_id", true),
    ("movie_asset_bindings", "asset_id", true),
    ("author_assets", "asset_id", true),
    ("collection_items", "asset_id", true),
    ("gallery_items", "asset_id", true),
    ("comic_volumes", "asset_id", true),
    ("comic_archives", "asset_id", true),
    ("comic_pages", "archive_asset_id", true),
    ("scrape_failures", "asset_id", true),
    ("scrape_ignored_assets", "asset_id", true),
    ("movie_subtitles", "asset_id", true),
    ("comic_reading_progress", "asset_id", true),
    ("comic_cover_overrides", "cover_asset_id", true),
    ("gallery_cover_overrides", "cover_asset_id", true),
    ("collection_cover_overrides", "cover_asset_id", true),
    ("comic_works", "cover_asset_id", false),
    ("comic_archives", "cover_asset_id", false),
    ("gallery_sets", "cover_asset_id", false),
    ("collection_albums", "cover_asset_id", false),
    ("authors", "avatar_asset_id", false),
    ("authors", "banner_asset_id", false),
    ("gallery_reading_history", "cover_asset_id", false),
    ("directory_sync_state", "cover_asset_id", false),
    ("assets", "thumbnail_asset_id", false),
    ("old_directory_sync_state", "cover_asset_id", false),
    ("old_assets", "thumbnail_asset_id", false),
];

fn module_for(path: &str) -> String {
    format!(
        "(SELECT module_id FROM v3_roots WHERE {path}=root
                 OR substr({path},1,length(root)+1)=root||'/'
                 ORDER BY length(root) DESC,sort_order,module_id LIMIT 1)"
    )
}

fn migrate_assets(db: &Connection) -> rusqlite::Result<()> {
    db.execute_batch(
        "CREATE TEMP TABLE v3_roots(module_id TEXT, root TEXT, sort_order INTEGER);
         INSERT INTO v3_roots SELECT id,rtrim(trim(remote_path),'/'),sort_order FROM library_modules
           WHERE trim(remote_path)<>'';
         INSERT INTO v3_roots
           SELECT m.id,rtrim(trim(p.value),'/'),m.sort_order FROM library_modules m,
                  json_each(CASE WHEN json_valid(m.extra_paths_json) THEN m.extra_paths_json ELSE '[]' END) p
           WHERE p.type='text' AND trim(p.value)<>'';
         CREATE TEMP TABLE v3_asset_modules(id TEXT PRIMARY KEY,module_id TEXT);
         CREATE TEMP TABLE v3_duplicates(old_id TEXT PRIMARY KEY,keep_id TEXT NOT NULL);",
    )?;
    let module = module_for("a.remote_path");
    let module = if column_exists(db, "old_assets", "module_id")? {
        format!("COALESCE(a.module_id,{module})")
    } else {
        module
    };
    db.execute_batch(&format!(
        "INSERT INTO v3_asset_modules SELECT a.id,{module} FROM old_assets a;"
    ))?;
    db.execute_batch("CREATE TEMP TABLE v3_referenced(id TEXT PRIMARY KEY) WITHOUT ROWID;")?;
    for (table, column) in RANK_REFERENCES {
        if column_exists(db, table, column)? {
            db.execute_batch(&format!(
                "INSERT OR IGNORE INTO v3_referenced SELECT {column} FROM {table};"
            ))?;
        }
    }
    db.execute_batch(&format!(
        "INSERT INTO v3_duplicates
         SELECT id,keep_id FROM (
             SELECT a.id,FIRST_VALUE(a.id) OVER (
                 PARTITION BY m.module_id,a.remote_path
                 ORDER BY (a.id IN (SELECT id FROM v3_referenced)) DESC, a.last_seen_at DESC,a.id
             ) keep_id
             FROM old_assets a JOIN v3_asset_modules m ON m.id=a.id
             JOIN library_modules l ON l.id=m.module_id
         ) WHERE id<>keep_id;"
    ))?;

    merge_references(db, true)?;
    db.execute_batch("DROP TABLE v3_referenced;")?;
    // Copy survivors after updating references (including thumbnail IDs on old_assets).
    db.execute_batch(
        "INSERT INTO assets(id,module_id,remote_path,file_name,parent_path,media_type,size_bytes,etag,content_hash,
             thumbnail_asset_id,duration_seconds,modified_at,missing,missing_since,missing_scan_count,
             first_seen_at,last_seen_at,last_scan_id)
         SELECT a.id,m.module_id,a.remote_path,a.file_name,a.parent_path,a.media_type,a.size_bytes,a.etag,a.content_hash,
             a.thumbnail_asset_id,a.duration_seconds,a.modified_at,a.missing,a.missing_since,a.missing_scan_count,
             a.first_seen_at,a.last_seen_at,a.last_scan_id
         FROM old_assets a JOIN v3_asset_modules m ON m.id=a.id
         JOIN library_modules l ON l.id=m.module_id WHERE a.id NOT IN (SELECT old_id FROM v3_duplicates);
         UPDATE assets SET media_type='comicPage'
          WHERE media_type='image'
            AND module_id IN (SELECT id FROM library_modules WHERE kind='comics');
         DELETE FROM comic_pages WHERE archive_asset_id NOT IN (SELECT asset_id FROM comic_archives);",
    )?;
    if table_exists(db, "old_scan_runs")? {
        // Keep history only when surviving evidence associates the run with one module.
        db.execute_batch(
            "INSERT INTO scan_runs
             SELECT s.id,m.module_id,s.status,s.started_at,s.finished_at,s.scanned_count,s.added_count,
                    s.updated_count,s.missing_count,s.deleted_count,s.conflict_count,s.error
             FROM old_scan_runs s JOIN (
                 SELECT a.last_scan_id,min(m.module_id) module_id
                 FROM old_assets a JOIN v3_asset_modules m ON m.id=a.id
                 JOIN library_modules l ON l.id=m.module_id
                 GROUP BY a.last_scan_id HAVING count(DISTINCT m.module_id)=1
             ) m ON m.last_scan_id=s.id;",
        )?;
    }
    Ok(())
}

// The caller creates v3_duplicates(old_id,keep_id) for the duration of the transaction.
pub(crate) fn merge_references(db: &Connection, migrating: bool) -> rusqlite::Result<()> {
    // Combine independent playback, reading and favorite fields before resolving the primary key.
    if table_exists(db, "asset_state")? {
        for col in ["favorite_at", "last_played_at"] {
            if !column_exists(db, "asset_state", col)? {
                db.execute_batch(&format!(
                    "ALTER TABLE asset_state ADD COLUMN {col} INTEGER;"
                ))?;
            }
        }
        db.execute_batch(
            "INSERT INTO asset_state(asset_id,favorite,progress_seconds,reading_page,favorite_at,last_played_at,last_opened_at,updated_at)
             SELECT d.keep_id,s.favorite,s.progress_seconds,s.reading_page,s.favorite_at,s.last_played_at,s.last_opened_at,s.updated_at
             FROM asset_state s JOIN v3_duplicates d ON d.old_id=s.asset_id WHERE 1 ORDER BY s.updated_at
             ON CONFLICT(asset_id) DO UPDATE SET
               favorite=max(asset_state.favorite,excluded.favorite),
               favorite_at=nullif(max(coalesce(asset_state.favorite_at,0),coalesce(excluded.favorite_at,0)),0),
               last_played_at=nullif(max(coalesce(asset_state.last_played_at,0),coalesce(excluded.last_played_at,0)),0),
               last_opened_at=nullif(max(coalesce(asset_state.last_opened_at,0),coalesce(excluded.last_opened_at,0)),0),
               progress_seconds=CASE WHEN coalesce(excluded.last_played_at,excluded.updated_at)>=coalesce(asset_state.last_played_at,asset_state.updated_at)
                   THEN coalesce(excluded.progress_seconds,asset_state.progress_seconds)
                   ELSE coalesce(asset_state.progress_seconds,excluded.progress_seconds) END,
               reading_page=CASE WHEN excluded.updated_at>=asset_state.updated_at
                   THEN coalesce(excluded.reading_page,asset_state.reading_page)
                   ELSE coalesce(asset_state.reading_page,excluded.reading_page) END,
               updated_at=max(asset_state.updated_at,excluded.updated_at);",
        )?;
    }
    if column_exists(db, "comic_archives", "manifest_json")? {
        db.execute_batch(
            "INSERT INTO comic_archives(asset_id,page_count,manifest_json,cover_asset_id,updated_at)
             SELECT d.keep_id,c.page_count,c.manifest_json,c.cover_asset_id,c.updated_at
             FROM comic_archives c JOIN v3_duplicates d ON d.old_id=c.asset_id WHERE 1 ORDER BY c.updated_at
             ON CONFLICT(asset_id) DO UPDATE SET
                 page_count=max(comic_archives.page_count,excluded.page_count),
                 manifest_json=coalesce(comic_archives.manifest_json,excluded.manifest_json),
                 cover_asset_id=coalesce(comic_archives.cover_asset_id,excluded.cover_asset_id),
                 updated_at=max(comic_archives.updated_at,excluded.updated_at);",
        )?;
    }
    // Keep archive pages until their parent ID has changed when cascading FKs are enabled.
    if !migrating {
        db.execute_batch("UPDATE OR IGNORE comic_pages SET archive_asset_id=(SELECT keep_id FROM v3_duplicates
            WHERE old_id=archive_asset_id) WHERE archive_asset_id IN (SELECT old_id FROM v3_duplicates);")?;
    }
    for (table, column, required) in ASSET_REFERENCES {
        if !column_exists(db, table, column)? {
            continue;
        }
        let target = format!("{column} IN (SELECT old_id FROM v3_duplicates)");
        db.execute_batch(&format!(
            "UPDATE OR IGNORE {table} SET {column}=(SELECT keep_id FROM v3_duplicates WHERE old_id={table}.{column}) WHERE {target};"
        ))?;
        let mut stale = target;
        if migrating {
            stale.push_str(&format!(
                " OR NOT EXISTS(SELECT 1 FROM v3_asset_modules m
                JOIN library_modules l ON l.id=m.module_id WHERE m.id={table}.{column})"
            ));
        }
        if *required {
            db.execute_batch(&format!(
                "DELETE FROM {table} WHERE {column} IS NOT NULL AND ({stale});"
            ))?;
        } else if matches!(
            *column,
            "cover_asset_id" | "avatar_asset_id" | "banner_asset_id"
        ) && db.query_row(
            "SELECT [notnull]=0 FROM pragma_table_info(?1) WHERE name=?2",
            params![table, column],
            |r| r.get::<_, bool>(0),
        )? {
            db.execute_batch(&format!(
                "UPDATE {table} SET {column}=NULL WHERE {column} IS NOT NULL AND ({stale});"
            ))?;
        }
    }
    Ok(())
}

fn migrate_directories(db: &Connection) -> rusqlite::Result<()> {
    let parent_module = module_for("parent_path");
    if table_exists(db, "old_provider_directory_snapshots")? {
        db.execute_batch(&format!(
            "INSERT INTO provider_directory_snapshots
             SELECT mid,parent_path,max(completed_at) FROM (
                 SELECT {parent_module} mid,parent_path,completed_at FROM old_provider_directory_snapshots
             ) WHERE mid IS NOT NULL GROUP BY mid,parent_path;"
        ))?;
    }
    if table_exists(db, "old_provider_directory_entries")? {
        let order = if table_exists(db, "old_provider_directory_snapshots")? {
            "COALESCE((SELECT completed_at FROM old_provider_directory_snapshots s
                    WHERE s.domain=e.domain AND s.root_id=e.root_id AND s.parent_path=e.parent_path),0),"
        } else {
            ""
        };
        let entry_module = module_for("e.parent_path");
        db.execute_batch(&format!(
            "INSERT OR REPLACE INTO provider_directory_entries
             SELECT mid,parent_path,remote_path,name,is_directory,size_bytes,modified_at,etag FROM (
                 SELECT {entry_module} mid,e.* FROM old_provider_directory_entries e
                 ORDER BY {order} e.domain,e.root_id
             ) WHERE mid IS NOT NULL;"
        ))?;
    }
    if table_exists(db, "old_directory_sync_state")? {
        let dir_module = module_for("remote_path");
        db.execute_batch(&format!(
            "INSERT OR REPLACE INTO directory_sync_state
             SELECT mid,remote_path,scanned_at,revision,cover_asset_id FROM (
                 SELECT {dir_module} mid,* FROM old_directory_sync_state ORDER BY scanned_at,root_id
             ) WHERE mid IS NOT NULL;"
        ))?;
    }
    db.execute_batch("DROP TABLE v3_duplicates; DROP TABLE v3_asset_modules; DROP TABLE v3_roots;")
}

#[cfg(test)]
pub(crate) fn test_db() -> Connection {
    let mut db = Connection::open_in_memory().unwrap();
    initialize(&mut db).unwrap();
    db
}

#[cfg(test)]
mod tests {
    use super::*;

    fn count(db: &Connection, sql: &str) -> i64 {
        db.query_row(sql, [], |r| r.get(0)).unwrap()
    }

    #[test]
    fn fresh_schema_seeds_five_modules_without_legacy_tables() {
        let db = test_db();
        assert_eq!(count(&db, "SELECT count(*) FROM library_modules"), 5);
        assert_eq!(count(&db,"SELECT count(*) FROM library_modules WHERE kind='comics' AND remote_path='/115open/文件/漫画'"),1);
        for table in OLD_TABLES {
            assert!(!table_exists(&db, table).unwrap());
        }
        for table in REBUILT_TABLES {
            assert!(!column_exists(&db, table, "domain").unwrap());
            assert!(!column_exists(&db, table, "root_id").unwrap());
        }
    }

    #[test]
    fn v2_to_v3_merges_comic_references_and_is_idempotent_on_reopen() {
        let file =
            std::env::temp_dir().join(format!("pml-migration-{}.sqlite3", rand::random::<u64>()));
        let mut db = Connection::open(&file).unwrap();
        db.execute_batch(r#"
            PRAGMA foreign_keys=ON;
            CREATE TABLE schema_meta(key TEXT PRIMARY KEY,value TEXT NOT NULL);
            INSERT INTO schema_meta VALUES('schema_version','2');
            CREATE TABLE settings(key TEXT PRIMARY KEY,value TEXT NOT NULL);
            INSERT INTO settings VALUES('dir_pending','/staging'),
                ('offline_creator_pending_dir','/custom'),
                ('curator_config','{"pendingPath":"/staging","targetVaultRoot":"/old","manualAssignments":{},"filterWords":["a"]}');
            CREATE TABLE library_modules(id TEXT PRIMARY KEY,kind TEXT,name TEXT,remote_path TEXT,
                domain TEXT,extra_paths_json TEXT,enabled INTEGER,sort_order INTEGER,
                last_scanned_at INTEGER,created_at INTEGER,updated_at INTEGER);
            INSERT INTO library_modules VALUES
                ('books','comics','漫画','/books','comics','["/115open/文件/漫画"]',1,2,NULL,1,1),
                ('all','collections','合集','/115open/文件','vault','[]',1,1,NULL,1,1);
            CREATE TABLE assets(id TEXT PRIMARY KEY,domain TEXT NOT NULL CHECK(domain IN ('vault','comics','pending')),
                root_id TEXT NOT NULL,module_id TEXT,remote_path TEXT NOT NULL,file_name TEXT NOT NULL,
                parent_path TEXT NOT NULL,media_type TEXT NOT NULL,size_bytes INTEGER DEFAULT 1,
                etag TEXT,content_hash TEXT,thumbnail_asset_id TEXT,duration_seconds INTEGER,modified_at TEXT,
                missing INTEGER DEFAULT 0,missing_since INTEGER,missing_scan_count INTEGER DEFAULT 0,
                first_seen_at INTEGER DEFAULT 1,last_seen_at INTEGER NOT NULL,last_scan_id TEXT,
                UNIQUE(domain,remote_path));
            INSERT INTO assets(id,domain,root_id,module_id,remote_path,file_name,parent_path,media_type,last_seen_at) VALUES
             ('winner','comics','r1','books','/115open/文件/漫画/本.cbz','本.cbz','/115open/文件/漫画','comicArchive',30),
             ('other','vault','r2',NULL,'/115open/文件/漫画/本.cbz','本.cbz','/115open/文件/漫画','comicArchive',20),
             ('orphan','pending','r3',NULL,'/staging/item','item','/staging','video',10),
             ('invalid','vault','r2','absent','/somewhere','item','/','video',10),
             ('prefix','vault','r2',NULL,'/115open/文件/漫画集/extra','extra','/115open/文件/漫画集','image',5),
             ('referenced','comics','r1',NULL,'/books/a','a','/books','comicPage',1),
             ('newer','vault','r2',NULL,'/books/a','a','/books','image',100);
            CREATE TABLE asset_state(asset_id TEXT PRIMARY KEY REFERENCES assets(id) ON DELETE CASCADE,
                favorite INTEGER NOT NULL DEFAULT 0,progress_seconds REAL,reading_page INTEGER,last_opened_at INTEGER,updated_at INTEGER NOT NULL);
            INSERT INTO asset_state VALUES('winner',0,NULL,5,3,3),('other',1,77,NULL,2,2),('orphan',1,1,1,1,1);
            CREATE TABLE comic_volumes(id TEXT PRIMARY KEY,asset_id TEXT REFERENCES assets(id));
            INSERT INTO comic_volumes VALUES('v1','other'),('v2','referenced');
            CREATE TABLE comic_archives(asset_id TEXT PRIMARY KEY REFERENCES assets(id) ON DELETE CASCADE,
                page_count INTEGER,manifest_json TEXT,cover_asset_id TEXT,updated_at INTEGER);
            INSERT INTO comic_archives VALUES('winner',0,NULL,NULL,1),('other',1,'manifest','other',2),('orphan',1,NULL,NULL,1);
            CREATE TABLE comic_pages(archive_asset_id TEXT REFERENCES comic_archives(asset_id) ON DELETE CASCADE,
                page_index INTEGER,entry_name TEXT,PRIMARY KEY(archive_asset_id,page_index));
            INSERT INTO comic_pages VALUES('other',0,'1.jpg'),('orphan',0,'lost.jpg');
            CREATE TABLE comic_cover_overrides(work_id TEXT PRIMARY KEY, cover_asset_id TEXT REFERENCES assets(id));
            INSERT INTO comic_cover_overrides VALUES('work','other');
            CREATE TABLE provider_directory_entries(domain TEXT,root_id TEXT,parent_path TEXT,remote_path TEXT,
                name TEXT,is_directory INTEGER,size_bytes INTEGER,modified_at TEXT,etag TEXT);
            INSERT INTO provider_directory_entries VALUES
                ('comics','r1','/115open/文件/漫画','/115open/文件/漫画/本.cbz','本.cbz',0,31,NULL,NULL),
                ('pending','r3','/staging','/staging/item','item',0,12,NULL,NULL);
            CREATE TABLE provider_directory_snapshots(domain TEXT,root_id TEXT,parent_path TEXT,completed_at INTEGER);
            INSERT INTO provider_directory_snapshots VALUES('comics','r1','/115open/文件/漫画',33),('pending','r3','/staging',1);
            CREATE TABLE directory_sync_state(root_id TEXT,remote_path TEXT,scanned_at INTEGER,revision TEXT,cover_asset_id TEXT);
            INSERT INTO directory_sync_state VALUES('r1','/115open/文件/漫画',33,'rev','other');
            CREATE TABLE scan_runs(id TEXT PRIMARY KEY,domain TEXT,status TEXT,started_at INTEGER,finished_at INTEGER,
                scanned_count INTEGER,added_count INTEGER,updated_count INTEGER,missing_count INTEGER,
                deleted_count INTEGER,conflict_count INTEGER,error TEXT);
            INSERT INTO scan_runs(id,domain,status,started_at) VALUES('run','comics','success',1);
            UPDATE assets SET last_scan_id='run' WHERE id='other';
        "#).unwrap();
        for table in OLD_TABLES {
            db.execute_batch(&format!("CREATE TABLE {table}(id TEXT PRIMARY KEY);"))
                .unwrap();
        }
        initialize(&mut db).unwrap();
        drop(db);
        let mut db = Connection::open(&file).unwrap();
        db.execute_batch("PRAGMA foreign_keys=ON;").unwrap();
        initialize(&mut db).unwrap();
        assert_eq!(db.total_changes(), 0);
        assert_eq!(
            count(&db, "SELECT count(*) FROM pragma_foreign_key_check"),
            0
        );
        assert_eq!(count(&db,"SELECT count(*) FROM schema_meta WHERE (key='schema_version' AND value='3') OR (key='module_first_v3' AND value='1')"),2);
        assert_eq!(count(&db, "SELECT count(*) FROM assets"), 3);
        assert_eq!(count(&db,"SELECT count(*) FROM assets WHERE module_id='books' AND id IN ('winner','referenced')"),2);
        assert_eq!(
            count(
                &db,
                "SELECT count(*) FROM assets WHERE module_id='all' AND id='prefix'"
            ),
            1
        );
        assert_eq!(count(&db,"SELECT count(*) FROM asset_state WHERE asset_id='winner' AND favorite=1 AND progress_seconds=77 AND reading_page=5"),1);
        assert_eq!(
            count(
                &db,
                "SELECT count(*) FROM comic_volumes WHERE asset_id IN ('winner','referenced')"
            ),
            2
        );
        assert_eq!(count(&db,"SELECT count(*) FROM comic_archives WHERE asset_id='winner' AND manifest_json='manifest' AND cover_asset_id='winner'"),1);
        assert_eq!(
            count(
                &db,
                "SELECT count(*) FROM comic_pages WHERE archive_asset_id='winner'"
            ),
            1
        );
        assert_eq!(
            count(
                &db,
                "SELECT count(*) FROM comic_cover_overrides WHERE cover_asset_id='winner'"
            ),
            1
        );
        assert_eq!(count(&db,"SELECT count(*) FROM directory_sync_state WHERE module_id='books' AND cover_asset_id='winner'"),1);
        assert_eq!(
            count(&db, "SELECT count(*) FROM provider_directory_entries"),
            1
        );
        assert_eq!(
            count(
                &db,
                "SELECT count(*) FROM provider_directory_snapshots WHERE module_id='books'"
            ),
            1
        );
        assert_eq!(
            count(
                &db,
                "SELECT count(*) FROM scan_runs WHERE module_id='books'"
            ),
            1
        );
        assert_eq!(
            count(
                &db,
                "SELECT count(*) FROM settings WHERE key='offline_creator_dir' AND value='/custom'"
            ),
            1
        );
        assert_eq!(count(&db,"SELECT count(*) FROM settings WHERE key='curator_config' AND json_type(value,'$.manualAssignments') IS NULL AND json_type(value,'$.targetVaultRoot') IS NULL"),1);
        for table in OLD_TABLES {
            assert!(!table_exists(&db, table).unwrap());
        }
        for table in REBUILT_TABLES {
            assert!(!column_exists(&db, table, "domain").unwrap());
            assert!(!column_exists(&db, table, "root_id").unwrap());
        }
        assert!(db
            .execute("UPDATE assets SET module_id=NULL WHERE id='winner'", [])
            .is_err());
        assert!(db
            .execute(
                "UPDATE assets SET remote_path='/books/a' WHERE id='winner'",
                []
            )
            .is_err());
        drop(db);
        std::fs::remove_file(file).unwrap();
    }
}
