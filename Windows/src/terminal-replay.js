'use strict';

const terminalReplay = (() => {
  const HISTORY_LIMIT = 262144;
  const SIZE_LIMIT = 512;

  function terminalHistory(cols, rows) {
    let history = '';
    let historyTruncated = false;
    const sizes = [{ offset: 0, cols, rows }];

    function trim(offset) {
      if (offset <= 0) return;
      historyTruncated = true;
      if (/[\uDC00-\uDFFF]/.test(history[offset])) offset++;
      history = Buffer.from(history.slice(offset), 'utf16le').toString('utf16le');
      while (sizes.length > 1 && sizes[1].offset <= offset) sizes.shift();
      // The first retained character still needs the size active at the cut.
      sizes[0].offset = offset;
      for (const size of sizes) size.offset -= offset;
    }

    return {
      get length() { return history.length; },
      trimTo(limit) { trim(history.length - limit); },
      append(data) {
        history += data;
        if (history.length > HISTORY_LIMIT) trim(history.length - HISTORY_LIMIT);
      },
      resize(cols, rows) {
        const previous = sizes.at(-1);
        if (previous.cols === cols && previous.rows === rows) return;
        const size = { offset: history.length, cols, rows };
        if (previous.offset === size.offset) sizes[sizes.length - 1] = size;
        else sizes.push(size);
        if (sizes.length > SIZE_LIMIT) trim(sizes[1].offset);
      },
      snapshot() {
        return { history, historyTruncated, historySizes: sizes.map(size => ({ ...size })) };
      }
    };
  }

  async function restore(terminal, { history, historySizes }, target, isCurrent) {
    const sizes = historySizes ?? [{ offset: 0, ...target }];
    for (const [index, { offset, cols, rows }] of sizes.entries()) {
      if (!isCurrent()) return;
      terminal.resize(cols, rows);
      const data = history.slice(offset, sizes[index + 1]?.offset);
      if (data) await new Promise(resolve => terminal.write(data, resolve));
    }
    if (isCurrent()) terminal.resize(target.cols, target.rows);
  }

  return { terminalHistory, restore };
})();

if (typeof module !== 'undefined') module.exports = terminalReplay;
