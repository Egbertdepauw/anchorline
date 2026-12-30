# Import FIT Files

Where: **Import** tab, **Import Garmin files…** button under **Start Scan**.

## What it's for

Loads dives from FIT files, the format Garmin and Suunto watches record dives in. You pick files you already have on your phone or computer. Nothing is downloaded from a watch over Bluetooth. For Bluetooth dive computers, see [Import](/manual/import).

## On this screen

- **Import Garmin files…**: opens the file picker. Under it the app says ".fit files, or a Garmin Connect export (.zip)". You can pick several files at once. On Android the picker shows every file and the app sorts out which ones are dives.
- **Choose a folder…**: on macOS, Windows and Linux only. The app reads every .fit and .zip file in the folder and the folders inside it.
- **Where do I find them?**: opens "Where do I find my Garmin dives?" with three ways to get the files, as the app words them:
  - **One dive**: in the Garmin Connect website, open the activity, choose the gear menu and then "Export Original". You get a zip with the .fit file in it.
  - **Every dive at once**: in your Garmin account, open Data Management and choose "Export Your Data". Garmin emails you a link, which can take days. Pick the zip you download from it.
  - **From the watch, with its cable**: connect the watch and open its Garmin/Activity folder. On Windows use Explorer; on Linux use the file manager. A Descent Mk1 shows up as a drive. On a Mac a tool such as OpenMTP can read the watch (named as an example, not endorsed). Then pick the files or the whole folder.
- **Reading**: while the app reads the files, the screen says "Reading 3 of 120 files…" and keeps a count below it, for example "12 dives, 3 other files skipped, 1 apnea session skipped, 1 file unreadable". Zero counts are left out. **Cancel** stops and returns to the Import start screen. The total can grow while the app opens zip files.
- **Dive list**: every dive found, newest first, with "N of M selected". **All** and **None** change the selection. Each row shows the dive number when the file has one (most Garmin dives have none, so the row shows the date and time), then the date and time, the maximum depth, the duration in minutes and the watch model. Tap **Import N dives** (or **Import all N dives** when every dive is ticked) to start. **Back** drops the files and returns to the start screen.
- **Already in Anchorline**: a note on a dive you already have. It starts unticked.
- **Overlaps your … dive**: a note on a dive that happened at the same time as a dive from another computer you imported. It starts unticked too. The name is that other computer's label.
- **No dives found in these files**: nothing in the files was a usable dive. The counts line below says what the files held. Tap **Back**.
- **Progress**: "Downloading dive 3 of 10" with a ring that counts dives saved.
- **Done**: "Imported N dives", plus "N failed" when a dive could not be saved. **View Dives** opens the Dives tab; **Import More** starts over.
- **Not yet tested by us**: after the import, a line lists the watch models that came in, for example "Not yet tested by us: Garmin Descent Mk1". Every model has this tag for now, because we have not yet checked any model against a recording from a real watch. The dives may well be right; please tell us how it went. **Send us one of these dives** shares the complete original .fit file that one imported dive came from, and opens the share sheet. A file can hold more than one dive, and all of them are in it. The file holds the dives, the watch's serial number and any GPS positions and heart rate it logged. Send it to recordings@anchorline.eu or attach it to an issue at github.com/Egbertdepauw/anchorline/issues. On Linux there is no share sheet: the file is saved to your Downloads folder, and a message shows where, with **Open folder**.

## What comes across

- **Dive mode**: open circuit, closed circuit or gauge, as the watch recorded it.
- **The profile**: depth and water temperature, with the gradient factors, the surface pressure and the water density when the file has them.
- **Decompression and oxygen**: CNS, the no-stop time or the stop depth and time, and the time to surface.
- **Gases**: the gas mixes in the file, and the gas in use during the dive.
- **Cylinders**: one for each pressure sensor, with the start and end pressure and the pressure along the profile.
- **Setpoint**: on a closed-circuit dive, the setpoint, and the switches between low and high setpoint.
- **Alerts**: the watch's deco, ceiling and ascent-speed alerts, as events on the dive.
- **Time**: the start time and time zone come from the file. If the file has no time zone, the app takes its clock as UTC.
- **The file itself**: the original FIT file is stored with the dive, so a later version of the app can read it again.
- **The computer**: the watch shows up under Equipment with the model and serial it reported: see [Dive Computers](/manual/dive-computers).

What does not come across: the measured ppO2 and the cell readings. The app does not read them from a FIT file, so a closed-circuit dive from a watch shows the setpoint only, and the cell health analysis has nothing from it.

## Good to know

- **Non-dive files**: the app reads only dive activities. A run, a bike ride, a settings file or any other FIT file is skipped and counted as "other file skipped". A freediving or spearfishing (apnea) session is skipped and counted as "apnea session skipped". A file that cannot be read is counted as "file unreadable".
- **Zip files**: a Garmin Connect export (.zip) is opened for you, also when it holds more zip files. A zip inside a zip inside a zip is not opened: it counts as one unreadable file. A file larger than 64 MB is not read.
- **Importing twice**: the app gives each dive a fixed ID from the watch and the file's own time stamps. Picking the same file or export again lists the same dives with **Already in Anchorline**, unticked. Another export of the same dives gives them the same ID.
- **Dives the app cannot use**: a dive with no profile samples or no duration cannot be saved. It is counted under "failed" on the done screen and the rest still import.
- **Errors**: "Could not read these files." means the scan itself failed. "Import stopped. 4 of 10 dives imported." means the import stopped part way; the dives saved stay saved. "Couldn't open the files you picked." means the picker failed. "Not enough free space to read this file." means the disk is full; the app stops reading there. On Android, "Some files couldn't be copied for reading. This usually means the phone is short of free space." In every case, tap **Back** to return to the start.
- **Suunto**: dives from a Suunto watch are read the same way and are labelled Suunto. The button and the help text say Garmin.
- **Big exports**: the app keeps the device awake while it reads and imports.
