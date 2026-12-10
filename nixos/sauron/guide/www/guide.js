// guide.iced.cool — renders listings.json (built hourly on sauron from
// Sonarr/Radarr/Seerr) as a scrolling cable program guide.
//
// Every string here comes from upstream metadata (TVDB/TMDB via the *arrs), so
// it is only ever set with textContent — never innerHTML.
(() => {
  'use strict';
  const $ = (id) => document.getElementById(id);
  const grid = $('grid'), reel = $('reel');
  const reduced = matchMedia('(prefers-reduced-motion: reduce)').matches;
  const POSTER_HOSTS = new Set(['artworks.thetvdb.com', 'image.tmdb.org']);
  const MOVIE_CH = { cinema: 'AT THE MOVIES', digital: 'HOME PREMIERE', physical: 'ON DISC' };
  const MOVIE_TAG = { cinema: 'IN CINEMAS', digital: 'HOME RELEASE', physical: 'ON DISC' };
  const FINALE = { series: 'SERIES FINALE', season: 'SEASON FINALE', midseason: 'MID-SEASON FINALE' };

  let items = [], spots = [], spotIdx = 0;

  // ---------- helpers ----------
  const el = (tag, cls, text) => {
    const e = document.createElement(tag);
    if (cls) e.className = cls;
    if (text != null) e.textContent = text;
    return e;
  };
  const tag = (cls, text) => el('span', 'tag ' + cls, text);
  const pad = (n) => String(n).padStart(2, '0');
  const dayKey = (d) => `${d.getFullYear()}-${pad(d.getMonth() + 1)}-${pad(d.getDate())}`;
  const fmtTime = (d) => {
    const h = d.getHours() % 12 || 12;
    return `${h}:${pad(d.getMinutes())}${d.getHours() < 12 ? 'A' : 'P'}`;
  };
  const fmtDate = (d) => d.toLocaleDateString('en-AU', { weekday: 'short', day: 'numeric', month: 'short' }).toUpperCase();
  const epCode = (it) => `S${pad(it.season)}E${pad(it.episode)}`;
  const safePoster = (u) => {
    try { const p = new URL(u); return p.protocol === 'https:' && POSTER_HOSTS.has(p.hostname) ? p.href : null; }
    catch { return null; }
  };
  function dayLabel(key) {
    const today = new Date(); today.setHours(0, 0, 0, 0);
    const d = new Date(key + 'T00:00:00');
    const diff = Math.round((d - today) / 864e5);
    if (diff === 0) return 'TODAY';
    if (diff === 1) return 'TOMORROW';
    if (diff === -1) return 'YESTERDAY';
    return d.toLocaleDateString('en-AU', { weekday: 'long' }).toUpperCase();
  }

  // ---------- data ----------
  function normalise(data) {
    const out = [];
    for (const e of data.episodes || []) {
      const at = new Date(e.at);
      if (isNaN(at)) continue;
      out.push({ ...e, kind: 'episode', at, end: new Date(+at + (e.runtime || 30) * 60e3),
        day: dayKey(at), channel: e.network || 'LOCAL' });
    }
    for (const m of data.movies || []) {
      const at = new Date(m.date + 'T00:00:00'); // a calendar date, not an instant
      if (isNaN(at)) continue;
      out.push({ ...m, film: m.kind, kind: 'movie', at, end: new Date(+at + 864e5),
        day: m.date, channel: MOVIE_CH[m.kind] || 'MOVIES' });
    }
    // Movies head their day ("all day"), then episodes by air time.
    out.sort((a, b) => a.day.localeCompare(b.day) ||
      (a.kind === b.kind ? a.at - b.at : a.kind === 'movie' ? -1 : 1) ||
      a.channel.localeCompare(b.channel));
    return out;
  }

  // Networks get 2, 3, 4… alphabetically; the movie channels sit up at 50+.
  function channelNumbers(list) {
    const nets = [...new Set(list.filter((i) => i.kind === 'episode').map((i) => i.channel))]
      .sort((a, b) => a.localeCompare(b));
    const nums = new Map(nets.map((n, i) => [n, i + 2]));
    Object.values(MOVIE_CH).forEach((n, i) => nums.set(n, 50 + i));
    return nums;
  }

  // ---------- render ----------
  function render() {
    const now = new Date();
    const nums = channelNumbers(items);
    const tDay = $('t-day').content, tRow = $('t-row').content;
    const frag = document.createDocumentFragment();
    let lastDay = null;

    for (const it of items) {
      if (it.day !== lastDay) {
        lastDay = it.day;
        const d = tDay.cloneNode(true).firstElementChild;
        d.dataset.day = it.day;
        d.querySelector('.day-name').textContent = dayLabel(it.day);
        d.querySelector('.day-date').textContent = fmtDate(new Date(it.day + 'T00:00:00'));
        frag.append(d);
      }
      const r = tRow.cloneNode(true).firstElementChild;
      r.querySelector('.time').textContent = it.kind === 'movie' ? 'ALL DAY' : fmtTime(it.at);
      r.querySelector('.ch-num').textContent = nums.get(it.channel) ?? '--';
      r.querySelector('.ch-name').textContent = it.channel;
      r.querySelector('.ch-name').title = it.channel;

      const title = r.querySelector('.prog-title'), sub = r.querySelector('.prog-sub');
      if (it.kind === 'episode') {
        title.textContent = it.show;
        if (it.episode === 1) title.append(tag('premiere', it.season === 1 ? 'SERIES PREMIERE' : 'SEASON PREMIERE'));
        if (FINALE[it.finale]) title.append(tag('finale', FINALE[it.finale]));
        sub.append(el('span', null, epCode(it)));
        if (it.title && it.title !== 'TBA') sub.append(' · ', el('span', 'ep', `“${it.title}”`));
        if (it.runtime) sub.append(` · ${it.runtime} MIN`);
      } else {
        r.classList.add('movie');
        title.textContent = it.title + (it.year ? ` (${it.year})` : '');
        title.append(tag('film', MOVIE_TAG[it.film] || 'FILM'));
        const bits = [it.studio, it.runtime ? `${it.runtime} MIN` : '', (it.genres || []).join('/')].filter(Boolean);
        sub.textContent = bits.join(' · ');
      }
      if (it.cert) title.append(tag('cert', it.cert));
      if (it.requested) title.append(tag('req', '★ BY REQUEST'));
      if (it.ready) title.append(tag('ready', '✓ ON JELLYFIN'));

      if (it.end < now && it.kind === 'episode') r.classList.add('past');
      else if (it.kind === 'episode' && it.at <= now) r.classList.add('now');
      frag.append(r);
    }

    reel.replaceChildren(frag);
    if (!items.length) reel.append(el('div', 'empty', 'NO LISTINGS · PLEASE STAND BY'));
  }

  // ---------- spotlight ----------
  function pickSpots() {
    const now = new Date();
    const soon = items.filter((i) => i.end >= now);
    const score = (i) => (i.kind === 'movie' ? 3 : 0) + (i.episode === 1 ? 4 : 0) +
      (FINALE[i.finale] ? 3 : 0) + (i.requested ? 2 : 0) + (i.poster ? 1 : 0);
    const seen = new Set();
    spots = soon.filter((i) => score(i) > 1)
      .concat(soon.slice(0, 8))
      .filter((i) => { const k = i.show || i.title; if (seen.has(k)) return false; seen.add(k); return true; })
      .slice(0, 12);
    spotIdx = 0;
  }
  function showSpot() {
    const s = spots[spotIdx++ % (spots.length || 1)];
    if (!s) return;
    const box = $('spot');
    box.classList.remove('swap'); void box.offsetWidth; box.classList.add('swap');
    const when = s.kind === 'movie'
      ? `${MOVIE_TAG[s.film]} · ${dayLabel(s.day)} ${fmtDate(s.at)}`
      : `${dayLabel(s.day)} ${fmtTime(s.at)} · ${s.channel}`;
    $('spot-when').textContent = when;
    $('spot-title').textContent = s.kind === 'movie' ? s.title : s.show;
    $('spot-sub').textContent = s.kind === 'movie'
      ? [s.year, s.cert, (s.genres || []).join('/')].filter(Boolean).join(' · ')
      : [epCode(s), FINALE[s.finale] || (s.episode === 1 ? 'PREMIERE' : ''), s.cert].filter(Boolean).join(' · ');
    $('spot-blurb').textContent = s.blurb || '';
    const img = $('spot-img'), src = safePoster(s.poster);
    if (src) { img.hidden = false; img.src = src; } else { img.hidden = true; img.removeAttribute('src'); }
  }
  $('spot-img').addEventListener('error', (e) => { e.target.hidden = true; });

  // ---------- crawl ----------
  function crawl(generated) {
    const now = new Date(), today = dayKey(now);
    const tonight = items.filter((i) => i.kind === 'episode' && i.day === today && i.end >= now).length;
    const prem = items.filter((i) => i.episode === 1 && i.at >= now).map((i) => i.show);
    const homes = items.filter((i) => i.film === 'digital' && i.at >= now).map((i) => i.title);
    const parts = [
      `${tonight} PROGRAM${tonight === 1 ? '' : 'S'} STILL TO COME TODAY`,
      prem.length && `PREMIERES AHEAD: ${[...new Set(prem)].slice(0, 6).join(' / ')}`,
      homes.length && `COMING HOME: ${homes.slice(0, 6).join(' / ')}`,
      'WANT SOMETHING ON THE GUIDE? ASK AT REQUESTS.ICED.COOL',
      generated && `LISTINGS UPDATED ${fmtTime(new Date(generated))}`,
      'STAY TUNED',
    ].filter(Boolean);
    const t = $('crawl-text');
    t.textContent = parts.join('   ✦   ');
    t.style.setProperty('--crawl', `${Math.max(30, t.textContent.length / 6)}s`);
  }

  // ---------- auto-scroll (pauses while you poke at it) ----------
  let held = false, idleUntil = 0, lastT = 0, acc = 0, wrapAt = 0;
  const SPEED = 28; // px per second
  function todayAnchor() {
    const days = [...reel.querySelectorAll('.day')];
    const today = dayKey(new Date());
    const d = days.find((x) => x.dataset.day >= today);
    return d ? Math.max(0, d.offsetTop - 6) : 0; // #grid is the offsetParent
  }
  function tick(t) {
    const dt = lastT ? (t - lastT) / 1000 : 0; lastT = t;
    if (!held && !reduced && Date.now() > idleUntil) {
      const max = grid.scrollHeight - grid.clientHeight;
      if (max > 0) {
        if (grid.scrollTop >= max - 1) {
          if (!wrapAt) wrapAt = t + 3000;
          else if (t > wrapAt) { wrapAt = 0; acc = 0; grid.scrollTop = todayAnchor(); }
        } else {
          acc += SPEED * dt;
          const step = Math.floor(acc);
          if (step) { grid.scrollTop += step; acc -= step; }
        }
      }
    }
    requestAnimationFrame(tick);
  }
  const poke = () => { idleUntil = Date.now() + 20000; };
  ['wheel', 'touchstart', 'keydown', 'mousedown'].forEach((ev) => grid.addEventListener(ev, poke, { passive: true }));
  const modeBtn = $('mode');
  const setHeld = (h) => { held = h; modeBtn.textContent = h ? '▶ ROLL' : '❚❚ HOLD'; };
  modeBtn.addEventListener('click', () => { setHeld(!held); idleUntil = 0; });
  if (reduced) setHeld(true);

  // ---------- clock ----------
  function clock() {
    const d = new Date();
    $('clock').textContent = fmtTime(d).replace(/([AP])$/, ' $1M');
    $('date').textContent = fmtDate(d);
  }

  // ---------- load ----------
  async function load(first) {
    try {
      const res = await fetch('listings.json', { cache: 'no-cache' });
      if (!res.ok) throw new Error(res.status);
      const data = await res.json();
      const keep = grid.scrollTop;
      items = normalise(data);
      render(); pickSpots(); showSpot(); crawl(data.generated);
      grid.scrollTop = first ? todayAnchor() : keep;
    } catch (e) {
      if (first) {
        $('spot-title').textContent = 'PLEASE STAND BY';
        $('spot-sub').textContent = 'WE ARE EXPERIENCING TECHNICAL DIFFICULTIES';
      }
      console.error('listings', e);
    }
  }

  clock(); setInterval(clock, 1000);
  setInterval(showSpot, 9000);
  setInterval(() => load(false), 15 * 60e3);
  load(true);
  requestAnimationFrame(tick);
})();
