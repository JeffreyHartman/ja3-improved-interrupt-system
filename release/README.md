# Release

The texts and images for the Steam Workshop and Nexus Mods pages.

| File | Use |
|---|---|
| `workshop.txt` | The Workshop description. `tools/set-description.py` writes it into the `description` field of `mod/metadata.lua`. The Mod Editor uploads that field, and the in-game Mod Manager shows it. Thus it is plain text, with no BBCode. |
| `nexus.bbcode` | The Nexus description, with the install steps and the full settings list. |
| `images/preview.jpg` | The preview image, 1024x1024. `tools/images.py preview [ART]` renders it from `preview.svg`. It needs Chrome or Chromium, and the Fira Sans Condensed font. |
| `images/preview.svg` | The layout of the preview image: the title band and the mod name. |
| `images/preview-art.jpg` | The picture behind the title: a posed scene from the game, with no UI. |
| `images/shot-N.jpg` | The screenshots. `tools/images.py shots FILE...` makes them. |
| `dist/` | The Nexus zip. `tools/package.sh` makes it. Git ignores this folder. |

Do not edit the description on the Steam page. Each upload replaces it with the text in `metadata.lua`. Edit `workshop.txt`, and then run `tools/set-description.py`.

## Screenshots to take

Take each screenshot with the game UI visible. On Steam, press F12. Steam saves the screenshots in its screenshot folder for app 1084160.

1. A merc interrupt: the INTERRUPT! banner, the merc that interrupted, and the enemy that stopped.
2. An enemy interrupt: the Enemy Interrupt banner.
3. An IOS interrupt: a merc on Overwatch that aims at an enemy, with the to-hit preview.
4. Mod Options: the options of the mod, with their group colors.

Then run `tools/images.py shots <the 4 files>`.

## Steam Workshop upload

The Workshop item is https://steamcommunity.com/sharedfiles/filedetails/?id=3852095693. `mod/metadata.lua` holds its `steam_id`. Without the ID, an upload makes a new Workshop item.

1. Bump the version in each of its copies:
   - `version` in `mod/metadata.lua`, and `version_minor` for a minor release.
   - `last_changes` in `mod/metadata.lua`: the changes of the version from `CHANGELOG.md`. The upload stops if this field is empty.
   - `IIS.version` in `mod/Code/IIS.lua`.
   - The `Version:` line at the end of `workshop.txt`.
   - A new section in `CHANGELOG.md`.
2. Run `tools/set-description.py`, and then run `tools/deploy.sh`.
3. Upload the mod in one of two ways:
   - Start the game, open the Mod Editor, open the mod, and click Upload.
   - Start the debug build with the `ja3-play` skill. Call `UploadMod(socket, Mods.ImprovedInterruptSystem, {}, Steam_PrepareForUpload, Steam_Upload)` in a real-time thread. `socket` is a table with the functions `ShowMessage(self, title, text)` and `WaitQuestion(self, title, text)`. `WaitQuestion` must return `"ok"`. The 0.10.0 upload used this way.
4. The preview image is `mod/Images/preview.jpg`, a copy of `release/images/preview.jpg` that `tools/images.py preview` writes. `metadata.lua` points to it as `Mod/ImprovedInterruptSystem/Images/preview.jpg`. Screenshots are optional. `WriteScreenshot` captures no UI, so take them with F12 in Steam.
5. If the Mod Editor saved the mod, copy `metadata.lua` from the game's Mods folder to `mod/metadata.lua`. The editor adds 1 to `version` on each save.

## Nexus Mods upload

- **Name:** Improved Interrupt System (JA2 1.13 Interrupts)
- **Category:** Gameplay
- **Summary:** JA2 1.13 interrupts for JA3. Your mercs can interrupt the enemy turn, and enemies can interrupt yours. Optional: take your Overwatch shots yourself. Works with vanilla and GBO 4.
- **Description:** paste `nexus.bbcode`.
- **Main file:** run `tools/package.sh`, and upload `release/dist/ImprovedInterruptSystem-<version>.zip`.
- **Images:** the preview and the screenshots.
