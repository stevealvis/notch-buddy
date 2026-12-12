const $ = (id) => document.getElementById(id);
const face = Face.mountFace($('face'));
$('hweb').innerHTML = Face.webSVG(440, 60, 0.45);
$('aweb').innerHTML = Face.webSVG(38, 38, 0.6, 9, 3);

const SUGGESTIONS = ["How's my battery?", "What's the weather in Delhi?", 'Open Notepad', 'Set volume to 30', 'Remind me in 20 minutes to drink water', 'Mujhe ek joke sunao'];
let state = null, renderedKey = '';

function render(s) {
  state = s;
  face.setMood(s.mood);
  $('status').textContent = s.reaction || s.status;
  $('dot').style.background = s.busy ? '#b06cff' : s.aiReady ? '#3cff6a' : '#ffa53c';
  $('speak').classList.toggle('on', s.settings.speak);
  $('speak').textContent = s.settings.speak ? '🔊' : '🔈';
  $('pin').classList.toggle('on', s.settings.pinned);
  $('hands').classList.toggle('on', s.settings.hands);
  $('power').classList.toggle('on', s.settings.enabled);
  $('send').classList.toggle('stop', s.busy);
  $('send').textContent = s.busy ? '■' : '➤';

  $('confirm').style.display = s.pending ? 'block' : 'none';
  $('card').classList.toggle('solid', !!s.pending);   // stay solid while asking Allow / Deny
  if (s.pending) { $('ctitle').textContent = s.pending.title; $('cdetail').textContent = s.pending.detail; }

  const key = s.messages.map((m) => m.id).join(',') + '|' + s.busy;
  if (key === renderedKey) return;
  renderedKey = key;
  const list = $('list');
  list.innerHTML = '';
  if (!s.messages.length) {
    const e = document.createElement('div');
    e.className = 'empty';
    e.innerHTML = '<div style="font-size:15px;color:#fff;margin-bottom:4px">Hey! I\'m Buddy 🕷️</div>Free, local AI. I can chat and do things on your PC.';
    const chips = document.createElement('div');
    chips.className = 'chips';
    for (const t of SUGGESTIONS) {
      const c = document.createElement('button');
      c.className = 'chip'; c.textContent = t;
      c.onclick = () => buddy.send('send', t);
      chips.appendChild(c);
    }
    e.appendChild(chips);
    list.appendChild(e);
  }
  for (const m of s.messages) {
    const d = document.createElement('div');
    d.className = `m ${m.role}`;
    d.textContent = m.text;
    list.appendChild(d);
  }
  if (s.busy) {
    const t = document.createElement('div');
    t.className = 'typing'; t.textContent = 'Buddy is spinning a web… 🕸';
    list.appendChild(t);
  }
  list.scrollTop = list.scrollHeight;
}

buddy.on('state', render);
buddy.on('look', (l) => face.setLook(l));
buddy.on('focus-input', () => setTimeout(() => $('input').focus(), 50));

$('form').addEventListener('submit', (e) => {
  e.preventDefault();
  if (state && state.busy) { buddy.send('stop'); return; }
  const v = $('input').value.trim();
  if (!v) return;
  buddy.send('send', v);
  $('input').value = '';
});
$('avatar').onclick = () => buddy.send('poke');
$('speak').onclick = () => buddy.send('set-setting', 'speak', !state.settings.speak);
$('hands').onclick = () => buddy.send('set-setting', 'hands', !state.settings.hands);
$('pin').onclick = () => buddy.send('set-setting', 'pinned', !state.settings.pinned);
$('clear').onclick = () => buddy.send('clear');
$('power').onclick = () => buddy.send('set-enabled', !state.settings.enabled);
$('allow').onclick = () => buddy.send('confirm', true);
$('deny').onclick = () => buddy.send('confirm', false);
document.addEventListener('keydown', (e) => {
  if (e.key === 'Escape') buddy.send('collapse');
  if (e.key === 'k' && e.ctrlKey) buddy.send('clear');
});
