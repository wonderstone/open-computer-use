const { app, BrowserWindow, ipcMain, screen } = require('electron');
const path = require('node:path');
const readline = require('node:readline');

const windows = new Map();
let events = [];
let phase;

function reply(id, result) {
  process.stdout.write(`${JSON.stringify({ id, ...result })}\n`);
}

ipcMain.on('fixture-click', (event, label, trusted, point) => {
  for (const [side, window] of windows) {
    if (event.sender === window.webContents) {
      events.push({ side, label, trusted, point });
      break;
    }
  }
});

async function openWindow(scenario, side) {
  const { x, y, width } = screen.getPrimaryDisplay().workArea;
  const window = new BrowserWindow({
    x: x + (side === 'B' ? Math.min(516, width - 520) : 12),
    y: y + 14,
    width: 500,
    height: 400,
    frame: false,
    resizable: false,
    show: false,
    backgroundColor: '#f2f5f8',
    title: scenario === 'same_title' ? 'OCU Harness Twin' : 'OCU Harness',
    webPreferences: { preload: path.join(__dirname, 'preload.cjs'), sandbox: true },
  });
  windows.set(side, window);
  await window.loadFile(path.join(__dirname, 'fixture.html'), { query: { scenario, side, phase } });
  window.showInactive();
}

function focus(side) {
  const window = windows.get(side);
  window.show();
  app.focus({ steal: true });
  window.focus();
}

app.whenReady().then(() => {
  app.setAccessibilitySupportEnabled(true);
  const commands = readline.createInterface({ input: process.stdin });
  let next = Promise.resolve();
  commands.on('line', line => {
    next = next.then(async () => {
      const { id, command, scenario, token, side } = JSON.parse(line);
      try {
        if (command === 'start') {
          for (const window of windows.values()) window.destroy();
          windows.clear();
          events = [];
          phase = token;
          if (scenario === 'same_title') await openWindow(scenario, 'B');
          await openWindow(scenario, 'A');
          focus('A');
        } else if (command === 'focus') {
          focus(side);
        } else if (command !== 'read') {
          throw new Error(`Invalid fixture command ${command}`);
        }
        const focused = BrowserWindow.getFocusedWindow();
        const focusedSide = [...windows].find(([, window]) => window === focused)?.[0];
        reply(id, { phase, events, focusedSide });
      } catch (error) {
        reply(id, { error: error.message });
      }
    });
  });
  commands.on('close', () => app.quit());
  reply(0, { ready: true });
});

app.on('window-all-closed', () => {});
