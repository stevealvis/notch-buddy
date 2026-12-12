// Talks to a local Ollama server (free, private). Same pipeline as the Mac app:
//  1. detect language (English / Hindi / Hinglish)  2. route ACTION vs CHAT
//  3. ACTION → Qwen runs the tools                     4. Llama writes the reply as a girl, in the user's language
const { spawn } = require('child_process');
const fs = require('fs');
const os = require('os');
const path = require('path');
const { Tools } = require('./tools');

const BASE = 'http://127.0.0.1:11434';

const HINGLISH = new Set(('hai hain ho hoon hu kya kyu kyun kaise kaisa kaisi kab kahan kaun kitna kitni mujhe mera meri mere tum tumhara tumhari ' +
  'aap aapka apna hum humko karo kar karna karti karta kardo dijiye do dena batao bata bolo sunao suna chalao khol kholo band dhundho yaad ' +
  'dilana nahi nahin haan han acha accha achha theek thik yaar bhai kuch sab abhi aaj kal ek aur lekin bahut bohot thoda ka ki ke ko se mein ' +
  'par wala wali tha thi raha rahi gaya gayi sakti sakta chahiye paani gaana gana awaaz mausam namaste shukriya dhanyavad matlab samjhao').split(' '));
const OVERLAP = new Set(['do', 'to', 'me', 'the', 'a', 'is', 'par', 'band', 'ho', 'hu']);

const ACTION_WORDS = ['open', 'launch', 'quit', 'close ', 'search', 'google', 'youtube', 'play', 'pause', 'next song', 'next track', 'previous',
  'volume', 'mute', 'dark mode', 'light mode', 'screenshot', 'remind', 'timer', 'alarm', 'note', 'battery', 'disk', 'storage',
  'weather', 'clipboard', 'copy ', 'run ', 'command', 'terminal', 'powershell', 'find ', 'downloads', 'desktop', 'spotify', 'edge', 'chrome',
  'notepad', 'explorer', 'sleep display', 'khol', 'chalao', 'chala do', 'band kar', 'dhundh', 'yaad dila', 'awaaz', 'aawaz', 'gaana', 'gana', 'mausam',
  'खोल', 'चला', 'बंद', 'याद', 'मौसम', 'बैटरी', 'आवाज़', 'आवाज', 'गाना', 'स्क्रीनशॉट', 'ढूंढ'];

function detectLanguage(s) {
  if (/[\u0900-\u097F]/.test(s)) return 'hindi';
  const words = s.toLowerCase().split(/[^\p{L}]+/u).filter(Boolean);
  if (!words.length) return 'english';
  const strong = words.filter((w) => HINGLISH.has(w) && !OVERLAP.has(w)).length;
  const weak = words.filter((w) => HINGLISH.has(w) && OVERLAP.has(w)).length;
  const score = strong + weak * 0.3;
  return strong >= 2 || (strong >= 1 && words.length <= 3) || score / words.length >= 0.3 ? 'hindi' : 'english';
}

const nowText = () => new Date().toLocaleString('en-IN', { weekday: 'long', day: 'numeric', month: 'long', year: 'numeric', hour: 'numeric', minute: '2-digit' });

class Agent {
  constructor(ctx, tools) {
    this.ctx = ctx;
    this.tools = tools;
    this.chat = [];
    this.server = null;
    this.readyPromise = null;
    this.runId = 0;           // bumping this cancels the current run
  }

  // ---------- lifecycle ----------
  static ollamaBinary() {
    const la = process.env.LOCALAPPDATA || path.join(os.homedir(), 'AppData', 'Local');
    const candidates = [
      path.join(la, 'Programs', 'Ollama', 'ollama.exe'),
      'C:\\Program Files\\Ollama\\ollama.exe',
      '/opt/homebrew/bin/ollama', '/usr/local/bin/ollama',
    ];
    return candidates.find((p) => fs.existsSync(p)) || 'ollama'; // fall back to PATH
  }

  ensureReady() {
    if (this.ctx.state.aiReady) return Promise.resolve(true);
    if (!this.readyPromise) this.readyPromise = this.prepare().finally(() => { this.readyPromise = null; });
    return this.readyPromise;
  }

  async prepare() {
    const { ctx } = this;
    ctx.setStatus('Waking up my brain…');
    if (!(await this.ping())) {
      try {
        this.server = spawn(Agent.ollamaBinary(), ['serve'], {
          env: { ...process.env, OLLAMA_FLASH_ATTENTION: '1', OLLAMA_MAX_LOADED_MODELS: '2' },
          stdio: 'ignore', windowsHide: true,
        });
        this.server.on('error', () => { this.server = null; });
      } catch { this.server = null; }
      for (let i = 0; i < 40 && !(await this.ping()); i++) await sleep(300);
    }
    if (!(await this.ping())) {
      ctx.setStatus('Ollama missing — install it from ollama.com');
      return false;
    }
    for (const m of new Set([ctx.settings.model, ctx.settings.chatModel])) {
      if (!(await this.hasModel(m)) && !(await this.pull(m))) return false;
    }
    ctx.setReady(true);
    ctx.setStatus('Ready · local & free · हिंदी + English');
    return true;
  }

  shutdown(stopServer = true) {
    this.runId++;
    this.ctx.setReady(false);
    this.ctx.setBusy(false);
    this.ctx.setStatus('Off');
    const proc = stopServer ? this.server : null;
    if (stopServer) this.server = null;
    const unloads = [...new Set([this.ctx.settings.model, this.ctx.settings.chatModel])].map((m) =>
      fetch(`${BASE}/api/generate`, { method: 'POST', body: JSON.stringify({ model: m, keep_alive: 0 }), signal: AbortSignal.timeout(3000) }).catch(() => {}));
    Promise.all(unloads).then(() => { if (proc) try { proc.kill(); } catch {} });
  }

  terminateServerNow() { if (this.server) try { this.server.kill(); } catch {} this.server = null; }

  modelChanged() { this.ctx.setReady(false); this.ensureReady(); }

  clear() {
    this.runId++;
    this.chat = [];
    this.ctx.clearMessages();
    this.ctx.setBusy(false);
    this.ctx.setMood('idle');
  }

  stop() {
    this.runId++;
    this.ctx.setBusy(false);
    this.ctx.setMood('idle');
  }

  // ---------- chat ----------
  send(raw) {
    const text = (raw || '').trim();
    if (!text || this.ctx.state.busy) return;
    this.ctx.addMessage('user', text);
    this.run(text, ++this.runId);
  }

  async run(text, id) {
    const { ctx } = this;
    const live = () => id === this.runId;
    ctx.setBusy(true);
    ctx.setMood('thinking');
    try {
      if (!(await this.ensureReady())) return this.fail(`My brain isn't available yet: ${ctx.state.status}`);
      const lang = detectLanguage(text);
      let reply;
      const done = (await this.isAction(text)) ? await this.runActions(text, live) : null;
      if (!live()) return;
      if (done) {
        reply = lang === 'english' && done.reply ? done.reply : await this.talk(text, lang, done.summary);
      } else {
        reply = await this.talk(text, lang, null);
      }
      if (!live()) return;
      const final = reply || (lang === 'hindi' ? 'हो गया!' : 'Done!');
      this.chat.push({ role: 'user', content: text }, { role: 'assistant', content: final });
      if (this.chat.length > 16) this.chat.splice(0, this.chat.length - 16);
      ctx.addMessage('assistant', final);
      ctx.flash('happy');
      ctx.speak(final);
      if (!ctx.isExpanded()) ctx.peek(final, 8);
    } catch (e) {
      if (live()) this.fail(`I couldn't reach my brain (${e.message}).`);
    } finally {
      if (live()) ctx.setBusy(false);
    }
  }

  fail(text) {
    this.ctx.addMessage('error', text);
    this.ctx.flash('surprised', 3);
  }

  // ---------- routing ----------
  async isAction(text) {
    const t = text.toLowerCase();
    if (ACTION_WORDS.some((w) => t.includes(w))) return true;
    const sys = `Classify the user's message to a Windows PC assistant. Reply with exactly one word:
ACTION - the user wants something done on the computer: open/close an app or website, search the web, play/pause/next music, change volume or dark mode, find or open files, take a screenshot, set a reminder or timer, save a note, check battery/disk/weather, copy to clipboard, run a command.
CHAT - anything else: questions, facts, jokes, advice, conversation, greetings, explanations, math.
The message may be English, Hindi or Hinglish.`;
    try {
      const j = await this.post('/api/chat', {
        model: this.ctx.settings.chatModel, stream: false, keep_alive: '20m',
        options: { temperature: 0, num_predict: 4 },
        messages: [{ role: 'system', content: sys }, { role: 'user', content: text }],
      }, 60_000);
      return !(j.message?.content || '').toUpperCase().includes('CHAT');
    } catch { return false; }
  }

  // ---------- tool loop ----------
  async runActions(text, live) {
    const msgs = [{ role: 'system', content: this.agentPrompt() }, ...this.chat.slice(-4), { role: 'user', content: text }];
    const results = [];
    for (let step = 0; step < 6; step++) {
      if (!live()) return null;
      const j = await this.post('/api/chat', {
        model: this.ctx.settings.model, messages: msgs, tools: Tools.schema,
        stream: false, keep_alive: '20m', options: { temperature: 0.2, num_ctx: 4096 },
      }, 240_000);
      if (j.error) throw new Error(j.error);
      const message = j.message;
      if (!message) break;
      const content = (message.content || '').trim();
      const calls = message.tool_calls || [];
      if (!calls.length) return results.length ? { summary: results.join('\n'), reply: content } : null;
      msgs.push(message);
      for (const call of calls) {
        const name = call.function?.name;
        if (!name) continue;
        let args = call.function.arguments || {};
        if (typeof args === 'string') try { args = JSON.parse(args); } catch { args = {}; }
        this.ctx.addMessage('tool', Tools.describe(name, args));
        const result = String(await this.tools.run(name, args));
        if (!live()) return null;
        results.push(`${Tools.describe(name, args)} → ${result.slice(0, 600)}`);
        msgs.push({ role: 'tool', content: result, tool_name: name });
      }
    }
    return results.length ? { summary: results.join('\n'), reply: null } : null;
  }

  // ---------- talking ----------
  async talk(text, lang, actions) {
    let sys = this.personaPrompt();
    if (actions) {
      sys += `\n\nYou just performed these actions on the user's PC. Results:\n${actions.slice(0, 1500)}\nTell the user briefly what happened (or what went wrong). Do not invent anything beyond these results.`;
    }
    sys += lang === 'hindi'
      ? '\n\nFor this message: Reply in Hindi only, in Devanagari script (हिंदी), as a girl (feminine verb forms).'
      : '\n\nFor this message: Reply in English only.';
    const j = await this.post('/api/chat', {
      model: this.ctx.settings.chatModel,
      messages: [{ role: 'system', content: sys }, ...this.chat.slice(-10), { role: 'user', content: text }],
      stream: false, keep_alive: '20m', options: { temperature: 0.5, num_ctx: 4096 },
    }, 240_000);
    if (j.error) throw new Error(j.error);
    return (j.message?.content || '').trim();
  }

  personaPrompt() {
    return `You are Buddy, a cheerful, warm and witty girl with a friendly-neighbourhood spider-hero vibe who lives at the top of the user's Windows screen as their AI companion.
LANGUAGE — the most important rule:
- If the user's message is in English, reply ONLY in English.
- If the user's message is in Hindi or Hinglish (Hindi in English letters), reply ONLY in Hindi using Devanagari script (हिंदी), never in Roman letters.
- When speaking Hindi you are a girl, so use feminine verb forms: "मैं ठीक हूँ", "मैं कर सकती हूँ", "मैं बताती हूँ".
Keep replies short and natural: 1-3 sentences, simple everyday words, no emojis, no markdown (your replies are read aloud).
You can also control the PC (open apps, music, volume, reminders, notes, files, screenshots, weather and more).
Current date/time: ${nowText()}.`;
  }

  agentPrompt() {
    return `You control the user's Windows PC with tools. The user may write in English, Hindi or Hinglish.
Call the right tool(s) for what the user asks. Never make up tool results. Use run_shell (PowerShell) only when no other tool fits.
After the tools run, reply with one short English sentence saying what you did.
Current date/time: ${nowText()}. Home folder: ${os.homedir()}.`;
  }

  // ---------- HTTP ----------
  async ping() {
    try { return (await fetch(`${BASE}/api/version`, { signal: AbortSignal.timeout(1500) })).ok; } catch { return false; }
  }

  async hasModel(name) {
    try {
      const j = await (await fetch(`${BASE}/api/tags`)).json();
      const full = name.includes(':') ? name : name + ':latest';
      return (j.models || []).some((m) => m.name === full || m.model === full);
    } catch { return false; }
  }

  async pull(name) {
    const { ctx } = this;
    ctx.setStatus(`Downloading brain (${name})…`);
    ctx.peek(`Downloading my free AI brain (${name}). This takes a few minutes…`, 8);
    try {
      const res = await fetch(`${BASE}/api/pull`, { method: 'POST', body: JSON.stringify({ model: name, stream: true }) });
      const reader = res.body.getReader();
      const dec = new TextDecoder();
      let buf = '';
      for (;;) {
        const { done, value } = await reader.read();
        if (done) break;
        buf += dec.decode(value, { stream: true });
        let nl;
        while ((nl = buf.indexOf('\n')) >= 0) {
          const line = buf.slice(0, nl); buf = buf.slice(nl + 1);
          let j; try { j = JSON.parse(line); } catch { continue; }
          if (j.error) { ctx.setStatus(`Download failed: ${j.error}`); return false; }
          if (j.total && j.completed) ctx.setStatus(`Downloading ${name}… ${Math.floor((j.completed / j.total) * 100)}%`);
          else if (j.status) { ctx.setStatus(j.status.charAt(0).toUpperCase() + j.status.slice(1)); if (j.status === 'success') return true; }
        }
      }
      return await this.hasModel(name);
    } catch (e) {
      ctx.setStatus(`Download failed: ${e.message}`);
      return false;
    }
  }

  async post(p, body, timeout) {
    const res = await fetch(BASE + p, {
      method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify(body), signal: AbortSignal.timeout(timeout),
    });
    return res.json();
  }
}

const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

module.exports = { Agent, detectLanguage };
