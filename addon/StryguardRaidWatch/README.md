# Stryguard Raid Watch

For when you're levelling an alt but would hop to your main for a raid. Raid Watch keeps an eye on the
group finder's **Raids** and on chat while you play, and tells you when a raid group is forming:
a raid-warning line on screen, a sound, a flash of the game's taskbar icon (if you're tabbed out), a chat
line, and a small window with the groups.

## Install

Copy this `StryguardRaidWatch` folder into
`C:\Program Files (x86)\World of Warcraft\_forever_\Interface\AddOns\` and restart the game.

## Turning it on and off

- `/raidwatch off` stops the alerts, `/raidwatch on` starts them again. `/raidwatch off 30` snoozes for 30 minutes.
- The **Alerts: on/off** button in the window does the same, and so can a key: Options, Keybindings,
  AddOns, "Turn raid alerts on or off".
- It goes quiet by itself while you're in a raid (`/raidwatch inraid on` to keep it watching).
- The setting is shared by all your characters.

## How it looks for raids

The game doesn't let an addon search the group finder on a timer: a search has to come from a key press
or a click. So about once a minute (`/raidwatch every 90` to change it) **the next key you press or click
you make** runs one Raids search, the way LFG Forever's Search button would. While you're levelling that's
all the time. It doesn't search in combat, while the group finder window is open, or for two minutes after you
ran a search yourself (so it doesn't swap your results under you).

It also reads:
- **every search anyone runs** on your client (yours, LFG Forever's, Blizzard's), and
- **chat**: trade, LFG, world and guild chat, for posts like "LFM Ony need heals" or "Forming Barrow Deeps 14/20 /w me".
  A post needs a raid's name or nickname and an "LFM / need / forming / /w me" kind of word; "LF ony" from a
  player looking for a group doesn't count. `/raidwatch chat off` turns this off.

If the game still refuses the search on your client, Raid Watch says so once, stops searching, and keeps
alerting from chat and from your own searches.

A group alerts once. It alerts again only if it disappears and comes back half an hour later.

## The window

`/raidwatch` opens it. Each raid group shows the raid, members out of its size, tanks / healers / damage
(blue / green / red), bosses already down, how long ago it was listed, the leader (in class colour) and its
note. Hover for the class makeup, the bosses defeated and the whole note. One-person listings that don't say
they're forming are greyed out (`/raidwatch solo on` to be alerted for those too).

- **Ask** whispers the leader to ask for a spot. Set your main with `/raidwatch main Old Iron` (log in on it once
  so the addon learns its class and level) and your role with `/raidwatch role healer`. From the alt it says:
  "Hi! Any room in Onyxia's Lair for Old Iron (60 Warrior, healer)? I'm on an alt right now and can log over."
  Write your own with `/raidwatch msg ...` using %raid% %main% %level% %class% %role%.
- **Whisper** opens a whisper to the leader so you can type your own.
- **x** hides that group.
- **Search now** looks straight away.

## All the commands

`/raidwatch` (or `/rwatch`) then:
`on`, `off`, `off <minutes>`, `search`, `status`, `help`, `main <name>`, `role tank|healer|dps|none`, `msg <text>`,
`every <seconds>` (30 or more), `raid <name>` (watch or skip a raid), `min <n>` (fewest members),
`chat`, `solo`, `sound`, `popup`, `flash`, `warn`, `inraid` (each `on`/`off`), `test` (a pretend group), `clear`
(forget every group seen).
