# Description
 Wtt-youtube-organizer is an application which makes watching ping pong matches published to [Wtt](https://worldtabletennis.com/) [youtube channel](https://www.youtube.com/@WTTGlobal/videos) more fun.

[Wtt](https://worldtabletennis.com/) does great job by publishing videos from all tournaments to their [youtube channel](https://www.youtube.com/@WTTGlobal/videos)\
However there are several problems which make the matches less enjoyable:

* There are always newest matches listed first in the video feed. And wtt often publishes videos in chunks. Eg. QF and SF matches are published in the same time and SF match pops up first.\
Right after opening it does not make sense to watch QF anymore because results are known.

* There are constant spoilers like match interviews with winners which are coming at the same time as a match itself
* Youtube videos have a duration which immediately gives prediction what kind of match it is.\
Also during a watching a match video duration gives clear understanding will it be 3-2 or 3-1. Which is not fun as well.


Wtt-youtube-organizer solves all of these problems.
It uses AI to read the live streams from [wtt youtube channel](https://www.youtube.com/@WTTGlobal/streams) and finds 
* match start time
* who is playing
* all the tournaments

Finally , there is a handy [web application](https://danilovsergei.github.io/wtt-youtube-organizer)\
https://danilovsergei.github.io/wtt-youtube-organizer

It allows to browser through tournaments, filter by type, single/double, year etc
![tournaments navigation](assets/tournaments_navigator.png)

It shows all available matches found in the streams
![matches view](assets/matches_view.png)

# Features
* No spoilers , just player names
* All stages of the tournament are hidden by default. Open from day1 to final one by one and watch

 ![](assets/no_spoilers.png)
* All matches from streams from ALL published tournaments
* All matches are FULL , nothing cut
* Matches showed up right after stream published, no need to wait for days
* Uses AI to find match start in the streams , it's reliable and fast

# Install

## Web
Open [https://danilovsergei.github.io/wtt-youtube-organizer](https://danilovsergei.github.io/wtt-youtube-organizer) in a browser. No install required.

## Android
The two Android editions use different package IDs and launcher names, so they can be installed side by side without signing conflicts.

- `TT Match Organizer` (`io.github.danilovsergei.wtt`) is the Google Play target. It plays matches through the built-in YouTube WebView only, without proxy settings, `libmpv` libraries, or an in-app APK updater.
- `TT Organizer Hosted` (`io.github.danilovsergei.wtt.github`) is the self-hosted edition. It defaults to the built-in YouTube WebView, includes GitHub release update checks, and adds an optional `Home Streaming Proxy` toggle in Quick Menu that switches playback to native MPV through a local `yt-dlp` streaming server (`wtt_server` on a home PC/NAS, or the companion `wtt-server.apk` on Android).

`wtt-organizer-release.apk` is the universal build (`arm64-v8a`, `armeabi-v7a`, `x86_64`) for phones and 32-bit Android TV devices. `wtt-organizer-pixel9.apk` is `arm64-v8a` only and smaller, for modern 64-bit phones. Do not install `wtt-organizer-pixel9.apk` on 32-bit `armeabi-v7a` Android TV boxes. Note that `.github/workflows/release.yml` currently publishes `wtt.flatpak` automatically on [GitHub Releases](https://github.com/danilovsergei/wtt-youtube-organizer/releases/latest); Android APKs are built locally (see [BUILD.md](BUILD.md)) or attached to releases manually.

## Linux Desktop (Flatpak)
Download `wtt.flatpak` from [GitHub Releases](https://github.com/danilovsergei/wtt-youtube-organizer/releases/latest) and install it for your user:

```bash
flatpak install --user wtt.flatpak
```

## Building from source
See [BUILD.md](BUILD.md) for commands to build both Android editions, the optional streaming server, the Linux Flatpak, and the web app.
