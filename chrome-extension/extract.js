// Chạy trong trang web qua chrome.scripting, nên hàm phải tự chứa mọi thứ nó dùng.
// Trả về Markdown vì reader.py áp dụng quy tắc đọc (bảng, code, tiêu đề) trên Markdown.
export function extractMarkdown(onlySelection) {
  const SKIPPED = [
    'script, style, noscript, template, iframe, object, svg, math, canvas, video, audio, pre',
    'nav, aside, footer, form, button, select, textarea, dialog, [aria-hidden="true"]',
    '[role="navigation"], [role="complementary"], [role="banner"], [role="contentinfo"], [role="search"]',
    '[role="dialog"], [role="toolbar"], [role="menu"], .mw-editsection, sup.reference',
  ].join(', ');
  const MIN_PARAGRAPH = 40;
  const MIN_ARTICLE = 400;
  const MOSTLY_LINKS = 0.8;

  const collapse = (text) => text.replace(/\s+/g, ' ').trim();

  function selectedRange() {
    const selection = getSelection();
    return selection.rangeCount && !selection.isCollapsed ? selection.getRangeAt(0) : null;
  }

  function isVisible(element) {
    const style = getComputedStyle(element);
    if (style.display === 'none' || style.visibility === 'hidden') return false;
    const isForScreenReaders = style.position === 'absolute' && style.overflow === 'hidden' && element.offsetWidth <= 1;
    return !isForScreenReaders;
  }

  function isLinkList(element) {
    if (!element.matches('ul, ol')) return false;
    const links = [...element.querySelectorAll('a')];
    const linked = links.reduce((length, link) => length + collapse(link.textContent).length, 0);
    return links.length >= 3 && linked > collapse(element.textContent).length * MOSTLY_LINKS;
  }

  function paragraphLength(element) {
    return [...element.querySelectorAll('p')]
      .filter((paragraph) => !paragraph.parentElement.closest(SKIPPED))
      .map((paragraph) => collapse(paragraph.textContent).length)
      .filter((length) => length >= MIN_PARAGRAPH)
      .reduce((total, length) => total + length, 0);
  }

  function densestBlock() {
    const scores = new Map();
    for (const paragraph of document.querySelectorAll('p')) {
      const length = collapse(paragraph.textContent).length;
      if (length < MIN_PARAGRAPH || paragraph.closest(SKIPPED) || !isVisible(paragraph)) continue;
      const parent = paragraph.parentElement;
      scores.set(parent, (scores.get(parent) ?? 0) + length);
      const grandparent = parent.parentElement;
      if (grandparent) scores.set(grandparent, (scores.get(grandparent) ?? 0) + length / 2);
    }
    const [best] = [...scores].sort((a, b) => b[1] - a[1]);
    return best && best[1] >= MIN_ARTICLE ? best[0] : null;
  }

  function mainContent() {
    const articles = [...document.querySelectorAll('[itemprop="articleBody"], article')]
      .map((element) => ({ element, length: paragraphLength(element) }))
      .sort((a, b) => b.length - a.length);
    const total = articles.reduce((sum, article) => sum + article.length, 0);
    const [longest] = articles;
    // Trang danh sách có nhiều <article> ngắn ngang nhau thì đọc cả phần chính.
    if (longest && longest.length >= MIN_ARTICLE && longest.length > total / 3) return longest.element;
    return document.querySelector('main, [role="main"]') ?? densestBlock() ?? document.body;
  }

  function toMarkdown(root, { range = null, skipsLinkLists = false } = {}) {
    const blocks = [];
    let line = '';
    let prefix = '';

    function flush() {
      const text = collapse(line);
      if (text) {
        blocks.push(prefix + text);
        prefix = '';
      }
      line = '';
    }

    function selectedText(node) {
      const start = range && node === range.startContainer ? range.startOffset : 0;
      const end = range && node === range.endContainer ? range.endOffset : node.length;
      return node.data.slice(start, end);
    }

    function walkChildren(element) {
      for (const child of element.childNodes) walk(child);
    }

    function cellText(cell) {
      return toMarkdown(cell, { range }).replace(/^(?:#+|-) /gm, '').replace(/\n+/g, ', ');
    }

    function walkTable(table) {
      const rows = [...table.rows].filter((row) => (!range || range.intersectsNode(row)) && isVisible(row));
      const width = Math.max(0, ...rows.map((row) => row.cells.length));
      const isLayout = width < 2 || table.querySelector('table') || table.matches('[role="presentation"], [role="none"]');
      if (isLayout) return walkChildren(table);
      if (table.caption) walk(table.caption);
      flush();
      const isHeader = (row) => [...row.cells].every((cell) => cell.tagName === 'TH');
      const texts = (row) => [...row.cells].flatMap((cell) => [cellText(cell), ...Array(cell.colSpan - 1).fill('')]);
      const headerRow = [...table.rows].find((row) => row.cells.length > 1);
      const header = headerRow && isHeader(headerRow) ? texts(headerRow) : [];
      const body = rows.filter((row) => row !== headerRow || !header.length).map(texts);
      const columns = Math.max(header.length, ...body.map((row) => row.length));
      const asLine = (cells) => `| ${Array.from({ length: columns }, (_, index) => cells[index] ?? '').join(' | ')} |`;
      blocks.push([asLine(header), `|${' --- |'.repeat(columns)}`, ...body.map(asLine)].join('\n'));
    }

    function walk(node) {
      if (range && !range.intersectsNode(node)) return;
      if (node.nodeType === Node.TEXT_NODE) {
        line += selectedText(node).replace(/`/g, '').replace(/\s*\|\s*/g, ', ');
        return;
      }
      if (node.nodeType !== Node.ELEMENT_NODE || node.matches(SKIPPED) || !isVisible(node)) return;
      if (skipsLinkLists && isLinkList(node)) return;
      if (node.tagName === 'BR') return flush();
      if (node.tagName === 'TABLE') return walkTable(node);
      if (node.tagName === 'CODE' && !range) {
        const code = collapse(node.textContent).replace(/[`|]/g, '');
        if (code) line += `\`${code}\``;
        return;
      }
      const isInline = /^(inline|contents)/.test(getComputedStyle(node).display);
      if (isInline) {
        walkChildren(node);
        if (getComputedStyle(node).display !== 'inline') line += ' ';
        return;
      }
      flush();
      if (/^H[1-6]$/.test(node.tagName)) prefix = '# ';
      if (node.tagName === 'LI') prefix = '- ';
      walkChildren(node);
      flush();
      prefix = '';
    }

    walkChildren(root);
    flush();
    return blocks.join('\n\n');
  }

  if (onlySelection) {
    const range = selectedRange();
    if (!range) return '';
    const container = range.commonAncestorContainer;
    return toMarkdown(container.nodeType === Node.ELEMENT_NODE ? container : container.parentElement, { range });
  }

  const root = mainContent();
  const content = toMarkdown(root, { skipsLinkLists: true }) || toMarkdown(root);
  const title = collapse(document.querySelector('h1')?.textContent || document.title);
  const hasTitle = !content || content.split('\n').some((text) => text === `# ${title}`);
  return hasTitle ? content : `# ${title}\n\n${content}`;
}
