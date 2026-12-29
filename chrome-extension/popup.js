import { changeSettings, pause, readTab, resume, savedPort, settings, status, stop } from './reader.js';

const REFRESH_MS = 700;
const SPEEDS = [1, 1.05, 1.1, 1.15, 1.2, 1.25, 1.3, 1.4, 1.5];
const FOLLOW_DEFAULT = '';
const STATE_KEYS = { idle: 'stateIdle', waiting: 'stateWaiting', loading: 'stateLoading', playing: 'statePlaying', paused: 'statePaused' };

const find = (id) => document.getElementById(id);
const buttons = [...document.querySelectorAll('button')];
let isBusy = false;
let hasSettings = false;

function show({ state, passage }) {
  find('state').textContent = chrome.i18n.getMessage(STATE_KEYS[state]);
  find('passage').textContent = passage;
  find('passage').hidden = !passage;
  find('controls').hidden = state === 'idle';
  find('pause').hidden = state === 'paused' || state === 'waiting';
  find('resume').hidden = state !== 'paused';
}

function showError(error) {
  if (error) console.error(error, error.cause);
  find('error').textContent = error?.message ?? '';
  find('error').hidden = !error;
}

const defaultLabel = (value) => chrome.i18n.getMessage('defaultChoice', [value ?? '']);
const speedLabel = (speed) => `${speed.toLocaleString()}×`;

function fill(select, fallback, choices, chosen) {
  select.replaceChildren(new Option(fallback, FOLLOW_DEFAULT), ...choices.map(([label, value]) => new Option(label, value)));
  select.value = chosen ?? FOLLOW_DEFAULT;
  select.disabled = false;
}

function showSettings({ voice, defaultVoice, speed, defaultSpeed, voices }) {
  const speeds = [...new Set([...SPEEDS, speed ?? defaultSpeed])].sort((a, b) => a - b);
  fill(find('voice'), defaultLabel(defaultVoice), voices.map(({ id, description }) => [description, id]), voice);
  fill(find('speed'), defaultLabel(speedLabel(defaultSpeed)), speeds.map((value) => [speedLabel(value), value]), speed);
  hasSettings = true;
}

async function loadSettings() {
  hasSettings = false;
  showSettings(await settings());
}

async function run(action) {
  if (isBusy) return;
  isBusy = true;
  buttons.forEach((button) => { button.disabled = true; });
  showError(null);
  try {
    await action();
    show(await status());
  } catch (error) {
    showError(error);
  } finally {
    isBusy = false;
    buttons.forEach((button) => { button.disabled = false; });
  }
}

async function refresh() {
  if (isBusy) return;
  try {
    const current = await status();
    if (!hasSettings) await loadSettings();
    if (!isBusy) show(current);
  } catch (error) {
    if (!isBusy) {
      show({ state: 'idle', passage: '' });
      showError(error);
    }
  }
}

async function readActiveTab(options) {
  const [tab] = await chrome.tabs.query({ active: true, currentWindow: true });
  await readTab(tab.id, options);
}

for (const element of document.querySelectorAll('[data-i18n]')) {
  element.textContent = chrome.i18n.getMessage(element.dataset.i18n);
}
find('read-page').addEventListener('click', () => run(() => readActiveTab()));
find('read-selection').addEventListener('click', () => run(() => readActiveTab({ onlySelection: true })));
find('pause').addEventListener('click', () => run(pause));
find('resume').addEventListener('click', () => run(resume));
find('stop').addEventListener('click', () => run(stop));
find('voice').addEventListener('change', ({ target }) => run(async () => {
  showSettings(await changeSettings({ voice: target.value || null }));
  find('voice-hint').hidden = find('controls').hidden;
}));
find('speed').addEventListener('change', ({ target }) => run(async () => {
  showSettings(await changeSettings({ speed: target.value ? Number(target.value) : null }));
}));
find('port').addEventListener('change', async ({ target }) => {
  if (!target.checkValidity()) return;
  await chrome.storage.local.set({ port: target.valueAsNumber });
  await run(loadSettings);
});

find('port').value = await savedPort();
await chrome.action.setBadgeText({ text: '' });
await refresh();
setInterval(refresh, REFRESH_MS);
