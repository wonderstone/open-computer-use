const { contextBridge, ipcRenderer } = require('electron');

contextBridge.exposeInMainWorld('recordFixtureClick', (label, trusted, point) => {
  ipcRenderer.send('fixture-click', label, trusted, point);
});
