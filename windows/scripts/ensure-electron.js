// Makes sure the Electron program is downloaded before `npm start`.
// Newer npm versions skip Electron's own install script unless it is approved, which leaves Electron half-installed.
const fs = require('fs');
const path = require('path');
const { execFileSync } = require('child_process');

const dir = path.join(__dirname, '..', 'node_modules', 'electron');
const pathTxt = path.join(dir, 'path.txt');
const exe = process.platform === 'win32' ? 'electron.exe' : null;

function installed() {
  try { return fs.existsSync(path.join(dir, 'dist', fs.readFileSync(pathTxt, 'utf8').trim())); } catch { return false; }
}

async function main() {
  if (!fs.existsSync(dir)) { console.error('Electron is missing: run "npm install" first.'); process.exit(1); }
  if (installed()) return;
  if (!exe) { execFileSync(process.execPath, [path.join(dir, 'install.js')], { stdio: 'inherit' }); return; }

  const dist = path.join(dir, 'dist');
  if (fs.existsSync(path.join(dist, exe))) {               // already unpacked, only the marker file is missing
    fs.writeFileSync(pathTxt, exe);
    return;
  }

  const { version } = require(path.join(dir, 'package.json'));
  const arch = process.arch === 'arm64' ? 'arm64' : process.arch === 'ia32' ? 'ia32' : 'x64';
  const url = `https://github.com/electron/electron/releases/download/v${version}/electron-v${version}-win32-${arch}.zip`;
  const zip = path.join(require('os').tmpdir(), `electron-v${version}-win32-${arch}.zip`);
  console.log(`Downloading Electron ${version} (about 100 MB, one time only)…`);
  const res = await fetch(url);
  if (!res.ok) throw new Error(`Download failed: HTTP ${res.status} for ${url}`);
  fs.writeFileSync(zip, Buffer.from(await res.arrayBuffer()));
  // A leftover partial folder is fine: tar overwrites it. Locked files (OneDrive, a running copy) only matter if tar can't write.
  try { fs.rmSync(dist, { recursive: true, force: true }); } catch {}
  fs.mkdirSync(dist, { recursive: true });
  execFileSync('tar', ['-xf', zip, '-C', dist], { stdio: 'inherit' });   // tar.exe ships with Windows 10/11
  fs.writeFileSync(pathTxt, exe);
  fs.rmSync(zip, { force: true });
  console.log('Electron is ready.');
}

main().catch((e) => { console.error(e.message); process.exit(1); });
