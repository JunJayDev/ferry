// Ferry's website: the language link, and the demo under the headline.
//
// The demo is the page's picture of Ferry. The other Mac's windows are small
// on the left; Ferry's list on this Mac brings one across the water, where
// the visitor moves it with their own pointer and sends it back.
//
// For a screenshot or a test, ?over=terminal,notes opens the page with those
// windows already here and nothing moving by itself.
(() => {
  'use strict';

  // The page at the root sends a first visit on by the browser's language;
  // a language picked by hand is kept from then on.
  for (const link of document.querySelectorAll('a[data-lang]')) {
    link.addEventListener('click', () => {
      try { localStorage.setItem('ferry-lang', link.dataset.lang); } catch (e) {}
    });
  }

  // Opened as a file from build/site/, a link to a folder does not lead to
  // the page in it.
  if (location.protocol === 'file:') {
    for (const link of document.querySelectorAll('a[href]')) {
      const href = link.getAttribute('href');
      if (/^[^:#]*\/(#|$)/.test(href)) link.setAttribute('href', href.replace(/\/(#|$)/, '/index.html$1'));
    }
  }

  const strait = document.getElementById('strait');
  if (!strait) return;
  const desk = document.getElementById('near-desk');
  const menubar = document.getElementById('menubar');
  const still = matchMedia('(prefers-reduced-motion: reduce)').matches;

  // Where each window lands, as a share of the room it has on this Mac's
  // screen; dragging changes it.
  const berths = { terminal: [0.9, 0.1], notes: [0.66, 0.95], calc: [1, 0.86] };

  const windows = new Map();
  for (const el of strait.querySelectorAll('.win')) {
    const name = el.dataset.win;
    windows.set(name, {
      name, el,
      thumb: strait.querySelector(`.thumb[data-win="${name}"]`),
      row: strait.querySelector(`.row[data-win="${name}"]`),
      here: false, sailing: false,
      fx: berths[name][0], fy: berths[name][1],
    });
  }
  let stack = [];        // the windows that are here, back to front
  let touched = false;   // the visitor has used the demo

  // The part of this Mac's screen windows may be on, in the strait's
  // coordinates. The top is kept clear for the bar above a window, and on a
  // phone for the window list.
  function room() {
    const s = strait.getBoundingClientRect(), d = desk.getBoundingClientRect();
    const inset = parseFloat(getComputedStyle(desk).getPropertyValue('--inset')) || 0;
    return { x: d.left - s.left, y: d.top - s.top + inset, w: d.width, h: d.height - inset };
  }

  function place(w) {
    const r = room();
    w.el.style.left = r.x + w.fx * Math.max(0, r.w - w.el.offsetWidth) + 'px';
    w.el.style.top = r.y + w.fy * Math.max(0, r.h - w.el.offsetHeight) + 'px';
  }

  // What shrinks a window onto its small self on the other Mac.
  function passage(w) {
    const a = w.thumb.getBoundingClientRect(), b = w.el.getBoundingClientRect();
    return `translate(${a.left - b.left}px, ${a.top - b.top}px) scale(${a.width / b.width}, ${a.height / b.height})`;
  }

  function show() {
    const front = stack[stack.length - 1];
    for (const w of windows.values()) {
      w.el.style.zIndex = stack.indexOf(w.name) + 1;
      w.el.classList.toggle('front', w.name === front);
      w.row.classList.toggle('here', w.here);
      w.row.setAttribute('aria-pressed', w.here);
    }
    // The app in front owns this Mac's menu bar.
    const names = (front ? windows.get(front).el.dataset.menus : menubar.dataset.idle).split(',');
    menubar.replaceChildren(...names.map((text, i) => {
      const item = document.createElement(i ? 'span' : 'b');
      item.textContent = text;
      return item;
    }));
  }

  function raise(w) {
    stack = stack.filter(name => name !== w.name).concat(w.name);
    show();
  }

  function bring(w, atOnce) {
    if (w.sailing || w.here) return;
    w.here = true;
    w.el.hidden = false;
    place(w);
    w.thumb.classList.add('away');
    raise(w);
    if (atOnce || still) return;
    w.sailing = true;
    w.el.classList.add('sailing');
    const crossing = w.el.animate(
      [{ transform: passage(w) }, { transform: 'none' }],
      { duration: 780, easing: 'cubic-bezier(.3, 0, .15, 1)' });
    crossing.onfinish = crossing.oncancel = () => {
      w.sailing = false;
      w.el.classList.remove('sailing');
    };
  }

  function sendBack(w) {
    if (w.sailing || !w.here) return;
    const landed = () => {
      w.here = w.sailing = false;
      w.el.hidden = true;
      w.el.classList.remove('sailing');
      w.thumb.classList.remove('away');
      stack = stack.filter(name => name !== w.name);
      show();
    };
    if (still) return landed();
    w.sailing = true;
    w.el.classList.add('sailing');
    const crossing = w.el.animate(
      [{ transform: 'none' }, { transform: passage(w) }],
      { duration: 640, easing: 'cubic-bezier(.5, 0, .3, 1)' });
    crossing.onfinish = crossing.oncancel = landed;
  }

  function drag(w, down) {
    const bar = down.currentTarget;
    const r = room();
    const spanX = Math.max(0, r.w - w.el.offsetWidth), spanY = Math.max(0, r.h - w.el.offsetHeight);
    const left = parseFloat(w.el.style.left), top = parseFloat(w.el.style.top);
    const move = e => {
      const x = Math.min(Math.max(left + e.clientX - down.clientX, r.x), r.x + spanX);
      const y = Math.min(Math.max(top + e.clientY - down.clientY, r.y), r.y + spanY);
      w.fx = spanX ? (x - r.x) / spanX : 0;
      w.fy = spanY ? (y - r.y) / spanY : 0;
      w.el.style.left = x + 'px';
      w.el.style.top = y + 'px';
    };
    const up = () => {
      bar.removeEventListener('pointermove', move);
      bar.removeEventListener('pointerup', up);
      bar.removeEventListener('pointercancel', up);
    };
    bar.setPointerCapture(down.pointerId);
    bar.addEventListener('pointermove', move);
    bar.addEventListener('pointerup', up);
    bar.addEventListener('pointercancel', up);
  }

  for (const w of windows.values()) {
    w.row.addEventListener('click', () => { touched = true; w.here ? sendBack(w) : bring(w); });
    w.thumb.addEventListener('click', () => { touched = true; bring(w); });
    w.el.addEventListener('pointerdown', () => { touched = true; if (!w.sailing) raise(w); });
    for (const button of w.el.querySelectorAll('.red, .handle')) {
      button.addEventListener('click', () => sendBack(w));
    }
    w.el.querySelector('.bar').addEventListener('pointerdown', e => {
      if (e.button || e.target.closest('button') || w.sailing) return;
      e.preventDefault();
      drag(w, e);
    });
  }

  const settle = () => { for (const w of windows.values()) if (w.here) place(w); };
  new ResizeObserver(settle).observe(strait);

  show();
  const asked = new URLSearchParams(location.search).get('over');
  if (asked !== null) {
    for (const name of asked.split(',')) if (windows.has(name)) bring(windows.get(name), true);
  } else if (still) {
    bring(windows.get('terminal'), true);
  } else {
    // Once the demo is in view, show one crossing, unless the visitor has
    // started on their own.
    const watcher = new IntersectionObserver(entries => {
      if (!entries.some(entry => entry.isIntersecting)) return;
      watcher.disconnect();
      setTimeout(() => { if (!touched) bring(windows.get('terminal')); }, 900);
    }, { threshold: 0.4 });
    watcher.observe(strait);
  }
})();
