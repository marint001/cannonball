# Cambodia Cannonball

A free driving game on real Cambodian roads, at 1:1 scale, against the clock.

**Status:** early test drive. You can drive every main road in and around Phnom Penh, with a timed 25 km run from Independence Monument to National Road 4. Flyovers, underpasses and medians are in. There are no buildings, rivers, hills or traffic yet.

## Play

**Windows, without installing anything:** download this repository, unzip it and double-click `build.bat`. It creates `dist\Cannonball.exe`, a single file you can copy anywhere. The first run needs the internet: it downloads about 107 MB of official Godot tools into `tools\.godot`, and later runs reuse them.

**From the Godot editor:** open `project.godot` in [Godot 4.8](https://godotengine.org/download) (standard version) and press F5.

| Action | Keyboard and mouse |
|---|---|
| Drive, brake, steer | WASD or arrow keys |
| Reverse | Hold brake when stopped |
| Handbrake | Space |
| Look around, zoom | Mouse, wheel |
| Look back | C |
| Put the car back on the road | R |
| Full map | M |
| Mark the road under the car as a problem | F |
| Pause | Esc |

The clock starts when you first press a pedal and keeps running while you are parked. It stops only while the game is paused.

## Mark a road that needs fixing

1. Press **M** for the map. Drag to move, use the wheel to zoom.
2. Click a road. Drag the two orange handles to cover the bad part.
3. Click what is wrong, add a note if you like, and save.

While driving, **F** marks the stretch around the car. To ask for a missing small street, zoom in until small streets appear and click one. **Drive here** on the map takes the car straight to a road, without the clock.

Marks stay on your own computer, in `%APPDATA%\Godot\app_userdata\Cambodia Cannonball\road_marks.json`. **Copy all as text** on the map screen copies them so you can send them to someone. `python tools/show_marks.py` lists them with their OpenStreetMap way numbers.

## Start somewhere else

To start somewhere else, copy `config/local.example.cfg` to `config/local.cfg` and edit it. Git ignores that file and the exe never includes it. For the exe, put the file at `%APPDATA%\Godot\app_userdata\Cambodia Cannonball\local.cfg` instead.

## Rebuild the roads

The generated roads are included. To refresh them from OpenStreetMap you need Python 3.9 or newer, and nothing else:

```
python tools/fetch_osm.py
python tools/build_roads.py
```

- `data/road_defaults.json`: lane counts and widths used where OpenStreetMap has none.
- `data/road_overrides.json`: corrections for single roads. Set `"include": true` on a way to add a small road.
- `python tools/build_roads.py --keep-routes` is faster when the two routes have not changed.
- `python tools/check_roads.py` follows every lane and lists barriers, kerbs, ledges and steep steps that a driver would hit.

## Test

```
godot --headless --path . --script tests/start_test.gd
godot --headless --fixed-fps 120 --path . --script tests/car_test.gd
godot --headless --fixed-fps 120 --path . --script tests/drive_test.gd -- 0 5
godot --headless --fixed-fps 120 --path . --script tests/tunnel_test.gd
godot --headless --fixed-fps 120 --path . --script tests/map_test.gd
```

`drive_test` makes an autopilot drive the route between two distances in km. `tunnel_test` drives through every underpass.

## Licence

Code: MIT, see [LICENSE](LICENSE). Map data: © [OpenStreetMap contributors](https://www.openstreetmap.org/copyright), ODbL 1.0. Details are in [CREDITS.md](CREDITS.md).
