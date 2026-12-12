// Everything Buddy can do on a Windows PC. Most actions use PowerShell (built into Windows 10/11).
const { spawn } = require('child_process');
const { app, shell, clipboard, desktopCapturer, screen, Notification } = require('electron');
const fs = require('fs');
const os = require('os');
const path = require('path');

/** Runs a PowerShell script (passed base64-encoded, so no quoting problems). */
function ps(script, timeout = 30_000) {
  return new Promise((resolve) => {
    const enc = Buffer.from(`$ProgressPreference='SilentlyContinue'\n[Console]::OutputEncoding=[Text.Encoding]::UTF8\n${script}`, 'utf16le').toString('base64');
    let out = '';
    let p;
    try {
      p = spawn('powershell.exe', ['-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-EncodedCommand', enc], { windowsHide: true });
    } catch (e) { return resolve({ code: -1, out: e.message }); }
    const killer = setTimeout(() => { try { p.kill(); } catch {} }, timeout);
    p.stdout.on('data', (d) => { out += d; });
    p.stderr.on('data', (d) => { out += d; });
    p.on('error', (e) => { clearTimeout(killer); resolve({ code: -1, out: e.message }); });
    p.on('close', (code) => { clearTimeout(killer); resolve({ code, out: out.trim() }); });
  });
}

/** Quotes a value as a PowerShell single-quoted string. */
const q = (s) => `'${String(s ?? '').replace(/'/g, "''")}'`;

const KEYS = `Add-Type -Namespace W -Name K -MemberDefinition '[DllImport("user32.dll")] public static extern void keybd_event(byte vk, byte scan, uint flags, UIntPtr extra);'
function Press([byte]$vk) { [W.K]::keybd_event($vk,0,0,[UIntPtr]::Zero); [W.K]::keybd_event($vk,0,2,[UIntPtr]::Zero) }`;

// Exact volume through the Windows Core Audio API (IAudioEndpointVolume on the default speakers).
const AUDIO = `Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
[ComImport, Guid("5CDF2C82-841E-4546-9722-0CF74078229A"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
interface IAudioEndpointVolume {
  int f(); int g(); int h(); int i();
  int SetMasterVolumeLevelScalar(float level, ref Guid ctx);
  int j();
  int GetMasterVolumeLevelScalar(out float level);
  int k(); int l(); int m(); int n();
  int SetMute([MarshalAs(UnmanagedType.Bool)] bool mute, ref Guid ctx);
  int GetMute([MarshalAs(UnmanagedType.Bool)] out bool mute);
}
[ComImport, Guid("D666063F-1587-4E43-81F1-B948E807363F"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
interface IMMDevice { int Activate(ref Guid id, int clsCtx, IntPtr p, [MarshalAs(UnmanagedType.IUnknown)] out object v); }
[ComImport, Guid("A95664D2-9614-4F35-A746-DE8DB63617E6"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
interface IMMDeviceEnumerator { int f(); int GetDefaultAudioEndpoint(int flow, int role, out IMMDevice d); }
[ComImport, Guid("BCDE0395-E52F-467C-8E3D-C4579291692E")] class MMDeviceEnumerator { }
public static class BuddyAudio {
  static IAudioEndpointVolume Vol() {
    var e = (IMMDeviceEnumerator)new MMDeviceEnumerator();
    IMMDevice d; Marshal.ThrowExceptionForHR(e.GetDefaultAudioEndpoint(0, 1, out d));
    Guid id = typeof(IAudioEndpointVolume).GUID; object o;
    Marshal.ThrowExceptionForHR(d.Activate(ref id, 23, IntPtr.Zero, out o));
    return (IAudioEndpointVolume)o;
  }
  public static void Set(float level, bool mute) {
    var v = Vol(); Guid g = Guid.Empty;
    if (!mute) Marshal.ThrowExceptionForHR(v.SetMasterVolumeLevelScalar(level, ref g));
    Marshal.ThrowExceptionForHR(v.SetMute(mute, ref g));
  }
  public static int Level() { float l; Marshal.ThrowExceptionForHR(Vol().GetMasterVolumeLevelScalar(out l)); return (int)Math.Round(l * 100); }
  public static bool Muted() { bool m; Marshal.ThrowExceptionForHR(Vol().GetMute(out m)); return m; }
}
'@`;

const fn = (name, description, params = {}, required = [], enums = {}) => ({
  type: 'function',
  function: {
    name, description,
    parameters: {
      type: 'object', required,
      properties: Object.fromEntries(Object.entries(params).map(([k, [type, desc]]) => [k, { type, description: desc, ...(enums[k] ? { enum: enums[k] } : {}) }])),
    },
  },
});

class Tools {
  constructor(ctx) {
    this.ctx = ctx;
    this.reminders = new Set();
  }

  static notesFolder() { return path.join(app.getPath('documents'), 'Notch Buddy Notes'); }

  cancelAll() { for (const t of this.reminders) clearTimeout(t); this.reminders.clear(); }

  static schema = [
    fn('open_app', 'Open / launch a Windows application.', { name: ['string', 'App name, e.g. Chrome, Notepad, Spotify, Calculator, File Explorer'] }, ['name']),
    fn('quit_app', 'Close a running Windows application.', { name: ['string', 'App name'] }, ['name']),
    fn('open_url', 'Open a website in the default browser.', { url: ['string', 'Website URL or domain'] }, ['url']),
    fn('web_search', 'Search the web (or YouTube) in the browser.', { query: ['string', 'What to search for'], site: ['string', 'google or youtube'] }, ['query'], { site: ['google', 'youtube'] }),
    fn('find_files', "Find files in the user's home folder by name.", { query: ['string', 'Part of the file name, e.g. resume or .pdf'] }, ['query']),
    fn('open_path', 'Open a file or folder (e.g. Downloads, Desktop or a full path) in File Explorer or its default app.', { path: ['string', 'Folder name like Downloads, or a full path'] }, ['path']),
    fn('set_volume', 'Set the output volume (0-100). 0 mutes.', { level: ['integer', '0 to 100 (0 = mute)'] }, ['level']),
    fn('set_brightness_mode', 'Switch Windows between dark mode and light mode.', { mode: ['string', 'dark, light or toggle'] }, ['mode'], { mode: ['dark', 'light', 'toggle'] }),
    fn('system_info', 'Get battery level, charging state, disk space, memory, uptime and current time.'),
    fn('media_control', 'Control music playback (Spotify, YouTube in the browser, Media Player…).', { action: ['string', 'play, pause, next, previous'] }, ['action'], { action: ['play', 'pause', 'next', 'previous'] }),
    fn('create_note', 'Save a note as a text file the user can read later.', { title: ['string', 'Short title'], content: ['string', 'Note text'] }, ['title', 'content']),
    fn('set_reminder', 'Remind the user about something after some minutes. Buddy will pop out and say it.', { message: ['string', 'What to remind about'], minutes: ['number', 'Minutes from now'] }, ['message', 'minutes']),
    fn('take_screenshot', 'Take a screenshot of the screen and save it to the Desktop.'),
    fn('clipboard', 'Read the clipboard text, or copy text to the clipboard.', { action: ['string', 'read or write'], text: ['string', 'Text to copy when writing'] }, ['action'], { action: ['read', 'write'] }),
    fn('get_weather', 'Get the current weather.', { city: ['string', 'City name; leave empty for current location'] }),
    fn('sleep_display', 'Turn the display off / put the screen to sleep.'),
    fn('run_shell', 'Run a PowerShell command on the PC and return its output. The user must approve it first. Use only when no other tool fits.', { command: ['string', 'The PowerShell command'] }, ['command']),
  ];

  static describe(name, a = {}) {
    const s = (k) => (a[k] ?? '').toString();
    return ({
      open_app: `Opening ${s('name')}`, quit_app: `Closing ${s('name')}`, open_url: `Opening ${s('url')}`,
      web_search: `Searching “${s('query')}”`, find_files: `Looking for “${s('query')}”`, open_path: `Opening ${s('path')}`,
      set_volume: `Volume → ${s('level')}`, set_brightness_mode: `Appearance → ${s('mode')}`, system_info: 'Checking your PC',
      media_control: `Music: ${s('action')}`, create_note: `Writing note “${s('title')}”`, set_reminder: `Reminder in ${s('minutes')} min`,
      take_screenshot: 'Taking a screenshot', clipboard: `Clipboard: ${s('action')}`, get_weather: 'Checking the weather',
      sleep_display: 'Sleeping the display', run_shell: `PS> ${s('command')}`,
    })[name] || name;
  }

  // ---------- helpers used by the UI too ----------
  async media(action) {
    const vk = { playpause: '0xB3', play: '0xB3', pause: '0xB3', next: '0xB0', previous: '0xB1' }[action] || '0xB3';
    const r = await ps(`${KEYS}\nPress ${vk}`);
    return r.code === 0 ? 'Done.' : `Couldn't control music: ${r.out}`;
  }

  async battery() {
    const r = await ps('$b = Get-CimInstance Win32_Battery | Select-Object -First 1; if ($b) { "$($b.EstimatedChargeRemaining)|$($b.BatteryStatus)" }', 15_000);
    const m = r.out.match(/(\d+)\|(\d+)/);
    if (!m) return null;
    return { pct: +m[1], charging: [2, 6, 7, 8, 9].includes(+m[2]) };
  }

  // ---------- tool execution ----------
  async run(name, a = {}) {
    const str = (k) => (a[k] ?? '').toString().trim();
    const num = (k) => { const n = parseFloat(a[k]); return Number.isFinite(n) ? n : null; };
    try {
      switch (name) {
        case 'open_app': {
          const n = str('name');
          const r = await ps(`$n = ${q(n)}
$a = Get-StartApps | Where-Object { $_.Name -like "*$n*" } | Sort-Object { $_.Name.Length } | Select-Object -First 1
if ($a) { Start-Process explorer.exe -ArgumentList "shell:AppsFolder\\$($a.AppID)"; "Opened $($a.Name)." }
else { try { Start-Process $n -ErrorAction Stop; "Opened $n." } catch { "Could not open $($n): $($_.Exception.Message)" } }`);
          return r.out || `Tried to open ${n}.`;
        }
        case 'quit_app': {
          const r = await ps(`$n = ${q(str('name'))}
function Find($w) { Get-Process | Where-Object { $_.MainWindowHandle -ne 0 -and $_.ProcessName -ne 'Notch Buddy' -and ($_.ProcessName -like "*$w*" -or $_.MainWindowTitle -like "*$w*") } }
$p = Find $n
if (-not $p) { $p = Find (($n -split ' ')[-1]) }
if (-not $p) { "No open app matches $n." } else { $p | ForEach-Object { [void]$_.CloseMainWindow() }; "Closed " + (($p | ForEach-Object ProcessName | Select-Object -Unique) -join ', ') + "." }`);
          return r.out;
        }
        case 'open_url': {
          let u = str('url');
          if (!u.includes('://')) u = 'https://' + u;
          if (!/^https?:\/\//i.test(u)) return 'Only web links can be opened.';
          await shell.openExternal(u);
          return `Opened ${u}.`;
        }
        case 'web_search': {
          const query = encodeURIComponent(str('query'));
          const u = str('site').toLowerCase() === 'youtube' ? `https://www.youtube.com/results?search_query=${query}` : `https://www.google.com/search?q=${query}`;
          await shell.openExternal(u);
          return `Opened search results for ${str('query')}.`;
        }
        case 'find_files': {
          const r = await ps(`Get-ChildItem -Path $HOME -Recurse -File -Depth 7 -Filter ("*" + ${q(str('query'))} + "*") -ErrorAction SilentlyContinue |
  Where-Object { $_.FullName -notmatch '\\\\AppData\\\\|\\\\\\.|node_modules' } | Select-Object -First 12 -ExpandProperty FullName`, 25_000);
          const lines = r.out.split(/\r?\n/).filter(Boolean);
          return lines.length ? `Found ${lines.length} files. Top results:\n${lines.join('\n')}` : `No files found matching ${str('query')}.`;
        }
        case 'open_path': {
          let p = str('path');
          const known = { downloads: 'downloads', desktop: 'desktop', documents: 'documents', pictures: 'pictures', music: 'music', videos: 'videos', movies: 'videos', home: 'home' };
          if (known[p.toLowerCase()]) p = app.getPath(known[p.toLowerCase()]);
          if (p.startsWith('~')) p = path.join(os.homedir(), p.slice(1));
          if (!fs.existsSync(p)) return `Path not found: ${p}`;
          const err = await shell.openPath(p);
          return err ? `Couldn't open ${p}: ${err}` : `Opened ${p}.`;
        }
        case 'set_volume': {
          const v = Math.round(Math.max(0, Math.min(100, num('level') ?? 50)));
          const r = await ps(`${AUDIO}\n[BuddyAudio]::Set(${(v / 100).toFixed(2)}, $${v === 0})\n"{0}|{1}" -f [BuddyAudio]::Level(), [BuddyAudio]::Muted()`);
          const m = r.out.match(/(\d+)\|(True|False)/);
          if (m) return m[2] === 'True' ? 'Muted.' : `Volume set to ${m[1]}%.`;
          // Fallback when Core Audio isn't available: volume keys move 2% per press, so go to zero, then step up.
          await ps(`${KEYS}\n1..50 | ForEach-Object { Press 0xAE }\n1..${Math.round(v / 2)} | ForEach-Object { Press 0xAF }`);
          return `Volume set to about ${v}%.`;
        }
        case 'set_brightness_mode': {
          const m = str('mode').toLowerCase();
          const r = await ps(`$k = 'HKCU:\\Software\\Microsoft\\Windows\\CurrentVersion\\Themes\\Personalize'
$cur = (Get-ItemProperty $k).AppsUseLightTheme
$light = ${m === 'dark' ? 0 : m === 'light' ? 1 : '1 - [int]$cur'}
Set-ItemProperty $k AppsUseLightTheme $light; Set-ItemProperty $k SystemUsesLightTheme $light
if ($light -eq 0) { "Switched to dark mode." } else { "Switched to light mode." }`);
          return r.code === 0 ? r.out : `Couldn't change appearance: ${r.out}`;
        }
        case 'system_info': {
          const b = await this.battery();
          const d = await ps('$d = Get-PSDrive C; "{0:N0} GB free of {1:N0} GB" -f ($d.Free/1GB), (($d.Used+$d.Free)/1GB)', 15_000);
          return `Battery: ${b ? `${b.pct}%${b.charging ? ', charging / plugged in' : ', on battery'}` : 'none (desktop PC)'}
Disk C: ${d.out}
RAM: ${Math.round(os.totalmem() / 1073741824)} GB (${Math.round(os.freemem() / 1073741824)} GB free). Uptime: ${Math.floor(os.uptime() / 3600)} hours. Time: ${new Date().toLocaleString()}`;
        }
        case 'media_control': return await this.media(str('action').toLowerCase());
        case 'create_note': {
          const title = str('title').replace(/[\\/:*?"<>|]/g, '-') || 'Note';
          fs.mkdirSync(Tools.notesFolder(), { recursive: true });
          const file = path.join(Tools.notesFolder(), `${title}.md`);
          fs.writeFileSync(file, `# ${title}\n\n${str('content')}\n\n_Saved by Notch Buddy on ${new Date().toLocaleString()}_\n`, 'utf8');
          return `Saved note to ${file}.`;
        }
        case 'set_reminder': {
          const minutes = Math.max(0.1, num('minutes') ?? 5);
          const msg = str('message');
          const t = setTimeout(() => {
            this.reminders.delete(t);
            shell.beep();
            if (Notification.isSupported()) new Notification({ title: '⏰ Notch Buddy reminder', body: msg }).show();
            this.ctx.flash('surprised', 4);
            this.ctx.peek(`⏰ Reminder: ${msg}`, 15);
            this.ctx.speak(`Reminder: ${msg}`, true);
          }, minutes * 60_000);
          this.reminders.add(t);
          const when = new Date(Date.now() + minutes * 60_000).toLocaleTimeString([], { hour: 'numeric', minute: '2-digit' });
          return `Reminder set for ${when}: ${msg}.`;
        }
        case 'take_screenshot': {
          const wasOpen = this.ctx.isExpanded();
          if (wasOpen) { this.ctx.setMode('collapsed'); await new Promise((r) => setTimeout(r, 600)); }
          const d = screen.getPrimaryDisplay();
          const sources = await desktopCapturer.getSources({
            types: ['screen'],
            thumbnailSize: { width: Math.round(d.size.width * d.scaleFactor), height: Math.round(d.size.height * d.scaleFactor) },
          });
          if (wasOpen) this.ctx.setMode('expanded');
          const src = sources.find((s) => s.display_id === String(d.id)) || sources[0];
          if (!src) return 'Screenshot failed: no screen found.';
          const stamp = new Date().toISOString().replace('T', ' at ').replace(/:/g, '.').slice(0, 22);
          const file = path.join(app.getPath('desktop'), `Buddy Screenshot ${stamp}.png`);
          fs.writeFileSync(file, src.thumbnail.toPNG());
          return `Screenshot saved to ${file}.`;
        }
        case 'clipboard': {
          if (str('action').toLowerCase() === 'write') { clipboard.writeText(str('text')); return 'Copied to clipboard.'; }
          const t = clipboard.readText();
          return t ? `Clipboard contains:\n${t.slice(0, 2000)}` : 'Clipboard is empty.';
        }
        case 'get_weather': {
          const city = encodeURIComponent(str('city').replace(/ /g, '+')).replace(/%2B/g, '+');
          const res = await fetch(`https://wttr.in/${city}?format=%l:+%C+%t+(feels+%f),+humidity+%h,+wind+%w`, {
            headers: { 'User-Agent': 'curl/8' }, signal: AbortSignal.timeout(10_000),
          });
          return await res.text();
        }
        case 'sleep_display': {
          await ps(`Add-Type -Namespace W -Name M -MemberDefinition '[DllImport("user32.dll")] public static extern bool PostMessage(int h, int m, int w, int l);'
[void][W.M]::PostMessage(0xFFFF, 0x0112, 0xF170, 2)`);
          return 'Display is asleep.';
        }
        case 'run_shell': {
          const cmd = str('command');
          if (!cmd) return 'No command given.';
          const ok = await this.ctx.confirm('Buddy wants to run a PowerShell command', cmd);
          if (!ok) return 'The user DENIED running this command. Do not retry it.';
          const r = await ps(cmd, 60_000);
          return `Exit code ${r.code}. Output:\n${(r.out || '(no output)').slice(0, 3000)}`;
        }
        default: return `Unknown tool ${name}.`;
      }
    } catch (e) {
      return `Failed: ${e.message}`;
    }
  }
}

module.exports = { Tools, ps };
