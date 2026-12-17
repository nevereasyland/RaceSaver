# Race Saver

Saves your online LFM race replay under a name you can actually find: the race ID.

Instead of `AC_091226-161203_R_ks_mazda_mx5_cup_vhe_interlagos_acf_gp_lfm.acreplay`
you get:

    345977 Mazda MX5 Cup GP Endurance - Interlagos.acreplay

## What it does

- Picks the race ID out of the server name while you're online.
- When the session ends, waits until you've stopped — parked, or teleported to
  the pits — then writes the replay into `replay/`.
- Never saves practice or qualifying automatically. Practice and qualifying can 
  still be found in `replay/temp`, the autosave location, if you want them.
- Never touches `replay/temp`.

## Trimming the folder

Settings has a limit on how many replays stay in `replay/`. Save while you're
over it and the oldest go until you're back under — races and practice replays
alike. `0` (the default) keeps everything; **Apply limit now** trims straight
away.

`replay/temp` and local replays are never counted and never removed.

## Install

Grab the `.zip` from the [latest release](https://github.com/nevereasyland/RaceSaver/releases/latest).

- **Content Manager:** drag the zip anywhere onto the window, press **Install**.
- **By hand:** extract it into your AC root — the folder with `AssettoCorsa.exe`.

Restart AC, switch **Race Saver** on in the apps list, done.

Keep the game's autosave on (`cfg/replay.ini`, `[AUTOSAVE] ENABLED=1`) as a
fail-safe — it keeps a couple of replays in `replay/temp` just in case.

## If a race didn't save

`logs/RaceSaver-events.txt` in `Documents/Assetto Corsa/logs/` records every
decision it made, and it survives AC restarting.

## License

MIT — see [LICENSE](LICENSE).
