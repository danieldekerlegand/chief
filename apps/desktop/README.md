# Chief Observatory desktop

The [observatory](../portfolio/README.md) as an app for macOS and Linux (Tauri 2), with what a page
cannot do by itself:

- **It opens on the market**, where there is a record of one: every project, how far it is and what changed around it.
- **A menu in the menu bar or tray.** It leads with the decisions waiting on you, then new threats, then the running loops
  and how far each one is. Every line opens its own page. What could not
  be read is listed too, with the reason, so that a broken roadmap or a missing folder never looks like an idle
  one. A tool that is not installed is left out. On macOS the number waiting stands beside the mark.
- **A notification for each change**: a new decision, or a loop that finished, paused, was blocked, failed or
  was stopped. Each change is told once. Of more than four together, three are told and the rest counted.
  Starting the app tells nothing of these, and neither does a status nobody can read.
- **A notification for each new threat** to a project, also one found while the app was closed. More than two at once
  are one notification. The menu keeps them until you mark the market as read. What counts
  is what you last marked as read: a rival that was a threat then, goes and comes back is no news.
- **What could not be shown is tried again** with the next reading. On macOS the app cannot know that: a notification
  you have not allowed is lost, and the menu still lists the threat, decision or loop.
- **Clicking a notification opens its page**: the finding, the decision or the loop. On macOS it has an Open button too.
  This was tried on Linux; on macOS it follows from the source of the notification plugin and was not tried.
  There, macOS may put a notification straight into Notification Center while Chief is in front, and one left
  from an earlier run opens the app and not its page.
- **Links.** `chief://loop/ID`, `chief://decision/ID`, `chief://finding/ID` and the other pages of the observatory open the app
  there. Write a slash inside an ID as `%2F`, as the address of its page does. Links work once the app is
  installed: an AppImage and `npm run dev` do not register them.
- **Links to your other tools**, named in the configuration under `workspace.links`, open in the browser.
- **One copy.** Starting it again brings the running one forward. Closing the window keeps the menu.
  On a desktop that shows no tray, such as plain GNOME, start the app again to get the window back.

The page itself comes with the app: `scripts/build_web.py` copies the observatory's own files beside
`web/desktop.js`, which tells the native side what the menu says. There is one reading of a snapshot, in
`apps/portfolio/public/model.js`. `chiefd` runs as a sidecar on `127.0.0.1:4174`. It reads sources and never
writes to one, and it stops when the app does, even after a crash. If it ends first, the app starts it again.
Hidden, the window keeps running, which needs macOS 14 or later: an older one pauses it after some minutes.

```sh
npm install
npm run check    # compiles and tests the native side
npm run dev
npm run build
```

Linux needs `libwebkit2gtk-4.1-dev`, `libayatana-appindicator3-dev`, `librsvg2-dev` and `libxdo-dev`.
`dev` and `build` first package `chiefd`, which needs PyInstaller in the active Python environment.
The packaged service keeps its snapshot at:

- macOS: `~/Library/Application Support/Chief Observatory/snapshot.json`
- Linux: `${XDG_DATA_HOME:-~/.local/share}/chief-observatory/snapshot.json`

On first launch it creates `portfolio.json` beside that snapshot, using the usual folder that holds the most
repositories (`~/Development`, `~/Projects`, `~/code` and the like) as the workspace, and the standard places of Claude Code, Codex, OpenCode and Chief, and of Rosetta and loop sites when they are there.
`chief track follow <folder>` sets `workspace.root` there, to follow another folder. Edit that private configuration to add or remove sources: one it names that goes missing is reported.
Only one service can hold port 4174, so the app shows what another `chiefd` running there reads. The sidecar collects at once, every 30 seconds, and when you choose "Read sources now".
