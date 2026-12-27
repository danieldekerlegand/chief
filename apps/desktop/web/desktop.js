// The observatory inside the desktop app: the same page, which also keeps the menu bar and says what changed.
import { changes, readable } from './model.js';
import { holds, menu, plain, teller, threats } from './news.js';

const { core, event } = window.__TAURI__;
const news = teller(), find = document.getElementById('search');
const take = async () => {
  const page = await core.invoke('wanted');
  // A search covers the page, also when the page asked for is the one below it.
  if (page && find.value) { find.value = ''; find.dispatchEvent(new Event('input')); }
  // The page that is open already goes to what was asked for again, too.
  if (page && page === location.hash) history.replaceState(null, '', '#/');
  if (page) location.hash = page;
};
const kept = (key) => { try { return JSON.parse(localStorage.getItem(key)); } catch { return null; } };
const whole = (told) => (told?.version === 1 && told.verdicts && typeof told.verdicts === 'object' && !Array.isArray(told.verdicts) ? told : null);
const tell = ({ title, body, to }) => core.invoke('notify', { title, body, to }).then(() => true, () => false);
// What was told outlives the app, so a threat found while it was closed is told when it starts again. Where nothing
// can be kept, each is still told once while the app runs.
const here = new Map();
const market = async (model) => {
  if (!model.market) return;
  // What was read last is where news starts from, and then what was told since. A look that had to start anew says
  // nothing of what was read before it.
  const key = `told:${model.market.key}`, seen = kept(model.market.key), told = here.get(key) || whole(kept(key));
  const before = readable(seen) && (!told || (!seen.first && seen.at > told.read)) ? { read: seen.at, verdicts: seen.verdicts } : told;
  const { notes, known } = threats(model.market, before?.verdicts ?? null);
  // Nobody has seen what could not be shown, so that is tried again with the next reading.
  for (const note of notes) if (!await tell(note)) for (const one of note.about) known[one] = before.verdicts[one] ?? '';
  const now = { version: 1, read: before?.read ?? 0, verdicts: known };
  here.set(key, now);
  try { localStorage.setItem(key, JSON.stringify(now)); } catch { /* kept above */ }
};
// The rest is told while the app runs, and what could not be shown waits its turn. Of many, the latest are kept.
let owed = [];
const rest = async (notes, model) => {
  const failed = [];
  for (const note of [...owed.filter((one) => holds(one, model)), ...notes]) if (!await tell(note)) failed.push(note);
  owed = failed.slice(-5);
};

// Readings can come close together: one is told in full before the next.
let turn = Promise.resolve(), shown = '', silent = '', last = null, lines = { waiting: 0, decisions: [], threats: [], loops: [], unread: [] };
const list = async (model) => {
  const now = menu(model, Date.now(), model.market ? changes(model.market, kept(model.market.key)) : []), text = JSON.stringify(now);
  lines = now;
  if (silent) return core.invoke('set_menu', { menu: { ...now, status: silent } });
  // One that fails is tried again with the next reading, and never keeps the rest from being told.
  if (text !== shown) await core.invoke('set_menu', { menu: now }).then(() => { shown = text; }, () => { shown = ''; });
};
addEventListener('chief:model', async ({ detail: model }) => {
  // The app opens on every project and what changed around it, where the first reading has a record of that.
  if (!last && !location.hash && model.market) history.replaceState(null, '', '#/market');
  last = model;
  silent = '';
  await list(model);
  const notes = news(model);
  await (turn = turn.then(() => rest(notes, model)).then(() => market(model)));
});
addEventListener('chief:seen', () => last && list(last));
addEventListener('chief:offline', ({ detail }) => { shown = ''; silent = detail === 'unavailable' ? 'The observer is not answering' : 'The observer answered with an error'; core.invoke('set_menu', { menu: { ...lines, status: silent } }); });
event.listen('open', take).then(take);
event.listen('refresh', async () => {
  let why = 'The observer is not answering.';
  try {
    const answer = await fetch(`${window.CHIEF_API}api/v1/refresh`, { method: 'POST', signal: AbortSignal.timeout?.(60e3) });
    why = answer.ok ? '' : (await answer.json()).error || `Error ${answer.status}`;
  } catch { /* it said nothing */ }
  if (why) core.invoke('notify', { title: 'The sources were not read', body: plain(why, 200) });
});
// A link out of the app belongs in the browser.
const leave = (click) => {
  const out = click.target.closest('a[target="_blank"]');
  if (out) { click.preventDefault(); core.invoke('open_link', { url: out.href }).catch(() => tell({ title: 'The link could not be opened', body: plain(out.href, 200) })); }
};
addEventListener('click', leave);
addEventListener('auxclick', (click) => click.button === 1 && leave(click));
