# App Store screenshots

Five 6.9" iPhone screenshots (1320×2868) ready for App Store Connect →
iPhone 6.9" Display. Drag in upload order:

| Order | File | Story |
|---|---|---|
| 1 | `01_onboarding.png` | First-launch FTP entry — sets the hook. |
| 2 | `02_workouts.png` | Workout library with brand wordmark + zone bars, hearts on cards, and the new tab bar including Favourites. |
| 3 | `03_workout_detail.png` | Kitchen Sink chart with all five training zones + the +/- adjuster + Schedule-for-later button. Hero shot. |
| 4 | `04_calendar.png` | Calendar with three scheduled rides on the grid, today highlighted, day-detail card showing Kitchen Sink scheduled for May 10. |
| 5 | `05_favourites.png` | Favourites tab with three heart-curated workouts. |

## How they were captured

Two debug-only launch arguments make it possible to land on any tab or
push a workout detail without tapping. They're plain `ProcessInfo`
reads, no behaviour change in production.

```bash
# Boot the 6.9" sim and clean the status bar
xcrun simctl boot 7A61C462-2E83-4C1D-A9D0-66B03FF47CCA   # iPhone 17 Pro Max
xcrun simctl status_bar booted override --time "9:41" \
  --batteryState charged --batteryLevel 100 \
  --cellularBars 4 --wifiBars 3
xcrun simctl spawn booted defaults write com.jamesbrowne.cyclejames \
  cyclejames_hasOnboarded -bool YES
xcrun simctl spawn booted defaults write com.jamesbrowne.cyclejames \
  cyclejames_ftp -int 240

# Build + install the latest debug build
APP_PATH=$(find ~/Library/Developer/Xcode/DerivedData/CycleJames-*/Build/Products/Debug-iphonesimulator \
  -maxdepth 2 -name "CycleJames.app" -type d | head -1)
xcrun simctl install booted "$APP_PATH"

# Capture each shot
xcrun simctl launch booted com.jamesbrowne.cyclejames \
  -screenshotWorkout "Kitchen Sink"
sleep 4
xcrun simctl io booted screenshot 02_workout_detail.png

xcrun simctl terminate booted com.jamesbrowne.cyclejames
xcrun simctl launch booted com.jamesbrowne.cyclejames -screenshotTab settings
sleep 3
xcrun simctl io booted screenshot 04_settings.png
# … etc for history, calendar, builder
```

Supported `-screenshotTab` values: `workouts` (default), `calendar`,
`history`, `builder`, `settings`. `-screenshotWorkout` takes a substring
of either workout id or workout name.

## To re-capture for a future build

Re-run the install + launch lines above. Status-bar override survives
across launches but is cleared on reboot — re-run `status_bar override`
if needed. To remove: `xcrun simctl status_bar booted clear`.

## Uploading

App Store Connect → My Apps → CycleJames → 1.0 Prepare for Submission →
Screenshots → iPhone 6.9" Display → drag in the five files in order.

## 1.4.0: the Stelvio set

`1.4.0/` holds the ten for the version with the Passo dello Stelvio and the
new rider, captured on 24 December 2026 and uploaded to the same slot as the
1.3.0 set. `1.4.0/overview.jpg` shows all ten, `1.4.0/store_text.md` has the
store text. Same recipe as 1.3.0 below; every ride used `-courseRideCamera
chase -courseQuality high -cyclejames_graphicsQuality high`.

| Shot | Arguments | At |
|---|---|---|
| `01_stelvio_hairpin` | `-courseRideDemo stelvio -courseRideStartS 12470 -courseRideWatts 270 -screenshotCoursePB 5820` | 14 s |
| `02_stelvio_snow_line` | the same from 16450 | 9 s |
| `03_stelvio_storm` | the same from 23900 | 9 s |
| `04_stelvio_profile` | `-screenshotCourse stelvio` | page |
| `05_poggio_hairpin` | `-courseRideDemo poggio -courseRideStartS 1630 -courseRideWatts 260 -screenshotCoursePB 668` | 14 s |
| `06_koppenberg_19_percent` | `-courseRideDemo koppenberg -courseRideStartS 545 -courseRideWatts 320 -screenshotCoursePB 227.4` | 17 s |
| `07_climbs_list` | `-screenshotCourses` | page |
| `08_workouts` | no arguments | page |
| `09_workout_detail`, `10_calendar` | copies from 1.3.0, without their alpha channel | |

A Stelvio ride started part-way up jumps there once its world is shown, so
the scenery needs some seconds to catch up: not before 9 s. Compare two
shots of a ride: if the road is the same in both, the 3D view stands still.

The header and the search image are one frame, at 7 s, of
`-coursePreview stelvio -courseStartS 12540 -courseSpeedKph 14 -courseCamera
broadcast -courseQuality high -courseLandscape`, turned upright: the header
is 2868x1229 at (0, 91), scaled up 1.34 times, and the search image 1980x1320
at (445, 0). The header's lowest bit is rounded off to stay under 10 MB.

## 1.3.0: the 3D climbs set

`1.3.0/` holds a set of ten for the first version with the 3D climbs,
captured on 12 November 2026. `1.3.0/overview.jpg` shows all ten.

- `1.3.0/6.5in/` — 1284×2778, the size of the five files above, so old and
  new can sit in one App Store Connect slot. That slot is "iPhone with Face
  ID (large display)", under Optional in the version page's Media Manager
  ("View All Sizes in Media Manager"). The required slot, "iPhone with
  Dynamic Island (medium display)", takes 1206×2622 or 1179×2556 and uses
  the large-display set until it has assets of its own. All ten were
  uploaded there for 1.3.0 on 12 November 2026, in name order.
- `1.3.0/6.9in/` — the same eight new shots as captured, 1320×2868, for the
  iPhone 6.9" Display slot.

| Order | File | Story |
|---|---|---|
| 1 | `01_poggio_hairpin` | Riding the Poggio di Sanremo's second hairpin. Hero shot. |
| 2 | `02_koppenberg_19_percent` | The Koppenberg's cobbles at 19.3 %, grade badge in red. |
| 3 | `03_climbs_list` | The 3D Climbs list with the berg series card and personal bests. |
| 4 | `04_muur_chapel` | The last metres of the Muur, the chapel ahead. |
| 5 | `05_poggio_profile` | The Poggio's page: figures and elevation profile. |
| 6 | `06_poggio_sea` | The Poggio above the sea. |
| 7 | `07_berg_series` | The bergs back to back. |
| 8 | `08_workouts` | The workout library with the 3D Climbs card. |
| 9 | `09_workout_detail` | Copy of `03_workout_detail.png` above. |
| 10 | `10_calendar` | Copy of `04_calendar.png` above. |

Ride shots are JPEG (quality 95; as PNG they are 5-6 MB each), pages are
PNG; none has an alpha channel. The rides run on virtual power, started
part-way up, so the climb panel reads "Not timed: started on the climb";
the personal bests are seeded sample values.

### How they were captured

`scripts/dev/storeshot.zsh` boots the iPhone 17 Pro Max simulator, sets the
9:41 status bar, marks onboarding done (FTP 240) and saves a screenshot at
each given number of seconds after the 3D world is on screen (or after
launch with `STORE_SCENE=0`, for plain pages). Run it under the build lock,
after a build:

```bash
scripts/dev/cj-build.sh build
scripts/dev/cj-build.sh run zsh scripts/dev/storeshot.zsh /tmp/poggio "4 9 14 19" \
  -courseRideDemo poggio -courseRideStartS 1630 -courseRideWatts 260 -courseRideCamera chase -screenshotCoursePB 668
STORE_SCENE=0 scripts/dev/cj-build.sh run zsh scripts/dev/storeshot.zsh /tmp/list "6" -screenshotCourses
```

The shots in the set, as launch arguments and seconds:

| Shot | Arguments | At |
|---|---|---|
| 01 | `-courseRideDemo poggio -courseRideStartS 1630 -courseRideWatts 260 -screenshotCoursePB 668` | 14 s |
| 02 | `-courseRideDemo koppenberg -courseRideStartS 545 -courseRideWatts 320 -screenshotCoursePB 227.4` | 17 s |
| 03 | `-screenshotCourses` | page |
| 04 | `-courseRideDemo muur -courseRideStartS 1350 -courseRideWatts 300 -screenshotCoursePB 342` | 22 s |
| 05 | `-screenshotCourse poggio` | page |
| 06 | `-courseRideDemo poggio -courseRideStartS 1470 -courseRideWatts 260 -screenshotCoursePB 668` | 11 s |
| 07 | `-screenshotCourseSeries` | page |
| 08 | no arguments | page |

Every ride used `-courseRideCamera chase`. `CourseLaunchArgs` in
`CycleJames/Views/Courses/CourseStyle.swift` lists every argument. For the 6.5" size each capture was scaled to 1284 wide and
trimmed by 6 px top and bottom:

```bash
sips -z 2790 1284 in.png --out out.png && sips -c 2778 1284 out.png
```

### Product page header

`1.3.0/header_3840x1646.png` is the banner at the top of the store page
(Product Page Information > Header and Search Results > Header), uploaded
for 1.3.0 on 13 November 2026. Apple's rules: 21:9, 3840×1646, no alpha,
the main subject inside the art safe area (1646×661 at x 1097, y 493); the
slot's file picker takes PNG only. Apple's Device Preview shows the rider
whole on iPhone and from the helmet to the front wheel on iPad.

It is a landscape frame of the preview host with no HUD, from the 6.9"
simulator, rotated upright, cropped to 2628×1126 at (240, 100) to leave
out the Dynamic Island, and scaled up 1.46 times:

```bash
scripts/dev/cj-build.sh run zsh scripts/dev/storeshot.zsh /tmp/broadcast "5 10 15" \
  -coursePreview poggio -courseStartS 1640 -courseSpeedKph 16 -courseCamera broadcast -courseQuality high -courseLandscape
sips -r 270 /tmp/broadcast_10.png
```

`1.3.0/search_1920x1280.png` is the same frame for the Search Results slot
beside it (3:2; the slot takes 1920×1280 or 3840×2560, PNG or JPEG; art
safe area 1084×515 at x 418, y 382 at this size). It is the full height of
the capture, 1980×1320 at (424, 0), scaled down to 1920×1280. With it in
place, search shows this image instead of the app preview and screenshots.
