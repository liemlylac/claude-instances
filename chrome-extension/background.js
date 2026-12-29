import { readTab, stop } from './reader.js';

const READ_PAGE = 'read-page';
const READ_SELECTION = 'read-selection';
const STOP = 'stop';

chrome.runtime.onInstalled.addListener(() => {
  chrome.contextMenus.create({ id: READ_SELECTION, title: chrome.i18n.getMessage('readSelection'), contexts: ['selection'] });
  chrome.contextMenus.create({ id: READ_PAGE, title: chrome.i18n.getMessage('readPage'), contexts: ['page'] });
});

/** Menu chuột phải và phím tắt không có chỗ hiện lỗi, nên báo trên biểu tượng của extension. */
async function reportingErrors(action) {
  let message = '';
  try {
    await action();
  } catch (error) {
    console.error(error, error.cause);
    message = error.message;
  }
  await chrome.action.setBadgeText({ text: message ? '!' : '' });
  await chrome.action.setTitle({ title: message || chrome.i18n.getMessage('name') });
}

chrome.contextMenus.onClicked.addListener(({ menuItemId, frameId }, tab) => {
  const options = menuItemId === READ_SELECTION ? { onlySelection: true, frameId } : {};
  reportingErrors(() => readTab(tab.id, options));
});

chrome.commands.onCommand.addListener((command, tab) => {
  if (command === READ_PAGE) reportingErrors(() => readTab(tab.id));
  if (command === STOP) reportingErrors(stop);
});
