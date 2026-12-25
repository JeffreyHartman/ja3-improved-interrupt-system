# Workshop activity

A log of the Steam Workshop page, https://steamcommunity.com/sharedfiles/filedetails/?id=3852095693. After each check, add a stats row and update the comments table. Report only what changed since the last row.

## Stats

| Checked | Live version | Unique visitors | Subscribers (lifetime) | Favorites (lifetime) | Comments | Discussions |
|---|---|---|---|---|---|---|
| 2026-12-24 | 0.10-017 | 187 | 35 (42) | 13 (14) | 1 | 0 |

0.10-018 and 0.10-019 went live on 2026-12-24, after this check. 0.10-019 only changes the preview image. The first screenshots went on the page the same day. The mod went live on Nexus Mods on 2026-12-24.

## Comments

| Posted | From | Comment | State |
|---|---|---|---|
| 2026-12-19 | Papill0n | "I set up an Overwatch during my interrupt then ended the turn. Overwatch interrupt didn't trigger during enemy turn after that. Is that intended or maybe just conincidential in my case?" | Jeff replied on Steam on 2026-12-24. Reproduced only with "After Interrupt" set to Continue, and fixed in 0.10-018. Look for an answer that names their setting: https://github.com/JeffreyHartman/ja3-improved-interrupt-system/issues/74 |

## How to check

- Stats: POST `itemcount=1&publishedfileids[0]=3852095693` to `https://api.steampowered.com/ISteamRemoteStorage/GetPublishedFileDetails/v1/`. No key is necessary.
- Comments: `curl -sL --compressed https://steamcommunity.com/sharedfiles/filedetails/comments/3852095693`. Discussions: the same URL with `discussions` in place of `comments`. Leave about 20 seconds between page requests, because Steam answers fast ones with HTTP 429.
- The page HTML always contains "removed from the community" and "incompatible" banners. They apply only if their `display: none` is gone.
