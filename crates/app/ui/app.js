const { invoke, Channel } = window.__TAURI__.core;
const { listen } = window.__TAURI__.event;

const main = document.querySelector('main');
const footer = document.querySelector('footer');

const TARGETS = {
  intune: ['Microsoft Intune', 'A package to upload, with every setting ready to copy.'],
  sccm: ['SCCM', 'Source folders, and a script that creates the applications.'],
  folder: ['Something else', 'A plain folder with the installer and its commands.'],
};

let apps = [];
/** The day of the app list, and what is known about a newer one. */
let list = { day: '', state: 'looking', problem: '' };
/** A newer app list that waits until no packages are being made or shown. */
let newer = null;
/** What the admin chose, by app id. An app without an entry has the usual options. */
const choices = {};
const picked = new Set();
let to = 'intune';
let folder = '';
/** The packages being made, or last made: app id -> its latest progress. */
let run = null;
let view = '';
/** Gets files dropped on the window, while a page wants one. */
let onDrop = null;

// ---- Building blocks

/** Makes an element. Text is always added as text, never as HTML. */
function h(tag, props = {}, ...children) {
  const element = document.createElement(tag);
  for (const [name, value] of Object.entries(props)) {
    if (name.startsWith('on')) element.addEventListener(name.slice(2), value);
    else if (value === true) element.setAttribute(name, '');
    else if (value !== false && value != null) element.setAttribute(name, value);
  }
  element.append(...children.flat().filter((child) => child != null && child !== false));
  return element;
}

const button = (text, onclick, kind = '') => h('button', { type: 'button', class: `button ${kind}`, onclick }, text);
const link = (text, onclick, props = {}) => h('button', { type: 'button', class: 'link', onclick, ...props }, text);
const heading = (title, text) =>
  h('div', { class: 'stack' }, h('h1', { tabindex: -1 }, title), h('p', { class: 'muted' }, text));
const count = (n, one, many = `${one}s`) => `${n} ${n === 1 ? one : many}`;
const byId = (id) => apps.find((app) => app.id === id);
const pickedApps = () => apps.filter((app) => picked.has(app.id));

function icon(path) {
  const ns = 'http://www.w3.org/2000/svg';
  const svg = document.createElementNS(ns, 'svg');
  for (const [name, value] of Object.entries({ width: 16, height: 16, viewBox: '0 0 16 16', fill: 'none', stroke: 'currentColor', 'stroke-width': 2, 'aria-hidden': true })) {
    svg.setAttribute(name, value);
  }
  svg.append(document.createElementNS(ns, 'path'));
  svg.firstChild.setAttribute('d', path);
  return svg;
}
const good = (text) => h('span', { class: 'status' }, icon('M3 8.5l3.2 3.2L13 4.8'), text);
const bad = (text) => h('span', { class: 'status bad' }, icon('M8 2a6 6 0 1 0 0 12A6 6 0 0 0 8 2zM4 12L12 4'), text);

function table(columns, rows, props = {}) {
  return h('div', { class: 'panel table' },
    h('table', props,
      h('thead', {}, h('tr', {}, columns.map((name) => h('th', { scope: 'col' }, name)))),
      h('tbody', {}, rows)));
}

function copyButton(text, label, kind) {
  const make = kind ? (t, f) => button(t, f, kind) : (t, f) => link(t, f, { 'aria-label': `Copy ${label.toLowerCase()}` });
  const start = kind ? label : 'Copy';
  const element = make(start, async () => {
    await navigator.clipboard.writeText(text);
    element.textContent = 'Copied';
    say('Copied');
    setTimeout(() => { element.textContent = start; }, 2000);
  });
  return element;
}

const announcer = h('div', { role: 'status', class: 'announcer' });
/** Tells screen readers about something that changed elsewhere on the page. */
function say(text) {
  announcer.textContent = '';
  setTimeout(() => { announcer.textContent = text; }, 50);
}

const formatDay = (day) =>
  new Date(`${day}T00:00`).toLocaleDateString('en-GB', { day: 'numeric', month: 'short', year: 'numeric' });

// ---- Moving between pages

const VIEWS = { pick, installed, options, export: exportTo, making, blocked, done, network };
const STEP = { pick: 'pick', installed: 'pick', options: 'options', export: 'export', making: 'export', blocked: 'export', done: 'export', network: 'network' };

function show(name, ...args) {
  if (!run) useNewerList();
  view = name;
  onDrop = null;
  footer.replaceChildren();
  main.replaceChildren(...VIEWS[name](...args));
  main.scrollTop = 0;
  updateSteps();
  const title = main.querySelector('h1');
  document.title = `${title.textContent} - Silentwrap`;
  title.focus();
}

function updateSteps() {
  const busy = run?.busy;
  for (const step of document.querySelectorAll('[data-view]')) {
    const target = step.dataset.view;
    const current = STEP[view] === target;
    step.disabled = busy || ((target === 'options' || target === 'export') && picked.size === 0);
    if (current) step.setAttribute('aria-current', target === 'network' ? 'page' : 'step');
    else step.removeAttribute('aria-current');
  }
}

// ---- The app list

function useNewerList() {
  if (!newer) return;
  apps = newer.apps;
  list.day = newer.day;
  newer = null;
  for (const id of picked) if (!byId(id)) picked.delete(id);
}

const listNote = h('p', { class: 'muted' });
function updateListNote() {
  listNote.textContent = {
    looking: 'Looking for a newer app list…',
    newest: `App list from ${formatDay(list.day)}.`,
    failed: `This app list is from ${formatDay(list.day)}. We couldn’t get the newest one. ${list.problem}`,
  }[list.state];
}

async function lookForNewerList() {
  try {
    await invoke('update_apps');
    newer = await invoke('apps');
    list.state = 'newest';
  } catch (error) {
    list.state = 'failed';
    list.problem = String(error);
  }
  const changed = newer && JSON.stringify(newer.apps) !== JSON.stringify(apps);
  if (!changed && newer) useNewerList();
  if (changed && view === 'pick' && !run) {
    const typed = main.querySelector('#search').value;
    const typing = document.activeElement.id === 'search';
    show('pick');
    const search = main.querySelector('#search');
    search.value = typed;
    search.dispatchEvent(new Event('input'));
    if (typing) search.focus();
  }
  updateListNote();
  if (list.state === 'failed') say(listNote.textContent);
}

// ---- 1. Pick apps

function pick() {
  const status = h('strong', { role: 'status' });
  const next = button('Set options', () => show('options'), 'primary');
  const update = () => {
    status.textContent = picked.size === 0 ? 'Pick at least one app' : `${count(picked.size, 'app')} picked`;
    next.disabled = picked.size === 0;
    updateSteps();
  };

  const rows = apps.map((app) =>
    h('tr', {},
      h('th', { scope: 'row' }, h('label', {},
        h('input', {
          type: 'checkbox',
          checked: picked.has(app.id),
          onchange: (event) => {
            if (event.target.checked) picked.add(app.id);
            else picked.delete(app.id);
            update();
          },
        }), app.name)),
      h('td', { class: 'mono' }, app.version),
      app.own ? h('td', { class: 'muted' }, 'Not tested by us') : h('td', {}, good(formatDay(app.tested))),
      h('td', { class: 'muted' }, app.own ? 'Extra settings' : app.options.length ? count(app.options.length, 'option') : 'None')));
  const found = table(['App', 'Newest version', 'Tested', 'Options'], rows, { class: 'pick' });
  const none = h('section', { class: 'panel pad', hidden: true },
    h('h2', {}, 'We don’t support that app yet'),
    h('p', {}, 'Request it and we’ll look at adding it, or use your own .msi or .exe file.'));
  const search = h('input', {
    id: 'search',
    type: 'search',
    oninput: () => {
      const wanted = search.value.trim().toLowerCase();
      let matches = 0;
      apps.forEach((app, i) => {
        rows[i].hidden = !app.name.toLowerCase().includes(wanted);
        if (!rows[i].hidden) matches += 1;
      });
      found.hidden = matches === 0;
      none.hidden = matches !== 0;
      say(matches === 0 ? 'We don’t support that app yet' : `${count(matches, 'app')} found`);
    },
  });

  const problem = h('p', { role: 'alert' });
  onDrop = async (file) => {
    problem.replaceChildren('Reading the file…');
    try {
      if (/\.exe$/i.test(file)) {
        const info = await invoke('open_exe', { file });
        if (view === 'pick') show('installed', file, info);
      } else {
        await addOwn(file, null);
      }
    } catch (error) {
      problem.replaceChildren(bad(String(error)));
    }
  };

  footer.append(status, next);
  update();
  updateListNote();
  return [
    h('div', { class: 'spread' },
      heading('Patch the apps Windows Update doesn’t',
        `${count(apps.filter((app) => !app.own).length, 'app')} supported. We install and uninstall every version before it appears here.`),
      h('div', { class: 'field search' }, h('label', { for: 'search' }, 'Find an app'), search)),
    found,
    none,
    h('div', { class: 'stack' },
      h('div', { class: 'row' },
        button('Use my own installer', async () => {
          const file = await invoke('choose_installer', { extensions: ['msi', 'exe'] });
          if (file) onDrop?.(file);
        }),
        link('Request an app', () => invoke('request_an_app'))),
      h('p', { class: 'muted' }, 'You can also drop your .msi or .exe file here.'),
      problem,
      listNote),
  ];
}

/** Adds the admin's own installer and picks it. An .exe comes with the app it installed here. */
async function addOwn(file, app) {
  const from = view;
  const id = await invoke('add_own', { file, picked: app });
  newer = await invoke('apps');
  useNewerList();
  picked.add(id);
  if (view !== from) return;
  show('pick');
  say(`${byId(id).name} ${byId(id).version} added`);
}

// ---- 1b. Say which app an .exe installs

function installed(file, info) {
  const problem = h('p', { role: 'alert' });
  let key = '';
  const field = (id, label, help) => {
    const input = h('input', {
      id, type: 'text', class: 'mono switches', spellcheck: 'false', autocomplete: 'off',
      'aria-describedby': `${id}-help`, oninput: () => update(),
    });
    return { input, row: h('div', { class: 'field' }, h('label', { for: id }, label), input, h('p', { class: 'muted', id: `${id}-help` }, help)) };
  };
  const silent = field('switches', 'Silent switches',
    'We don’t recognise this installer. Your vendor’s guide says how to run it silently, such as /S or /quiet.');
  const gone = field('uninstall-switches', 'Uninstall switches (optional)',
    'Only needed if Windows doesn’t know a silent way to uninstall the app. We’ll tell you.');
  const add = button('Use this app', async () => {
    add.disabled = true;
    problem.replaceChildren('Reading the file…');
    try {
      await addOwn(file, { key, switches: { install: silent.input.value, uninstall: gone.input.value } });
    } catch (error) {
      problem.replaceChildren(bad(String(error)));
      update();
    }
  }, 'primary');
  const update = () => { add.disabled = !key || (!info.recognised && !silent.input.value.trim()); };

  const list = h('div', { class: 'stack' });
  function fill(apps) {
    key = '';
    update();
    const rows = apps.map((app) =>
      h('tr', {},
        h('th', { scope: 'row' }, h('label', {},
          h('input', { type: 'radio', name: 'installed', onchange: () => { key = app.key; update(); } }), app.name)),
        h('td', { class: 'mono' }, app.version),
        h('td', { class: 'muted' }, app.publisher)));
    list.replaceChildren(apps.length
      ? table(['App on this PC', 'Version', 'Publisher'], rows, { class: 'pick' })
      : h('p', {}, 'No apps are installed for everyone on this PC.'));
  }
  const again = button('Look again', async () => {
    again.disabled = true;
    try {
      const { installed: apps } = await invoke('open_exe', { file });
      fill(apps);
      say(`${count(apps.length, 'app')} found`);
      problem.replaceChildren();
    } catch (error) {
      problem.replaceChildren(bad(String(error)));
    }
    again.disabled = false;
  });

  fill(info.installed);
  footer.append(button('Back', () => show('pick')), add);
  return [
    heading('Which app does it install?',
      `${file.split(/[\\/]/).pop()} doesn’t say how to find or uninstall its app, but Windows knows once the app is installed.`),
    h('ol', {},
      h('li', {}, 'Run the installer on this PC, for all users. Do this even if an older version is here.'),
      h('li', {}, 'Choose Look again, then pick the app below.')),
    h('div', { class: 'row' }, again),
    ...(info.recognised ? [] : [silent.row, gone.row]),
    problem,
    list,
  ];
}

// ---- 2. Set options

const usual = (id) => ({ options: [], files: {}, everyone: !byId(id).finds_older, settings: '' });
const job = (id) => ({ id, ...(choices[id] ?? usual(id)) });

function options() {
  const panel = h('section', { class: 'panel pad' });
  const items = pickedApps().map((app) =>
    h('button', { type: 'button', class: 'item', onclick: () => open(app) },
      h('strong', {}, app.name), h('span', { class: 'muted' })));

  const describe = () => pickedApps().forEach((app, i) => {
    const { options: chosen, everyone, settings } = job(app.id);
    const changed = chosen.length || settings.trim() || everyone !== usual(app.id).everyone;
    items[i].lastChild.textContent = changed ? 'Your own options' : 'Usual options';
  });

  function open(app) {
    choices[app.id] ??= usual(app.id);
    const mine = choices[app.id];
    pickedApps().forEach((other, i) => {
      if (other === app) items[i].setAttribute('aria-current', 'true');
      else items[i].removeAttribute('aria-current');
    });
    const code = h('pre', { class: 'code', tabindex: 0, 'aria-label': 'Install command file' });
    const problem = h('p', { role: 'alert' });
    let latest = 0;
    const changed = async () => {
      describe();
      latest += 1;
      const turn = latest;
      let text = '';
      let error = null;
      try {
        text = (await invoke('preview', { job: job(app.id) })).install.trim();
      } catch (e) {
        error = bad(String(e));
      }
      // Typing can start a second one before the first is back.
      if (turn !== latest) return;
      code.textContent = text;
      problem.replaceChildren(...(error ? [error] : []));
    };
    const who = (everyone, title, text) =>
      h('label', { class: 'choice' },
        h('input', { type: 'radio', name: 'who', checked: mine.everyone === everyone, onchange: () => { mine.everyone = everyone; changed(); } }),
        h('span', {}, h('strong', {}, title), h('span', { class: 'muted' }, text)));
    panel.replaceChildren(...[
      h('h2', {}, `${app.name} ${app.version}`),
      app.own && h('p', {}, ['This is your own installer, and we haven’t tested it.', app.note ?? 'Try it on a test PC first.'].join(' ')),
      h('fieldset', {},
        h('legend', {}, 'Which PCs get it'),
        app.finds_older && who(false, `Only PCs that already have ${app.name}`, 'Patches old versions. Nobody gets a new app.'),
        who(true, 'Every PC you assign', app.finds_older
          ? `Installs ${app.name} where it’s missing too.`
          : 'This installer doesn’t say how to find older versions, so there is no other choice.')),
      app.own && h('div', { class: 'field' },
        h('label', { for: 'settings' }, 'Extra installer settings (optional)'),
        h('input', {
          id: 'settings', type: 'text', class: 'mono', value: mine.settings, spellcheck: 'false', autocomplete: 'off',
          'aria-describedby': 'settings-help',
          oninput: (event) => { mine.settings = event.target.value; changed(); },
        }),
        h('p', { class: 'muted', id: 'settings-help' }, 'Such as LICENSEKEY=123. Your vendor’s guide lists them. Anyone who can open the package can read them.')),
      problem,
      app.options.length > 0 && h('fieldset', {},
        h('legend', {}, 'Options'),
        app.options.map((option) => optionRow(app, option, mine, changed))),
      h('div', { class: 'stack' }, h('h3', {}, 'What will run on each PC'), code),
    ].filter(Boolean));
    changed();
  }

  open(pickedApps()[0]);
  footer.append(button('Back', () => show('pick')), button('Choose where to export', () => show('export'), 'primary'));
  return [
    heading('Set options', 'The usual choices are already made. Change only what you need.'),
    h('div', { class: 'with-list' }, h('div', { class: 'list' }, items), panel),
  ];
}

function optionRow(app, option, mine, changed) {
  const chosen = h('span', { class: 'mono' });
  const file = option.file && h('div', { class: 'row option-file' }, chosen, link('Choose another file', chooseFile));
  const box = h('input', { type: 'checkbox', checked: mine.options.includes(option.id), onchange: toggle });

  function showFile() {
    if (!file) return;
    file.hidden = !box.checked;
    chosen.textContent = mine.files[option.id]?.split(/[\\/]/).pop() ?? '';
  }

  async function chooseFile() {
    const path = await invoke('choose_option_file', { id: app.id, option: option.id });
    if (path) mine.files[option.id] = path;
    showFile();
  }

  async function toggle() {
    // An option that needs a file can't be on without one.
    if (box.checked && file && !mine.files[option.id]) {
      await chooseFile();
      box.checked = Boolean(mine.files[option.id]);
    }
    mine.options = mine.options.filter((id) => id !== option.id);
    if (box.checked) mine.options.push(option.id);
    showFile();
    changed();
  }

  showFile();
  return h('div', {}, h('label', { class: 'choice' }, box, option.label), file);
}

// ---- 3. Export

function filesFor(target, app) {
  const name = app.package_name;
  const report = ['report.html', app.own ? 'What’s in the package, for your change request.' : 'What was tested, for your change request.'];
  return {
    intune: [[`${name}.intunewin`, 'The file you upload to Intune.'], ['intune-settings.txt', 'Name, commands, detection rule and requirement rule.'], report],
    sccm: [['Source', 'The folder to copy to your file share.'], ['Create-Application.ps1', 'Creates the application and its detection rule in SCCM. Read it before you run it.'], report],
    folder: [[app.file_name, 'The installer, unchanged from the vendor.'], ['install.cmd, uninstall.cmd', 'The commands any tool can run.'], report],
  }[target];
}

const fileList = (target, app) =>
  h('dl', { class: 'values files' }, filesFor(target, app).map(([name, text]) =>
    h('div', {}, h('dt', { class: 'mono' }, name), h('dd', {}, text))));

function exportTo() {
  const files = h('section', { class: 'panel pad' });
  const showFiles = () => files.replaceChildren(
    h('h2', {}, picked.size === 1 ? 'You’ll get' : 'You’ll get, for each app'),
    fileList(to, pickedApps()[0]));
  const start = button(`Make ${count(picked.size, 'package')}`, () => {
    localStorage.setItem('folder', folder);
    make(pickedApps().map((app) => app.id));
  }, 'primary');
  const input = h('input', {
    id: 'folder', type: 'text', class: 'mono', value: folder, spellcheck: 'false',
    oninput: () => {
      folder = input.value.trim();
      start.disabled = folder === '';
    },
  });
  const browse = button('Browse', async () => {
    const chosen = await invoke('choose_folder', { start: folder });
    if (chosen) {
      folder = chosen;
      input.value = chosen;
      start.disabled = false;
    }
  });
  start.disabled = folder === '';
  showFiles();
  footer.append(button('Back', () => show('options')), start);
  return [
    heading('Where are you deploying?', 'Silentwrap makes the files. You stay in control of who gets them and when.'),
    h('div', { class: 'targets', role: 'radiogroup', 'aria-label': 'Export for' },
      Object.entries(TARGETS).map(([id, [title, text]]) =>
        h('label', { class: 'panel target' },
          h('input', { type: 'radio', name: 'to', checked: to === id, onchange: () => { to = id; showFiles(); } }),
          h('span', {}, h('strong', {}, title), h('span', { class: 'muted' }, text))))),
    files,
    h('div', { class: 'field folder' }, h('label', { for: 'folder' }, 'Save in'), h('div', { class: 'row' }, input, browse)),
  ];
}

// ---- Making the packages

/** With `earlier`, tries these apps of that run again and keeps its other results. */
async function make(ids, earlier = { to, folder, progress: {} }) {
  const mine = { ...earlier, busy: true, progress: { ...earlier.progress } };
  for (const id of ids) mine.progress[id] = { stage: 'waiting' };
  run = mine;
  show('making');

  const progress = new Channel();
  progress.onmessage = ({ id, ...state }) => {
    if (run !== mine) return;
    mine.progress[id] = state;
    if (view === 'making') updateRow(id);
  };
  const jobs = ids.map(job);
  let problem = null;
  try {
    await invoke('make', { jobs, to: mine.to, folder: mine.folder, progress });
  } catch (error) {
    problem = String(error);
  }
  if (run !== mine) return;
  // The last messages can arrive just after the call returns.
  while (!problem && ids.some((id) => !ended(mine.progress[id]))) {
    await new Promise((resolve) => { setTimeout(resolve, 20); });
    if (run !== mine) return;
  }
  for (const id of ids) {
    if (problem && !ended(mine.progress[id])) mine.progress[id] = { stage: 'failed', message: problem };
  }
  mine.busy = false;
  show(failures().length ? 'making' : 'done');
}

const ended = ({ stage }) => stage === 'ready' || stage === 'blocked' || stage === 'failed';
const inStage = (...stages) => Object.keys(run.progress).filter((id) => stages.includes(run.progress[id].stage));
const failures = () => inStage('blocked', 'failed');

function cells(id) {
  const state = run.progress[id];
  const waiting = () => h('span', { class: 'muted' }, 'Waiting');
  const none = () => h('span', { class: 'muted' }, 'Not made');
  const { own } = byId(id);
  const genuine = own
    ? () => [good('Your file'), h('span', { class: 'muted' }, 'Not tested by us')]
    : () => [good('Downloaded'), good('Checked')];
  const help = () => link('See what to do', () => show('blocked', id), { 'aria-label': `See what to do about ${byId(id).name}` });
  switch (state.stage) {
    case 'downloading': {
      const known = state.percent != null;
      return [
        h('span', {}, known ? `Downloading, ${state.percent}%` : 'Connecting',
          h('progress', { max: 100, value: known ? state.percent : null, 'aria-label': `Downloading ${byId(id).name}` })),
        waiting(), waiting(),
      ];
    }
    case 'checked': return [...genuine(), 'Making'];
    case 'ready': return [...genuine(), good('Ready')];
    case 'blocked': return [bad(state.request ? 'Looks blocked' : 'Failed'), none(), help()];
    case 'failed': return [...genuine(), h('span', {}, bad('Couldn’t be saved'), h('br'), help())];
    default: return [waiting(), waiting(), waiting()];
  }
}

function updateRow(id) {
  const row = main.querySelector(`tr[data-id="${id}"]`);
  row.replaceChildren(row.firstChild, ...cells(id).map((cell) => h('td', {}, cell)));
  const status = footer.querySelector('[role=status]');
  const text = `${inStage('ready').length} of ${Object.keys(run.progress).length} ready`;
  if (status && status.textContent !== text) status.textContent = text;
}

function making() {
  const ids = Object.keys(run.progress);
  const rows = ids.map((id) =>
    h('tr', { 'data-id': id }, h('th', { scope: 'row' }, byId(id).name), cells(id).map((cell) => h('td', {}, cell))));
  const page = table(['App', 'Download', 'Genuine file', 'Package'], rows);

  if (run.busy) {
    footer.append(
      h('span', { role: 'status' }, `${inStage('ready').length} of ${ids.length} ready`),
      button('Cancel', () => {
        invoke('cancel');
        run = null;
        show('export');
      }));
    return [
      heading(`Making ${count(ids.length, 'package')}`,
        ids.length === 1 ? 'You can keep working.' : 'You can keep working. One app’s problem doesn’t stop the others.'),
      page,
    ];
  }

  const failed = failures();
  const ready = inStage('ready').length;
  const names = new Intl.ListFormat('en').format(failed.map((id) => byId(id).name));
  const blockedOnes = failed.filter((id) => run.progress[id].request);
  footer.append(button(failed.length === 1 ? `Try ${names} again` : 'Try them again', () => make(failed, run)));
  footer.append(ready
    ? button(failed.length === 1 ? `Continue without ${names}` : 'Continue without them', () => {
        for (const id of failed) delete run.progress[id];
        show('done');
      })
    : button('Back', () => show('export')));
  return [
    heading(ready ? `${ready} of ${count(ids.length, 'package is', 'packages are')} ready` : 'No package was made',
      `${names} couldn’t be finished.${ready ? ' The other apps weren’t affected.' : ''}`),
    page,
    blockedOnes.length > 0 && h('section', { class: 'panel pad warning' },
      h('div', { class: 'spread' },
        h('div', { class: 'stack' },
          h('h2', {}, blockedOnes.length === 1 ? `Your network looks like it’s blocking ${byId(blockedOnes[0]).name}’s download` : `Your network looks like it’s blocking ${blockedOnes.length} downloads`),
          h('p', {}, 'You can ask your security team to allow it, or finish with a copy that someone downloads for you.')),
        button('See what to do', () => show('blocked', blockedOnes[0]), 'primary'))),
  ].filter(Boolean);
}

// ---- A download that failed

function blocked(id) {
  const app = byId(id);
  const { stage, message, request } = run.progress[id];
  const back = () => show('making');
  const again = (kind) => button('Try again', () => make([id], run), kind);
  footer.append(button('Back to packages', back));

  if (stage === 'failed') {
    return [
      heading(`${app.name}’s package couldn’t be saved`, message),
      h('div', { class: 'row' }, again('primary'), button('Choose another folder', () => { run = null; show('export'); })),
    ];
  }

  const result = h('p', { role: 'alert' });
  const useFile = async (file) => {
    result.replaceChildren('Checking the file…');
    try {
      const made = await invoke('make_from_file', { job: job(id), to: run.to, folder: run.folder, file });
      run.progress[id] = { stage: 'ready', folder: made };
      show(failures().length ? 'making' : 'done');
    } catch (error) {
      result.replaceChildren(bad(String(error)));
    }
  };
  onDrop = useFile;

  return [
    heading(request ? `${app.name}’s download looks blocked` : `${app.name} couldn’t be downloaded`, message),
    h('div', { class: 'two' },
      request
        ? h('section', { class: 'panel pad' },
            h('div', { class: 'stack' }, h('h2', {}, 'Ask for access'), h('p', { class: 'muted' }, 'Send this to your security team.')),
            h('pre', { class: 'request', tabindex: 0, 'aria-label': 'Request for your security team' }, request.trim()),
            h('div', { class: 'row' }, copyButton(request, 'Copy request', 'primary'), again()))
        : h('section', { class: 'panel pad' },
            h('div', { class: 'stack' }, h('h2', {}, 'Try again'), h('p', { class: 'muted' }, 'The problem may be on the vendor’s side and pass by itself.')),
            h('div', { class: 'row' }, again('primary'))),
      h('section', { class: 'panel pad' },
        h('div', { class: 'stack' }, h('h2', {}, 'Use a file you already have'), h('p', { class: 'muted' }, 'Someone else can download it and pass it to you.')),
        h('div', { class: 'drop' },
          h('span', {}, 'Drop ', h('span', { class: 'mono' }, app.file_name), ' here'),
          button('Choose file', async () => {
            const file = await invoke('choose_installer', { extensions: ['exe', 'msi'] });
            if (file) useFile(file);
          })),
        result,
        h('p', { class: 'muted' }, 'We compare it with the file we tested, so a wrong or changed file is caught.'))),
  ];
}

// ---- Packages ready

function done() {
  const ids = inStage('ready');
  const panel = h('section', { class: 'panel pad' });
  const items = ids.map((id) =>
    h('button', { type: 'button', class: 'item', onclick: () => open(id) },
      h('strong', {}, byId(id).name), h('span', { class: 'muted' }, byId(id).version)));

  async function open(id) {
    const app = byId(id);
    ids.forEach((other, i) => {
      if (other === id) items[i].setAttribute('aria-current', 'true');
      else items[i].removeAttribute('aria-current');
    });
    const problem = h('p', { role: 'alert' });
    const top = [
      h('div', { class: 'spread' },
        h('h2', {}, `${app.name} ${app.version}`),
        button('Open folder', async () => {
          problem.replaceChildren();
          try {
            await invoke('open_folder', { folder: run.progress[id].folder });
          } catch (error) {
            problem.replaceChildren(bad(String(error)));
          }
        })),
      problem,
    ];
    if (run.to !== 'intune') {
      panel.replaceChildren(...top, nextSteps(run.to), fileList(run.to, app));
      return;
    }
    const sections = await invoke('intune_values', { job: job(id) });
    panel.replaceChildren(...top, ...sections.map(({ title, rows }) =>
      h('div', { class: 'stack' },
        h('h3', {}, title),
        h('dl', { class: 'values' }, rows.map(([label, value]) =>
          h('div', {}, h('dt', {}, label),
            h('dd', {}, h('span', { class: 'mono' }, value), !value.startsWith('(') && copyButton(value, label))))))));
  }

  open(ids[0]);
  footer.append(
    h('span', {}, 'Try it on a few test PCs before everyone gets it.'),
    button('Patch more apps', () => {
      run = null;
      picked.clear();
      show('pick');
    }, 'primary'));
  const ready = ids.length === 1 ? 'Your package is ready' : `${ids.length} packages are ready`;
  const it = ids.length === 1 ? 'it' : 'each one';
  const next = {
    intune: `Upload ${it}, then copy these values into Intune.`,
    sccm: `Follow these steps for ${it}.`,
    folder: 'Any tool that can run a command can install from there.',
  }[run.to];
  return [
    heading(ready, `Saved in ${run.folder}. ${next}`),
    h('div', { class: 'with-list' }, h('div', { class: 'list' }, items), panel),
  ];
}

function nextSteps(target) {
  const steps = target === 'sccm'
    ? ['Copy the Source folder to a file share that SCCM can read.', 'Read Create-Application.ps1, then run it on a PC with the SCCM console.', 'Deploy the application to a test collection first.']
    : ['Copy the folder to where your tool can read it.', 'Have it run install.cmd as an administrator or as SYSTEM.', 'Use uninstall.cmd to take the app off again.'];
  return h('div', { class: 'stack' }, h('h3', {}, 'What to do next'), h('ol', {}, steps.map((step) => h('li', {}, step))));
}

// ---- Check my network

function network() {
  const chosen = (picked.size ? pickedApps() : apps).filter((app) => !app.own);
  const results = h('div', { class: 'stack', 'aria-live': 'polite' });
  const again = button('Check again', check);

  async function check() {
    again.disabled = true;
    results.replaceChildren(h('p', {}, 'Checking…'));
    try {
      const { addresses, request } = await invoke('check_network', { ids: chosen.map((app) => app.id) });
      const problems = addresses.filter((address) => address.problem).length;
      results.replaceChildren(...[
        h('h2', {}, problems ? `${problems} of ${count(addresses.length, 'address', 'addresses')} had a problem` : 'This PC can reach every address'),
        table(['Address', 'Port', 'Needed for', 'Result'], addresses.map((address) =>
          h('tr', {},
            h('th', { scope: 'row', class: 'mono' }, address.host),
            h('td', {}, '443'),
            h('td', {}, address.needed_for.join(', ')),
            h('td', {}, address.problem ? bad(address.problem) : good('Reached'))))),
        request && h('section', { class: 'panel pad' },
          h('div', { class: 'stack' }, h('h2', {}, 'Ask for access'), h('p', { class: 'muted' }, 'Send this to your security team. Only this PC needs access. The PCs you patch don’t.')),
          h('pre', { class: 'request', tabindex: 0, 'aria-label': 'Request for your security team' }, request.trim()),
          h('div', { class: 'row' }, copyButton(request, 'Copy request', 'primary'))),
      ].filter(Boolean));
    } catch (error) {
      results.replaceChildren(bad(String(error)));
    }
    again.disabled = false;
  }

  check();
  footer.append(run && failures().length
    ? button('Back to packages', () => show('making'))
    : button('Back to apps', () => show('pick')));
  return [
    h('div', { class: 'spread' },
      heading('Check my network', picked.size
        ? 'See what’s blocked before you start. This tests the addresses for the apps you picked.'
        : 'See what’s blocked before you start. This tests the addresses for every app.'),
      again),
    results,
  ];
}

// ---- Start

const theme = document.querySelector('#theme');
theme.value = document.documentElement.dataset.theme ?? 'system';
function applyTheme() {
  if (theme.value === 'system') delete document.documentElement.dataset.theme;
  else document.documentElement.dataset.theme = theme.value;
  localStorage.setItem('theme', theme.value);
  invoke('set_title_bar', { theme: theme.value });
}
theme.addEventListener('change', applyTheme);
applyTheme();

for (const step of document.querySelectorAll('[data-view]')) {
  step.addEventListener('click', () => show(step.dataset.view));
}
listen('tauri://drag-drop', ({ payload }) => {
  if (payload.paths.length) onDrop?.(payload.paths[0]);
});

document.body.append(announcer);
({ apps, day: list.day } = await invoke('apps'));
folder = localStorage.getItem('folder') ?? await invoke('default_folder');
show('pick');
lookForNewerList();
