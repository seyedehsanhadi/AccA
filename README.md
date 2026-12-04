# Advanced Charging Controller App (AccA)

AccA is an Android app for rooted phones. You set charge limits, save them as profiles and schedule changes. Everything happens in normal app screens. Terminal commands still work too, for example in Termux (a free terminal app for Android).

AccA controls ACC (Advanced Charging Controller). ACC is a module, an add-on installed through your root manager. It watches your battery and stops or starts charging at your limits. ACC must be installed first, because AccA does not bundle or install it.

This AccA is a fork (an independently maintained copy) of the original AccA by MatteCarra and Squabbi. It works with the ACC fork from the same maintainer. The original ACC is by VR-25.

> **Before you start**
>
> First-time users: leave Shutdown capacity (the battery level where the phone turns itself off while not charging) above 0 (the default is 5) and use a switch from Find my charging switch (see Words used in this guide for these terms).
>
> - Shutdown capacity 0 turns off auto power-off. The battery can then drain too low (a deep discharge) and may become hard to recharge or boot.
> - A drain-type switch discharges the battery to hold your limit. With shutdown 0, this risks deep discharge too.

## Contents

- [Words used in this guide](#words-used-in-this-guide)
- [Requirements](#requirements) and [Install](#install)
- Main screens
  - [Dashboard](#dashboard)
  - [Profiles](#profiles)
  - [Schedules](#schedules)
  - [Config editor](#config-editor)
  - [Find my charging switch](#find-my-charging-switch)
  - [Logs and diagnostics](#logs-and-diagnostics)
  - [Quick settings tiles and widget](#quick-settings-tiles-and-widget)
  - [Scripts](#scripts)
  - [Import and export](#import-and-export)
  - [App settings](#app-settings)
- [Advanced (most users never need this)](#advanced-most-users-never-need-this)
- Troubleshooting
  - [Startup dialogs](#startup-dialogs)
  - [The daemon is not running](#the-daemon-is-not-running)
  - [Settings are not applying](#settings-are-not-applying)
  - [Charging does not stop at your limit](#charging-does-not-stop-at-your-limit)
  - [Battery not charging at all](#battery-not-charging-at-all)
  - ["ACC module not found"](#acc-module-not-found)
  - ["Root access required" or "No Root"](#root-access-required-or-no-root)
  - [Schedules do not run](#schedules-do-not-run)
- [Links](#links) and [License](#license)

## Words used in this guide

- Root: full control over your phone's system.
- Root manager: the app that grants root, such as Magisk or KernelSU.
- ACC: the module that does the charge limiting. AccA is its remote control.
- Daemon: ACC's small background service that enforces your limits.
- Profile: a saved set of charge settings.
- Schedule: a rule that applies a profile at a set time or on boot.
- DJS (Daily Job Scheduler): a small add-on that runs jobs at set times.
- Charging switch: the phone setting that ACC flips to stop and start charging.
- Drain-type switch: a charging switch that discharges the battery to hold your limit.
- Shutdown capacity: the battery level where the phone turns itself off while not charging.

## Requirements

You need a rooted Android phone and a root manager, such as Magisk or KernelSU.

- AccA version 2.0.1-rc25.
- Android 4.1 (API 16) or newer.
- Needs ACC v2025.5.18-6.5.1-rc26 or newer from this fork (github.com/seyedehsanhadi/acc). About in the 3-dot menu shows the ACC version.

Read [ACC's README](https://github.com/seyedehsanhadi/acc). All of ACC's disclaimers and warnings apply to AccA too.

## Install

Install in this order:

1. Your root manager.
2. The ACC module zip from the [ACC releases page](https://github.com/seyedehsanhadi/acc/releases). Flash it in your root manager (Magisk: Modules, then Install from storage; KernelSU and APatch: Module, then Install).
3. The AccA APK (the app's install file) from the [AccA releases page](https://github.com/seyedehsanhadi/AccA/releases).
4. Open AccA and grant root.

What you will see:

- A root prompt from your root manager. Tap Grant (the wording can differ by root manager).
- If ACC is missing, the "ACC module not found" screen. See [its fix](#acc-module-not-found).
- If all is well, the Dashboard says "ACC Daemon is Running". If it does not, see Troubleshooting.

## Main screens

### Dashboard

The Dashboard shows your battery capacity, temperature and current profile. The ACC Daemon card shows "ACC Daemon is Running" or "ACC Daemon is Not Running". Use its Start or Stop button to start or stop the daemon. Restart restarts it.

Stopping asks "Stop ACC daemon?". It warns that ACC will stop enforcing your charge limit until you start it again. Charging then turns back on, unless the battery is already at or above your stop level or too hot.

"Charge once to #%" charges one time to a level you pick (20 to 100%). It ignores your limit, for example before a trip. Below your limit, it holds that level until you unplug. "End charge once" in the same dialog cancels it and brings your saved limit back.

While charging, the Dashboard also shows the power coming from the charger.

The "Find my charging switch" button opens the [finder](#find-my-charging-switch). "Reset battery stats" resets the battery stats and shows "Battery stats reset", or "Could not reset battery stats" if it failed.

The Battery card lists Status, To battery (shown as "Current Now" when the battery is not charging), Temperature, Voltage and Health. Units follow Settings, Units of measure (defaults: Celsius and Fahrenheit, mA, V). Status also shows the level, for example "Charging · 80%". The current row shows current and power, for example "412 mA · 2.1 W". Status uses these words:

- Charging: the battery is filling.
- Idle: plugged in, the battery is resting (held or full).
- Bypass: plugged in, the phone runs on the charger.
- Standby: unplugged.
- Discharging, or Draining: the battery is going down. "Draining to N%" means it is going down to your firmware limit.
- Full: the battery is full.
- Unknown: the status could not be read.

When a charger is plugged in, a "From charger" line shows its volts, amps and watts, plus a speed class while charging, for example "From charger: 9.0 V · 1.50 A · 13.500 W · Fast charge". When ACC cannot measure the charger, it shows "From charger: ~13.500 W or more (Fast charge, approximate)". A reason such as "your Max current cap is applied" or "slowed by heat" may follow. While ACC holds the battery, the line ends with "W input" and has no speed class.

"Manual lock — protected" appears when you pinned the charging switch yourself, so ACC will not replace it. On phones with a firmware limit, the card also shows "Firmware limit: N% – M%".

### Profiles

The Profiles screen lists your saved profiles. A new install has one, called Default. If you delete every profile, the screen shows "No Profiles".

- Tap a profile, or swipe it left or right, to apply it. A message with an Undo button stays for 10 seconds. Undo puts your previous settings back.
- Long press a profile to edit it.
- The menu button on a profile gives Edit, Rename and Delete. Delete asks you to confirm first, because it cannot be undone.

The last settings you applied stay after a reboot. ACC starts by itself at boot, and AccA only makes sure the daemon is running. It also starts DJS and the status bar meter, if you use them. AccA also does this after an AccA update, and it starts ACC before you unlock the phone after a reboot. It does not re-apply a profile, unless a schedule uses "Execute on boot" (see [Schedules](#schedules)).

"Custom settings" means the current settings match no saved profile. Change a setting while a profile is selected and AccA asks what to do. You can choose "Update profile" or "Keep profile, go custom".

To create a profile:

1. Tap the add button on the Profiles screen.
2. The config editor (the screen where you edit ACC's settings) opens as "Profile creator", with ACC's default settings. Set your values and save.
3. Enter a "Profile name" and tap Save. The name cannot contain \ / : * ? " < > |, and the same rule applies when you rename a profile.

### Schedules

A schedule applies a profile at a time you set, or on boot. The Schedules list shows each one, for example "Boot job scheduled". Each schedule has an on/off switch and a menu with Edit and Delete.

To create a schedule:

1. Tap the add button on the Schedules screen. If DJS is off, AccA shows "DJS required" and offers "Open Settings", where the checkbox is called "Djs".
2. In the "Create schedule" dialog, enter a schedule name.
3. Pick a saved profile, or "New custom config" to make new settings.
4. Choose a type: Recurrent, Run once or Run on boot.
5. Pick a time. Recurrent and Run once also have an "Execute on boot" checkbox. Run on boot has no time.
6. For "New custom config", the config editor opens as "Schedule creator". Set your values and save.

The edit dialog offers "Keep current config", "Edit current config" or "New custom config".

Schedules need the DJS add-on. If it is missing when you open the Schedules tab, AccA shows "DJS is Required" with an Install button.

On KernelSU and APatch, DJS boot support is experimental. If a boot fails, DJS turns itself off so your phone can start.

### Config editor

The ACC config editor holds all your charge settings. The menu offers Restore to default, Undo and Save.

Restore to default loads ACC's own default settings into the editor. Nothing is saved until you tap Save. Each card also has a restore icon, which undoes your changes on that card since you opened the editor. See [ACC's README](https://github.com/seyedehsanhadi/acc).

- Charging power control: charge more gently by limiting voltage or current. Not every phone supports it. It is off only when both AccVoltControl and AccCurrentMax are turned off in Settings, under Experimental Tools (see [App settings](#app-settings)).
  - "Edit current and voltage limits" opens a dialog. It has "Custom charging voltage limit" (Max voltage, 3700 to 4300 mV) and "Custom charging current limit" (Max current, in mA).
  - The current limit caps the charger input current. On a fast charger the battery can get more than the number you set.
- Prioritize battery idle mode: lets a supported phone draw power from the charger while charging is paused.
- Capacity Control: choose where charging stops and starts. Start with ACC's defaults: stop at 75%, start at 70%.
  - It has labels such as "Shutdown (if not charging) at:" and "Resume charging at:".
  - If the config holds voltage levels instead of percent, the pickers show millivolts (3001 to 5000 mV). A shutdown of 0 turns shutdown off. The cooldown percent picker is then disabled.
  - It also holds the charging switch ACC uses. You can edit it or add one. A new switch gets a live test first, so "Add Charging Switch" needs the charger plugged in. AccA refuses with "Plug in the charger to add a switch" otherwise.
  - You can also choose "Automatic (ACC picks a working switch each cycle)".
  - Automatic often cannot stop charging on its own. If your limit is ignored, run Find my charging switch.
- Temperature Control: pause charging when the battery gets too hot.
  - "Cooldown temp:" is 15 to 60 °C. It must be at least 3 °C below the max temperature. At or above it, the cooldown cycle starts.
  - The max temperature must be between 20 and 60 °C.
  - "Resume temp (°C):" is 15 to 60 °C. It must be below the max temperature, and at or below the cooldown temp.
  - The shutdown temperature must be between 40 °C and 70 °C.
- Cool Down: ease heat and battery stress by pausing charging in short bursts, for example 50 seconds on and 10 off.
  - "Start cooling down at %:" is on this card. Pick a battery level, or Off.
- Apply on Boot: runs your own settings once at each boot, usually to write values to control files. Leave it empty unless you need it.
  - Each entry has the form `file::value::default`. Example: `/sys/kernel/fast_charge/force_fast_charge::1::0`.
  - Add `--exit` at the end if you want the daemon to stop after it applies the settings. It is optional.
  - The edit dialog has a "clear" button and the hint "Leave blank to disable". It warns that entries run as root, so paste only commands you trust.
  - The info popup says: "It does NOT re-apply your charge limits, ACC does that automatically."
- Apply on Plug: keeps control files updated while the charger is connected. Useful for a custom max voltage or current on USB or wireless charging. Example: `wireless/voltage_max::9000000`.
  - Profile cards show these two as applyOnBoot and applyOnPlug. The editor rows show apply_on_boot and apply_on_plug. They are the same settings.
- Miscellaneous: has two toggles, "Reset battery stats on unplug" and "Reset battery stats on pause %".

### Find my charging switch

Each phone model has different charging switches, and not all of them work well. Find my charging switch runs AMPS (Adaptive Multi-device Probe & Selector) to test them for you.

It briefly pauses ACC and tests each switch one by one. Then it restores everything. It only suggests a switch. Nothing is locked until you tap "Apply this switch" or "Apply & Lock".

For best results, use a battery level of 40 to 80%, a cool phone, a good charger and the screen on. You can cancel at any time, and charging is restored.

1. When the finder opens, a "Before you start" dialog explains the test. Tap "Quick scan" (about 2 to 5 minutes) or "Deep scan" (every switch, lists all, about 5 to 15 minutes). Cancel closes it. A Quick scan starts at once. A Deep scan then asks you to pick "Standard" or "Highest accuracy", which also asks you to unplug the charger for a moment (about 10 to 20 minutes). Terminal equivalents: `acc -ss f --quick`, `acc -ss f --complete`, `acc -ss f --complete --unplug`.
2. When it ends, tap "Apply this switch" to use the result.

After a scan, the charging switch card in the config editor can offer "Change switch". In some states it also offers "Re-scan".

You can open the finder from the Dashboard button, or from the charging switch card in the config editor. Its menu has "Copy log" and "Share log file".

- "Apply this switch" is on the finder screen. "Apply & Lock" is on the config editor card.
- A verified result is pinned at once. An unverified result needs the charger plugged in, because AccA runs a live test first.
- A percent-cap result that is not proven asks you to re-run at a lower level, best between 40 and 80%.
- "See all N switches" lists every working switch. Pick one and Apply uses it.
- If nothing works, the finder shows "No reliable switch found". Try a stronger charger, or read the log. "Battery not ready" says why the scan did not start. If the saved result belongs to another device, run the finder again on this phone.

### Logs and diagnostics

Tap the Logs icon in the toolbar. The screen is titled Diagnostics. You can Copy or Share the log, or Refresh it. "Capture charging (60s)" is in the overflow menu (three dots) of that screen. It records a minute of charging. Tap it again to stop early.

"Report a problem" is the toolbar icon on the same screen. It starts a report. Pick one mode:

- Quick: pick this first. It covers almost everything, such as charging not stopping at your limit, a wrong level, or the app misbehaving. It gathers your charge settings and logs.
- Full: pick it only for a stubborn bug that a maintainer asks you to capture.

Both read your charging setup, ACC's own logs, and this app. They also read filtered Android and kernel messages about charging, battery and power. Full also reads all device properties and every app's permission denials. When the report is ready, tap Share. Then pick your messaging app or email.

### Quick settings tiles and widget

A tile is a button in your pull-down panel. A widget is a small panel on your home screen.

The daemon tile is named "Accd manager" in the tile editor. It shows "Daemon running", "Daemon stopped" or "No Root". "No Root" means AccA has no root access. Grant it in your root manager. Tap the tile to start or stop the daemon. Stopping has no confirmation. If you remove the tile, AccA starts the daemon.

The profile tile is named "Acc profile editor" in the tile editor. It shows "Profile: " followed by the current profile name, "Custom settings" if no saved profile is current, or "No Profiles" if you have none. Tap it to apply the next profile in the list. After the last one, it goes back to the first. If ACC does not accept the profile, the tile shows "An error has occurred" and the current profile does not change.

The battery info widget shows battery details. Tapping it opens a pop-up with buttons such as "Select profile" and "Setting Widget". The daemon button there starts or stops the daemon with no confirmation. "Setting Widget" opens a dialog with three tabs: Main, Text and Background. These settings let you choose what it displays, such as charging status, current, temperature, voltage and profile, and its text size and colors.

### Scripts

Scripts are your own saved shell scripts, which are short lists of commands your phone runs. The app ships 14 starter scripts, such as Daemon status, Battery Info, Enable charging and Disable charging. The screen shows "No Scripts" only if you delete them all. The add button (plus icon) opens "New script". It appears only when "Allow custom shell scripts" is on. Each script has a name, a description and the shell text.

Swipe a script right to run it, or left to run it silently. Long press a script and drag it to reorder. Open a script's menu to use these actions:

- Run, or Run (Silent)
- Edit
- Copy
- Rename
- Move up or Move down
- Delete

"Allow custom shell scripts" in Settings is off by default. While it is off, you can copy and rename existing scripts, and run the ones made only of acc commands. You cannot add new scripts or edit their commands.

While the setting is off, a script is blocked if it has anything other than plain `acc` commands. AccA shows "Blocked: this script is more than a plain acc command".

Turn the setting on only if you know what your script does. Scripts run as root, so they can change anything on your phone.

A script with a typing error usually has a quotation mark that was opened but never closed. Edit the script and fix it.

### Import and export

Import and Export are in the main menu. They act on the tab you have open, so on the Scripts tab they handle scripts. Use them to move profiles or scripts between phones or keep a copy.

- Export: select profiles. Then choose Share, Copy to clipboard or "Save as…".
- Select all and Deselect all are in the export menu.
- Import: choose "Load from AccA folder" for your saved exports.
- You can also choose "Load from Clipboard", or "Browse…" for a file from somewhere else.
- "Clear this list (nothing saved is deleted)" empties the import list only.

### App settings

Settings and About are in the overflow menu (three dots) on the main screen. About shows the AccA, ACC daemon and API versions, with project links.

The Settings screen has these options, among others. Defaults: update notifications on, battery percentage source ACC, status bar meter off, include pre-releases on, fast-charge guard on, headroom preset off, AccCurrentMax and AccVoltControl on, state refresh interval Off, allow custom shell scripts off, theme System default, debugging log Disable.

- Battery percentage source: choose ACC (the level ACC reads from the kernel, the default) or System (follows Android's status bar, including any Capacity Mask you set).
- Theme
- Language
- Debugging Log: Disable, Output to the console, or Output to file and console. Restart the app after you change it.
- Update notifications: a notification when a newer ACC or AccA version is available, with the changelog.
- Include pre-releases: also notify about beta and release-candidate builds. It is on by default. Off keeps you on stable releases only.
- Djs: tick to install and turn on DJS (off by default) for [Schedules](#schedules). Unticking it removes DJS.
- Check for updates: lists the latest AccA releases on GitHub (pre-releases only if that option is on). Tap one to open its APK download, or its release page if it has no APK, in your browser.
- "Show charging current in status bar": adds a live meter of the charging current to the status bar. "Meter style", "Status bar shows" and "Show battery temperature" change how it looks. The meter notification has a Stop button.
- Units of measure: tell AccA how to show current, voltage and temperature. Change these only if a number looks 1000 times too big or too small. On current ACC versions only the three Output unit rows can be changed. The Input rows are greyed out.
- Experimental Tools group:
  - AccCurrentMax and AccVoltControl: let AccA send the current and voltage limit commands. Turn them off if those commands freeze or restart your device, as on some MediaTek phones.
  - State refresh interval: how often the daemon republishes the data the app shows. It is the same as `acca -s ui_refresh=N`.
  - "Fast-charge guard" and "Fast-charge headroom preset": ACC's fast-charge options, the same as `acc --fcguard` and `acc --cdthr-preset`. The headroom preset appears only on phones that have the OPPO/OnePlus charger cool-down node. See ACC's README.
  - "Allow custom shell scripts": see [Scripts](#scripts).

On Android 13 and newer, AccA asks once for the notification permission when update notifications are on, and again if you turn them back on in Settings. If you deny it, Android shows no update notifications. An update notification has an "Update AccA" button when a newer AccA exists and an "Update ACC" button when a newer ACC exists. AccA also asks for this permission when you turn on the status bar meter.

ACC is a module you flash yourself, and AccA never installs or overrides it. Tap "ACC module" in Settings to check for a newer ACC version. AccA updates itself separately.

## Advanced (most users never need this)

### Blocked settings

This is a list of charge settings that are never written. A setting lands here when it crashed a scan, or when ACC blocked it. Each entry shows its path. Entries from a crashed scan also show the value that was being written. Reading or changing the list needs root.

- Tap an entry to select it. Then tap "Unblock selected" to remove the selected entries. Only entries from a crashed scan have an edit button.
- "Block a setting" adds one. Pick it from the settings found on your phone, or type a path.
- Use it only if you already know a setting is unsafe on your phone.
- "Unblock selected", "Select all / none" and "Clear all" are in the menu.
- Typing a path is advanced. A path is the file location of a phone setting. Example: /sys/class/power_supply/battery/input_suspend

Take care when unblocking. Anything that crashed your phone before can crash it again.

## Troubleshooting

| Symptom | Fix |
| --- | --- |
| Dashboard says "ACC Daemon is Not Running" | [Start the daemon](#the-daemon-is-not-running) |
| "Could not apply", or a setting does not stick | [Check the daemon](#settings-are-not-applying) |
| Charging goes past your limit | [Find my charging switch](#charging-does-not-stop-at-your-limit) |
| Battery does not charge at all | [Replug, then test switches](#battery-not-charging-at-all) |
| "ACC module not found" | [Flash ACC](#acc-module-not-found) |
| "No Root" | [Grant root](#root-access-required-or-no-root) |
| Schedule does not run | [Check DJS](#schedules-do-not-run) |
| "AccA could not start" or "Failed to Parse ACC Config" | [Startup dialogs](#startup-dialogs) |
| "ACC daemon not responding" | [Daemon not running](#the-daemon-is-not-running) |

### Startup dialogs

- "AccA could not start": ACC was found, but AccA could not load its controls. Tap "Retry". If it keeps happening, report it at github.com/seyedehsanhadi/AccA/issues/.
- "Failed to Parse ACC Config": AccA could not read ACC's config. "Load Default" tries the default configuration, and the dialog warns that AccA will not be functional with it. If the error stays, tap Share and send the stack trace with your ACC and AccA versions (3-dot menu, About) to the Telegram group.

### The daemon is not running

The Dashboard shows "ACC Daemon is Not Running". Use the button on that card to start it. If AccA shows "ACC daemon not responding", reboot, or reinstall ACC, then retry.

### Settings are not applying

Check that the daemon is running. If a switch in Settings cannot be applied, AccA shows "Could not apply. Is the ACC daemon running?" If ACC adjusts a temperature or capacity value you set, AccA may show the message ACC gives for it.

### Charging does not stop at your limit

Run Find my charging switch to pick a switch that works on your phone. If charging still does not stop, send a report. Open Logs, tap "Report a problem" and choose Quick. Then tap Share and send the file to us.

### Battery not charging at all

1. Unplug the charger and plug it in again.
2. Run Find my charging switch.
3. If it still does not charge, tap "Report a problem" in Logs and choose Quick. Then tap Share.

### "ACC module not found"

ACC is not installed. Download the ACC release from the same maintainer as AccA from the [ACC releases page](https://github.com/seyedehsanhadi/acc/releases). Flash it in Magisk, KernelSU or APatch. Then return to AccA and tap "Retry". The "Get ACC" button opens the ACC releases page.

### "Root access required" or "No Root"

AccA needs root to control charging. Grant it in Magisk, KernelSU or APatch, then tap "Retry". If you denied it by mistake, clear AccA's denial in your root manager's app list. Then tap "Retry".

"No Root" is the Quick Settings tile label. The app dialog is titled "Root access required". The same fix applies to "Could not extract AMPS" in Find my charging switch and to the no-root banner on Blocked settings.

### Schedules do not run

- Schedules need DJS. Make sure it is enabled in Settings. See [Schedules](#schedules).
- Check that the daemon is running.
- If you see "DJS Installation Failed!", share the log from Logs. See the KernelSU and APatch note in Schedules.

## Links

- Download AccA: [AccA releases](https://github.com/seyedehsanhadi/AccA/releases)
- AccA source: https://github.com/seyedehsanhadi/AccA
- [Telegram group](https://t.me/+hU1oF-BCf5hmM2Rk)
- Translations: [CrowdIn](https://crowdin.com/project/advanced-charging-controller/)

## License

Copyright 2019-2021, [MatteCarra](https://github.com/MatteCarra/), [Squabbi](https://github.com/Squabbi/), [VR25](https://github.com/VR-25/) (original projects)
Copyright 2026, [Seyed Ehsan Hadi](https://github.com/seyedehsanhadi/) (AccA fork changes and AMPS)

The bundled CircleProgressBar is Copyright 2015-2019 dinuscxj, licensed under Apache 2.0. Its license text is included in `app/src/main/assets/Apache-2.0.txt` and in the APK.

This program is free software: you can redistribute it and/or modify
it under the terms of the GNU General Public License as published by
the Free Software Foundation, either version 3 of the License, or
(at your option) any later version.

This program is distributed in the hope that it will be useful,
but WITHOUT ANY WARRANTY; without even the implied warranty of
MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
GNU General Public License for more details.

You should have received a copy of the GNU General Public License
along with this program. If not, see <https://www.gnu.org/licenses/>.
