# Changelog

## Unreleased

### Added

- **Display styles:** new setting *Display style* under *Appearance*. Besides the familiar boxes (still the default), you can choose a *Level bar* with three segments or *Rings*, three rings around a center point with melee range on the inside. All styles use the same range levels, colors, size, scale, opacity and border, and Edit Mode shows the selected style at melee range.
- **Level bar text:** the level bar can show the current level below the bar (Melee, Medium, Visible). Use *Show text* to switch it off; it is on by default.
- **Flash when leaving melee range** (off by default): a visual signal under the same rules as the sound. It only plays in combat and never in Edit Mode, *Also on target change* applies, and nothing plays for 1 second afterwards. The boxes pulse white, the level bar shakes and the rings send out a red ring. Sound and flash can be switched on and off separately, and *Preview flash* shows the effect.
- **Mythic+ window tooltips:** hover over a section or over the total to see this run, your best, your average and the number of runs. A new best also shows your previous best, as long as it is still known from the current session. The tooltip also marks your first rated run and sections that are too short to be rated.

### Changed

- **Mythic+ window:** the end-of-run window now shows the result first. The title reads "Time on target", followed by your total as a large number with a short explanation, and then your best, average and number of runs. Every section is shown as a bar in its result color, with a white line marking your best for that section, and trash sections are shown in gray. A new best for a section is marked with a small gold "new" next to its percentage. A short legend explains the bars and markers. Measurement and ratings are unchanged.
- The *Box size* setting is now called *Size*, because it applies to all display styles.
- The settings section for the sound is now called *Leaving melee range* and also contains the flash.

## 3.3.1

### Added

- **LibSharedMedia sounds:** the sound for leaving melee range can now also be any sound that other addons register with LibSharedMedia. The list shows WoW sounds first, then LibSharedMedia sounds.
- Two more sound channels: Music and Ambience.

### Changed

- The WoW sounds on offer are now Raid Warning, Ready Check, Alarm Clock 2, Alarm Clock 3, Raid Boss Emote and PvP Queue Ready. Sounds that are not available in the game are not listed.
- Map ping and Boss whisper warning are no longer available. If you had selected one of them, Ready Check is used instead. Your other sound settings are kept.
- If the selected sound can no longer be played (for example because the addon that provided it was removed), Ready Check is played instead, and the settings show the sound as *missing*.

## 3.3.0

- **Sound when leaving melee range** (off by default): in combat, DotRange can play a sound when your target leaves melee range (3 boxes → 2, 1 or 0 boxes). It never plays outside combat or in Edit Mode. After a sound, no further sound plays for 1 second.
- **Also on target change** (off by default): when off, no sound plays if melee range is lost because you changed your target, have no target, or your target died. After a target change, only the next change in range counts.
- Choose from six WoW sounds (Ready check, Raid warning, Boss emote warning, Boss whisper warning, Alarm clock, Map ping) and the sound channel (Master, Effects, Dialog), with a *Preview* button. If a sound is missing in the game, the Ready check sound is used.
- Existing profiles keep working; the new settings start with their defaults.

## 3.2.3

- Compatible with patch 12.1.7 (Interface 120107)

## 3.2.2

- Compatible with patch 12.1.5 (Interface 120105)
- The addon version is shown in the settings

## 3.2.0

- **M+ statistics per section:** the end-of-run window now lists every section in the order you played it, like WarpDeplete: trash, first boss, trash, second boss, and so on, each with its percentage in range and your best for that section. Trash counts towards the next boss you pull; trash after the last boss is a separate section. A wipe and the next attempt count as the same boss section.
- Boss names come from the encounter, the dungeon journal or the scenario objectives; if none is readable, the boss is shown as "Boss N". The dungeon journal window is never opened.
- Sections are stored per character and dungeon, with best, average and last value. Existing statistics remain valid.
- **Fixed:** the window could show "Unknown dungeon". The start event reports the instance ID, not the keystone dungeon ID. The dungeon is now always taken from the active keystone (or from the completion info at the end of the run), with the instance name as a fallback.
- Statistics recorded with 3.1.0 under the instance ID are moved to the correct dungeon automatically (merged if both exist).
- The window adapts its height to the number of sections and has wider columns.

## 3.1.0

- **Mythic+ statistics "time in range":** during a Mythic+ run, DotRange measures how much of your combat time your target was in melee range (3 boxes; for Devourer: Consume). At the end of the run, a small window shows the result for total, bosses and trash, compared with your best and average in that dungeon. New bests are highlighted.
- Only completed runs with at least 30 seconds of counted combat time are stored, per character and dungeon. Aborted runs are shown but not stored. The measurement continues after a `/reload`.
- New settings tab *M+ statistics*: record statistics, show window at the end of the run, show last run, overview per dungeon, reset statistics.
- New commands: `/dotrange stats` and `/dotrange stats reset`.
- **Devourer Demon Hunter:** own range levels, see 3.1.0-alpha.1 below.

## 3.0.3

- Addon icon in the AddOns list.

## 3.1.0-alpha.1

Pre-release.

- **Devourer Demon Hunter:** the new ranged Devourer specialization gets its own range levels: 3 boxes with Consume in range (25 yd), 2 boxes with Disrupt (30 yd), 1 box with Voidblade (35 yd). Beyond 35 yd, all boxes are inactive. For the other Demon Hunter specializations nothing changes; Disrupt stays in their melee list.
- DotRange is now made for melee classes and specializations, plus Devourer Demon Hunter.
- Range levels are chosen per specialization and updated when you change your specialization.
- Automatic hiding and `/dotrange check` take the Devourer range levels into account; `/dotrange check` also shows the current specialization.

## 3.0.1

- DotRange is now available on CurseForge.

## 3.0.0

DotRange 3.0 keeps the familiar three boxes and range logic of 2.1 and brings a settings menu, WoW Edit Mode support, visibility rules, profiles and an English and German translation.

### Features

- **Three boxes** show the distance to your target: 3 green boxes in melee range, 2 yellow boxes at medium distance, 1 white box when the target is visible but further away. The range check uses several class-specific spells; one of them being in range is enough.
- **Edit Mode:** move the display in WoW's Edit Mode (*Esc > Edit Mode*); the position is saved per layout. The Edit Mode dialog has a scale slider and a *More settings* button. An optional lock prevents moving, even in Edit Mode. While editing, a sample with three green boxes is shown, regardless of target and visibility rules.
- **Settings menu** under *Settings > AddOns > DotRange* or with `/dotrange`. All changes apply immediately.
- **Visibility:** always, only in combat, only in instances, or only in a group; optionally hidden in vehicles; always hidden during pet battles.
- **Target options:** hide without a target; new option to show the display only for hostile targets.
- **Automatic hiding:** if your character knows none of the spells used for the range check (for example a mage or a Beast Mastery hunter), the display is hidden and the menu shows a note. This is checked again when your specialization or spells change.
- **Appearance:** colors for melee, just outside, medium distance, inactive boxes and border; box size, border width, scale and opacity.
- **Profiles:** settings are stored per character; copy them from another character or reset them.
- **Languages:** English and German.
- **Debug mode** (off by default) that writes a log to the SavedVariables; `/dotrange check` prints the range check for the current target in the chat.

### Changes since 2.1

- Your settings from 2.x are taken over automatically on the first start. Your previous position becomes the starting position in every Edit Mode layout.
- The display is moved in Edit Mode only. Outside Edit Mode, mouse clicks always go through it.
- The old settings window has been replaced by the settings menu.
- `/dotrange` opens the settings instead of showing or hiding the display. The previous `/dotrange debug` output is now `/dotrange check`.
- Leftover files from older versions (`Config.lua`, `DotRange.lua`) are no longer loaded and can be deleted from the `DotRange` folder.

### Changes since 3.0.0-alpha.2

- Edit Mode support (LibEditMode) with position per layout, scale slider, *More settings* button, lock and a sample display.
- Moving the display with the mouse outside Edit Mode has been removed.
- New menu options: *Scale* and *Reset position*.

## 3.0.0-alpha.2

Pre-release.

- New settings menu under *Settings > AddOns > DotRange* (AceConfig), opened with `/dotrange`. All changes apply immediately. The old settings window has been removed.
- Profiles: switch, copy from another character, or reset (AceDBOptions).
- Visibility: always, only in combat, only in instances, or only in a group; optionally hidden in vehicles; always hidden during pet battles.
- New option *Only for hostile targets* (off by default).
- If your character knows none of the spells used for the range check, the display is hidden automatically and the menu shows a note. This is checked again when your specialization or spells change. With only medium-range spells, the display shows at most 2 boxes.
- Debug mode can also be switched on and off in the menu.
- The chat message for classes without spells on login has been replaced by the note in the menu.

## 3.0.0-alpha.1

Pre-release. The display works as in 2.1.

- The addon is now split into several files and uses AceDB-3.0 for its settings (still per character by default).
- Settings from 2.x (`DotRangeCharDB`) are taken over automatically on the first start. The old data is kept and only marked as migrated.
- English is the default language, German is included as a translation.
- `/dotrange` now opens the settings. `/dotrange help` lists the commands. Showing and hiding the display with `/dotrange` has been removed.
- The previous chat output of `/dotrange debug` is now `/dotrange check`.
- New debug mode (`/dotrange debug on|off|clear|status`, off by default) that writes a log to the SavedVariables. Protected ("secret") values are never stored.
- All range and unit checks are protected against errors and secret values.
- Releases are published as a zip file that includes all required libraries.
- License: MIT.

## 2.1

- Several candidate spells per class and specialization; hunter spell ID fixed, warrior gap between 5 and 8 yards closed, druid and shaman added
- Locked display lets mouse clicks through; position no longer stored twice
- Option "Hide without target"; reset refreshes the open settings window
- Protection against secret values (Midnight 12.0)
