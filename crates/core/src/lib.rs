//! Turns a tested catalog app into packages for Intune, SCCM or any other tool.
//!
//! The steps, in order: read the [`catalog`], [`download`] the vendor's
//! installer and check it, then [`package`] it for one or more targets.

pub mod catalog;
pub mod commands;
pub mod download;
pub mod exe;
mod http;
pub mod intunewin;
pub mod network;
pub mod own;
pub mod package;
mod report;
mod sccm;
pub mod updates;
