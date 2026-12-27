//! The Silentwrap window. The pages are in `ui`; this file is what they can ask for.

// Without this, Windows opens a console next to the window.
#![cfg_attr(not(debug_assertions), windows_subsystem = "windows")]

use std::collections::BTreeMap;
use std::ops::ControlFlow;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex, PoisonError, RwLock};
use std::thread;

use serde::{Deserialize, Serialize};
use silentwrap_core::catalog::{App, Catalog};
use silentwrap_core::download::{self, DownloadError, Problem};
use silentwrap_core::exe::{self, Installed, Switches};
use silentwrap_core::own::{self, Own};
use silentwrap_core::package::{self, Audience, Choices, Target};
use silentwrap_core::{network, updates};
use tauri::ipc::Channel;
use tauri::{AppHandle, Manager, State, Theme, WebviewWindow};
use tauri_plugin_dialog::DialogExt;
use tauri_plugin_opener::OpenerExt;

const REQUEST_AN_APP: &str =
    "https://github.com/mfadzli-cmd/Silentwrap/issues/new?template=app-request.yml";
const DOWNLOADS_AT_ONCE: usize = 3;

struct Silentwrap {
    catalog: RwLock<Catalog>,
    /// The installers that the admin added, until the window closes.
    own: RwLock<Vec<Own>>,
    /// Off with --no-update: use the app list inside this program.
    look_for_updates: bool,
    /// Set to stop the packages being made now. Each run has its own.
    cancel: Mutex<Arc<AtomicBool>>,
}

impl Silentwrap {
    fn catalog(&self) -> Catalog {
        let catalog = self.catalog.read().unwrap_or_else(PoisonError::into_inner);
        catalog.clone()
    }

    fn own(&self) -> Vec<Own> {
        let own = self.own.read().unwrap_or_else(PoisonError::into_inner);
        own.clone()
    }

    fn app(&self, id: &str) -> Result<App, String> {
        if let Some(own) = self.own().into_iter().find(|own| own.app.id == id) {
            return Ok(own.app);
        }
        self.catalog()
            .find(id)
            .cloned()
            .ok_or_else(|| format!("Silentwrap doesn't support '{id}'."))
    }

    fn new_run(&self) -> Arc<AtomicBool> {
        let mut current = self.cancel.lock().unwrap_or_else(PoisonError::into_inner);
        current.store(true, Ordering::Relaxed);
        *current = Arc::default();
        current.clone()
    }
}

#[derive(Serialize)]
struct AppList {
    apps: Vec<AppInfo>,
    /// The day of the list, as YYYY-MM-DD.
    day: String,
}

#[derive(Serialize)]
struct AppInfo {
    id: String,
    name: String,
    version: String,
    tested: String,
    /// The installer's file name.
    file_name: String,
    package_name: String,
    options: Vec<OptionInfo>,
    /// The admin's own installer, not from the catalog.
    own: bool,
    /// Whether it can go to only the PCs that already have the app.
    finds_older: bool,
    note: Option<String>,
}

#[derive(Serialize)]
struct OptionInfo {
    id: String,
    label: String,
    /// What to ask for, when the option needs a file.
    file: Option<String>,
}

/// One app and what the admin chose for it.
#[derive(Deserialize)]
struct Job {
    id: String,
    options: Vec<String>,
    files: BTreeMap<String, PathBuf>,
    everyone: bool,
    /// For the admin's own installer: more settings for its command.
    settings: String,
}

impl Job {
    fn audience(&self) -> Audience {
        if self.everyone {
            Audience::Everyone
        } else {
            Audience::AlreadyInstalled
        }
    }

    fn choices(&self) -> Choices {
        Choices {
            options: self.options.clone(),
            files: self.files.clone(),
            audience: self.audience(),
            extra_args: self.settings.clone(),
        }
    }
}

#[derive(Clone, Copy, Deserialize)]
#[serde(rename_all = "lowercase")]
enum To {
    Intune,
    Sccm,
    Folder,
}

impl From<To> for Target {
    fn from(to: To) -> Self {
        match to {
            To::Intune => Self::Intune,
            To::Sccm => Self::Sccm,
            To::Folder => Self::Folder,
        }
    }
}

#[derive(Clone, Serialize)]
struct Progress {
    id: String,
    #[serde(flatten)]
    stage: Stage,
}

#[derive(Clone, Serialize)]
#[serde(tag = "stage", rename_all = "lowercase")]
enum Stage {
    Downloading {
        percent: Option<u64>,
    },
    /// Downloaded, and the same file we tested.
    Checked,
    Ready {
        folder: PathBuf,
    },
    /// The installer couldn't be downloaded.
    Blocked(Blocked),
    /// The installer is fine, but the package couldn't be written.
    Failed {
        message: String,
    },
}

#[derive(Clone, Serialize)]
struct Blocked {
    message: String,
    /// The text for the security team, if the network could be the cause.
    request: Option<String>,
}

impl Blocked {
    fn new(app: &App, error: &DownloadError) -> Self {
        Self {
            message: error.to_string(),
            request: error
                .may_be_blocked()
                .then(|| network::request(&[app], &[error])),
        }
    }
}

#[derive(Serialize)]
struct Commands {
    install: String,
    uninstall: String,
}

#[derive(Serialize)]
struct Section {
    title: String,
    rows: Vec<(&'static str, String)>,
}

#[derive(Serialize)]
struct Network {
    addresses: Vec<Address>,
    request: Option<String>,
}

#[derive(Serialize)]
struct Address {
    host: String,
    needed_for: Vec<String>,
    problem: Option<String>,
}

#[tauri::command]
fn apps(state: State<Silentwrap>) -> AppList {
    let info = |app: &App, note| AppInfo {
        id: app.id.clone(),
        name: app.name.clone(),
        version: app.version.clone(),
        tested: app.tested.clone(),
        file_name: app.installer.file_name.clone(),
        package_name: app.package_name(),
        options: app
            .options
            .iter()
            .map(|option| OptionInfo {
                id: option.id.clone(),
                label: option.label.clone(),
                file: option.file.as_ref().map(|file| file.label.clone()),
            })
            .collect(),
        own: app.is_own(),
        finds_older: app.finds_older(),
        note,
    };
    let (own, catalog) = (state.own(), state.catalog());
    let own = own.iter().map(|own| info(&own.app, own.note.clone()));
    AppList {
        apps: own
            .chain(catalog.apps.iter().map(|app| info(app, None)))
            .collect(),
        day: catalog.day().to_owned(),
    }
}

/// What the page needs to ask about an .exe.
#[derive(Serialize)]
struct ExeInfo {
    /// Whether its silent switches are known.
    recognised: bool,
    /// The apps on this PC, the likely ones first.
    installed: Vec<Installed>,
}

#[tauri::command(async)]
fn open_exe(file: PathBuf) -> Result<ExeInfo, String> {
    let exe = exe::open(&file)?;
    Ok(ExeInfo {
        recognised: exe.kind.switches().is_some(),
        installed: exe::installed(&exe),
    })
}

/// The app that an .exe installed on this PC.
#[derive(Deserialize)]
struct Picked {
    key: String,
    /// Empty for the ones that Silentwrap knows.
    switches: Switches,
}

/// Adds the admin's own installer to the list, and returns its id.
#[tauri::command(async)]
fn add_own(
    state: State<Silentwrap>,
    file: PathBuf,
    picked: Option<Picked>,
) -> Result<String, String> {
    let new = match picked {
        None => own::read(&file)?,
        Some(Picked { key, switches }) => {
            let exe = exe::open(&file)?;
            let installed = exe::installed(&exe);
            let app = installed.iter().find(|app| app.key == key);
            exe::read(
                &exe,
                app.ok_or("That app isn't on this PC any more.")?,
                &switches,
            )?
        }
    };
    let id = new.app.id.clone();
    let mut own = state.own.write().unwrap_or_else(PoisonError::into_inner);
    own.retain(|other| other.app.id != id);
    own.insert(0, new);
    Ok(id)
}

/// Looks for a newer app list. Without one, the list on this PC still works.
#[tauri::command(async)]
fn update_apps(state: State<Silentwrap>) -> Result<(), String> {
    if !state.look_for_updates {
        return Ok(());
    }
    let folder = updates::folder();
    updates::update(&folder).map_err(|e| e.to_string())?;
    let mut catalog = state
        .catalog
        .write()
        .unwrap_or_else(PoisonError::into_inner);
    *catalog = updates::saved(&folder);
    Ok(())
}

#[tauri::command]
fn preview(state: State<Silentwrap>, job: Job) -> Result<Commands, String> {
    let (install, uninstall) =
        package::preview(&state.app(&job.id)?, &job.choices()).map_err(|e| e.to_string())?;
    Ok(Commands { install, uninstall })
}

#[tauri::command]
fn intune_values(state: State<Silentwrap>, job: Job) -> Result<Vec<Section>, String> {
    let sections = package::intune_values(&state.app(&job.id)?, job.audience());
    Ok(sections
        .into_iter()
        .map(|s| Section {
            title: s.title,
            rows: s.rows,
        })
        .collect())
}

/// Downloads the installers and makes the packages. One app's problem doesn't
/// stop the others. Returns when all are done.
#[tauri::command(async)]
fn make(
    state: State<Silentwrap>,
    jobs: Vec<Job>,
    to: To,
    folder: PathBuf,
    progress: Channel<Progress>,
) -> Result<(), String> {
    let cancel = state.new_run();
    let jobs = jobs
        .iter()
        .map(|job| Ok((job, state.app(&job.id)?)))
        .collect::<Result<Vec<_>, String>>()?;
    let own = state.own();
    let own_file = |app: &App| own.iter().find(|o| o.app.id == app.id).map(|o| &*o.file);
    let queue = Mutex::new(jobs.into_iter());
    let next = || {
        let mut queue = queue.lock().unwrap_or_else(PoisonError::into_inner);
        queue.next()
    };
    thread::scope(|scope| {
        for _ in 0..DOWNLOADS_AT_ONCE {
            scope.spawn(|| {
                while let Some((job, app)) = next() {
                    let report = |stage| {
                        let id = job.id.clone();
                        // This only fails once the window is gone.
                        let _ = progress.send(Progress { id, stage });
                    };
                    if cancel.load(Ordering::Relaxed) {
                        return;
                    }
                    if let Some(end) =
                        make_one(&app, own_file(&app), job, to, &folder, &cancel, &report)
                    {
                        report(end);
                    }
                }
            });
        }
    });
    Ok(())
}

/// Returns how it ended, or nothing if it was cancelled.
fn make_one(
    app: &App,
    own_file: Option<&Path>,
    job: &Job,
    to: To,
    folder: &Path,
    cancel: &AtomicBool,
    report: &dyn Fn(Stage),
) -> Option<Stage> {
    let installer = match own_file {
        Some(file) => file.to_owned(),
        None => match download(app, cancel, report) {
            Ok(installer) => installer,
            Err(e) if matches!(e.problem, Problem::Cancelled) => return None,
            Err(e) => return Some(Stage::Blocked(Blocked::new(app, &e))),
        },
    };
    if cancel.load(Ordering::Relaxed) {
        return None;
    }
    report(Stage::Checked);
    Some(
        match package::make(app, &job.choices(), &installer, to.into(), folder) {
            Ok(folder) => Stage::Ready { folder },
            Err(e) => Stage::Failed {
                message: format!("The package couldn't be saved: {e}"),
            },
        },
    )
}

fn download(
    app: &App,
    cancel: &AtomicBool,
    report: &dyn Fn(Stage),
) -> Result<PathBuf, DownloadError> {
    report(Stage::Downloading { percent: None });
    let mut shown = None;
    download::download(app, &download::folder(), &mut |done, size| {
        if cancel.load(Ordering::Relaxed) {
            return ControlFlow::Break(());
        }
        let percent = size.filter(|&size| size > 0).map(|size| done * 100 / size);
        if percent != shown {
            shown = percent;
            report(Stage::Downloading { percent });
        }
        ControlFlow::Continue(())
    })
}

#[tauri::command]
fn cancel(state: State<Silentwrap>) {
    state.new_run();
}

/// Makes one package from a file the admin already has, and returns its folder.
#[tauri::command(async)]
fn make_from_file(
    state: State<Silentwrap>,
    job: Job,
    to: To,
    folder: PathBuf,
    file: PathBuf,
) -> Result<PathBuf, String> {
    package::make(
        &state.app(&job.id)?,
        &job.choices(),
        &file,
        to.into(),
        &folder,
    )
    .map_err(|e| e.to_string())
}

#[tauri::command(async)]
fn check_network(state: State<Silentwrap>, ids: Vec<String>) -> Result<Network, String> {
    let apps = ids
        .iter()
        .map(|id| state.app(id))
        .collect::<Result<Vec<_>, _>>()?;
    let apps: Vec<_> = apps.iter().collect();
    let results = network::check(&apps);
    let blocked: Vec<_> = results
        .iter()
        .filter_map(|address| address.result.as_ref().err())
        .filter(|e| e.may_be_blocked())
        .collect();
    let affected: Vec<_> = apps
        .into_iter()
        .filter(|app| {
            blocked
                .iter()
                .any(|e| app.installer.hosts.contains(&e.host))
        })
        .collect();
    let request = (!blocked.is_empty()).then(|| network::request(&affected, &blocked));
    Ok(Network {
        request,
        addresses: results
            .into_iter()
            .map(|address| Address {
                host: address.host,
                needed_for: address.needed_for,
                problem: address.result.err().map(|e| e.to_string()),
            })
            .collect(),
    })
}

#[tauri::command]
fn default_folder(app: AppHandle) -> PathBuf {
    app.path()
        .document_dir()
        .unwrap_or_default()
        .join("Silentwrap packages")
}

#[tauri::command(async)]
fn choose_folder(app: AppHandle, window: WebviewWindow, start: PathBuf) -> Option<PathBuf> {
    app.dialog()
        .file()
        .set_parent(&window)
        .set_directory(start)
        .blocking_pick_folder()?
        .into_path()
        .ok()
}

/// Asks for the file that one of the app's options needs.
#[tauri::command(async)]
fn choose_option_file(
    app: AppHandle,
    window: WebviewWindow,
    state: State<Silentwrap>,
    id: String,
    option: String,
) -> Option<PathBuf> {
    let options = state.app(&id).ok()?.options;
    let wanted = options.iter().find(|o| o.id == option)?.file.as_ref()?;
    let extension = Path::new(&wanted.name).extension()?.to_str()?;
    app.dialog()
        .file()
        .set_parent(&window)
        .add_filter(&wanted.label, &[extension])
        .blocking_pick_file()?
        .into_path()
        .ok()
}

#[tauri::command(async)]
fn choose_installer(
    app: AppHandle,
    window: WebviewWindow,
    extensions: Vec<String>,
) -> Option<PathBuf> {
    let extensions: Vec<_> = extensions.iter().map(String::as_str).collect();
    app.dialog()
        .file()
        .set_parent(&window)
        .add_filter("Installer", &extensions)
        .blocking_pick_file()?
        .into_path()
        .ok()
}

#[tauri::command]
fn open_folder(app: AppHandle, folder: PathBuf) -> Result<(), String> {
    // Opening a file could run it, so only folders are opened.
    if !folder.is_dir() {
        return Err(format!("{} isn't there any more.", folder.display()));
    }
    app.opener()
        .open_path(folder.to_string_lossy(), None::<&str>)
        .map_err(|e| e.to_string())
}

#[tauri::command]
fn request_an_app(app: AppHandle) -> Result<(), String> {
    app.opener()
        .open_url(REQUEST_AN_APP, None::<&str>)
        .map_err(|e| e.to_string())
}

/// Makes the title bar match the page. Anything but "light" and "dark" follows Windows.
#[tauri::command]
fn set_title_bar(window: WebviewWindow, theme: &str) -> tauri::Result<()> {
    window.set_theme(match theme {
        "light" => Some(Theme::Light),
        "dark" => Some(Theme::Dark),
        _ => None,
    })
}

fn main() {
    let look_for_updates = !std::env::args().any(|arg| arg == "--no-update");
    let catalog = if look_for_updates {
        updates::saved(&updates::folder())
    } else {
        Catalog::built_in()
    };
    tauri::Builder::default()
        .plugin(tauri_plugin_dialog::init())
        .plugin(tauri_plugin_opener::init())
        .manage(Silentwrap {
            catalog: RwLock::new(catalog),
            own: RwLock::default(),
            look_for_updates,
            cancel: Mutex::default(),
        })
        .invoke_handler(tauri::generate_handler![
            apps,
            update_apps,
            add_own,
            open_exe,
            preview,
            intune_values,
            make,
            cancel,
            make_from_file,
            check_network,
            default_folder,
            choose_folder,
            choose_installer,
            choose_option_file,
            open_folder,
            request_an_app,
            set_title_bar,
        ])
        .run(tauri::generate_context!())
        .expect("the window couldn't start");
}
