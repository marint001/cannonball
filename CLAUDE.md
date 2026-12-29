# Cambodia Cannonball: project brief

A free driving game, published on GitHub. The player drives real Cambodian roads from a start point to a province, against the clock.

## First thing, on every device: check the hardware

Developed on 2-3 devices with different specs. At the start of a session, if `docs/devices/<hostname>.md` is missing or out of date:

1. Detect OS, CPU, GPU, VRAM, RAM, free disk space, screen resolution and connected controllers, using commands suited to the OS.
2. Find the installed Godot version (ask for its path if it is not found).
3. Write the results to `docs/devices/<hostname>.md`. Keep this folder in `.gitignore`.
4. Recommend a graphics preset (low / medium / high) and renderer (Forward+, Mobile or Compatibility).
5. Once a playable build exists, measure frame rate and memory use, and record them.

Do not change drivers or system settings, or install software, without asking.

## Design

- Engine: Godot 4. Use the same version on all devices.
- Handling: between arcade and simulation.
- Scale: roads, cars and distances at 1:1. Trips can be saved and resumed.
- Modes: **Empty Road** (clock only), **Traffic** (cars, motorbikes, tuk-tuks, trucks), **Everything** (traffic, rain, police, chases). Separate best times per mode.
- First route: Phnom Penh to Sihanoukville, with both National Road 4 and the expressway selectable. Traffic types should suit each road.
- Buildings and scenery stay simple. Roads get the detail.
- Input: keyboard to drive and mouse for the camera first; gamepad also supported.
- Clock: starts with the trip and keeps running while the car is stopped or parked. It stops only while the game is paused or saved, and continues on resume.
- Phnom Penh: build all main roads (motorway, trunk, primary, secondary) to scale. Smaller streets are added only for sections the developer names.
- Code licence: MIT. Map data stays under ODbL.

## Technical approach

- Road data: OpenStreetMap Cambodia extract, fetched by a script. Elevation: free DEM data.
- Convert to a local metric coordinate system, then generate road meshes in chunks.
- Stream chunks around the car and shift the world origin to avoid float jitter.
- Estimate missing lane counts, widths and surfaces from road class, and keep overrides in a data file.
- Credit OpenStreetMap contributors in the game and README (ODbL licence). Record the licence of every asset in `CREDITS.md`.

## Cars

- Use original names, badges and body designs. No real brands, logos or model replicas in the repo.
- Cars may be grouped into realistic classes (compact hatchback, sedan, pickup, SUV, sports coupe) with plausible mass, power, gearing and dimensions.
- Keep each car's model and stats in its own folder so cars are easy to swap.

## Privacy

The start point is the developer's home. Store it only in a local, git-ignored config file. Never commit it, log it, or include it in screenshots, replays or sample saves. The committed default start is a public landmark in Phnom Penh.

## Milestones

1. Drivable car on real road shapes, with a timer.
2. Lanes, bridges, hills, simple towns, save and resume.
3. Traffic.
4. Rain and police.

Finish and test each milestone before starting the next. Commit or push only when asked.