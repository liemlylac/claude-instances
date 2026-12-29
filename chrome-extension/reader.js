import { extractMarkdown } from './extract.js';

export const DEFAULT_PORT = 8765;

const ERROR_KEYS = { 404: 'errServerOld', 409: 'errReadingOff', 413: 'errPageTooLong', 501: 'errHookMissing' };

/** Lỗi có câu giải thích cho người dùng, lấy theo khoá trong _locales. */
export class ReadingError extends Error {
  constructor(key, options) {
    super(chrome.i18n.getMessage(key), options);
  }
}

export async function savedPort() {
  const { port } = await chrome.storage.local.get({ port: DEFAULT_PORT });
  return port;
}

async function request(path, options) {
  const url = `http://127.0.0.1:${await savedPort()}${path}`;
  let response;
  try {
    response = await fetch(url, options);
  } catch (cause) {
    throw new ReadingError('errServerOffline', { cause });
  }
  if (!response.ok) {
    throw new ReadingError(ERROR_KEYS[response.status] ?? 'errServer', { cause: await response.text() });
  }
  return response.json();
}

export const status = () => request('/read');
export const settings = () => request('/read/settings');
export const changeSettings = (changes) => postJSON('/read/settings', changes);
export const pause = () => request('/read/pause', { method: 'POST' });
export const resume = () => request('/read/resume', { method: 'POST' });
export const stop = () => request('/read/stop', { method: 'POST' });

function postJSON(path, body) {
  return request(path, {
    method: 'POST',
    headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify(body),
  });
}

async function textOfTab(tabId, { onlySelection, frameId }) {
  try {
    const [{ result }] = await chrome.scripting.executeScript({
      target: { tabId, frameIds: [frameId] },
      func: extractMarkdown,
      args: [onlySelection],
    });
    return result;
  } catch (cause) {
    throw new ReadingError('errPageBlocked', { cause });
  }
}

export async function readTab(tabId, { onlySelection = false, frameId = 0 } = {}) {
  const text = await textOfTab(tabId, { onlySelection, frameId });
  if (!text) throw new ReadingError(onlySelection ? 'errNoSelection' : 'errNoText');
  return postJSON('/read', { text });
}
