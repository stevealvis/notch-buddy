// Spider-mask face drawn as SVG. Shared by the notch and the chat header.
(function () {
  const MOOD_COLOR = {
    idle: '#59d9ff', listening: '#59d9ff', happy: '#73ff99', thinking: '#bf8cff', sleepy: '#8c8c8c',
    surprised: '#ffb34d', love: '#ff73b3', dizzy: '#ffe659', annoyed: '#ff594d',
  };

  // Left eye: a teardrop with its sharp point at the outer top and its round body towards the nose.
  const X0 = 4, Y0 = 4, W = 14.5, H = 11;
  const pt = (u, v) => `${(X0 + u * W).toFixed(2)} ${(Y0 + v * H).toFixed(2)}`;
  const LENS = `M${pt(0, 0)} Q${pt(0.8, 0.02)} ${pt(1, 0.78)} Q${pt(1.02, 1.04)} ${pt(0.55, 1)} Q${pt(0.12, 0.85)} ${pt(0, 0)} Z`;
  const CX = X0 + W / 2, CY = Y0 + H / 2;

  function lens(squash = 1, tilt = 0) {
    return `<g transform="rotate(${tilt} ${CX} ${CY}) translate(${CX} ${CY}) scale(1 ${squash}) translate(${-CX} ${-CY})">
      <path d="${LENS}" fill="#fff" stroke="#000" stroke-width="1.9" stroke-linejoin="round"/></g>`;
  }

  function eye(mood, blink) {
    switch (mood) {
      case 'love':
        return `<path transform="translate(${CX - 5.5} ${CY - 5}) scale(${blink ? 0.4 : 0.46})"
          d="M12 21s-7.5-4.6-10-9.3C.3 8.4 2 4.5 5.7 4.1 8 3.9 9.6 5 12 7.4c2.4-2.4 4-3.5 6.3-3.3 3.7.4 5.4 4.3 3.7 7.6C19.5 16.4 12 21 12 21z"
          fill="#ffd9e6" stroke="#000" stroke-width="2.4"/>`;
      case 'dizzy':
        return `<g class="spin" style="transform-origin:${CX}px ${CY}px"><path d="M${CX - 4} ${CY - 4}L${CX + 4} ${CY + 4}M${CX + 4} ${CY - 4}L${CX - 4} ${CY + 4}"
          stroke="#000" stroke-width="4" stroke-linecap="round"/><path d="M${CX - 4} ${CY - 4}L${CX + 4} ${CY + 4}M${CX + 4} ${CY - 4}L${CX - 4} ${CY + 4}"
          stroke="#fff" stroke-width="2" stroke-linecap="round"/></g>`;
      case 'happy': {
        const d = `M${CX - 5.5} ${CY + 2.5} Q${CX} ${CY - 6} ${CX + 5.5} ${CY + 2.5}`;
        return `<path d="${d}" stroke="#000" stroke-width="5.4" fill="none" stroke-linecap="round"/>
                <path d="${d}" stroke="#fff" stroke-width="3" fill="none" stroke-linecap="round"/>`;
      }
      case 'annoyed': return lens(0.45, 12);
      case 'sleepy': return lens(0.18);
      case 'surprised': return lens(blink ? 0.15 : 1.2, -6);
      default: return lens(blink ? 0.12 : 1);
    }
  }

  /** Returns the SVG markup for the face. look = {x,y} in -1..1. */
  function faceSVG(mood, look, blink) {
    let dx = 0, dy = 0;
    if (mood === 'sleepy') dy = 1.5;
    else if (mood !== 'dizzy' && mood !== 'annoyed' && mood !== 'thinking') { dx = look.x * 2.6; dy = look.y * 1.6; }
    const glow = mood === 'idle' ? 'drop-shadow(0 0 1px rgba(0,0,0,.5))' : `drop-shadow(0 0 2.5px ${MOOD_COLOR[mood] || '#fff'})`;
    const e = eye(mood, blink);
    const z = mood === 'sleepy' ? `<text x="36" y="7" font-size="8" font-weight="900" fill="#fff" stroke="#000" stroke-width=".6" font-family="Segoe UI, sans-serif">z</text>` : '';
    return `<svg viewBox="0 0 40 20" width="100%" height="100%" style="overflow:visible;filter:${glow}">
      <g class="${mood === 'thinking' ? 'wander' : ''}" style="transform:translate(${dx}px,${dy}px);transition:transform .12s ease-out">
        ${e}<g transform="translate(40 0) scale(-1 1)">${e}</g>
      </g>${z}</svg>`;
  }

  /** Black web lines radiating from the top centre of a w×h box. */
  function webSVG(w, h, opacity = 0.55, spokes = 13, rings = 5) {
    const cx = w / 2, cy = -6, R = Math.hypot(w / 2, h) + 8;
    const angles = [...Array(spokes)].map((_, i) => Math.PI * (0.03 + (0.94 * i) / (spokes - 1)));
    const P = (a, r) => `${(cx + Math.cos(a) * r).toFixed(1)} ${(cy + Math.sin(a) * r).toFixed(1)}`;
    let d = angles.map((a) => `M${cx} ${cy}L${P(a, R)}`).join('');
    for (let k = 1; k <= rings; k++) {
      const r = (R * k * 0.95) / rings;
      for (let i = 0; i < angles.length - 1; i++) {
        const am = (angles[i] + angles[i + 1]) / 2;
        d += `M${P(angles[i], r)}Q${P(am, r * 0.86)} ${P(angles[i + 1], r)}`;
      }
    }
    return `<svg width="${w}" height="${h}" viewBox="0 0 ${w} ${h}"><path d="${d}" fill="none" stroke="rgba(0,0,0,${opacity})" stroke-width="0.8"/></svg>`;
  }

  /** Small black spider (body, head and eight legs). */
  function spiderSVG(color = '#000') {
    let legs = '';
    for (const s of [-1, 1]) {
      [0.3, 0.42, 0.55, 0.66].forEach((dy, i) => {
        const knee = [50 + s * 28, (dy - (i < 2 ? 0.14 : -0.04)) * 100];
        const foot = [50 + s * 48, (i < 2 ? dy - 0.3 : dy + 0.28) * 100];
        legs += `M50 ${dy * 100}L${knee[0]} ${knee[1]}L${foot[0]} ${foot[1]}`;
      });
    }
    return `<svg viewBox="0 0 100 100" width="100%" height="100%"><path d="${legs}" stroke="${color}" stroke-width="7" fill="none" stroke-linecap="round" stroke-linejoin="round"/>
      <ellipse cx="50" cy="29" rx="12" ry="11" fill="${color}"/><ellipse cx="50" cy="61" rx="15" ry="23" fill="${color}"/></svg>`;
  }

  /** Mounts a live face into an element; returns an updater. */
  function mountFace(el) {
    let mood = 'idle', look = { x: 0, y: 0 }, blink = false;
    const draw = () => { el.innerHTML = faceSVG(mood, look, blink); };
    (function scheduleBlink() {
      setTimeout(() => {
        blink = true; draw();
        setTimeout(() => {
          blink = false; draw();
          if (Math.random() < 0.25) setTimeout(() => { blink = true; draw(); setTimeout(() => { blink = false; draw(); }, 110); }, 180);
          scheduleBlink();
        }, 130);
      }, 2200 + Math.random() * 3300);
    })();
    draw();
    return {
      setMood(m) { if (m !== mood) { mood = m; draw(); } },
      setLook(l) { if (Math.abs(l.x - look.x) > 0.02 || Math.abs(l.y - look.y) > 0.02) { look = l; draw(); } },
    };
  }

  window.Face = { mountFace, webSVG, spiderSVG, MOOD_COLOR };
})();
