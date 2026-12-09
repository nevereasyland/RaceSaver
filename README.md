# Race Saver

An Assetto Corsa Lua app that saves your **online race** replay under a name you
can actually find later — the race ID — the moment the session ends.

It was written with **LFM (Low Fuel Motorsport) races** in mind, where the server
name already carries everything needed to name the file:

```
server name   lowfuelmotorsport.com | 345977|1
saved as      345977 Mazda MX5 Cup GP Endurance - Interlagos.acreplay
```

Instead of `AC_091226-161203_R_ks_mazda_mx5_cup_vhe_interlagos_acf_gp_lfm.acreplay`,
you get the race number first, so the folder sorts by race and every replay is
searchable by ID, car or track.

## What it does

- Reads the race ID out of the server name while you are in an online session.
- When the session finishes (results screen), asks CSP's replay library to write
  the replay straight into `replay/` under that name — once per session.
- Shows what it is doing: server, race ID, car, track, and the last result.
- Keeps a log of every decision it made, in `logs/RaceSaver-events.txt`.

## Practice and qualifying

Practice servers carry no race ID, so **nothing is saved automatically** — you
save those by hand with the **Save replay now** button in the window, and they
come out with `manual` on the end:

```
practice server   lowfuelmotorsport.com | Mazda Cup | DRY Practice 3 EU | S24W9 #LFMPREU
manual save       2026-12-09 Mazda MX5 Cup Interlagos manual.acreplay
```

## What it never does

- **Never touches `replay/temp`.** No renaming, no moving, nothing. If a save
  fails, AC's own autosave file stays exactly where AC put it, under the name AC
  gave it, for you to find.
- Never saves a local/offline session.
- Never writes a file it cannot name.

## Requirements

- Assetto Corsa with **Custom Shaders Patch** — the save itself goes through
  CSP's shared replay library (`shared/ui/replay`), which is what lets the file
  land in `replay/` under our name in the first place.

## Install

Copy this folder to `assettocorsa/apps/lua/RaceSaver/`, then enable it from the
in-game apps list. The **Enabled** tick box in its settings window turns the
automatic saving off; the manual button keeps working either way.

## Troubleshooting

Every decision is appended to `logs/RaceSaver-events.txt` (next to `ac.log` in
your `Documents/Assetto Corsa/logs/`), which survives AC restarting — CSP
overwrites `ac.log` on every launch, so that file is the one to read when a race
did not get saved.

## Tests

```sh
lua tests/run.lua     # offline: stubs the AC/CSP surface, uses a temp folder
```

It needs nothing but a plain Lua interpreter (5.x or LuaJIT) and never touches
your real replay folders.

## License

MIT — see [LICENSE](LICENSE).
