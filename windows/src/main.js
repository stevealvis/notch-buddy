// Notch Buddy for Windows: a small Spider-style companion hanging from the top-centre of the screen.
const { app, BrowserWindow, screen, ipcMain, Tray, Menu, globalShortcut, shell, protocol } = require('electron');
const path = require('path');
const fs = require('fs');
const { Agent } = require('./agent');
const { Tools } = require('./tools');
const { makeIcon } = require('./icon');

if (!app.requestSingleInstanceLock()) { app.quit(); process.exit(0); }
app.setAppUserModelId('local.notchbuddy.app');

// buddy://app/… serves the hand-gesture page, MediaPipe's WebAssembly and the model from inside the app.
// It counts as a secure origin, which the camera needs.
protocol.registerSchemesAsPrivileged([{ scheme: 'buddy', privileges: { standard: true, secure: true, supportFetchAPI: true } }]);

// ---------- settings ----------
const DEFAULTS = { enabled: true, speak: false, model: 'qwen2.5:3b', chatModel: 'llama3.2:3b', voice: '', pinned: false, hands: false };
const settingsPath = () => path.join(app.getPath('userData'), 'settings.json');
let settings = { ...DEFAULTS };
function loadSettings() {
  try { settings = { ...DEFAULTS, ...JSON.parse(fs.readFileSync(settingsPath(), 'utf8')) }; } catch { settings = { ...DEFAULTS }; }
}
function saveSettings() {
  try { fs.mkdirSync(path.dirname(settingsPath()), { recursive: true }); fs.writeFileSync(settingsPath(), JSON.stringify(settings, null, 2)); } catch {}
}

// ---------- shared state ----------
const S = {
  mode: 'collapsed', peekText: '', mood: 'idle', busy: false, aiReady: false, status: 'Starting…',
  messages: [], pending: null, reaction: null, hotkey: '', voices: [],
};
let notchWin, chatWin, tray, agent, tools;
let msgId = 0;

function snapshot() { return { ...S, settings }; }
function push() {
  const s = snapshot();
  for (const w of [notchWin, chatWin]) if (w && !w.isDestroyed()) w.webContents.send('state', s);
  rebuildTray();
}

const timers = {};
function later(name, ms, fn) { clearTimeout(timers[name]); timers[name] = setTimeout(fn, ms); }

const ctx = {
  get state() { return S; },
  get settings() { return settings; },
  isExpanded: () => S.mode === 'expanded',
  setStatus(t) { S.status = t; push(); },
  setReady(v) { S.aiReady = v; push(); },
  setBusy(v) { S.busy = v; push(); },
  setMood(m) { S.mood = m; push(); },
  addMessage(role, text) { S.messages.push({ id: ++msgId, role, text }); push(); },
  clearMessages() { S.messages = []; push(); },
  flash, peek, speak, confirm, react,
  setMode,
};

// ---------- moods / peeks ----------
function flash(m, seconds = 2.5) {
  S.mood = m; push();
  later('mood', seconds * 1000, () => { if (S.mood === m) { S.mood = 'idle'; push(); } });
}

function peek(text, seconds = 6) {
  if (!settings.enabled) return;
  if (S.mode === 'expanded') { ctx.addMessage('assistant', text); return; }
  S.peekText = text;
  setMode('peek');
  later('peek', seconds * 1000, () => { if (S.mode === 'peek') setMode('collapsed'); });
}

function react(text, m, seconds = 2.5) {
  if (!settings.enabled) return;
  flash(m, seconds);
  if (S.mode === 'expanded') {
    S.reaction = text; push();
    later('reaction', seconds * 1000, () => { S.reaction = null; push(); });
  } else peek(text, seconds + 1);
}

function speak(text, force = false) {
  if (!(settings.speak || force) || !settings.enabled) return;
  if (notchWin && !notchWin.isDestroyed()) notchWin.webContents.send('speak', { text, voice: settings.voice });
}

function confirm(title, detail) {
  setMode('expanded');
  S.mood = 'surprised';
  return new Promise((resolve) => {
    S.pending = { title, detail };
    S._resolve = (ok) => { S.pending = null; S._resolve = null; S.mood = 'thinking'; push(); resolve(ok); };
    push();
  });
}

// ---------- windows ----------
const NOTCH = { collapsed: { w: 230, h: 160 }, peek: { w: 620, h: 160 } };  // room for the hanging Spider-Man (+ speech bubble)
const CHAT = { w: 420, h: 580 };

function topCentre(w, h, y = 0) {
  const wa = screen.getPrimaryDisplay().bounds;
  return { x: Math.round(wa.x + wa.width / 2 - w / 2), y: wa.y + y, width: w, height: h };
}

function placeNotch() {
  if (!notchWin) return;
  const sz = S.mode === 'peek' ? NOTCH.peek : NOTCH.collapsed;
  const target = topCentre(sz.w, sz.h);
  const cur = notchWin.getBounds();
  if (target.width >= cur.width) notchWin.setBounds(target);
  else later('shrink', 450, () => notchWin && notchWin.setBounds(topCentre(...Object.values(S.mode === 'peek' ? NOTCH.peek : NOTCH.collapsed))));
}

function placeChat() {
  if (!chatWin) return;
  chatWin.setBounds(topCentre(CHAT.w, CHAT.h, 44));
}

function setMode(m) {
  if (!settings.enabled && m !== 'collapsed') return;
  if (m !== 'peek') clearTimeout(timers.peek);
  S.mode = m;
  if (m === 'expanded') {
    if (S.mood === 'sleepy') S.mood = 'idle';
    placeChat();
    chatWin.show();
    chatWin.focus();
    chatWin.webContents.send('focus-input');
  } else if (chatWin && chatWin.isVisible()) {
    chatWin.hide();
  }
  placeNotch();
  push();
}

function expand() { if (settings.enabled) setMode('expanded'); }
function collapse() { if (!S.pending) setMode('collapsed'); }
function toggleChat() { if (!settings.enabled) return; S.mode === 'expanded' ? collapse() : expand(); }

function createWindows() {
  const common = {
    frame: false, transparent: true, resizable: false, movable: false, minimizable: false, maximizable: false,
    skipTaskbar: true, alwaysOnTop: true, hasShadow: false, show: false, backgroundColor: '#00000000',
    webPreferences: { preload: path.join(__dirname, 'preload.js'), contextIsolation: true, nodeIntegration: false },
  };
  notchWin = new BrowserWindow({ ...common, ...topCentre(NOTCH.collapsed.w, NOTCH.collapsed.h), focusable: false });
  notchWin.setAlwaysOnTop(true, 'screen-saver');
  notchWin.setVisibleOnAllWorkspaces(true);
  notchWin.setIgnoreMouseEvents(true, { forward: true });
  notchWin.loadFile(path.join(__dirname, 'notch.html'));
  notchWin.webContents.on('did-finish-load', push);

  chatWin = new BrowserWindow({ ...common, ...topCentre(CHAT.w, CHAT.h, 44), hasShadow: true });
  chatWin.setAlwaysOnTop(true, 'floating');
  chatWin.loadFile(path.join(__dirname, 'chat.html'));
  chatWin.webContents.on('did-finish-load', push);
  chatWin.on('blur', () => {
    setTimeout(() => {
      if (S.mode === 'expanded' && !settings.pinned && !S.pending && chatWin && !chatWin.isFocused()) collapse();
    }, 150);
  });

  screen.on('display-metrics-changed', () => { placeNotch(); placeChat(); });
  screen.on('display-added', () => { placeNotch(); placeChat(); });
  screen.on('display-removed', () => { placeNotch(); placeChat(); });
}

// ---------- eye tracking, idle, shake ----------
let last = { x: 0, y: 0 }, idle = 0, trail = [], lastShake = 0, eyeTimer = null;

function reversals(xs, threshold) {
  let count = 0, dir = 0, anchor = xs[0];
  for (const x of xs) {
    const d = x - anchor;
    if (Math.abs(d) >= threshold) {
      const nd = Math.sign(d);
      if (dir !== 0 && nd !== dir) count++;
      dir = nd; anchor = x;
    }
  }
  return count;
}

function startEyes() {
  if (eyeTimer) return;
  eyeTimer = setInterval(() => {
    const p = screen.getCursorScreenPoint();
    const b = screen.getPrimaryDisplay().bounds;
    if (Math.hypot(p.x - last.x, p.y - last.y) > 1) {
      last = p; idle = 0;
      if (S.mood === 'sleepy') flash('surprised', 1.2);
    } else {
      idle += 0.05;
      if (idle > 120 && S.mood === 'idle' && S.mode !== 'expanded') { S.mood = 'sleepy'; push(); }
    }
    // shake detection (away from the notch)
    const now = Date.now();
    trail.push([now, p.x]);
    trail = trail.filter(([t]) => now - t < 800);
    if (p.y > b.y + 60 && now - lastShake > 2500 && trail.length > 6) {
      const xs = trail.map((t) => t[1]);
      let len = 0; for (let i = 1; i < xs.length; i++) len += Math.abs(xs[i] - xs[i - 1]);
      if (len > 900 && reversals(xs, 40) >= 4) {
        lastShake = now; trail = []; idle = 0;
        if (S.mood === 'sleepy') react("Whoa! I'm awake, I'm awake! 😳", 'surprised');
        else react(pick(['Wheee! 😵‍💫', "Stop shaking, I'm dizzy!", '@_@ the world is spinning', 'Earthquake?! 🌋']), 'dizzy', 2);
      }
    }
    const look = {
      x: Math.max(-1, Math.min(1, (p.x - (b.x + b.width / 2)) / 500)),
      y: Math.max(-1, Math.min(1, (p.y - b.y - 250) / 400)),
    };
    for (const w of [notchWin, chatWin]) if (w && !w.isDestroyed() && w.isVisible()) w.webContents.send('look', look);
  }, 50);
}
function stopEyes() { clearInterval(eyeTimer); eyeTimer = null; }

const pick = (a) => a[Math.floor(Math.random() * a.length)];

// ---------- poke ----------
let pokeCount = 0, lastPoke = 0;
function poke() {
  pokeCount = Date.now() - lastPoke < 3000 ? pokeCount + 1 : 1;
  lastPoke = Date.now();
  if (pokeCount === 1) react('Hey! 👀', 'surprised', 1.5);
  else if (pokeCount <= 3) react('Hehe, that tickles!', 'happy', 1.5);
  else if (pokeCount <= 5) react('Stop poking me 😤', 'annoyed');
  else if (pokeCount <= 7) react("I'm warning you… 😠", 'annoyed');
  else react("Fine. I'm ignoring you now. 😑", 'sleepy', 3);
}

// ---------- hand gestures (webcam, on-device) ----------
const VISION = path.join(__dirname, '..', 'node_modules', '@mediapipe', 'tasks-vision');
const BUDDY_FILES = {
  '/gestures.html': path.join(__dirname, 'gestures.html'),
  '/gestures.js': path.join(__dirname, 'gestures.js'),
  '/vision.mjs': path.join(VISION, 'vision_bundle.mjs'),
  '/gesture_recognizer.task': path.join(__dirname, '..', 'models', 'gesture_recognizer.task'),
};
const MIME = { '.html': 'text/html', '.js': 'text/javascript', '.mjs': 'text/javascript', '.wasm': 'application/wasm' };

function registerBuddyProtocol() {
  protocol.handle('buddy', async (req) => {
    const p = decodeURIComponent(new URL(req.url).pathname);
    const file = BUDDY_FILES[p] || (/^\/wasm\/[\w.-]+$/.test(p) ? path.join(VISION, p) : null);
    if (!file) return new Response('Not found', { status: 404 });
    try {
      const data = await fs.promises.readFile(file);
      return new Response(data, { headers: { 'content-type': MIME[path.extname(file)] || 'application/octet-stream' } });
    } catch {
      return new Response('Not found', { status: 404 });
    }
  });
}

let handsWin = null, handsAnnounce = false;
function updateHands(announce = false) {
  if (!(settings.enabled && settings.hands)) {
    if (handsWin) { handsWin.destroy(); handsWin = null; }       // closing the window turns the camera off
    return;
  }
  if (handsWin) return;
  handsAnnounce = announce;
  handsWin = new BrowserWindow({
    show: false, width: 320, height: 240, skipTaskbar: true, focusable: false,
    webPreferences: { preload: path.join(__dirname, 'preload.js'), contextIsolation: true, nodeIntegration: false, backgroundThrottling: false },
  });
  handsWin.on('closed', () => { handsWin = null; });
  handsWin.loadURL('buddy://app/gestures.html');
}

const fromHands = (e) => handsWin && !handsWin.isDestroyed() && e.sender === handsWin.webContents;

function handleHand(g) {
  if (!settings.enabled || !settings.hands || S.pending) return;
  switch (g) {
    case 'wave': react(pick(['👋 Hi there!', '👋 Hello, friend!', '👋 Hey hey!']), 'happy'); break;
    case 'openPalm': tools.media('playpause'); react('✋ Play / Pause', 'listening', 1.5); break;
    case 'pointUp': expand(); react("☝️ Yes? I'm listening", 'listening'); break;
    case 'peace': tools.media('next'); react('✌️ Next track', 'happy', 1.5); break;
    case 'thumbsUp': react(pick(['👍 Yay!', '👍 You got it!', '👍 Thanks!']), 'love'); break;
    case 'fist': if (S.mode === 'expanded') collapse(); react('✊ Got it', 'idle', 1.5); break;
  }
}

// ---------- hotkey ----------
function registerHotkey() {
  globalShortcut.unregisterAll();
  for (const k of ['Alt+Space', 'Control+Alt+Space', 'Control+Shift+Space']) {
    try { if (globalShortcut.register(k, toggleChat)) { S.hotkey = k.replace('Control', 'Ctrl'); return; } } catch {}
  }
  S.hotkey = '';
}

// ---------- enable / disable ----------
let batteryTimer = null, warnedBattery = false;
function greeting() {
  const h = new Date().getHours(), k = S.hotkey || 'the tray icon';
  if (h < 12) return pick([`Good morning! ☀️ ${k} to chat`, 'Morning! Ready when you are ☕️']);
  if (h < 18) return pick([`Hey there! 👋 Press ${k} to chat`, "I'm awake! Click me anytime"]);
  return pick([`Good evening! 🌙 ${k} to chat`, 'Evening! Need anything?']);
}

async function checkBattery() {
  const b = await tools.battery();
  if (!b) return;
  if (b.pct <= 15 && !b.charging && !warnedBattery) {
    warnedBattery = true;
    flash('surprised', 4);
    peek(`🪫 Battery at ${b.pct}% — feed me a charger, please!`, 10);
  } else if (b.charging || b.pct > 20) warnedBattery = false;
}

function applyEnabled(on) {
  if (on) {
    registerHotkey();
    notchWin.showInactive();
    startEyes();
    S.mood = 'surprised';
    peek(greeting(), 5);
    setTimeout(() => { if (S.mood === 'surprised') { S.mood = 'idle'; push(); } }, 1500);
    agent.ensureReady().then((ok) => { if (!ok) peek(`⚠️ ${S.status}`, 8); });
    clearInterval(batteryTimer);
    batteryTimer = setInterval(checkBattery, 90_000);
    updateHands(false);
  } else {
    globalShortcut.unregisterAll();
    if (S._resolve) S._resolve(false);
    S.mode = 'collapsed';
    if (chatWin) chatWin.hide();
    notchWin.webContents.send('speak', { stop: true });
    agent.shutdown();
    tools.cancelAll();
    stopEyes();
    clearInterval(batteryTimer); batteryTimer = null;
    updateHands();
    setTimeout(() => { if (!settings.enabled) notchWin.hide(); }, 350);
  }
  push();
}

function setEnabled(on) {
  if (settings.enabled === on) return;
  settings.enabled = on; saveSettings();
  applyEnabled(on);
}

function setSetting(key, value) {
  const before = settings[key];
  settings[key] = value; saveSettings();
  if ((key === 'model' || key === 'chatModel') && before !== value) {
    agent.shutdown(false);
    if (settings.enabled) agent.modelChanged();
  }
  if (key === 'hands' && before !== value) updateHands(true);
  push();
}

// ---------- tray ----------
function rebuildTray() {
  if (!tray) return;
  const voices = S.voices.map((v) => ({
    label: `${v.name} (${v.lang})`, type: 'radio', checked: settings.voice ? settings.voice === v.name : false,
    click: () => { setSetting('voice', v.name); testVoice(); },
  }));
  const brain = (key, list) => list.map(([id, label]) => ({
    label, type: 'radio', checked: settings[key] === id, click: () => setSetting(key, id),
  }));
  const loginOn = app.getLoginItemSettings().openAtLogin;
  const menu = Menu.buildFromTemplate([
    { label: 'Notch Buddy', type: 'checkbox', checked: settings.enabled, click: (i) => setEnabled(i.checked) },
    { label: settings.enabled ? `AI: ${S.status}` : 'Companion is off — AI unloaded', enabled: false },
    { type: 'separator' },
    { label: `Open Chat${S.hotkey ? '   ' + S.hotkey : ''}`, enabled: settings.enabled, click: expand },
    { label: 'Speak Replies Out Loud', type: 'checkbox', checked: settings.speak, click: (i) => setSetting('speak', i.checked) },
    { label: 'Hand Gestures (Camera)', type: 'checkbox', checked: settings.hands, enabled: settings.enabled, click: (i) => setSetting('hands', i.checked) },
    {
      label: 'Voice', submenu: [
        ...(voices.length ? voices : [{ label: 'No voices found', enabled: false }]),
        { type: 'separator' },
        { label: '▶ Test Voice', click: testVoice },
        { label: 'Get Hindi Voice… (Windows Settings)', click: () => shell.openExternal('ms-settings:speech') },
      ],
    },
    {
      label: 'AI Brain', submenu: [
        { label: 'Talking (Hindi + English)', enabled: false },
        ...brain('chatModel', [['llama3.2:3b', 'Llama 3.2 3B — good Hindi (recommended)'], ['qwen2.5:3b', 'Qwen 2.5 3B — English only, saves RAM']]),
        { type: 'separator' },
        { label: 'Doing things on the PC', enabled: false },
        ...brain('model', [['qwen2.5:3b', 'Qwen 2.5 3B — reliable tool use (recommended)'], ['qwen2.5:7b', 'Qwen 2.5 7B — smarter, slower, needs RAM']]),
      ],
    },
    { label: 'Clear Conversation', click: () => agent.clear() },
    { label: 'Open Notes Folder', click: () => { fs.mkdirSync(Tools.notesFolder(), { recursive: true }); shell.openPath(Tools.notesFolder()); } },
    { type: 'separator' },
    { label: 'Launch at Login', type: 'checkbox', checked: loginOn, click: (i) => app.setLoginItemSettings({ openAtLogin: i.checked }) },
    { label: 'Quit Notch Buddy', click: () => app.quit() },
  ]);
  tray.setContextMenu(menu);
  tray.setToolTip(settings.enabled ? `Notch Buddy — ${S.status}` : 'Notch Buddy (off)');
}

function testVoice() {
  speak('नमस्ते! मैं बडी हूँ, आपकी दोस्त। Hello! I can talk in Hindi and English.', true);
}

// ---------- IPC ----------
ipcMain.on('ignore-mouse', (_e, ignore) => { if (notchWin) notchWin.setIgnoreMouseEvents(ignore, { forward: true }); });
ipcMain.on('toggle-chat', toggleChat);
ipcMain.on('expand', expand);
ipcMain.on('collapse', collapse);
ipcMain.on('pet', () => react(pick(['Purrr… 🥰', "Hehe, that's nice ♥", 'More pets please!', 'I like you too 💕', '✨ happy buddy ✨']), 'love'));
ipcMain.on('poke', poke);
ipcMain.on('send', (_e, text) => agent.send(text));
ipcMain.on('stop', () => agent.stop());
ipcMain.on('clear', () => agent.clear());
ipcMain.on('confirm', (_e, ok) => { if (S._resolve) S._resolve(!!ok); });
ipcMain.on('set-enabled', (_e, on) => setEnabled(!!on));
ipcMain.on('set-setting', (_e, k, v) => { if (k in DEFAULTS && k !== 'enabled') setSetting(k, v); });
ipcMain.on('voices', (_e, list) => { S.voices = list || []; rebuildTray(); });
ipcMain.on('wheel', (_e, dx, dy) => {
  if (S.mode !== 'expanded' && dy > 0 && Math.abs(dy) > Math.abs(dx)) expand();
  else if (Math.abs(dx) > Math.abs(dy) * 1.5) {
    const next = dx > 0;
    tools.media(next ? 'next' : 'previous');
    react(next ? '⏭ Next track' : '⏮ Previous track', 'happy', 1.5);
  }
});
ipcMain.on('quick', async (_e, action) => {
  switch (action) {
    case 'chat': expand(); break;
    case 'playpause': tools.media('playpause'); break;
    case 'next': tools.media('next'); break;
    case 'previous': tools.media('previous'); break;
    case 'battery': {
      const b = await tools.battery();
      react(b ? `🔋 ${b.pct}%${b.charging ? ' · charging' : ''}` : '🔌 No battery (desktop PC)', 'happy', 3);
      break;
    }
    case 'dark': react(await tools.run('set_brightness_mode', { mode: 'toggle' }), 'happy', 2); break;
    case 'screenshot': react(await tools.run('take_screenshot', {}), 'happy', 3); break;
    case 'speak': setSetting('speak', !settings.speak); break;
    case 'off': setEnabled(false); break;
  }
});
ipcMain.on('hand', (e, g) => { if (fromHands(e)) handleHand(g); });
ipcMain.on('hands-ready', (e) => {
  if (!fromHands(e)) return;
  if (handsAnnounce) react('✋ Hand gestures on — wave at me!', 'happy', 3);
  handsAnnounce = false;
});
ipcMain.on('hands-error', (e, msg) => {
  if (!fromHands(e)) return;
  settings.hands = false; saveSettings();
  updateHands();
  peek(`📷 ${msg || 'Camera unavailable'}`, 8);
  push();
});
ipcMain.on('quick-menu', () => {
  Menu.buildFromTemplate([
    { label: '💬  Open Chat', click: expand },
    { type: 'separator' },
    { label: '⏯  Play / Pause', click: () => tools.media('playpause') },
    { label: '⏭  Next Track', click: () => tools.media('next') },
    { label: '⏮  Previous Track', click: () => tools.media('previous') },
    { type: 'separator' },
    { label: '🔋  Battery', click: () => ipcMain.emit('quick', null, 'battery') },
    { label: '🌓  Toggle Dark Mode', click: () => ipcMain.emit('quick', null, 'dark') },
    { label: '📸  Screenshot', click: () => ipcMain.emit('quick', null, 'screenshot') },
    { type: 'separator' },
    { label: '🔈  Speak Replies', type: 'checkbox', checked: settings.speak, click: (i) => setSetting('speak', i.checked) },
    { label: '✋  Hand Gestures (Camera)', type: 'checkbox', checked: settings.hands, click: (i) => setSetting('hands', i.checked) },
    { type: 'separator' },
    { label: '⏻  Turn Off Buddy', click: () => setEnabled(false) },
  ]).popup();
});

// ---------- lifecycle ----------
app.whenReady().then(() => {
  loadSettings();
  registerBuddyProtocol();
  tools = new Tools(ctx);
  agent = new Agent(ctx, tools);
  createWindows();
  tray = new Tray(makeIcon(32));
  tray.on('click', () => { if (settings.enabled) toggleChat(); else setEnabled(true); });
  rebuildTray();
  notchWin.webContents.once('did-finish-load', () => applyEnabled(settings.enabled));
});

app.on('second-instance', expand);
app.on('window-all-closed', (e) => e.preventDefault());
app.on('before-quit', stopEyes);
app.on('will-quit', () => { globalShortcut.unregisterAll(); agent && agent.terminateServerNow(); });
