# Sync

Where: **Settings** tab, **Sync** sub-tab.

![The Sync settings with the Anchorline account, Subsurface Cloud and Repair sections](images/settings-sync-1.png)

## What it's for

Signing in to keep your logbook the same on every device, connecting to Subsurface Cloud, and repair tools for when sync misbehaves.

## On this screen

- **Anchorline account**: signed out, you see **Sign in to enable cloud sync**. It is optional and the app works fully offline. Tap it to **Sign in** or **Create account** with an e-mail and password. Signed in, the row shows your address, the sync state (Synced, Syncing… or Offline), the time of the last sync and **Sign out**. Your local dives stay after you sign out. When the server refused some of your changes, the account section also shows **Retry changes that couldn't sync** with how many there are (only this account's). Once the problem on the server is fixed, tap it to send them again. The result says how many were sent and why any were refused again. A change is kept for manual repair instead of sent when the same item was changed on another device after it, or when it can't be checked for that (a removal, for instance), so a retry never overwrites newer data. Changes made under another account stay with that account. Nothing is retried by itself and nothing is thrown away.
- **Subsurface Cloud**: on Android and the desktops, enter **Subsurface email** and **Subsurface password** and tap **Save credentials**. **Import from Subsurface** adds the dives the app does not have yet, those in a trip and those without a number included, and leaves out one that starts within a minute of a dive you already have from the same dive computer, or of one earlier in Subsurface, and one without a dive computer that starts at the same second (deleted dives count, and every dive computer Subsurface has for the dive); **Sync now** and **Push to Subsurface** send your dives there. A push adds new dives and fills in what Subsurface has no value for. It never changes or clears a value Subsurface already has, and never touches an existing dive's recording: where the two differ, Subsurface's value stays and the dive is listed under **Kept Subsurface's values**. Change it in Subsurface if you want it there too. A dive is found in Subsurface wherever it sits, in a trip or without a number, and is changed in place. If more than one dive in the app (deleted ones count) or in Subsurface could be the same dive, nothing is sent for it and it is listed under **Skipped** with **more than one dive here or in Subsurface could be this one**. A dive whose folder on Subsurface Cloud holds more than one dive file is listed under **Skipped** and not written to, because the app can't tell which of them Subsurface shows. A new dive is also left out and listed there, with **Subsurface already has something at this time, or it can't be read**, when its place in Subsurface is taken or a dive around its start time can't be read. A new dive gets the number after the dive before it by date. **Last synced** shows when. On iPhone and iPad you see a notice that Subsurface sync is not supported there yet and to use a desktop.
- **Repair**:
  - **Re-assign dives to this account**: for dives imported while signed out or under another account. It takes over everything on this device that syncs, plans, equipment and gas analyses included.
  - **Push stuck uploads**: for when "Syncing…" never finishes; sends the queued changes one at a time.
  - **Reset local data**: wipes this device. The cloud copy stays and syncs back. You then quit and reopen the app. When you are signed in, the confirmation offers **Also delete cloud data**, which is permanent.

## Good to know

- Sign in before you import dives, so they upload under your account.
- After Reset local data, dives return from the cloud only if you were signed in and synced before.
