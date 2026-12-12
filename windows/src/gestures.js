// Hand gestures from the webcam, all on-device (MediaPipe Gesture Recognizer running in WebAssembly).
// Same gestures and timing as the Mac version: wave, open palm, point up, peace, thumbs up, fist.
import { FilesetResolver, GestureRecognizer } from './vision.mjs';

const video = document.getElementById('cam');
window.handsStats = { frames: 0, hands: 0, last: null, error: null };

const MAP = { Open_Palm: 'openPalm', Pointing_Up: 'pointUp', Victory: 'peace', Thumb_Up: 'thumbsUp', Closed_Fist: 'fist' };

/** Counts back-and-forth direction changes in a series of positions (same as the Mac version). */
function reversals(xs, threshold) {
  if (!xs.length) return 0;
  let ext = xs[0], dir = 0, n = 0;
  for (const x of xs.slice(1)) {
    if (dir >= 0 && x < ext - threshold) { if (dir === 1) n++; dir = -1; ext = x; }
    else if (dir <= 0 && x > ext + threshold) { if (dir === -1) n++; dir = 1; ext = x; }
    else if ((dir === 1 && x > ext) || (dir === -1 && x < ext)) ext = x;
  }
  return n;
}

// Detection state (times in seconds)
let candidate = null, candidateSince = 0, lastFired = null, lastFireTime = -Infinity;
let palmXs = [];

function fire(g, now) {
  if (now - lastFireTime <= 1.5) return;
  lastFireTime = now;
  lastFired = g;
  window.handsStats.last = g;
  buddy.send('hand', g);
}

function update(g, x, now) {
  // Wave = open palm moving side to side.
  if (g === 'openPalm' && x != null) palmXs.push([now, x]);
  palmXs = palmXs.filter(([t]) => now - t <= 1.6);
  if (reversals(palmXs.map((p) => p[1]), 0.035) >= 2) {
    palmXs = [];
    fire('wave', now);
    candidate = null;
    return;
  }

  if (!g) { candidate = null; lastFired = null; return; }
  if (g !== lastFired) lastFired = null;                  // a new pose re-arms gestures
  if (g !== candidate) { candidate = g; candidateSince = now; return; }

  const hold = g === 'thumbsUp' ? 0.45 : 0.8;
  if (now - candidateSince < hold || lastFired === g) return;
  if (g === 'openPalm') {                                  // a moving palm is a wave in progress, not a hold
    const recent = palmXs.filter(([t]) => now - t < 0.6).map((p) => p[1]);
    if (recent.length && Math.max(...recent) - Math.min(...recent) > 0.05) return;
  }
  fire(g, now);
}

function fail(msg) {
  window.handsStats.error = msg;
  buddy.send('hands-error', msg);
}

async function start() {
  let stream;
  try {
    stream = await navigator.mediaDevices.getUserMedia({ video: { width: 640, height: 480, frameRate: { ideal: 15 } }, audio: false });
  } catch (e) {
    if (e.name === 'NotAllowedError' || e.name === 'SecurityError')
      return fail('Camera is blocked. Turn on Settings → Privacy & security → Camera → "Let desktop apps access your camera".');
    if (e.name === 'NotFoundError' || e.name === 'OverconstrainedError') return fail('No camera found.');
    if (e.name === 'NotReadableError') return fail('The camera is busy in another app (Teams, Zoom…). Close it and try again.');
    return fail(`Camera error: ${e.message || e.name}`);
  }
  video.srcObject = stream;
  try { await video.play(); } catch {}

  let rec;
  try {
    const files = await FilesetResolver.forVisionTasks(new URL('wasm', location.href).href);
    rec = await GestureRecognizer.createFromOptions(files, {
      baseOptions: { modelAssetPath: new URL('gesture_recognizer.task', location.href).href, delegate: 'CPU' },
      runningMode: 'VIDEO',
      numHands: 1,
    });
  } catch (e) {
    stream.getTracks().forEach((t) => t.stop());
    return fail(`Couldn't load the gesture model: ${e.message || e}`);
  }
  buddy.send('hands-ready');

  let lastTs = 0;
  setInterval(() => {                                     // ~9 fps is plenty and keeps CPU low
    if (video.readyState < 2) return;
    const ts = Math.max(performance.now(), lastTs + 1);
    lastTs = ts;
    let r;
    try { r = rec.recognizeForVideo(video, ts); } catch (e) { window.handsStats.error = String(e); return; }
    window.handsStats.frames++;
    const now = ts / 1000;
    const hand = r.landmarks && r.landmarks[0];
    if (!hand) return update(null, null, now);
    window.handsStats.hands++;
    const top = r.gestures && r.gestures[0] && r.gestures[0][0];
    const g = top && top.score > 0.55 ? MAP[top.categoryName] || null : null;
    update(g, hand[0].x, now);
  }, 110);
}

start();
