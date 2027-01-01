# Description

TT Match Organizer is a spoiler-free app for watching full, uncut WTT matches from [YouTube @WTTGlobal](https://www.youtube.com/@WTTGlobal/streams) live streams.\
It runs on Web, Linux (Flatpak), Android phones, and Android TV / Google TV.

Watching WTT directly on YouTube has trade offs of:
* settle for highlights with cut points
* wait 1-2 days for full matches, available only for selected tournaments
* spoils results in thumbnails, video titles, and match lengths before you hit play.

TT Match Organizer uses AI to parse match broadcasts and represents matches in familiar tournament -> stage -> match navigator.

# Features

## Full matches with LIVE availability
WTT publishes raw matches broadcasts instantly, which are 30+ hours per day. It makes it hard to find match you want to watch.

WTT also publishes highlights with 1-2 days delay.\
Highlights skip points and lose that tension and excitement of the full match.
And for some tournaments they publish full matches, with even longer delay.

TT Match Organizer designed specifically to show full matches from WTT broadcasts the same moment it starts playing:

* Match appears in TT Match Organizer the moment it started and you can start watching it!
* It shows matches for ALL WTT tournaments, including smash, champions, star/contender, feeder, youth etc.

<p>
  <img src="docs/screenshots/full_match_view.png" alt="Any tournament stage could be opened separately" width="100%" />
</p>

## No spoilers

YouTube posts matches as a feed with thumbnails.

It's common to see result being spoiled in the thumbnail.\
Or try to watch a semi-final spoiler free, when final spoiling player names already published in the same feed!

## Remember Match Progress

TT Match Organizer remembers match progress.\
Watch progress saved locally automatically.

And it optionally works across the devices as well. Start watch in the web browser and continue on your Google TV.

<p>
  <img src="docs/screenshots/tournament_stages.png" alt="Tournament stages" width="220" />
</p>

Cross device sync requires enabling Cloud sync once which uses Supabase.\
TT Match Organizer does not keep any data itself, it facilitates to create personal free Supabase account.

<p>
  <img src="docs/screenshots/supabase_connection.png" alt="Supabase connection" width="480" />
</p>

## Multiple platforms support

### Web
All the desktop needs covered by [Web Application](https://danilovsergei.github.io/wtt-youtube-organizer).

### Linux

There is a separate Linux flatpak. See [Installation](#native-linux-desktop).\
Main difference with web is desktop app allows to optionally use `yt-dlp` instead of YouTube embedded player.\
That gives more flexibility like always ad-free watching.

### Android
For Android there is a native application available optimized for touchscreens. [Installation](#androidgoogle-tv).

Native application installed from [Releases](https://github.com/danilovsergei/wtt-youtube-organizer/releases) has optional `yt-dlp` + `mpv` support which allows to watch ad-free.\
While Play Store version relies on native YouTube embedded viewer.

### Google TV
There is Google/Android TV version optimized for Remote Control navigation. [Installation](#androidgoogle-tv).

Native application installed from [Releases](https://github.com/danilovsergei/wtt-youtube-organizer/releases) has optional `yt-dlp` + `mpv` support which allows to watch ad-free.\
While Play Store version relies on native YouTube embedded viewer.

Google TV version also benefits from Device Linking.\
Once linked with laptop or phone, Google TV version will copy all auth for Cloud Sync.

## Search and filters

Search by tournament name or player, and open the `Filters` dialog to narrow more specifically.

| Tournaments | Filters |
| :---: | :---: |
| <img src="docs/screenshots/tournaments_page_filters.png" alt="Tournaments page with search and filters" width="220" /> | <img src="docs/screenshots/filter_details.png" alt="Filters dialog" width="220" /> |

## Diagnostics and QR log sharing
If you found a bug, it's easy to share it with a single click `Share Link` button.

Create a bug at [GitHub Issues](https://github.com/danilovsergei/wtt-youtube-organizer/issues) and attach generated dpaste link.

<p>
  <img src="docs/screenshots/share_logs_link.png" alt="Diagnostics and Logs view with QR code and dpaste.org share link" width="760" />
</p>

# Install

## Desktop (Windows, macOS, Linux): Web app

[TT Match Organizer Web App](https://danilovsergei.github.io/wtt-youtube-organizer) covers all features and works in any desktop browser.\
There is nothing to install.

## Native Linux Desktop

Linux Flatpak releases are published on [GitHub Releases](https://github.com/danilovsergei/wtt-youtube-organizer/releases/latest) (not on Flathub yet, which expects a longer release history).

Single line installation using flatpak:
```bash
TMP_DIR=$(mktemp -d) && curl -fLo "$TMP_DIR/wtt.flatpak" 'https://github.com/danilovsergei/wtt-youtube-organizer/releases/latest/download/wtt.flatpak' && flatpak install --user -y --reinstall "$TMP_DIR/wtt.flatpak" && rm -rf "$TMP_DIR"
```

## Android/Google TV
Install either through:
* [Releases](https://github.com/danilovsergei/wtt-youtube-organizer/releases)
* Google Play Store (currently in Beta: join [tt-match-organizer-beta](https://groups.google.com/g/tt-match-organizer-beta), then opt in on the [Google Play testing page](https://play.google.com/apps/testing/io.github.danilovsergei.wtt))

## Building and self-hosting
Besides UI Clients, TT Match Organizer also has server part which scans WTT broadcasts using AI OCR Model.

See [BUILDING.md](BUILDING.md) to build and self host both UI and server.\
Component-specific guides live in [cmd/wtt-youtube-organizer/matchfinder_cli/README.md](cmd/wtt-youtube-organizer/matchfinder_cli/README.md) and [ocr_extractor/README.md](ocr_extractor/README.md).
