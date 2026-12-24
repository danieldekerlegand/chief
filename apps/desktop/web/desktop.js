// The observatory inside the desktop app: the same page, which also keeps the menu bar and says what changed.
import { menu, teller } from './news.js';

const { core, event } = window.__TAURI__;
const news = teller(), take = async () => { const page = await core.invoke('wanted'); if (page) location.hash = page; };
let shown = '';

addEventListener('chief:model', async ({ detail: model }) => {
  const now = menu(model), text = JSON.stringify(now);
  // One that fails is tried again with the next reading, and never keeps the rest from being told.
  if (text !== shown) await core.invoke('set_menu', { menu: now }).then(() => { shown = text; }, () => { shown = ''; });
  for (const note of news(model)) await core.invoke('notify', note).catch(() => {});
});
addEventListener('chief:offline', ({ detail }) => { shown = ''; core.invoke('set_menu', { menu: { status: detail === 'unavailable' ? 'The observer is not answering' : 'The observer answered with an error', waiting: 0, decisions: [], loops: [], unread: [] } }); });
event.listen('open', take).then(take);
event.listen('refresh', () => fetch(`${window.CHIEF_API}api/v1/refresh`, { method: 'POST' }).then((answer) => answer.ok, () => false)
  .then((ok) => ok || core.invoke('notify', { title: 'The sources were not read', body: 'The Sources page may say why.' })));
// A link out of the app belongs in the browser.
addEventListener('click', (click) => {
  const out = click.target.closest('a[target="_blank"]');
  if (out) { click.preventDefault(); core.invoke('open_link', { url: out.href }); }
});
