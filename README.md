# DotRange

<p align="center"><img src="docs/dotrange_logo.png" alt="DotRange logo" width="256"></p>

World of Warcraft addon (Retail 12.1.7, Midnight) that shows the distance to your current target in three range levels: as colored boxes (default), as a level bar or as rings. Made for melee classes and specializations, plus Devourer Demon Hunter.

| Boxes | Color (default) | Meaning |
|---|---|---|
| 3 | Green | Melee range (~5 yd) |
| 2 | Yellow | Medium distance (~13–30 yd, depending on class) |
| 1 | White | Target visible, but further away |
| 0 | Dark | No target / target not visible |

<!-- Screenshot: display in combat -->
<!-- Screenshot: settings menu -->
<!-- Screenshot: Edit Mode with the DotRange dialog -->

## Features

- **Three range levels** for melee range, medium distance and "visible but far away", with class-specific range checks
- **Display styles:** boxes (default), a level bar with optional text below it (Melee, Medium, Visible), or three rings around a center point with melee range on the inside
- **Devourer Demon Hunter:** own range levels for the ranged Devourer specialization (25, 30 and 35 yd)
- **Edit Mode:** move the display in WoW's Edit Mode, position saved per layout, scale slider, option to lock it; a sample of the selected style at melee range is shown there
- **Visibility:** always, only in combat, only in instances, or only in a group; optionally hidden in vehicles; always hidden during pet battles
- **Target options:** hide without a target, show only for hostile targets
- **Sound when leaving melee range:** optional sound in combat when your target leaves melee range; choose a WoW sound or any LibSharedMedia sound, and the sound channel
- **Flash when leaving melee range:** optional visual signal with the same rules as the sound: the boxes pulse white, the level bar shakes, the rings send out a red ring
- **Automatic hiding** for classes and specializations without matching spells
- **Appearance:** display style, colors for every range level, inactive level and border; size, border width, scale, opacity
- **Profiles:** settings per character, copy them from another character
- **Mythic+ statistics:** at the end of a Mythic+ run, a small window shows how much of your combat time your target was in range: the total as a large number, then every section (trash, each boss) as a bar with a marker for your best, compared with your best and average in that dungeon
- **Languages:** English and German

## Installation

Install DotRange from [CurseForge](https://curseforge.com/project/1709677) (for example with the CurseForge app), or download the zip from the [Releases](../../releases) page and extract it to `World of Warcraft\_retail_\Interface\AddOns\`.

The zip contains all required libraries. A plain copy of the repository does **not** work, because the libraries are only added by the packager.

### Updating from an older version

Your settings from DotRange 2.x are taken over automatically on the first start of 3.0. Your previous position is used as the starting position in every Edit Mode layout.

Extracting the new version over an old one leaves files behind that DotRange no longer uses. They are not loaded and can be deleted from the `DotRange` folder:

- `Config.lua` (settings window from 3.0.0-alpha.1)
- `DotRange.lua` (DotRange 2.x)

Alternatively, delete the whole `DotRange` folder before extracting the new version. Your settings are stored elsewhere (in `WTF`) and are kept.

## Usage

- **Settings:** type `/dotrange` or open *Settings > AddOns > DotRange*. Changes apply immediately. The settings cannot be opened during combat.
- **Position:** open WoW's Edit Mode (*Esc > Edit Mode*) and drag the DotRange frame. Clicking it opens a dialog with a scale slider and a *More settings* button. The position is saved per Edit Mode layout. With *Lock* enabled, the frame cannot be moved, not even in Edit Mode. Outside Edit Mode, mouse clicks always go through the display.
- **Edit Mode preview:** in Edit Mode the display always shows the selected style at melee range, regardless of target, visibility rules and automatic hiding, so you can place it without a target.
- **Display style:** under *Appearance*, choose *Boxes* (default), *Level bar* or *Rings*. All styles use the same range levels, colors, size, scale, opacity and border. For the level bar, *Show text* (on by default) adds the current level below the bar; without a target, no text is shown.
- **Visibility:** always, only in combat, only in instances, or only in a group; optionally hidden in vehicles; always hidden during pet battles.
- **Target:** optionally hidden without a target, and optionally only shown for hostile targets.
- **Classes without matching spells:** if your character knows none of the spells below (for example a mage or a Beast Mastery hunter), the display is hidden automatically and the settings show a note. This is checked again when you change your specialization or talents.
- **Sound when leaving melee range** (off by default): in combat, a sound plays when your target leaves melee range (3 boxes → fewer boxes). It never plays outside combat or in Edit Mode, and after a sound no further sound plays for 1 second. With *Also on target change* off (default), no sound plays if the range is lost because you changed your target, have no target, or your target died. Choose the sound and the sound channel (Master, Effects, Dialog, Music, Ambience; default Master) and test it with *Preview*.
- **Flash when leaving melee range** (off by default): the display flashes under the same rules as the sound, and you can switch the sound and the flash on and off separately. *Also on target change* applies to both, and after a sound or flash nothing plays for 1 second. Test it with *Preview flash*.
- **Sounds:** the list shows WoW sounds first (Raid Warning, Ready Check, Alarm Clock 2, Alarm Clock 3, Raid Boss Emote, PvP Queue Ready), then every sound that other addons register with LibSharedMedia (for example the SharedMedia addon). If the selected sound is no longer available, Ready Check is played instead.
- **Profiles:** settings are stored per character; copy them from another character or reset them.

### Settings

- **General:** hide without target, only for hostile targets, visibility, hide in vehicles, lock, reset position, leaving melee range (sound, flash, also on target change, sound, sound channel, preview, preview flash), debug mode
- **Appearance:** display style, show text (level bar), colors (melee, just outside, medium distance, inactive, border), size, border width, scale, opacity
- **M+ statistics:** record statistics, show window at the end of the run, show last run, overview per dungeon, reset statistics
- **Profiles:** switch, copy from another character, reset

## Commands

| Command | Effect |
|---|---|
| `/dotrange` | Open the settings |
| `/dotrange help` | List the commands |
| `/dotrange check` | Print the range check for the current target in the chat |
| `/dotrange stats` | Show the M+ statistics window of the last run |
| `/dotrange stats reset` | Reset the M+ statistics of this character (type it twice, or add `confirm`) |
| `/dotrange debug on\|off\|clear\|status` | Debug log (`DotRangeDebugLog` in SavedVariables, off by default) |

## How it works

The distance is determined with `C_Spell.IsSpellInRange` and class-specific spells. Each range level has several candidates; one of them being in range is enough. Spells your character does not know (other specialization, talent, form) return no result and are ignored.

| Class | Melee | Medium distance |
|---|---|---|
| Warrior | Pummel | Taunt (30 yd), Charge (8–25 yd) |
| Rogue | Kick | Shadowstep (25 yd), Pistol Shot (20 yd) |
| Paladin | Rebuke, Crusader Strike | Hand of Reckoning (30 yd) |
| Monk | Spear Hand Strike | Provoke (30 yd) |
| Death Knight | Death Strike | Death Grip (30 yd) |
| Demon Hunter | Chaos Strike, Shear, Disrupt | Throw Glaive (30 yd), Torment (30 yd) |
| Hunter (Survival) | Muzzle, Raptor Strike | Harpoon (8–30 yd) |
| Druid (Cat/Bear) | Shred, Mangle | Growl (30 yd), Skull Bash (13 yd) |
| Shaman | Stormstrike, Lava Lash | Wind Shear (30 yd) |

### Devourer Demon Hunter

The Devourer specialization is a ranged specialization and has its own range levels. They replace the Demon Hunter list above for this specialization only:

| Boxes | Spell | Range |
|---|---|---|
| 3 | Consume | 25 yd |
| 2 | Disrupt | 30 yd (Devourer) |
| 1 | Voidblade | 35 yd |
| 0 | — | target further away than 35 yd |

For Devourer, a single box always means "Voidblade in range". There is no fallback to "target visible": beyond 35 yd, all boxes are inactive. `/dotrange check` shows which range levels are active.

## Mythic+ statistics

During a Mythic+ run, DotRange measures how much of your combat time your target was in melee range, that is, how long the display would show 3 boxes (for Devourer: Consume, 25 yd). The measurement runs in the background, even while the display itself is hidden.

- **Counted time:** only while you are in combat, alive, and have a target that is not yourself and can be attacked. Time between boss pull and boss end counts as *bosses*, everything else as *trash*.
- **Sections:** like WarpDeplete, the run is split into sections in the order you play them: trash, first boss, trash, second boss, and so on. Trash counts towards the next boss you pull ("trash before …"); trash after the last boss is a separate section. A wipe and the next attempt count as the same boss section. Boss names come from the encounter, the dungeon journal or the scenario objectives; if none is readable, the boss is shown as "Boss N".
- **End of the run:** after the key is completed, a window lists every section with its percentage in range and your best for that section, followed by the total with best, average and number of runs, and a line with bosses, trash and counted combat time. Values of 90 % or more are green, 75 % or more yellow, below that red. A new best is highlighted. If you are still in combat, the window appears when combat ends.
- **Rating:** only completed runs with at least 30 seconds of counted time are stored. Bosses, trash and each section are only rated with at least 10 seconds each; otherwise "–" is shown. Runs that are reset or left before completion are shown with the note "Aborted, not rated" and are not stored.
- **Reload:** a `/reload` during the run does not lose the measurement; it continues afterwards.
- **Storage:** the statistics are stored per character and dungeon (not in the profile, so copying a profile does not copy statistics). The keystone level of the last run is shown, but runs are not separated by level.

<!-- Screenshot: M+ statistics window -->

## Known limitations

- **Friendly targets:** the spells only work on hostile targets, so friendly targets show at most 1 box. Enable *Only for hostile targets* to hide the display for them.
- **Secret values (Midnight):** in tests, the range check was readable in combat, in the open world and in dungeons. Should the game ever return it as a protected ("secret") value, DotRange treats it as out of range instead of causing an error.

## Development

Libraries are fetched by the [BigWigs packager](https://github.com/BigWigsMods/packager) from `.pkgmeta` and are not part of the repository: LibStub, CallbackHandler-1.0, AceDB-3.0, AceDBOptions-3.0, AceGUI-3.0, AceConfig-3.0, LibEditMode.

### Releases

Pushing a tag `v*` (for example `v3.0.0`, test builds `v3.0.0-alpha.N` or `v3.0.0-beta.N`) starts `.github/workflows/release.yml`. It builds a zip with all libraries, publishes it as a GitHub release and uploads it to [CurseForge](https://curseforge.com/project/1709677).

**CurseForge upload:** the packager uploads to CurseForge because both a token and a project ID are present:

- the project ID is set in `DotRange.toc` (`## X-Curse-Project-ID: 1709677`),
- the API token is stored as the Actions secret **`CF_API_TOKEN`** (*Settings > Secrets and variables > Actions*) and passed to the packager by the workflow. A new token can be created at <https://authors.curseforge.com/#/settings/api-tokens>.

## License

MIT, see [LICENSE](LICENSE).
