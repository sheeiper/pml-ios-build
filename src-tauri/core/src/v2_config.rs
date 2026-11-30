//! V2-resident runtime configuration.
use crate::{four_domains, AppHandle};
use rusqlite::{Connection, OptionalExtension};

pub(crate) fn open(app: &AppHandle) -> Result<Connection, String> {
    four_domains::ensure_v2(app)?;
    let mut db = four_domains::open_v2(app)?;
    // The durable marker is committed with both auxiliary tables. Ordinary
    // configuration/media requests must not take a SQLite writer lock.
    let ready = db
        .query_row(
            "SELECT 1 FROM schema_meta WHERE key='runtime_config_imported'",
            [],
            |_| Ok(()),
        )
        .optional()
        .map_err(|e| e.to_string())?
        .is_some();
    if ready {
        return Ok(db);
    }
    let tx = db
        .transaction_with_behavior(rusqlite::TransactionBehavior::Immediate)
        .map_err(|e| e.to_string())?;
    tx.execute_batch(
        "CREATE TABLE IF NOT EXISTS settings(key TEXT PRIMARY KEY,value TEXT NOT NULL);
        CREATE TABLE IF NOT EXISTS library_roots(id TEXT PRIMARY KEY,kind TEXT NOT NULL,remote_path TEXT NOT NULL,created_at INTEGER NOT NULL);",
    )
    .map_err(|e| e.to_string())?;
    tx.execute(
        "INSERT OR IGNORE INTO schema_meta(key,value) VALUES('runtime_config_imported','1')",
        [],
    )
    .map_err(|e| e.to_string())?;
    tx.execute(
        "INSERT OR IGNORE INTO library_roots(id,kind,remote_path,created_at) SELECT root_id,CASE WHEN domain='comics' THEN 'comics' ELSE 'media' END,remote_path,updated_at FROM domain_roots",
        [],
    )
    .map_err(|e| e.to_string())?;
    tx.commit().map_err(|e| e.to_string())?;
    Ok(db)
}
