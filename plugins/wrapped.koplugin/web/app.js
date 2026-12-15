/*
 * Kindle Wrapped phone page. Served by the Kindle over the local network
 * (wrapped/share/server.lua); everything it needs comes from the Kindle.
 * Flow: read the token from the URL, load fonts, fetch wrapped.json and the
 * real covers, draw the cards (cards.js) as stories or posts, offer saving.
 *
 * Saving (D24): the page is plain http on a LAN, which is not a "secure context",
 * so phones hide the Web Share API and iPhones send downloads to Files, not Photos.
 * The one way into Photos on an iPhone is press-and-hold on a picture, so "Save
 * all" opens a sheet with every picture ready for that. Android and computers get
 * the pictures as plain downloads (the browser asks once), which galleries show.
 * Where a share sheet with files does exist, it is used ("Save Images").
 */
(function () {
  'use strict';

  var $ = function (id) { return document.getElementById(id); };
  var token = new URLSearchParams(location.search).get('k') || '';
  var q = '?k=' + encodeURIComponent(token);
  var sets = { story: [], post: [] };   // per format: [{ name, label, blob, url }]
  var format = 'story';
  var current = 0;
  var COUNT = window.WrappedCards.list.length;   // cards per format (intro to thanks)
  var data = null, covers = {};
  var IOS = /iPhone|iPad|iPod/i.test(navigator.userAgent) ||
    (navigator.platform === 'MacIntel' && navigator.maxTouchPoints > 1);   // iPadOS reports a Mac

  var FONTS = [
    ['Literata', 'Literata-Regular.ttf', { weight: '400' }],
    ['Literata', 'Literata-Italic.ttf', { weight: '400', style: 'italic' }],
    ['Literata', 'Literata-ExtraBold.ttf', { weight: '800' }],
    ['Literata Display', 'Literata72pt-Black.ttf', { weight: '900' }],
    ['Literata Display', 'Literata72pt-ExtraBoldItalic.ttf', { weight: '800', style: 'italic' }],
    ['Literata Display', 'Literata72pt-BlackItalic.ttf', { weight: '900', style: 'italic' }],
    ['Inter', 'Inter-Medium.ttf', { weight: '500' }],
    ['Inter', 'Inter-Bold.ttf', { weight: '700' }],
  ];

  // Canvas only uses a web font once it is loaded, so load them explicitly.
  function loadFonts() {
    if (!window.FontFace || !document.fonts) return Promise.resolve();
    return Promise.all(FONTS.map(function (f) {
      var face = new FontFace(f[0], 'url(/fonts/' + f[1] + ')', f[2]);
      return face.load().then(function (loaded) { document.fonts.add(loaded); }, function () {});
    }));
  }

  function loadData() {
    return fetch('/wrapped.json' + q, { cache: 'no-store' }).then(function (r) {
      if (r.status === 403) throw new Error('expired');
      if (!r.ok) throw new Error('HTTP ' + r.status);
      return r.json();
    });
  }

  function loadImage(src) {
    return new Promise(function (resolve) {
      var img = new Image();
      img.onload = function () { resolve(img); };
      img.onerror = function () { resolve(null); };
      img.src = src;
    });
  }

  // Only the covers the Kindle said it has (data.covers); the rest get the typographic cover.
  function loadCovers(d) {
    var have = d.covers && !Array.isArray(d.covers) ? d.covers : {};
    var keys = {};
    (d.top_books || []).concat(d.library || []).forEach(function (b) {
      if (b && b.cover_key && have[b.cover_key]) keys[b.cover_key] = true;
    });
    var out = {};
    return Promise.all(Object.keys(keys).map(function (key) {
      return loadImage('/cover/' + key + '.jpg' + q).then(function (img) { if (img) out[key] = img; });
    })).then(function () { return out; });
  }

  function toBlob(canvas) {
    return new Promise(function (resolve) {
      if (canvas.toBlob) canvas.toBlob(resolve, 'image/png');
      else fetch(canvas.toDataURL('image/png')).then(function (r) { return r.blob(); }).then(resolve);
    });
  }

  function cards() { return sets[format]; }

  function fileName(i) {
    return 'kindle-wrapped-' + (data && data.year || '') + '-' + format + '-' +
      String(i + 1).padStart(2, '0') + '-' + cards()[i].name + '.png';
  }

  // Draws every card of one format (once; switching back reuses them).
  var rendering = {};
  function renderCards(fmt) {
    var grid = $('grid');
    grid.className = 'grid ' + fmt;
    grid.innerHTML = '';
    var list = window.WrappedCards.list;
    var tiles = list.map(function (c, i) {
      var b = document.createElement('button');
      b.type = 'button';
      b.className = 'card loading';
      b.setAttribute('aria-label', 'Card ' + (i + 1) + ': ' + c.label);
      b.innerHTML = '<span class="n">' + (i + 1) + '</span>';
      b.addEventListener('click', function () { if (sets[fmt][i] && sets[fmt][i].url) openViewer(i); });
      grid.appendChild(b);
      return b;
    });
    function show(n) {
      if (format !== fmt || tiles[n].querySelector('img')) return;
      var img = document.createElement('img');
      img.alt = 'Card ' + (n + 1) + ': ' + list[n].label;
      img.src = sets[fmt][n].url;
      tiles[n].classList.remove('loading');
      tiles[n].appendChild(img);
    }
    if (rendering[fmt]) {   // drawn before (or still drawing): show what exists, the rest as it comes
      sets[fmt].forEach(function (c, n) { if (c) show(n); });
      return rendering[fmt].then(function () { sets[fmt].forEach(function (c, n) { if (c) show(n); }); });
    }
    // One card at a time, yielding between them, so the page stays responsive.
    var i = 0;
    function next() {
      if (i >= list.length) return Promise.resolve();
      var n = i;
      var canvas = document.createElement('canvas');
      try {
        window.WrappedCards.draw(canvas, n + 1, data, covers, fmt);
      } catch (e) {
        console.error('card', n + 1, e);
      }
      return toBlob(canvas).then(function (blob) {
        sets[fmt][n] = { name: list[n].name, label: list[n].label, blob: blob, url: URL.createObjectURL(blob) };
        show(n);
        i++;
        return new Promise(function (r) { setTimeout(r, 0); }).then(next);
      });
    }
    rendering[fmt] = next();
    return rendering[fmt];
  }

  function setFormat(fmt) {
    format = fmt;
    $('tab-story').setAttribute('aria-selected', String(fmt === 'story'));
    $('tab-post').setAttribute('aria-selected', String(fmt === 'post'));
    $('save').textContent = 'Save all ' + COUNT + (fmt === 'post' ? ' posts' : ' stories');
    $('save').disabled = true;
    renderCards(fmt).then(function () { if (format === fmt) $('save').disabled = false; });
  }

  // ------------------------------------------------------------- viewer
  function openViewer(i) {
    current = i;
    var c = cards()[i];
    $('big').src = c.url;
    $('big').alt = 'Card ' + (i + 1) + ': ' + c.label;
    $('big').className = format;
    $('download').href = c.url;
    $('download').setAttribute('download', fileName(i));
    $('download').hidden = IOS;   // an iPhone download goes to Files; holding the picture goes to Photos
    $('viewer-hint').hidden = !IOS;
    $('viewer').hidden = false;
  }
  function step(delta) { openViewer((current + delta + cards().length) % cards().length); }
  $('close').addEventListener('click', function () { $('viewer').hidden = true; });
  $('prev').addEventListener('click', function () { step(-1); });
  $('next').addEventListener('click', function () { step(1); });
  document.addEventListener('keydown', function (e) {
    if (e.key === 'Escape') { $('viewer').hidden = true; $('sheet').hidden = true; }
    if ($('viewer').hidden) return;
    if (e.key === 'ArrowLeft') step(-1);
    if (e.key === 'ArrowRight') step(1);
  });

  // ------------------------------------------------------------- saving
  function files() {
    return cards().map(function (c, i) { return new File([c.blob], fileName(i), { type: 'image/png' }); });
  }
  function canShareFiles(f) {
    try { return !!(navigator.share && navigator.canShare && window.File && navigator.canShare({ files: f })); }
    catch (e) { return false; }
  }

  // iPhone: every picture in one scrolling sheet, each ready for press-and-hold.
  function openSaveSheet() {
    var list = $('sheet-list');
    list.innerHTML = '';
    cards().forEach(function (c, i) {
      var img = document.createElement('img');
      img.src = c.url;
      img.alt = 'Card ' + (i + 1) + ': ' + c.label;
      img.className = format;
      list.appendChild(img);
    });
    $('sheet').hidden = false;
    $('sheet').scrollTop = 0;
  }

  // Android and computers: plain downloads, spaced out (browsers drop rapid-fire ones).
  function downloadAll() {
    var i = 0, all = cards();
    (function one() {
      if (i >= all.length) return;
      var a = document.createElement('a');
      a.href = all[i].url;
      a.download = fileName(i);
      document.body.appendChild(a);
      a.click();
      a.remove();
      i++;
      setTimeout(one, 400);
    })();
  }

  function saveAll() {
    var f = files();
    if (canShareFiles(f)) {
      navigator.share({ files: f, title: 'My Kindle Wrapped' }).catch(function () {});
    } else if (IOS) {
      openSaveSheet();
    } else {
      downloadAll();
    }
  }
  $('sheet-close').addEventListener('click', function () { $('sheet').hidden = true; });

  // -------------------------------------------------------------- footer
  function footer(b) {
    b = b || {};
    var links = $('links');
    links.innerHTML = '';
    function add(label, text, href) {
      var a = document.createElement('a');
      a.href = href;
      a.rel = 'noopener';
      var s = document.createElement('span');
      s.textContent = label;
      a.appendChild(s);
      a.appendChild(document.createTextNode(text));
      links.appendChild(a);
    }
    if (b.instagram) add('Instagram', '@' + b.instagram, 'https://instagram.com/' + encodeURIComponent(b.instagram));
    if (b.github) add('GitHub', b.github, 'https://github.com/' + encodeURIComponent(b.github));
    if (b.display_name) {
      var p = document.createElement('p');
      p.className = 'muted';
      p.textContent = 'By ' + b.display_name;
      links.appendChild(p);
    }
    if (b.project_url) $('get').href = b.project_url;
  }

  function fail(err) {
    document.body.classList.add('error');
    $('headline').textContent = err && err.message === 'expired' ?
      'This link has expired.' : 'Could not load your Wrapped.';
    $('sub').textContent = err && err.message === 'expired' ?
      'Open the Share screen on your Kindle and scan the new code.' :
      'Check that your phone is on the same Wi-Fi as your Kindle, and that the Share screen is still open.';
    $('hint').hidden = true;
  }

  Promise.all([loadFonts(), loadData()]).then(function (res) {
    data = res[1];
    footer(data.branding);
    $('headline').textContent = 'Your ' + (data.year || '') + ' Wrapped is ready.';
    $('sub').textContent = (data.demo ? 'Sample data: ' : '') + COUNT + ' cards, made on ' +
      (data.demo ? 'a' : 'your') + ' Kindle. Nothing was uploaded anywhere.';
    $('hint').textContent = IOS ?
      'Save all shows every picture: press and hold each one, then tap Save to Photos.' :
      'Save all downloads the ' + COUNT + ' pictures. Your browser may ask once to allow several downloads.';
    $('tab-story').addEventListener('click', function () { setFormat('story'); });
    $('tab-post').addEventListener('click', function () { setFormat('post'); });
    $('save').addEventListener('click', saveAll);
    return loadCovers(data);
  }).then(function (c) {
    covers = c || {};
    if (data) setFormat('story');
  }).catch(fail);
})();
