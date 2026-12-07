//! In-app updates. On every launch the app asks the release bucket's
//! `latest.json` (see `scripts/publish-release.sh`) whether a newer version
//! exists, offers to install it, and restarts into it. Updates are verified
//! against the public key in `tauri.conf.json`; the matching private key signs
//! the `.app.tar.gz` updater artifacts on CI.

use tauri::AppHandle;
use tauri_plugin_dialog::{DialogExt, MessageDialogButtons, MessageDialogKind};
use tauri_plugin_updater::UpdaterExt;

/// Checks for an update and, if the user accepts, installs it and restarts.
/// Runs off the main thread: the dialogs block the calling task.
pub async fn check_and_offer(app: AppHandle) {
    let updater = match app.updater() {
        Ok(updater) => updater,
        Err(error) => {
            log::warn!("updater unavailable: {error}");
            return;
        }
    };
    let update = match updater.check().await {
        Ok(Some(update)) => update,
        Ok(None) => {
            log::info!("update check: this is the latest version");
            return;
        }
        Err(error) => {
            log::warn!("update check failed: {error}");
            return;
        }
    };
    log::info!(
        "update available: {} (running {})",
        update.version,
        update.current_version
    );

    let install = app
        .dialog()
        .message(format!(
            "Multi Desktop {} is available (you have {}). The app restarts after installing.",
            update.version, update.current_version
        ))
        .title("Update available")
        .kind(MessageDialogKind::Info)
        .buttons(MessageDialogButtons::OkCancelCustom(
            "Install and Restart".to_string(),
            "Later".to_string(),
        ))
        .blocking_show();
    if !install {
        return;
    }

    match update.download_and_install(|_, _| {}, || {}).await {
        Ok(()) => {
            log::info!("update installed; restarting");
            app.restart();
        }
        Err(error) => {
            log::error!("update failed: {error}");
            app.dialog()
                .message(format!(
                    "The update could not be installed: {error}\n\nDownload the new version from https://multi.bighelp.ai/ instead."
                ))
                .title("Update failed")
                .kind(MessageDialogKind::Error)
                .blocking_show();
        }
    }
}
