// Spider-Man hanging from a web thread at the top of the screen. Click him for chat & actions.
const $ = (id) => document.getElementById(id);
const rig = $('rig'), sway = $('sway'), thread = $('thread'), fig = $('fig'), bubble = $('bubble'), tail = $('tail');
const face = Face.mountFace($('face'));
$('hweb').innerHTML = Face.webSVG(34, 34, 0.6, 9, 3);
$('chest').innerHTML = Face.spiderSVG('#000');

// Body: legs (blue) with red boots, arms (left out, right raised), torso.
(function drawBody() {
  const red = '#dc121a', blue = '#1f4dcc';
  const limb = (a, b, c, w) => `<line x1="${a[0]}" y1="${a[1]}" x2="${b[0]}" y2="${b[1]}" stroke="#000" stroke-width="${w + 2}" stroke-linecap="round"/>
    <line x1="${a[0]}" y1="${a[1]}" x2="${b[0]}" y2="${b[1]}" stroke="${c}" stroke-width="${w}" stroke-linecap="round"/>`;
  $('body').innerHTML =
    limb([19, 50], [15, 61], blue, 7) + limb([27, 50], [32, 60], blue, 7) +
    limb([15, 61], [14, 65], red, 7) + limb([32, 60], [34, 64], red, 7) +
    limb([16, 40], [5, 45], red, 5.5) + limb([30, 40], [41, 6], red, 5.5) +
    `<rect x="14" y="33" width="18" height="20" rx="7" fill="#000"/><rect x="15" y="34" width="16" height="18" rx="6" fill="${blue}"/>
     <rect x="17" y="34" width="12" height="12" rx="4" fill="${red}"/>`;
  // hand gripping the web (drawn above the head) with the loose end dangling
  $('grip').innerHTML = `<path d="M41 6 Q47 12 45 24" stroke="rgba(0,0,0,.6)" stroke-width="2.2" fill="none" stroke-linecap="round"/>
    <path d="M41 6 Q47 12 45 24" stroke="#fff" stroke-width="1.1" fill="none" stroke-linecap="round"/>
    <circle cx="41" cy="5" r="3.5" fill="${red}" stroke="#000" stroke-width="1.1"/>`;
})();

let state = null, lastMood = 'idle';

buddy.on('state', (s) => {
  state = s;
  face.setMood(s.mood);
  const peek = s.mode === 'peek';
  if (peek) bubble.textContent = s.peekText;
  bubble.classList.toggle('show', peek);
  tail.classList.toggle('show', peek);
  const c = s.busy ? '#b06cff' : s.aiReady ? '#3cff6a' : '#ffa53c';
  $('chest').style.filter = `drop-shadow(0 0 2px ${c})`;
  if (s.mood !== lastMood) {
    lastMood = s.mood;
    ({ happy: () => stunt(Math.random() < 0.5 ? 'flip' : 'webShoot'), love: () => stunt('twirl'), dizzy: () => stunt('wild'),
       surprised: () => stunt('bungee'), annoyed: () => stunt('shake') }[s.mood] || (() => {}))();
  }
});
buddy.on('look', (l) => face.setLook(l));

// ---- stunts ----
let performing = false;
function run(el, frames, ms, easing = 'ease-in-out') {
  return el.animate(frames, { duration: ms, easing }).finished.catch(() => {});
}
const swingFrames = (angles) => angles.map((a) => ({ rotate: `${a}deg` }));
const STUNTS = {
  swing: () => run(rig, swingFrames([0, 24, -20, 15, -10, 5, 0]), 2700),
  wild: () => run(rig, swingFrames([0, 34, -32, 28, -24, 16, -8, 0]), 2000),
  shake: () => run(rig, swingFrames([0, -7, 7, -7, 7, -4, 0]), 450, 'linear'),
  bungee: () => run(thread, [{ height: '20px' }, { height: '74px', offset: 0.2 }, { height: '6px', offset: 0.45 },
    { height: '42px', offset: 0.65 }, { height: '14px', offset: 0.82 }, { height: '20px' }], 1600, 'ease-out'),
  flip: () => run(fig, [{ rotate: '0deg' }, { rotate: '360deg' }], 700),
  twirl: () => run(fig, [{ transform: 'rotateY(0deg)' }, { transform: 'rotateY(360deg)' }], 1000),
  climb: () => run(sway, [{ translate: '0 0' }, { translate: '0 -95px', offset: 0.3 }, { translate: '0 -95px', offset: 0.65 },
    { translate: '0 12px', offset: 0.85 }, { translate: '0 0' }], 3200),
  // Flip upside-down, slowly lower on the web, hang and look around, then climb back up.
  upsideDown: async () => {
    const opts = (ms, easing = 'ease-in-out') => ({ duration: ms, easing, fill: 'forwards' });
    const anims = [];
    const go = async (el, frames, ms, easing) => { const a = el.animate(frames, opts(ms, easing)); anims.push(a); await a.finished.catch(() => {}); };
    await go(fig, [{ rotate: '0deg', translate: '-18px 0' }, { rotate: '180deg', translate: '0 0' }], 650, 'cubic-bezier(.3,1.4,.5,1)');
    await go(thread, [{ height: '20px' }, { height: '70px' }], 3600);
    await new Promise((r) => setTimeout(r, 3200));
    await go(thread, [{ height: '70px' }, { height: '20px' }], 1600);
    await go(fig, [{ rotate: '180deg', translate: '0 0' }, { rotate: '0deg', translate: '-18px 0' }], 650, 'cubic-bezier(.3,1.4,.5,1)');
    anims.forEach((a) => a.cancel());
  },
  webShoot: () => {
    const b = document.createElement('div');
    b.className = 'blob'; b.textContent = '✳';
    fig.appendChild(b);
    return run(b, [{ transform: 'translate(-8px,0) scale(.8)', opacity: 1 }, { transform: 'translate(-120px,12px) scale(1.8)', opacity: 0 }], 650, 'ease-out')
      .then(() => b.remove());
  },
};
async function stunt(name) {
  if (performing || !STUNTS[name]) return;
  performing = true;
  try { await STUNTS[name](); } finally { performing = false; }
}
(function randomStunts() {
  setTimeout(() => {
    if (state && state.settings.enabled && state.mood !== 'sleepy' && !state.pending) {
      const names = ['swing', 'bungee', 'flip', 'twirl', 'climb', 'webShoot', 'upsideDown', 'upsideDown'];
      stunt(names[Math.floor(Math.random() * names.length)]);
    }
    randomStunts();
  }, 9000 + Math.random() * 9000);
})();

// ---- mouse: only Spider-Man and his bubble catch the mouse; the rest is click-through ----
for (const el of [fig, bubble]) {
  el.addEventListener('mouseenter', () => { buddy.send('ignore-mouse', false); if (el === fig) fig.classList.add('hover'); });
  el.addEventListener('mouseleave', () => { buddy.send('ignore-mouse', true); fig.classList.remove('hover'); rub = []; });
}
fig.addEventListener('click', () => {
  stunt('flip');
  if (state && state.mode === 'peek') buddy.send('expand'); else buddy.send('toggle-chat');
});
bubble.addEventListener('click', () => buddy.send('expand'));
fig.addEventListener('contextmenu', (e) => { e.preventDefault(); buddy.send('quick-menu'); });

// Scroll down on him opens chat; scroll sideways (touchpad) changes track.
let wheel = { x: 0, y: 0, t: 0, fired: false };
fig.addEventListener('wheel', (e) => {
  const now = Date.now();
  if (now - wheel.t > 400) wheel = { x: 0, y: 0, t: now, fired: false };
  wheel.t = now; wheel.x += e.deltaX; wheel.y += e.deltaY;
  if (wheel.fired) return;
  if ((wheel.y > 30 && Math.abs(wheel.y) > Math.abs(wheel.x)) || (Math.abs(wheel.x) > 70 && Math.abs(wheel.x) > Math.abs(wheel.y) * 1.5)) {
    wheel.fired = true;
    buddy.send('wheel', wheel.x, wheel.y);
  }
}, { passive: true });

// Rub the cursor back and forth over him to pet him.
let rub = [], lastPet = 0;
fig.addEventListener('mousemove', (e) => {
  const now = Date.now();
  rub.push([now, e.screenX]);
  rub = rub.filter(([t]) => now - t < 1300);
  let count = 0, dir = 0, anchor = rub[0][1];
  for (const [, x] of rub) {
    const d = x - anchor;
    if (Math.abs(d) >= 8) { const nd = Math.sign(d); if (dir && nd !== dir) count++; dir = nd; anchor = x; }
  }
  if (count >= 4 && now - lastPet > 2000) { rub = []; lastPet = now; buddy.send('pet'); }
});

// ---- voice (Windows voices via the browser speech engine) ----
const synth = window.speechSynthesis;
function voices() { return synth.getVoices(); }
function girlVoices() {
  const female = /female|zira|heera|kalpana|swara|aria|jenny|neerja|hazel|susan|eva/i;
  return voices()
    .filter((v) => /^(hi|en)[-_]/i.test(v.lang))
    .sort((a, b) => rank(b) - rank(a));
  function rank(v) {
    return (/^hi/i.test(v.lang) ? 100 : 0) + (/en[-_]IN/i.test(v.lang) ? 50 : 0) + (female.test(v.name) ? 20 : 0) + (/natural|online/i.test(v.name) ? 5 : 0);
  }
}
function reportVoices() { buddy.send('voices', girlVoices().slice(0, 20).map((v) => ({ name: v.name, lang: v.lang }))); }
synth.onvoiceschanged = reportVoices;
setTimeout(reportVoices, 800);

function speakable(t) {
  return t.replace(/[\p{Extended_Pictographic}️‍]/gu, '').replace(/[*`#_~>|]/g, '').trim();
}

buddy.on('speak', ({ text, voice, stop }) => {
  synth.cancel();
  if (stop || !text) return;
  const u = new SpeechSynthesisUtterance(speakable(text));
  const list = girlVoices();
  const isHindi = /[ऀ-ॿ]/.test(text);
  u.voice = (voice && voices().find((v) => v.name === voice)) || (isHindi ? list.find((v) => /^hi/i.test(v.lang)) : null) || list[0] || null;
  if (u.voice) u.lang = u.voice.lang;
  u.rate = 0.98;
  u.pitch = 1.08;
  synth.speak(u);
});
