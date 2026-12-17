//! Library runtime configuration.
use crate::{library_db, AppHandle};
use rusqlite::Connection;

pub(crate) fn open(app: &AppHandle) -> Result<Connection, String> {
    library_db::open(app)
}
