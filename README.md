# Time Crisis 5 Launcher

Launcher with multiple settings and support for absolute mouse input (lightgun).

**The game data is not included in this repository.** You need your own copy of
Time Crisis 5 (the `TC5` folder).

The launcher is written in PowerShell only: no compiled program, nothing to install on
Windows 10 or 11.

<img src="launcher.png" alt="Time Crisis 5 Launcher" width="487">

## Usage

Download the latest [release](https://github.com/second-reality/tc5-launcher/releases/latest)
(select **Source code (zip)**), extract it and click on `tc5_launcher.bat`.

The first time, select the game executable `TimeCrisisGame-Win64-Shipping.exe` (in
`TC5\Binaries\Win64`) with **Browse...**, or put the launcher files next to the `TC5` folder
to have it found automatically. Choose your settings, then click **Launch game**.

Settings are saved to `settings.json`, next to the scripts, and reloaded on the next start.

To use a gamepad or lightgun buttons (pedals, weapon, credit...), map them to keyboard keys
with [AntiMicroX](https://github.com/AntiMicroX/antimicrox) for a gamepad, or with your
lightgun software, then select these keys in the launcher key mapping.

## Absolute mouse mode

By default, the game aims with a *relative* mouse: the crosshair moves by the mouse
movement. This works with a regular mouse, but not with devices that give an *absolute*
pointer position, such as lightguns, touchscreens, tablets or remote desktop / streaming
tools: menus work, but in gameplay the aim jumps far too much and sticks to the screen edges.

Time Crisis 5 has a hidden implementation for the GunCon 3 lightgun, which uses absolute
coordinates: the crosshair follows the pointer position on screen 1:1. The game selects its
input device at startup and falls back to the relative mouse when no arcade gun is found,
and no setting can select the GunCon mode.

The launcher's **Absolute** mode enables it by patching a value in the game memory while the
game runs (the input device of the player controller, set to GunCon 3). The benefit is that
**no game file is modified**: nothing to patch or restore, and the game stays untouched when
it is launched without this mode.

## License

The launcher scripts are released under the [MIT License](LICENSE).

Time Crisis 5 and all its assets are the property of Bandai Namco Entertainment Inc. This
project is not affiliated with or endorsed by Bandai Namco Entertainment Inc.
