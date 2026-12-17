pub(crate) mod library_db;
pub(crate) mod module_scan;
pub mod folder_duplicates;
pub mod library_modules;
pub mod comic_library;
pub mod comic_scraper;
pub mod online_comics;
pub mod magnet_search;
pub mod offline_download;
pub mod cloud_fs;
pub mod media_library;
pub mod telegram_public;
pub mod v2_catalog;
pub mod v2_state;
pub mod jav_scraper;
pub mod movie_extras;
pub mod performers;
pub mod album_bundler;
mod v2_config;
mod v2_moves;
pub mod rt;
pub mod server;
pub mod releases;

pub mod compat;
pub mod enhance_models;
pub use compat::{AppHandle, State};

#[cfg(feature = "ios-ffi")]
pub mod ios_ffi;
