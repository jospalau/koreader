/*
 * Kindle Wrapped story cards: nine 1080 x 1920 canvases (Instagram story size),
 * laid out on a 360 x 640 grid (every grid unit is S = 3 canvas px).
 * The e-ink screens are calm and minimal; these are the loud version, made to be
 * shared: each card is a poster in one mood of the owner's brand palette
 * (charcoal, gray, Hot Pink, Card Pink), with pixel stars and hard shadows.
 * Real covers are drawn in color; a typographic cover only appears for a book
 * that has no cover image at all.
 * No dependencies, no network: the page hands in the data and loaded images.
 */
(function (global) {
  'use strict';

  // Two formats share one width: stories (9:16) and feed posts (4:5). H is set per draw.
  var FORMATS = { story: 1920, post: 1350 };
  var W = 1080, H = 1920, S = 3;
  // Brand palette (owner's style guide): charcoal, gray and pink. Hot Pink is the
  // accent; Card Pink + Ink are the typographic covers.
  var BG = '#1E1E1E', PAPER = '#FFF6FA', MUTED = '#B4B4B4', PINK = '#FF5CAD';
  var CARD = '#FAC0DA', INK = '#111111';
  var PAD_X = 28 * S, PAD_Y = 30 * S;
  var SERIF = '"Literata", Georgia, serif';
  var DISPLAY = '"Literata Display", "Literata", Georgia, serif';
  var SANS = '"Inter", "Helvetica Neue", Arial, sans-serif';
  var MONTHS = ['January', 'February', 'March', 'April', 'May', 'June', 'July', 'August',
    'September', 'October', 'November', 'December'];

  // ---------------------------------------------------------------- helpers
  function setFont(ctx, family, size, weight, style) {
    ctx.font = (style || 'normal') + ' ' + (weight || 400) + ' ' + Math.round(size) + 'px ' + family;
  }

  // Letter-spaced text; uses ctx.letterSpacing where the browser has it.
  function spaced(ctx, text, x, y, em, align) {
    var px = parseFloat(ctx.font.match(/(\d+(?:\.\d+)?)px/)[1]) * (em || 0);
    var width = measure(ctx, text, em);
    var start = align === 'right' ? x - width : align === 'center' ? x - width / 2 : x;
    var saved = ctx.textAlign;
    ctx.textAlign = 'left';
    if (!px) {
      ctx.fillText(text, start, y);
    } else if ('letterSpacing' in ctx) {
      var old = ctx.letterSpacing;
      ctx.letterSpacing = px + 'px';
      ctx.fillText(text, start, y);
      // Chromium reports "" for the default and ignores "" on assignment, so restore to 0px.
      ctx.letterSpacing = old || '0px';
    } else {
      var cx = start;
      for (var i = 0; i < text.length; i++) {
        ctx.fillText(text[i], cx, y);
        cx += ctx.measureText(text[i]).width + px;
      }
    }
    ctx.textAlign = saved;
    return width;
  }

  function measure(ctx, text, em) {
    var px = parseFloat(ctx.font.match(/(\d+(?:\.\d+)?)px/)[1]) * (em || 0);
    return ctx.measureText(text).width + Math.max(0, text.length - 1) * px;
  }

  // Greedy word wrap; the last allowed line gets an ellipsis if text remains.
  function wrap(ctx, text, maxW, maxLines, em) {
    var words = String(text || '').split(/\s+/).filter(Boolean);
    var lines = [], line = '';
    for (var i = 0; i < words.length; i++) {
      var test = line ? line + ' ' + words[i] : words[i];
      if (measure(ctx, test, em) <= maxW || !line) {
        line = test;
      } else {
        lines.push(line);
        line = words[i];
      }
    }
    if (line) lines.push(line);
    if (maxLines && lines.length > maxLines) {
      // Fill the last line with as many characters as fit ("The Brothers Kar…", not "The…").
      var last = lines.slice(maxLines - 1).join(' ');
      lines = lines.slice(0, maxLines - 1);
      while (last.length > 1 && measure(ctx, last + '…', em) > maxW) last = last.slice(0, -1);
      lines.push(last.replace(/[\s,.:;–-]+$/, '') + '…');
    }
    return lines;
  }

  // Shrinks a font size until `text` fits in maxW.
  function fit(ctx, text, family, size, weight, style, maxW, em, min) {
    for (;;) {
      setFont(ctx, family, size, weight, style);
      if (measure(ctx, text, em) <= maxW || size <= (min || 20)) return size;
      size *= 0.94;
    }
  }

  function hm(seconds) {
    var m = Math.floor((seconds || 0) / 60), h = Math.floor(m / 60);
    if (h === 0) return (m % 60) + 'm';
    return h + 'h ' + String(m % 60).padStart(2, '0') + 'm';
  }
  function wholeHours(s) { return Math.floor((s || 0) / 3600 + 0.5); }
  function hourLabel(h) {
    if (h === null || h === undefined) return '–';
    var t = h % 12 === 0 ? 12 : h % 12;
    return t + ' ' + (h < 12 ? 'AM' : 'PM');
  }
  function plural(n, one, many) { return n + ' ' + (n === 1 ? one : (many || one + 's')); }
  function dateLong(s) {
    if (!s) return '';
    var p = s.split('-');
    return MONTHS[+p[1] - 1] + ' ' + (+p[2]);
  }
  function rect(ctx, x, y, w, h, color) { ctx.fillStyle = color; ctx.fillRect(x, y, w, h); }
  function arr(v) { return Array.isArray(v) ? v : []; }

  // Cover: the real image cropped to fill (object-fit: cover), else the typographic cover.
  function cover(ctx, book, img, x, y, w, h) {
    if (img && img.naturalWidth) {
      var s = Math.max(w / img.naturalWidth, h / img.naturalHeight);
      var sw = w / s, sh = h / s;
      var sx = (img.naturalWidth - sw) / 2, sy = (img.naturalHeight - sh) / 2;
      ctx.drawImage(img, sx, sy, sw, sh, x, y, w, h);
      return;
    }
    typoCover(ctx, book || {}, x, y, w, h);
  }

  // The typographic cover, same design as the e-ink one (ui/widgets/cover.lua):
  // a Card Pink sheet in a double frame, author in spaced caps, the title in italic,
  // and a dinkus (rule, diamond, rule) in ink. Medium sizes keep the
  // title; small ones show the title's first letter.
  function diamond(ctx, cx, cy, r, color) {
    ctx.fillStyle = color;
    ctx.beginPath();
    ctx.moveTo(cx, cy - r); ctx.lineTo(cx + r, cy); ctx.lineTo(cx, cy + r); ctx.lineTo(cx - r, cy);
    ctx.closePath(); ctx.fill();
  }
  function dinkus(ctx, cx, cy, width, r, line) {
    var arm = (width - 2 * r) / 2 - r;
    if (arm > 2) {
      rect(ctx, cx - 2 * r - arm, cy - line / 2, arm, line, 'rgba(17,17,17,0.55)');
      rect(ctx, cx + 2 * r, cy - line / 2, arm, line, 'rgba(17,17,17,0.55)');
    }
    diamond(ctx, cx, cy, r, INK);
  }
  function initial(title) {
    var t = String(title || '').trim();
    var m = t.match(/^(?:the|an?)\s+(.+)/i);
    var ch = Array.from(m ? m[1] : t)[0] || '?';
    return ch.toUpperCase();
  }
  // Largest size (from `size` down) where the title fits in maxLines lines of maxW.
  function fitTitle(ctx, title, size, maxW, maxLines, min) {
    for (;;) {
      setFont(ctx, DISPLAY, size, 800, 'italic');
      var all = wrap(ctx, title, maxW, 99);
      var widest = all.reduce(function (m, l) { return Math.max(m, ctx.measureText(l).width); }, 0);
      if ((all.length <= maxLines && widest <= maxW) || size * 0.92 < min) return size;
      size *= 0.92;
    }
  }
  function typoCover(ctx, book, x, y, w, h) {
    rect(ctx, x, y, w, h, CARD);
    var title = String(book.title || '') || 'Untitled';
    ctx.textAlign = 'left';
    if (w < 150) {
      // Small: the first letter, a diamond near the bottom.
      setFont(ctx, DISPLAY, w * 0.62, 800, 'italic');
      var letter = initial(title);
      ctx.fillStyle = INK;
      ctx.fillText(letter, x + (w - ctx.measureText(letter).width) / 2, y + h * 0.58);
      diamond(ctx, x + w / 2, y + h * 0.82, Math.max(2, w * 0.06), INK);
      return;
    }
    var k = w / 210, inset = 12 * k, line = Math.max(2, 2 * k);
    ctx.strokeStyle = INK;
    ctx.lineWidth = line;
    ctx.strokeRect(x + inset + line / 2, y + inset + line / 2, w - 2 * inset - line, h - 2 * inset - line);
    var gap = inset + line + Math.max(3, 4 * k);
    ctx.lineWidth = Math.max(1, k);
    ctx.strokeStyle = 'rgba(17,17,17,0.5)';
    ctx.strokeRect(x + gap, y + gap, w - 2 * gap, h - 2 * gap);
    var ix = x + gap, iw = w - 2 * gap, ih = h - 2 * gap, iy = y + gap, textW = iw - 24 * k;
    var large = w >= 260;
    if (large && book.author) {
      setFont(ctx, SANS, Math.max(12, 10 * k), 700);
      ctx.fillStyle = 'rgba(17,17,17,0.75)';
      var a = wrap(ctx, String(book.author).toUpperCase(), textW, 1, 0.22)[0] || '';
      spaced(ctx, a, x + w / 2, iy + 20 * k + 10 * k, 0.22, 'center');
    }
    var size = fitTitle(ctx, title, (large ? 30 : 36) * k, textW, 4, 12);
    var lines = wrap(ctx, title, textW, 4);
    var lh = size * 1.12, r = Math.max(4, 5 * k), space = 16 * k;
    var block = lines.length * lh + space + 2 * r;
    var ty = iy + (ih - block) / 2;
    ctx.fillStyle = INK;
    ctx.textAlign = 'center';
    lines.forEach(function (l, i) { ctx.fillText(l, x + w / 2, ty + size * 0.9 + i * lh); });
    ctx.textAlign = 'left';
    dinkus(ctx, x + w / 2, ty + lines.length * lh + space + r, iw * 0.5, r, Math.max(1.5, k));
  }

  // Same rules as core/layout.lua cover_wall (unit-tested there).
  function coverWall(n, area, unit) {
    var res = { cols: 0, rows: 0, w: 0, h: 0, cells: [] };
    if (n <= 0) return res;
    var gapMock = n <= 24 ? 10 : n <= 60 ? 5 : n <= 200 ? 3 : 2;
    var g = Math.max(1, Math.round(gapMock * unit)), maxW = 120 * unit;
    var bestC = 1, bestW = -1;
    for (var c = 1; c <= n; c++) {
      var r = Math.ceil(n / c);
      var w = Math.min((area.w - (c - 1) * g) / c, ((area.h - (r - 1) * g) / r) * 2 / 3, maxW);
      if (w > bestW + 1e-9 || (Math.abs(w - bestW) <= 1e-9 && c > bestC)) { bestC = c; bestW = w; }
    }
    var cols = bestC, rows = Math.ceil(n / cols);
    var cw = Math.max(1, Math.floor(bestW)), ch = Math.floor(cw * 1.5);
    var x0 = area.x + Math.floor((area.w - (cols * cw + (cols - 1) * g)) / 2);
    var y0 = area.y + Math.floor((area.h - (rows * ch + (rows - 1) * g)) / 2);
    for (var i = 0; i < n; i++) {
      res.cells.push({ x: x0 + (i % cols) * (cw + g), y: y0 + Math.floor(i / cols) * (ch + g), w: cw, h: ch });
    }
    res.cols = cols; res.rows = rows; res.w = cw; res.h = ch;
    return res;
  }

  // ------------------------------------------------------------- the look
  // Each card is a poster in one colour "mood" from the brand palette, and
  // neighbouring cards never share one. Motifs from the owner's style guide:
  // hard offset shadows with no blur, pixel stars (her reel covers), plus
  // sunbursts, halftone dots and oversized type. Layout is on a 360 x 640 grid.
  var GRAY = MUTED;
  var MOODS = {
    hot:   { bg: PINK,  fg: INK,   accent: PAPER, soft: 'rgba(17,17,17,0.66)', shadow: INK,  rule: 'rgba(17,17,17,0.85)' },
    night: { bg: BG,    fg: PAPER, accent: PINK,  soft: GRAY,                  shadow: PINK, rule: 'rgba(255,246,250,0.3)' },
    blush: { bg: CARD,  fg: INK,   accent: PINK,  soft: 'rgba(17,17,17,0.66)', shadow: INK,  rule: 'rgba(17,17,17,0.85)' },
    paper: { bg: PAPER, fg: INK,   accent: PINK,  soft: 'rgba(17,17,17,0.6)',  shadow: PINK, rule: 'rgba(17,17,17,0.85)' },
  };
  var TAU = Math.PI * 2;

  // A 4-point pixel sparkle: white fill, ink outline, optional pink outer edge.
  var STAR = ['....#....', '....#....', '...###...', '..#####..', '#########',
              '..#####..', '...###...', '....#....', '....#....'];
  function pixelStar(ctx, cx, cy, px, fill, line, edge) {
    var n = STAR.length, x0 = cx - n * px / 2, y0 = cy - n * px / 2;
    function layer(grow, color) {
      ctx.fillStyle = color;
      for (var r = 0; r < n; r++) for (var c = 0; c < n; c++) {
        if (STAR[r][c] === '#') ctx.fillRect(x0 + (c - grow) * px, y0 + (r - grow) * px, (1 + 2 * grow) * px, (1 + 2 * grow) * px);
      }
    }
    if (edge) layer(2, edge);
    layer(1, line || INK);
    layer(0, fill || PAPER);
  }

  // Dots that grow toward one corner (corner: 'tl' | 'tr' | 'bl' | 'br').
  function halftone(ctx, x, y, w, h, gap, color, corner) {
    ctx.fillStyle = color;
    for (var yy = y + gap / 2; yy < y + h; yy += gap) {
      for (var xx = x + gap / 2; xx < x + w; xx += gap) {
        var fx = (xx - x) / w, fy = (yy - y) / h;
        if (corner === 'tl' || corner === 'bl') fx = 1 - fx;
        if (corner === 'tl' || corner === 'tr') fy = 1 - fy;
        var r = gap * 0.46 * Math.max(0, (fx + fy) / 2 * 1.4 - 0.4);
        if (r > 0.8) { ctx.beginPath(); ctx.arc(xx, yy, r, 0, TAU); ctx.fill(); }
      }
    }
  }

  function sunburst(ctx, cx, cy, r, rays, color, turn) {
    ctx.fillStyle = color;
    for (var i = 0; i < rays; i++) {
      var a0 = i / rays * TAU + (turn || 0), a1 = a0 + Math.PI / rays;
      ctx.beginPath();
      ctx.moveTo(cx, cy);
      ctx.lineTo(cx + r * Math.cos(a0), cy + r * Math.sin(a0));
      ctx.lineTo(cx + r * Math.cos(a1), cy + r * Math.sin(a1));
      ctx.closePath();
      ctx.fill();
    }
  }

  function ring(ctx, cx, cy, r, width, color) {
    ctx.strokeStyle = color;
    ctx.lineWidth = width;
    ctx.beginPath(); ctx.arc(cx, cy, r, 0, TAU); ctx.stroke();
  }

  // A box with an ink border and a hard offset shadow (the style guide's windows).
  function ticket(ctx, x, y, w, h, fill, line, shadow) {
    var lw = 2 * S, o = 4 * S;
    if (shadow) rect(ctx, x + o, y + o, w, h, shadow);
    rect(ctx, x, y, w, h, line);
    rect(ctx, x + lw, y + lw, w - 2 * lw, h - 2 * lw, fill);
  }

  // Text drawn twice: a shadow copy offset down-right, then the text.
  function shadowText(ctx, text, x, y, em, align, color, shadow, off) {
    ctx.fillStyle = shadow;
    spaced(ctx, text, x + off, y + off, em, align);
    ctx.fillStyle = color;
    return spaced(ctx, text, x, y, em, align);
  }

  // A cover with an ink border, an optional hard shadow, rotated about its centre.
  function bookCover(ctx, book, image, x, y, w, h, o) {
    o = o || {};
    var lw = o.border === undefined ? Math.max(2, 1.5 * S) : o.border;
    ctx.save();
    ctx.translate(x + w / 2, y + h / 2);
    if (o.angle) ctx.rotate(o.angle * Math.PI / 180);
    if (o.shadow) {
      var sh = o.offset || 5 * S;
      rect(ctx, -w / 2 - lw + sh, -h / 2 - lw + sh, w + 2 * lw, h + 2 * lw, o.shadow);
    }
    if (lw) rect(ctx, -w / 2 - lw, -h / 2 - lw, w + 2 * lw, h + 2 * lw, o.line || INK);
    cover(ctx, book, image, -w / 2, -h / 2, w, h);
    ctx.restore();
  }

  // -------------------------------------------------------------- the frame
  // Stories: Instagram covers roughly the top 200 px and the bottom 160 px with its
  // own buttons, so content stays between 64 and 548 grid units. Posts have no
  // overlay: content between 34 units and 46 units from the bottom.
  function frame(ctx, data, mood) {
    var m = MOODS[mood];
    var G = H / S, post = H < 1600;
    rect(ctx, 0, 0, W, H, m.bg);
    ctx.textBaseline = 'alphabetic';
    ctx.textAlign = 'left';
    var b = data.branding || {};
    var base = (post ? G - 18 : 580) * S;
    setFont(ctx, SANS, 15 * S, 700);
    ctx.fillStyle = m.fg;
    ctx.fillText(b.instagram ? '@' + b.instagram : 'Kindle Wrapped', PAD_X, base);
    setFont(ctx, SANS, 10 * S, 700);
    ctx.fillStyle = m.soft;
    spaced(ctx, 'KINDLE WRAPPED · ' + (data.year || ''), W - PAD_X, base - 1 * S, 0.2, 'right');
    var top = (post ? 34 : 64) * S, bottom = (post ? G - 46 : 548) * S;
    return { top: top, bottom: bottom, m: m, compact: bottom - top < 420 * S };
  }

  // CSS justify-content: space-between for blocks of known height.
  function stack(area, heights) {
    var used = heights.reduce(function (a, b) { return a + b; }, 0);
    var gap = heights.length > 1 ? (area.bottom - area.top - used) / (heights.length - 1) : 0;
    // Overlapping blocks are a layout bug; say so instead of drawing text on text.
    if (used > area.bottom - area.top && global.console) console.warn('card content overflows by ' + Math.round(used - (area.bottom - area.top)) + 'px');
    if (heights.length === 1) return [area.top + (area.bottom - area.top - used) / 2];
    var tops = [], y = area.top;
    for (var i = 0; i < heights.length; i++) { tops.push(Math.round(y)); y += heights[i] + gap; }
    return tops;
  }

  function lead(ctx, text, x, y, color, align) {
    setFont(ctx, SERIF, 22 * S, 400);
    ctx.fillStyle = color;
    ctx.textAlign = align || 'left';
    ctx.fillText(text, x, y + 22 * S);
    ctx.textAlign = 'left';
  }

  // A huge number, shrunk to fit maxW. Returns its drawn size.
  function hugeNumber(ctx, value, x, y, size, maxW, color, shadow, off) {
    size = fit(ctx, String(value), DISPLAY, size, 900, 'normal', maxW, -0.05, 50 * S);
    shadowText(ctx, String(value), x - size * 0.02, y + size * 0.8, -0.05, 'left', color, shadow, off || 6 * S);
    return size;
  }

  function hoursValue(seconds) {
    var hours = wholeHours(seconds), mins = Math.floor((seconds || 0) / 60);
    if (hours > 0) return { n: hours, unit: hours === 1 ? 'hour' : 'hours' };
    return { n: mins, unit: mins === 1 ? 'minute' : 'minutes' };
  }

  // ---------------------------------------------------------------- cards
  var CARDS = [];

  // 0. Cover slide, like the Kindle's intro screen: a welcome, the year, a shelf.
  // It opens the set, so a story or carousel does not start with a bare number.
  var SPINES = [[20, 64, 0], [16, 47, 1], [23, 79, 2], [17, 56, 3], [15, 70, 0], [21, 51, 2],
    [19, 75, 1], [16, 60, 0], [23, 44, 3], [17, 80, 1], [20, 55, 2], [15, 67, 0], [19, 48, 3]];
  CARDS.push({ name: 'intro', label: 'Intro', draw: function (ctx, d) {
    var area = frame(ctx, d, 'night'), m = area.m;
    halftone(ctx, 0, 0, 170 * S, 150 * S, 9 * S, 'rgba(255,92,173,0.35)', 'tl');
    ring(ctx, W - 14 * S, area.top + 60 * S, 78 * S, 10 * S, PINK);
    var year = String(d.year || '');
    var maxW = W - 2 * PAD_X - 10 * S;
    setFont(ctx, SERIF, 18 * S, 400);
    var body = wrap(ctx, 'Every page I turned this year, counted on my own Kindle.', W - 2 * PAD_X, 2);
    var shelfH = (area.compact ? 96 : 190) * S;   // stories have room for taller spines
    var fixed = 32 * S + 56 * S + body.length * 26 * S + shelfH + 24 * S;
    var size = Math.min(fit(ctx, year, DISPLAY, 230 * S, 900, 'normal', maxW, -0.05, 60 * S),
      (area.bottom - area.top - fixed) / 0.86);
    var heroH = 32 * S + size * 0.86 + 56 * S + body.length * 26 * S;
    var tops = stack(area, [heroH, shelfH]);
    lead(ctx, 'Welcome to my year in books', PAD_X, tops[0], PAPER);
    hugeNumber(ctx, year, PAD_X, tops[0] + 32 * S, size, maxW, PAPER, PINK, 7 * S);
    setFont(ctx, DISPLAY, 46 * S, 800, 'italic');
    ctx.fillStyle = PINK;
    var wy = tops[0] + 32 * S + size * 0.86 + 44 * S;
    ctx.fillText('Wrapped.', PAD_X, wy);
    pixelStar(ctx, PAD_X + ctx.measureText('Wrapped.').width + 26 * S, wy - 16 * S, 2.6 * S, PAPER, INK, PINK);
    setFont(ctx, SERIF, 18 * S, 400);
    ctx.fillStyle = GRAY;
    body.forEach(function (l, i) { ctx.fillText(l, PAD_X, wy + 34 * S + i * 26 * S); });

    // The shelf: thirteen spines in the brand tones, a star over the tallest.
    var tones = [PAPER, CARD, GRAY, PINK], gap = 4 * S;
    var total = SPINES.reduce(function (t, s) { return t + s[0] * S + gap; }, 0);
    var k = Math.min(1, (W - 2 * PAD_X - 10 * S) / total);
    var scaleH = (shelfH - 30 * S) / (80 * S);
    var base = tops[1] + shelfH - 8 * S, x = PAD_X + 5 * S, tallest = 0, tx = 0;
    SPINES.forEach(function (s) {
      var w = s[0] * S * k, h = s[1] * S * scaleH;
      rect(ctx, x, base - h, w, h, tones[s[2]]);
      rect(ctx, x, base - h + 7 * S, w, 1.5 * S, 'rgba(17,17,17,0.55)');
      rect(ctx, x, base - h + 11 * S, w, 1.5 * S, 'rgba(17,17,17,0.55)');
      if (h > tallest) { tallest = h; tx = x + w / 2; }
      x += w + gap * k;
    });
    rect(ctx, PAD_X, base, W - 2 * PAD_X, 6 * S, PAPER);
    pixelStar(ctx, tx, base - tallest - 20 * S, 2.2 * S, PAPER, INK, PINK);
  } });

  // 1. Summary: hot pink poster, the hours as one giant number.
  CARDS.push({ name: 'summary', label: 'Your year', draw: function (ctx, d, img) {
    var area = frame(ctx, d, 'hot'), m = area.m;
    ring(ctx, W - 18 * S, 190 * S, 108 * S, 12 * S, PAPER);
    halftone(ctx, 0, 0, 170 * S, 150 * S, 9 * S, 'rgba(17,17,17,0.16)', 'tl');
    var top = arr(d.top_books)[0];
    var hv = hoursValue(d.totals && d.totals.seconds);
    var widthSize = fit(ctx, String(hv.n), DISPLAY, 230 * S, 900, 'normal', W - 2 * PAD_X - 10 * S, -0.05, 60 * S);
    var tickH = 86 * S, mostH = top ? 98 * S : 0;
    var room = function () { return (area.bottom - area.top - tickH - mostH - 86 * S - 20 * S) / 0.86; };
    // Short (post) cards drop the most-read row rather than shrink the big number.
    if (top && room() < 150 * S) { top = null; mostH = 0; }
    var size = Math.min(230 * S, widthSize, room());
    var heroH = 32 * S + size * 0.86 + 54 * S;
    var tops = stack(area, top ? [heroH, tickH, mostH] : [heroH, tickH]);
    lead(ctx, 'This year I read for', PAD_X, tops[0], m.fg);
    hugeNumber(ctx, hv.n, PAD_X, tops[0] + 32 * S, size, W - 2 * PAD_X - 10 * S, INK, PAPER, 7 * S);
    setFont(ctx, DISPLAY, 46 * S, 800, 'italic');
    ctx.fillStyle = INK;
    var uy = tops[0] + 32 * S + size * 0.86 + 44 * S;
    ctx.fillText(hv.unit + '.', PAD_X, uy);
    var uw = ctx.measureText(hv.unit + '.').width;
    pixelStar(ctx, PAD_X + uw + 26 * S, uy - 16 * S, 2.6 * S, PAPER, INK);
    var cells = [
      [String((d.totals && d.totals.books_finished) || 0), (d.totals && d.totals.books_finished) === 1 ? 'book finished' : 'books finished'],
      [String((d.streak && d.streak.days) || 0), 'day streak'],
      [hourLabel(d.peak_hour), 'peak hour'],
    ];
    var gap = 12 * S, tw = (W - 2 * PAD_X - 2 * gap - 4 * S) / 3;
    cells.forEach(function (c, i) {
      var x = PAD_X + i * (tw + gap), y = tops[1];
      ticket(ctx, x, y, tw, tickH - 4 * S, PAPER, INK, INK);
      fit(ctx, c[0], DISPLAY, 34 * S, 900, 'normal', tw - 20 * S, -0.02, 14 * S);
      ctx.fillStyle = INK;
      spaced(ctx, c[0], x + 12 * S, y + 46 * S, -0.02);
      fit(ctx, c[1], SANS, 11 * S, 700, 'normal', tw - 22 * S, 0, 8 * S);
      ctx.fillStyle = 'rgba(17,17,17,0.7)';
      ctx.fillText(c[1], x + 12 * S, y + 66 * S);
    });
    if (top) {
      var y = tops[2];
      bookCover(ctx, top, img(top), PAD_X + 4 * S, y + 2 * S, 50 * S, 74 * S, { angle: -5, shadow: PAPER, offset: 4 * S });
      var tx = PAD_X + 74 * S, tw2 = W - PAD_X - tx;
      setFont(ctx, SANS, 11 * S, 700);
      ctx.fillStyle = 'rgba(17,17,17,0.7)';
      spaced(ctx, 'MOST READ', tx, y + 18 * S, 0.18);
      setFont(ctx, SERIF, 22 * S, 800);
      var tl = wrap(ctx, top.title, tw2, 2);
      ctx.fillStyle = INK;
      tl.forEach(function (l, i) { ctx.fillText(l, tx, y + 44 * S + i * 25 * S); });
      setFont(ctx, SERIF, 15 * S, 400, 'italic');
      ctx.fillStyle = 'rgba(17,17,17,0.7)';
      ctx.fillText(wrap(ctx, top.author || '', tw2, 1)[0] || '', tx, y + 44 * S + tl.length * 25 * S);
    }
  } });

  // 2. Hours by month: a bookshelf, one spine per month.
  CARDS.push({ name: 'hours', label: 'Hours', draw: function (ctx, d) {
    var area = frame(ctx, d, 'night'), m = area.m;
    halftone(ctx, W - 170 * S, 0, 170 * S, 160 * S, 9 * S, 'rgba(255,92,173,0.35)', 'tr');
    var monthly = arr(d.monthly_seconds);
    var hv = hoursValue(d.totals && d.totals.seconds);
    var heroH = 32 * S + 96 * S;
    var capH = 50 * S, shelfH = Math.min(250 * S, area.bottom - area.top - heroH - capH - 16 * S);
    var tops = stack(area, [heroH, shelfH, capH]);
    lead(ctx, 'My reading year', PAD_X, tops[0], m.fg);
    var size = hugeNumber(ctx, hv.n, PAD_X, tops[0] + 32 * S, 110 * S, 200 * S, PINK, 'rgba(255,246,250,0.18)', 5 * S);
    setFont(ctx, DISPLAY, size, 900);
    var nw = measure(ctx, String(hv.n), -0.05);
    setFont(ctx, DISPLAY, 40 * S, 800, 'italic');
    ctx.fillStyle = PAPER;
    ctx.fillText(hv.unit + '.', PAD_X + nw + 12 * S, tops[0] + 32 * S + size * 0.8);

    var max = Math.max.apply(null, monthly.concat([0])), topI = max > 0 ? monthly.indexOf(max) : -1;
    var gap = 4 * S, sw = (W - 2 * PAD_X - 11 * gap) / 12;
    var base = tops[1] + shelfH - 30 * S, tall = shelfH - 64 * S;
    var tones = [PAPER, CARD, GRAY];
    for (var i = 0; i < 12; i++) {
      var v = monthly[i] || 0, x = PAD_X + i * (sw + gap);
      if (v <= 0) {
        ctx.strokeStyle = 'rgba(255,246,250,0.3)';
        ctx.lineWidth = 1.5 * S;
        ctx.strokeRect(x + 0.75 * S, base - 16 * S, sw - 1.5 * S, 16 * S);
        continue;
      }
      var h = Math.max(22 * S, Math.round(v / max * tall));
      var color = i === topI ? PINK : tones[i % 3];
      // Spines lean a little, like a real shelf: every fourth book tilts.
      rect(ctx, x, base - h, sw, h, color);
      rect(ctx, x, base - h + 7 * S, sw, 1.5 * S, 'rgba(17,17,17,0.55)');
      rect(ctx, x, base - h + 11 * S, sw, 1.5 * S, 'rgba(17,17,17,0.55)');
      if (h >= 52 * S) {
        ctx.save();
        ctx.translate(x + sw / 2 + 4 * S, base - 8 * S);
        ctx.rotate(-Math.PI / 2);
        setFont(ctx, SANS, 11 * S, 700);
        ctx.fillStyle = INK;
        spaced(ctx, MONTHS[i].slice(0, 3).toUpperCase(), 0, 0, 0.12);
        ctx.restore();
      }
      if (i === topI) pixelStar(ctx, x + sw / 2, base - h - 22 * S, 2.2 * S, PAPER, INK, PINK);
    }
    rect(ctx, PAD_X - 8 * S, base, W - 2 * PAD_X + 16 * S, 6 * S, PAPER);
    rect(ctx, PAD_X + 10 * S, base + 6 * S, 6 * S, 12 * S, PAPER);
    rect(ctx, W - PAD_X - 16 * S, base + 6 * S, 6 * S, 12 * S, PAPER);
    setFont(ctx, SANS, 11 * S, 700);
    ctx.fillStyle = GRAY;
    ctx.textAlign = 'center';
    for (var k = 0; k < 12; k++) ctx.fillText(MONTHS[k][0], PAD_X + k * (sw + gap) + sw / 2, base + 30 * S);
    ctx.textAlign = 'left';
    setFont(ctx, SERIF, 18 * S, 400);
    ctx.fillStyle = PAPER;
    if (topI >= 0) {
      var secs = monthly[topI];
      var amount = secs >= 3600 ? plural(wholeHours(secs), 'hour') : plural(Math.floor(secs / 60), 'minute');
      wrap(ctx, MONTHS[topI] + ' was my biggest month: ' + amount + '.', W - 2 * PAD_X, 2)
        .forEach(function (l, j) { ctx.fillText(l, PAD_X, tops[2] + 20 * S + j * 26 * S); });
    }
  } });

  // 3. Top book: the cover in a spotlight of pink rays.
  CARDS.push({ name: 'top-book', label: 'Top book', draw: function (ctx, d, img) {
    var area = frame(ctx, d, 'blush'), m = area.m;
    var b = arr(d.top_books)[0];
    if (!b) return empty(ctx, area, 'My most-read book', 'Still choosing my first book of the year.');
    setFont(ctx, DISPLAY, 36 * S, 900);
    var titleLines = wrap(ctx, b.title, W - 2 * PAD_X, 2, -0.02);
    var stripH = area.compact ? 64 * S : 74 * S;
    var textH = titleLines.length * 38 * S + 30 * S;
    var ch = Math.min(280 * S, area.bottom - area.top - 40 * S - textH - stripH - 30 * S);
    var cw = Math.round(ch * 0.68);
    var tops = stack(area, [40 * S + ch + 16 * S + textH, stripH]);
    var cy = tops[0] + 40 * S + ch / 2;
    sunburst(ctx, W / 2, cy, 900 * S, 18, 'rgba(255,92,173,0.42)', 0.05);
    ring(ctx, W / 2, cy, ch * 0.72, 2 * S, 'rgba(17,17,17,0.25)');
    lead(ctx, 'My most-read book', W / 2, tops[0], INK, 'center');
    var x = (W - cw) / 2, y = tops[0] + 40 * S;
    bookCover(ctx, b, img(b), x, y, cw, ch, { angle: -3, shadow: INK, offset: 8 * S, border: 2 * S });
    // The "No. 1" badge and two pixel stars, like the owner's reel covers.
    ctx.save();
    ctx.translate(x - 6 * S, y + 18 * S);
    ctx.rotate(-12 * Math.PI / 180);
    ctx.fillStyle = INK;
    ctx.beginPath(); ctx.arc(0, 0, 30 * S, 0, TAU); ctx.fill();
    ring(ctx, 0, 0, 25 * S, 1.5 * S, PINK);
    setFont(ctx, DISPLAY, 21 * S, 900, 'italic');
    ctx.fillStyle = PAPER;
    ctx.textAlign = 'center';
    ctx.fillText('No.1', 0, 7 * S);
    ctx.restore();
    ctx.textAlign = 'left';
    pixelStar(ctx, x + cw + 4 * S, y + 4 * S, 3.2 * S, PAPER, INK, PINK);
    pixelStar(ctx, x - 2 * S, y + ch - 30 * S, 2.2 * S, PAPER, INK, PINK);
    var ty = y + ch + 16 * S;
    setFont(ctx, DISPLAY, 36 * S, 900);
    ctx.fillStyle = INK;
    titleLines.forEach(function (l, i) { spaced(ctx, l, W / 2, ty + 32 * S + i * 38 * S, -0.02, 'center'); });
    setFont(ctx, SERIF, 17 * S, 400, 'italic');
    ctx.fillStyle = 'rgba(17,17,17,0.72)';
    ctx.textAlign = 'center';
    ctx.fillText(wrap(ctx, b.author || '', W - 2 * PAD_X, 1)[0] || '', W / 2, ty + titleLines.length * 38 * S + 24 * S);
    ctx.textAlign = 'left';
    // Stats strip in ink.
    var sy = tops[1];
    rect(ctx, PAD_X, sy, W - 2 * PAD_X, stripH, INK);
    var cells = [[hm(b.seconds), 'time spent'], [String(b.pages || 0), 'pages'],
      [String(b.days || 1), b.days === 1 ? 'day' : 'days']];
    var cwid = (W - 2 * PAD_X) / 3;
    cells.forEach(function (c, i) {
      var cx = PAD_X + i * cwid + cwid / 2;
      fit(ctx, c[0], DISPLAY, 28 * S, 900, 'normal', cwid - 16 * S, 0, 14 * S);
      ctx.fillStyle = PAPER;
      ctx.textAlign = 'center';
      ctx.fillText(c[0], cx, sy + stripH / 2 + 1 * S);
      setFont(ctx, SANS, 10 * S, 700);
      ctx.fillStyle = PINK;
      spaced(ctx, c[1].toUpperCase(), cx, sy + stripH / 2 + 21 * S, 0.16, 'center');
      ctx.textAlign = 'left';
      if (i) rect(ctx, PAD_X + i * cwid, sy + 16 * S, 1.5 * S, stripH - 32 * S, 'rgba(255,246,250,0.25)');
    });
  } });

  // 4. Streak: the year as twelve pixel calendars.
  CARDS.push({ name: 'streak', label: 'Streak', draw: function (ctx, d) {
    var area = frame(ctx, d, 'paper'), m = area.m;
    var st = d.streak || { days: 0 };
    var cell = area.compact ? 6.4 * S : 8 * S, cg = 1.2 * S, blockW = 7 * cell + 6 * cg;
    var rowH = 14 * S + 6 * (cell + cg), calH = 3 * rowH + 2 * 10 * S;
    var footH = 26 * S;
    var num = Math.min(140 * S, (area.bottom - area.top - calH - footH - 76 * S) / 0.92);
    var heroH = 60 * S + num * 0.92;
    var tops = stack(area, [heroH, calH, footH]);
    lead(ctx, 'My longest streak', PAD_X, tops[0], INK);
    var size = hugeNumber(ctx, st.days || 0, PAD_X, tops[0] + 32 * S, num, 190 * S, INK, PINK, 6 * S);
    setFont(ctx, DISPLAY, size, 900);
    var nx = PAD_X + measure(ctx, String(st.days || 0), -0.05) + 16 * S;
    var us = Math.min(34 * S, size * 0.42);
    setFont(ctx, DISPLAY, us, 800, 'italic');
    ctx.fillStyle = INK;
    var base = tops[0] + 32 * S + size * 0.8;
    ctx.fillText(st.days === 1 ? 'day' : 'days', nx, base - us * 1.18);
    ctx.fillText('in a row.', nx, base);
    setFont(ctx, SERIF, 16 * S, 400);
    ctx.fillStyle = m.soft;
    var short = function (s) { var p = String(s || '').split('-'); return MONTHS[+p[1] - 1].slice(0, 3) + ' ' + (+p[2]); };
    var line = st.days >= 2 ? short(st.start) + ' to ' + short(st['end']) + ', every single day.' :
      st.days === 1 ? 'Every streak starts with one day.' : 'My first streak is still ahead.';
    ctx.fillText(wrap(ctx, line, W - 2 * PAD_X, 1)[0] || '', PAD_X, tops[0] + heroH - 4 * S);
    calendars(ctx, d, PAD_X, tops[1], cell, cg, blockW, rowH);
    setFont(ctx, SANS, 13 * S, 700);
    ctx.fillStyle = INK;
    var dr = (d.totals && d.totals.days_read) || 0, big = d.biggest_day;
    ctx.fillText(dr + ' of ' + (d.days_in_year || 365) + ' days with a book', PAD_X, tops[2] + 18 * S);
    if (big) {
      ctx.textAlign = 'right';
      ctx.fillStyle = m.soft;
      ctx.fillText('best day ' + hm(big.seconds), W - PAD_X, tops[2] + 18 * S);
      ctx.textAlign = 'left';
    }
  } });

  // Twelve month blocks, 4 x 3. Streak days pink, read days ink by amount.
  function calendars(ctx, d, x0, y0, cell, cg, blockW, rowH) {
    var year = d.year;
    var read = {}, secs = [];
    arr(d.heatmap).forEach(function (r) { read[r.date] = r.seconds; secs.push(r.seconds); });
    secs.sort(function (a, b) { return a - b; });
    var inStreak = {};
    if (d.streak && d.streak.start) {
      var s = Date.parse(d.streak.start + 'T00:00:00Z');
      for (var k = 0; k < d.streak.days; k++) inStreak[new Date(s + k * 864e5).toISOString().slice(0, 10)] = true;
    }
    var alphas = [0.07, 0.35, 0.55, 0.78, 1];
    var colGap = (W - 2 * PAD_X - 4 * blockW) / 3;
    for (var mo = 0; mo < 12; mo++) {
      var bx = x0 + (mo % 4) * (blockW + colGap), by = y0 + Math.floor(mo / 4) * (rowH + 10 * S);
      setFont(ctx, SANS, 10 * S, 700);
      ctx.fillStyle = 'rgba(17,17,17,0.6)';
      spaced(ctx, MONTHS[mo].slice(0, 3).toUpperCase(), bx, by + 9 * S, 0.14);
      var first = new Date(Date.UTC(year, mo, 1)), offset = first.getUTCDay();
      var days = new Date(Date.UTC(year, mo + 1, 0)).getUTCDate();
      for (var dd = 0; dd < days; dd++) {
        var date = new Date(first.getTime() + dd * 864e5).toISOString().slice(0, 10);
        var slot = offset + dd, cx = bx + (slot % 7) * (cell + cg), cy = by + 14 * S + Math.floor(slot / 7) * (cell + cg);
        var v = read[date], lvl = 0;
        if (v !== undefined) {
          var lo = 0, hi = secs.length;     // upper bound, as core/layout.lua heat_levels
          while (lo < hi) { var mid = (lo + hi) >> 1; if (secs[mid] <= v) lo = mid + 1; else hi = mid; }
          lvl = Math.max(1, Math.ceil(lo * 4 / secs.length));
        }
        if (inStreak[date]) { rect(ctx, cx, cy, cell, cell, PINK); continue; }
        ctx.globalAlpha = alphas[lvl];
        rect(ctx, cx, cy, cell, cell, INK);
        ctx.globalAlpha = 1;
      }
    }
  }

  // 5. Archetype + a 24-hour clock of when I read.
  CARDS.push({ name: 'rhythm', label: 'Rhythm', draw: function (ctx, d) {
    var area = frame(ctx, d, 'night'), m = area.m;
    var a = d.archetype || {};
    var name = a.name || 'Reader';
    var maxW = W - 2 * PAD_X - 6 * S;
    // Largest size where the name fits on at most two lines, without an ellipsis.
    var size = area.compact ? 60 * S : 76 * S, nameLines;
    for (;;) {
      setFont(ctx, DISPLAY, size, 900, 'italic');
      nameLines = wrap(ctx, name, maxW, 99, -0.03);
      var widest = nameLines.reduce(function (w, l) { return Math.max(w, measure(ctx, l, -0.03)); }, 0);
      if ((nameLines.length <= 2 && widest <= maxW) || size < 30 * S) break;
      size *= 0.94;
    }
    if (nameLines.length > 2) nameLines = wrap(ctx, name, maxW, 2, -0.03);
    setFont(ctx, SERIF, 18 * S, 400);
    var detail = String(a.detail || '').replace(/(\d) ([AP]M)/g, '$1 $2');
    var body = wrap(ctx, detail, W - 2 * PAD_X, area.compact && nameLines.length > 1 ? 2 : 3);
    var runner = area.compact ? null : a.runner_up;   // posts: no room for the runner-up line
    var heroH = 34 * S + nameLines.length * size * 0.95 + 12 * S + body.length * 26 * S + (runner ? 28 * S : 0);
    var R = Math.max(52 * S, Math.min(98 * S, (area.bottom - area.top - heroH - 46 * S) / 2)), clockH = 2 * R + 36 * S;
    var tops = stack(area, [heroH, clockH]);
    lead(ctx, a.key === 'getting_started' ? 'So far, I am' : 'Turns out I am a', PAD_X, tops[0], m.fg);
    var y = tops[0] + 34 * S;
    setFont(ctx, DISPLAY, size, 900, 'italic');
    nameLines.forEach(function (l, i) {
      var by = y + size * 0.8 + i * size * 0.95;
      ctx.strokeStyle = PAPER;
      ctx.lineWidth = Math.max(1.5, size * 0.016);
      ctx.lineJoin = 'round';
      ctx.strokeText(l, PAD_X + size * 0.065, by + size * 0.065);
      ctx.fillStyle = PINK;
      ctx.fillText(l, PAD_X, by);
    });
    y += nameLines.length * size * 0.95 + 12 * S;
    setFont(ctx, SERIF, 18 * S, 400);
    ctx.fillStyle = PAPER;
    body.forEach(function (l, j) { ctx.fillText(l, PAD_X, y + 18 * S + j * 26 * S); });
    y += body.length * 26 * S;
    if (runner) {
      setFont(ctx, SERIF, 15 * S, 400, 'italic');
      ctx.fillStyle = GRAY;
      ctx.fillText('Also a bit of a ' + a.runner_up + '.', PAD_X, y + 22 * S);
    }
    clock(ctx, d, W / 2, tops[1] + clockH / 2, R);
  } });

  function clock(ctx, d, cx, cy, R) {
    var hourly = arr(d.hourly_seconds), max = Math.max.apply(null, hourly.concat([0]));
    var r0 = Math.max(34 * S, R * 0.41);
    halftone(ctx, cx - R - 30 * S, cy - R - 10 * S, 2 * R + 60 * S, 2 * R + 20 * S, 9 * S, 'rgba(255,246,250,0.07)', 'br');
    ring(ctx, cx, cy, r0 - 8 * S, 1.5 * S, 'rgba(255,246,250,0.35)');
    ring(ctx, cx, cy, R + 4 * S, 1 * S, 'rgba(255,246,250,0.2)');
    ctx.lineCap = 'butt';
    for (var h = 0; h < 24; h++) {
      var ang = h / 24 * TAU - Math.PI / 2, v = hourly[h] || 0;
      var len = max > 0 && v > 0 ? Math.max(5 * S, v / max * (R - r0)) : 0;
      var c = Math.cos(ang), s = Math.sin(ang);
      if (!len) {
        ctx.fillStyle = 'rgba(255,246,250,0.3)';
        ctx.beginPath(); ctx.arc(cx + c * (r0 + 3 * S), cy + s * (r0 + 3 * S), 1.5 * S, 0, TAU); ctx.fill();
        continue;
      }
      ctx.strokeStyle = h === d.peak_hour ? PINK : PAPER;
      ctx.lineWidth = 7 * S;
      ctx.beginPath();
      ctx.moveTo(cx + c * r0, cy + s * r0);
      ctx.lineTo(cx + c * (r0 + len), cy + s * (r0 + len));
      ctx.stroke();
    }
    setFont(ctx, SANS, 10 * S, 700);
    ctx.fillStyle = GRAY;
    ctx.textAlign = 'center';
    ctx.fillText('MIDNIGHT', cx, cy - R - 12 * S);
    ctx.fillText('NOON', cx, cy + R + 20 * S);
    ctx.textAlign = 'left';
    ctx.fillText('6 AM', cx + R + 10 * S, cy + 4 * S);
    ctx.textAlign = 'right';
    ctx.fillText('6 PM', cx - R - 10 * S, cy + 4 * S);
    ctx.textAlign = 'center';
    if (d.peak_hour !== null && d.peak_hour !== undefined) {
      setFont(ctx, SANS, 8 * S, 700);
      ctx.fillStyle = PINK;
      spaced(ctx, 'PEAK', cx, cy - 8 * S, 0.2, 'center');
      setFont(ctx, DISPLAY, 19 * S, 900);
      ctx.fillStyle = PAPER;
      ctx.fillText(hourLabel(d.peak_hour), cx, cy + 14 * S);
    }
    ctx.textAlign = 'left';
  }

  // 6. Top 5: hot pink list with outlined numerals.
  CARDS.push({ name: 'top-5', label: 'Top 5', draw: function (ctx, d, img) {
    var area = frame(ctx, d, 'hot'), m = area.m;
    halftone(ctx, W - 190 * S, 0, 190 * S, 150 * S, 9 * S, 'rgba(17,17,17,0.16)', 'tr');
    var books = arr(d.top_books).slice(0, 5);
    if (!books.length) return empty(ctx, area, 'My top 5', 'My favourite books of the year will line up here.');
    // Rows share the space left under the heading (max 110); roomy rows let titles take 2 lines.
    var rule = 2 * S, headH = area.compact ? 46 * S : 58 * S, headGap = area.compact ? 14 * S : 22 * S;
    var avail = area.bottom - area.top - headH - headGap - (books.length - 1) * rule;
    var rowH = Math.min(110 * S, Math.floor(avail / books.length));
    var titleMax = rowH >= 100 * S ? 2 : 1;
    var listH = books.length * rowH + (books.length - 1) * rule;
    var top = stack(area, [headH + headGap + listH])[0];
    setFont(ctx, DISPLAY, headH, 900);
    var head = books.length === 1 ? 'My top book' : 'My top ' + books.length;
    var hw = shadowText(ctx, head, PAD_X, top + headH * 0.83, -0.03, 'left', INK, PAPER, 4 * S);
    pixelStar(ctx, PAD_X + hw + 24 * S, top + headH * 0.35, 2.4 * S, PAPER, INK);
    var y = top + headH + headGap, max = Math.max(1, books[0].seconds || 1);
    books.forEach(function (b, i) {
      setFont(ctx, DISPLAY, Math.min(50 * S, rowH * 0.8), 900);
      ctx.strokeStyle = INK;
      ctx.lineWidth = 1.6 * S;
      ctx.lineJoin = 'round';
      ctx.strokeText(String(i + 1), PAD_X, y + rowH / 2 + Math.min(18 * S, rowH * 0.29));
      var cw = Math.min(48 * S, (rowH - 20 * S) * 0.68), ch = cw / 0.68;
      var cx = PAD_X + 40 * S;
      bookCover(ctx, b, img(b), cx, y + (rowH - ch) / 2 - 2 * S, cw, ch, { shadow: INK, offset: 3 * S, angle: i % 2 ? 2 : -2 });
      setFont(ctx, SANS, 15 * S, 700);
      var time = hm(b.seconds), timeW = ctx.measureText(time).width;
      var tx = cx + cw + 16 * S, tw = W - PAD_X - timeW - 14 * S - tx;
      setFont(ctx, SERIF, 19 * S, 800);
      var title = wrap(ctx, b.title, tw, titleMax);
      var blockH = title.length * 23 * S + 22 * S + 12 * S;
      var ty = y + (rowH - blockH) / 2 + 17 * S;
      ctx.fillStyle = INK;
      title.forEach(function (l, k) { ctx.fillText(l, tx, ty + k * 23 * S); });
      ty += (title.length - 1) * 23 * S;
      setFont(ctx, SERIF, 14 * S, 400, 'italic');
      ctx.fillStyle = 'rgba(17,17,17,0.7)';
      ctx.fillText(wrap(ctx, b.author || '', tw, 1)[0] || '', tx, ty + 22 * S);
      rect(ctx, tx, ty + 32 * S, Math.max(4 * S, (b.seconds || 0) / max * Math.min(tw, 180 * S)), 6 * S, i === 0 ? PAPER : INK);
      setFont(ctx, SANS, 15 * S, 700);
      ctx.fillStyle = INK;
      ctx.textAlign = 'right';
      ctx.fillText(time, W - PAD_X, y + rowH / 2 + 6 * S);
      ctx.textAlign = 'left';
      y += rowH;
      if (i < books.length - 1) { rect(ctx, PAD_X, y, W - 2 * PAD_X, rule, 'rgba(17,17,17,0.35)'); y += rule; }
    });
  } });

  // 7. Top authors: a type poster, names shrinking by rank.
  CARDS.push({ name: 'authors', label: 'Authors', draw: function (ctx, d) {
    var area = frame(ctx, d, 'paper'), m = area.m;
    var authors = arr(d.top_authors).slice(0, 5);
    if (!authors.length) return empty(ctx, area, 'My top authors', 'The writers I spend the most time with will show up here.');
    var sizes = [60, 44, 36, 31, 27];
    var timed = function (a) { return (a.seconds || 0) >= 60; };   // D22: finished, no time
    var maxW = W - 2 * PAD_X;
    var rows = authors.map(function (a, i) {
      var s = fit(ctx, a.name || '', DISPLAY, sizes[i] * S, 900, i === 0 ? 'normal' : 'italic', maxW - 6 * S, -0.02, 18 * S);
      return { a: a, size: s, h: 14 * S + s * 0.92 + (area.compact ? 8 : 22) * S };
    });
    var leadH = 40 * S, gap = area.compact ? 8 * S : 12 * S;
    var listH = rows.reduce(function (t, r) { return t + r.h; }, 0) + (rows.length - 1) * gap;
    var top = stack(area, [leadH + listH])[0];
    lead(ctx, authors.length === 1 ? 'My top author' : 'My top authors', PAD_X, top, INK);
    // Monogram sticker for the top author.
    var hero = authors[0];
    var initials = String(hero.name || '?').split(/[\s.]+/).filter(Boolean);
    initials = (initials[0] || '?')[0] + (initials.length > 1 ? initials[initials.length - 1][0] : '');
    var mr = 28 * S, mx = W - PAD_X - mr - 4 * S, my = top + 8 * S;
    ctx.fillStyle = INK;
    ctx.beginPath(); ctx.arc(mx + 4 * S, my + 4 * S, mr, 0, TAU); ctx.fill();
    ctx.fillStyle = PINK;
    ctx.beginPath(); ctx.arc(mx, my, mr, 0, TAU); ctx.fill();
    ring(ctx, mx, my, mr, 2 * S, INK);
    setFont(ctx, DISPLAY, 22 * S, 900);
    ctx.fillStyle = INK;
    ctx.textAlign = 'center';
    ctx.fillText(initials.toUpperCase(), mx, my + 8 * S);
    ctx.textAlign = 'left';
    pixelStar(ctx, mx + mr * 0.8, my - mr * 0.8, 1.8 * S, PAPER, INK, PINK);
    var y = top + leadH;
    rows.forEach(function (r, i) {
      setFont(ctx, SANS, 11 * S, 700);
      ctx.fillStyle = PINK;
      spaced(ctx, String(i + 1).padStart(2, '0'), PAD_X, y + 10 * S, 0.18);
      setFont(ctx, DISPLAY, r.size, 900, i === 0 ? 'normal' : 'italic');
      var nameY = y + 14 * S + r.size * 0.8;
      var lim = maxW - 6 * S;
      var name = wrap(ctx, r.a.name || '', lim, 1, -0.02)[0] || '';
      if (i === 0) shadowText(ctx, name, PAD_X, nameY, -0.02, 'left', INK, PINK, 4 * S);
      else { ctx.fillStyle = INK; spaced(ctx, name, PAD_X, nameY, -0.02); }
      setFont(ctx, SANS, 12 * S, 500);
      ctx.fillStyle = m.soft;
      var books = plural(r.a.books || 0, 'book');
      var stat = timed(r.a) ? hm(r.a.seconds) + '  ·  ' + books : books + ' finished';
      if (area.compact) {
        ctx.textAlign = 'right';
        ctx.fillText(stat, W - PAD_X - (i === 0 ? 70 * S : 0), y + 10 * S);
        ctx.textAlign = 'left';
      } else {
        ctx.fillText(stat, PAD_X, y + 14 * S + r.size * 0.92 + 16 * S);
      }
      y += r.h + gap;
    });
  } });

  // 8. Library: every finished book, as a pinned-up collage when there are few.
  CARDS.push({ name: 'library', label: 'Library', draw: function (ctx, d, img) {
    var area = frame(ctx, d, 'night'), m = area.m;
    var books = arr(d.library);
    sunburst(ctx, W / 2, H * 0.62, 900 * S, 20, 'rgba(255,246,250,0.035)', 0);
    lead(ctx, 'Every book I finished', PAD_X, area.top, PAPER);
    var size = hugeNumber(ctx, books.length, PAD_X, area.top + 32 * S, area.compact ? 84 * S : 120 * S, 170 * S, PINK, 'rgba(255,246,250,0.18)', 5 * S);
    setFont(ctx, DISPLAY, size, 900);
    var nx = PAD_X + measure(ctx, String(books.length), -0.05) + 14 * S;
    var base = area.top + 32 * S + size * 0.8;
    setFont(ctx, DISPLAY, 34 * S, 800, 'italic');
    ctx.fillStyle = PAPER;
    var us = Math.min(34 * S, size * 0.36);
    setFont(ctx, DISPLAY, us, 800, 'italic');
    ctx.fillText(books.length === 1 ? 'book' : 'books', nx, base - us * 1.08);
    ctx.fillText('finished.', nx, base);
    var wallTop = area.top + 32 * S + size * 0.86 + 26 * S;
    if (!books.length) {
      setFont(ctx, SERIF, 20 * S, 400, 'italic');
      ctx.fillStyle = GRAY;
      ctx.fillText('The year is not over yet.', PAD_X, (wallTop + area.bottom) / 2);
      return;
    }
    var few = books.length <= 16;
    var inset = few ? 10 * S : 0;
    var wall = coverWall(books.length, { x: PAD_X + inset, y: wallTop + inset, w: W - 2 * PAD_X - 2 * inset, h: area.bottom - wallTop - 2 * inset }, S * 0.95);
    var tilt = [-4, 3, -2, 5, -3, 2, -5, 4, -1, 3, -4, 2, -3, 5, -2, 1];
    wall.cells.forEach(function (c, i) {
      if (few) bookCover(ctx, books[i], img(books[i]), c.x, c.y, c.w, c.h, { angle: tilt[i % tilt.length], shadow: PINK, offset: 4 * S, line: PAPER, border: 1.5 * S });
      else if (books.length <= 60) bookCover(ctx, books[i], img(books[i]), c.x, c.y, c.w, c.h, { shadow: PINK, offset: 2.5 * S, border: 0 });
      else cover(ctx, books[i], img(books[i]), c.x, c.y, c.w, c.h);
    });
    if (few && wall.cells.length) {
      var last = wall.cells[0];
      pixelStar(ctx, last.x + last.w - 2 * S, last.y + 4 * S, 2 * S, PAPER, INK, PINK);
    }
  } });

  // 9. Thanks / call to action.
  CARDS.push({ name: 'thanks', label: 'Thanks', draw: function (ctx, d) {
    var area = frame(ctx, d, 'hot'), m = area.m;
    var b = d.branding || {};
    halftone(ctx, W - 200 * S, 0, 200 * S, 170 * S, 9 * S, 'rgba(17,17,17,0.16)', 'tr');
    var words = [['That was', false], ['my year', false], ['in books.', true]];
    var size = 74 * S;
    setFont(ctx, DISPLAY, size, 900);
    var widest = words.reduce(function (w, t) { return Math.max(w, measure(ctx, t[0], -0.03)); }, 0);
    if (widest > W - 2 * PAD_X) size *= (W - 2 * PAD_X) / widest;
    setFont(ctx, SERIF, 18 * S, 400);
    var body = wrap(ctx, area.compact ? 'Made on my Kindle with Kindle Wrapped. Nothing was uploaded anywhere.' :
      'Made on my Kindle with Kindle Wrapped. It reads my own reading statistics on the device, and nothing is uploaded anywhere.', W - 2 * PAD_X, 4);
    var bodyH = body.length * 26 * S;
    var ctaH = 96 * S;
    size = Math.min(size, (area.bottom - area.top - 22 * S - bodyH - ctaH - 20 * S) / (words.length * 0.98));
    var titleH = words.length * size * 0.98;
    var tops = stack(area, [titleH + 22 * S + bodyH, ctaH]);
    words.forEach(function (t, i) {
      var y = tops[0] + size * 0.82 + i * size * 0.98;
      setFont(ctx, DISPLAY, size, 900, t[1] ? 'italic' : 'normal');
      if (t[1]) {
        ctx.fillStyle = PAPER;
        spaced(ctx, t[0], PAD_X + 5 * S, y + 5 * S, -0.03);
        ctx.strokeStyle = INK;
        ctx.lineWidth = 2 * S;
        ctx.lineJoin = 'round';
        ctx.strokeText(t[0], PAD_X, y);
      } else {
        ctx.fillStyle = INK;
        spaced(ctx, t[0], PAD_X, y, -0.03);
      }
    });
    setFont(ctx, DISPLAY, size, 900);
    var w2 = measure(ctx, words[1][0], -0.03), room = W - PAD_X - (PAD_X + w2);
    if (room > 40 * S) {
      pixelStar(ctx, PAD_X + w2 + Math.min(room / 2, 34 * S), tops[0] + size * 1.45, 3 * S, PAPER, INK);
      if (room > 80 * S) pixelStar(ctx, PAD_X + w2 + Math.min(room / 2, 34 * S) + 36 * S, tops[0] + size * 1.0, 1.8 * S, PAPER, INK);
    }
    setFont(ctx, SERIF, 18 * S, 400);
    ctx.fillStyle = INK;
    body.forEach(function (l, i) { ctx.fillText(l, PAD_X, tops[0] + titleH + 22 * S + 18 * S + i * 26 * S); });
    var y = tops[1];
    ticket(ctx, PAD_X, y, W - 2 * PAD_X - 4 * S, ctaH - 4 * S, PAPER, INK, INK);
    setFont(ctx, SANS, 21 * S, 700);
    ctx.fillStyle = INK;
    ctx.fillText('Get it for your Kindle →', PAD_X + 16 * S, y + 40 * S);
    setFont(ctx, SANS, 14 * S, 500);
    ctx.fillStyle = 'rgba(17,17,17,0.7)';
    var url = String(b.project_url || (b.github ? 'https://github.com/' + b.github : '')).replace(/^https?:\/\//, '');
    // A repo URL can be long: shrink it to fit inside the ticket rather than clip it.
    var urlMax = W - 2 * PAD_X - 4 * S - 32 * S;
    for (var fs = 14; fs > 10 && ctx.measureText(url).width > urlMax; fs -= 0.5) setFont(ctx, SANS, (fs - 0.5) * S, 500);
    ctx.fillText(url, PAD_X + 16 * S, y + 66 * S);
    if (b.display_name) {
      ctx.textAlign = 'right';
      ctx.fillText(b.display_name, W - PAD_X - 20 * S, y + 66 * S);
      ctx.textAlign = 'left';
    }
  } });

  function empty(ctx, area, heading, text) {
    var m = area.m;
    var tops = stack(area, [22 * S, 100 * S]);
    lead(ctx, heading, PAD_X, tops[0], m.fg);
    setFont(ctx, SERIF, 24 * S, 400, 'italic');
    ctx.fillStyle = m.soft;
    wrap(ctx, text, W - 2 * PAD_X, 3).forEach(function (l, i) { ctx.fillText(l, PAD_X, tops[1] + 24 * S + i * 34 * S); });
    pixelStar(ctx, W - PAD_X - 30 * S, tops[1] - 40 * S, 3 * S, PAPER, INK, m.bg === PINK ? null : PINK);
  }

  // ------------------------------------------------------------------ API
  global.WrappedCards = {
    WIDTH: W, HEIGHT: H,
    list: CARDS.map(function (c) { return { name: c.name, label: c.label }; }),
    // Draws card n (1-based). covers: { cover_key: HTMLImageElement }.
    FORMATS: FORMATS,
    // format: 'story' (default, 1080 x 1920) or 'post' (1080 x 1350).
    draw: function (canvas, n, data, covers, format) {
      H = FORMATS[format] || FORMATS.story;
      canvas.width = W; canvas.height = H;
      var ctx = canvas.getContext('2d');
      var img = function (book) { return book && covers ? covers[book.cover_key] : null; };
      ctx.save();
      try { CARDS[n - 1].draw(ctx, data, img); } finally { ctx.restore(); }
    },
    _coverWall: coverWall,
  };
})(typeof window !== 'undefined' ? window : this);
