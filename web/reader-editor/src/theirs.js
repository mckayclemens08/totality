// Someone else's changes to a doc that's open here. Only what they changed is replaced, so the cursor, the
// scroll and undo stay with the person writing.

const lines = (text) => text.match(/[^\n]*\n|[^\n]+$/g) || [];

/// The edits that turn `before` into `after`, in order, line by line and then by the letters that differ.
export function patch(before, after) {
  if (before === after) return [];
  const old = lines(before), now = lines(after);
  let start = 0, oldEnd = old.length, nowEnd = now.length;
  while (start < oldEnd && start < nowEnd && old[start] === now[start]) start += 1;
  while (oldEnd > start && nowEnd > start && old[oldEnd - 1] === now[nowEnd - 1]) { oldEnd -= 1; nowEnd -= 1; }
  const n = oldEnd - start, m = nowEnd - start;
  // The longest run of lines both have. A huge rewrite is replaced as one piece instead.
  const pairs = [];
  if (n && m && n * m <= 1_000_000) {
    const width = m + 1, best = new Uint32Array((n + 1) * width);
    for (let i = n - 1; i >= 0; i -= 1)
      for (let j = m - 1; j >= 0; j -= 1)
        best[i * width + j] = old[start + i] === now[start + j]
          ? best[(i + 1) * width + j + 1] + 1
          : Math.max(best[(i + 1) * width + j], best[i * width + j + 1]);
    for (let i = 0, j = 0; i < n && j < m;) {
      if (old[start + i] === now[start + j]) { pairs.push([start + i, start + j]); i += 1; j += 1; }
      else if (best[(i + 1) * width + j] >= best[i * width + j + 1]) i += 1;
      else j += 1;
    }
  }
  pairs.push([oldEnd, nowEnd]);

  const changes = [];
  let at = 0;
  for (let i = 0; i < start; i += 1) at += old[i].length;
  let i = start, j = start;
  for (const [nextOld, nextNow] of pairs) {
    const gone = old.slice(i, nextOld).join(""), come = now.slice(j, nextNow).join("");
    if (gone !== come) {
      const most = Math.min(gone.length, come.length);
      let head = 0, tail = 0;
      while (head < most && gone[head] === come[head]) head += 1;
      while (tail < most - head && gone[gone.length - 1 - tail] === come[come.length - 1 - tail]) tail += 1;
      // Never between the halves of an emoji.
      const splits = (text, k) => k > 0 && k < text.length && /[\uDC00-\uDFFF]/.test(text[k]) && /[\uD800-\uDBFF]/.test(text[k - 1]);
      if (splits(gone, head) || splits(come, head)) head -= 1;
      if (splits(gone, gone.length - tail) || splits(come, come.length - tail)) tail -= 1;
      changes.push({ from: at + head, to: at + gone.length - tail, insert: come.slice(head, come.length - tail) });
    }
    at += gone.length + (nextOld < oldEnd ? old[nextOld].length : 0);
    i = nextOld + 1;
    j = nextNow + 1;
  }
  return changes;
}

/// `text`, keeping the blank lines someone has just added at the end to write on.
export function keepingEnd(before, text) {
  return text.trimEnd() + before.slice(before.trimEnd().length);
}
