// The observatory inside the desktop app: the same page, which also keeps the menu bar and says what changed.
import { changes } from './model.js';
import { menu, plain, teller, threats } from './news.js';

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
const whole = (told) => (told?.version === 1 && told.verdicts && typeof told.verdicts === 'object' && !Array.isArray(told.verdicts) ? told.verdicts : null);
// What was told outlives the app, so a threat found while it was closed is told when it starts again. Where nothing
// can be kept, each is still told once while the app runs.
const here = new Map(), tell = (note) => core.invoke('notify', note).then(() => true, () => false);
const market = async (model) => {
  if (!model.market) return;
  const key = `told:${model.market.key}`, { notes, known } = threats(model.market, here.get(key) || whole(kept(key)));
  // Nobody has seen what could not be shown, so it is tried again with the next reading.
  for (const note of notes) if (!await tell(note)) return;
  here.set(key, known);
  try { localStorage.setItem(key, JSON.stringify({ version: 1, verdicts: known })); } catch { /* kept above */ }
};

// Readings can come close together: one is told in full before the next.
let turn = Promise.resolve(), shown = '', last = null, lines = { waiting: 0, decisions: [], threats: [], loops: [], unread: [] };
const list = async (model) => {
  const now = menu(model, Date.now(), model.market ? changes(model.market, kept(model.market.key)) : []), text = JSON.stringify(now);
  lines = now;
  // One that fails is tried again with the next reading, and never keeps the rest from being told.
  if (text !== shown) await core.invoke('set_menu', { menu: now }).then(() => { shown = text; }, () => { shown = ''; });
};
addEventListener('chief:model', async ({ detail: model }) => {
  // The app opens on every project and what changed around it, where the first reading has a record of that.
  if (!last && !location.hash && model.market) history.replaceState(null, '', '#/market');
  last = model;
  await list(model);
  for (const note of news(model)) await tell(note);
  await (turn = turn.then(() => market(model)));
});
addEventListener('chief:seen', () => last && list(last));
addEventListener('chief:offline', ({ detail }) => { shown = ''; core.invoke('set_menu', { menu: { ...lines, status: detail === 'unavailable' ? 'The observer is not answering' : 'The observer answered with an error' } }); });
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
addEventListener('click', (click) => {
  const out = click.target.closest('a[target="_blank"]');
  if (out) { click.preventDefault(); core.invoke('open_link', { url: out.href }); }
});
