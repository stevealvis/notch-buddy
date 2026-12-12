const { contextBridge, ipcRenderer } = require('electron');

contextBridge.exposeInMainWorld('buddy', {
  on: (channel, fn) => {
    if (['state', 'look', 'speak', 'focus-input'].includes(channel)) ipcRenderer.on(channel, (_e, data) => fn(data));
  },
  send: (channel, ...args) => {
    const ok = ['ignore-mouse', 'toggle-chat', 'expand', 'collapse', 'pet', 'poke', 'send', 'stop', 'clear', 'confirm',
      'set-enabled', 'set-setting', 'voices', 'wheel', 'quick', 'quick-menu', 'hand', 'hands-ready', 'hands-error'];
    if (ok.includes(channel)) ipcRenderer.send(channel, ...args);
  },
});
