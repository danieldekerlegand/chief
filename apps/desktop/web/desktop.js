// The observatory inside the desktop app: the same page, which also keeps the menu bar and says what changed.
import { menu, news } from './news.js';

const { core, event } = window.__TAURI__;
let last = null, shown = '';

addEventListener('chief:model', async ({ detail: model }) => {
  const now = menu(model), text = JSON.stringify(now);
  if (text !== shown) { shown = text; await core.invoke('set_menu', { menu: now }); }
  for (const note of news(last, model)) await core.invoke('notify', note);
  last = model;
});
addEventListener('chief:offline', () => { shown = ''; core.invoke('set_menu', { menu: { status: 'The observer is not answering', waiting: 0, decisions: [], loops: [] } }); });
event.listen('open', ({ payload }) => { location.hash = payload; });
event.listen('refresh', () => fetch(`${window.CHIEF_API}api/v1/refresh`, { method: 'POST' }).catch(() => {}));
// A link out of the app belongs in the browser.
addEventListener('click', (click) => {
  const out = click.target.closest('a[target="_blank"]');
  if (out) { click.preventDefault(); core.invoke('open_link', { url: out.href }); }
});
