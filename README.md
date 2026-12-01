# crush80-remap

VIA-style control of a Wobkey Crush80 over Bluetooth, done on the Mac: a sleep lock, remaps, layers, tap-hold
keys and macros, from a window with the keyboard drawn in it or from the command line. The built-in keyboard
is never touched. Starts at login, no sudo, no driver.

## The window

Menu bar icon > Open Crush80, or `crush80 ui`, or open Crush80Lock from Spotlight.

- Keymap: click a key on the picture (or press it on the keyboard, it lights up), choose what it does: another
  key, a combination, a layer while held, a layer toggle, a macro, nothing, or tap-hold. Layers are tabs.
- Macros: write the steps or record them from the keyboard, then play or bind them.
- Lighting: effect, brightness, speed, colour, and save to the keyboard. Needs the 2.4 GHz dongle or a cable.
- The lock, the connection and the two macOS grants are always on screen.

The window writes the same `config.json` as the commands, through the same checks; a change that is not valid
is refused with the reason and nothing is saved. Cmd+Q and Cmd+W close the window and leave the agent (and the
lock) running; Quit is in the menu bar icon.

The page is `ui/index.html` and `ui/layout.js` (the key picture, ANSI, from Wobkey's VIA layout). It is a local
file inside the signed app, shown in a web view that loads nothing else, and it reaches the agent only through
one message handler: no port is opened. The key names on the picture are the standard ones for this layout,
not read from the board: if a key on the picture does not light up when pressed, the board sends another name
for it, shown next to the picture.

What works over Bluetooth, and what does not:

| Feature | Over Bluetooth | How |
|---|---|---|
| Sleep lock (Cmd+Mute, or Pause) | yes | per-device hidutil map |
| Remap a key to another key or media key | yes | per-device hidutil map |
| Combinations, layers, tap-hold, macros | yes, on this Mac only | the agent types them (needs Accessibility) |
| Changing the keyboard's own firmware keymap | no | the board's Bluetooth link has no VIA channel |
| Lighting colour, effect, brightness | no | `crush80 light` through the 2.4 GHz dongle or a USB cable, or the board's own Fn keys |

## Set up

1. Run `scripts/install.sh`. It builds, tests, signs and starts the agent at login.
   If macOS asks for keychain access for `codesign`, click Always Allow.
2. Input Monitoring: System Settings > Privacy & Security > Input Monitoring > turn on `Crush80Lock`.
3. Accessibility (only for combinations, layers, tap-hold and macros): System Settings > Privacy & Security >
   Accessibility > turn on `Crush80Lock`. The agent asks once, the first time a binding needs it.
4. `crush80 status` shows both grants, the lock and the active layers.

## Ways back

- Press the toggle on the Crush80, or use the menu bar icon > Toggle lock. A padlock icon means locked.
- From the built-in keyboard: `crush80 unlock`. Works without the agent and with a broken config.
- Quitting the agent, or a restart, leaves the board unlocked with no key silenced.

## Configure

Ask Claude, use the commands below, or edit `~/.config/crush80-remap/config.json` and run `crush80 reload`.

```
crush80 bind caps_lock escape                    # one key to another
crush80 bind f12 play_pause                      # to a media key
crush80 bind insert cmd+shift+4                  # to a combination
crush80 bind h left nav                          # in layer "nav", h is left arrow
crush80 bind right_option layer:nav              # hold Right Option for layer nav
crush80 bind scroll_lock toggle_layer:nav        # press to turn nav on, again to turn it off
crush80 bind caps_lock '{"tap":"escape","hold":"layer:nav"}'
crush80 bind tab '{"tap":"tab","hold":"left_control"}'
crush80 macro record sig                         # type it on the Crush80; stops 3 s after the last key
crush80 bind print_screen macro:sig
crush80 macro play sig
crush80 unbind h nav
crush80 show
```

```json
{
  "toggles": [["pause"], ["left_command", "mute"], ["right_command", "mute"]],
  "keys": { "caps_lock": { "tap": "escape", "hold": "layer:nav" }, "insert": "cmd+shift+4" },
  "layers": { "nav": { "h": "left", "j": "down", "k": "up", "l": "right", "m": "macro:sig" } },
  "macros": { "sig": [{ "text": "Best, David" }, { "delay": 200 }, { "key": "return" }] },
  "devices": [{ "vendorID": 9306, "productID": 33398 }, { "vendorID": 12815, "productID": 20565 },
              { "vendorID": 12815, "productID": 20616 }]
}
```

- Key names: `crush80 listen` prints them. The full list is in `Sources/Crush80Core/KeyNames.swift`;
  `cmd`, `shift`, `ctrl`, `opt`, `alt`, `esc`, `enter` also work. On this board the F13 position sends `mute`.
- `toggles`: any entry locks and unlocks, on release. In a chord the agent blocks the last key while the
  modifiers are held, so Cmd+Mute does not also mute. Press the modifier first.
- A layer key falls through to lower layers for keys the layer does not name. Each key keeps what it did when
  pressed until it is released, whatever layers change meanwhile.
- Tap-hold: released within 200 ms with no other key pressed in between is a tap. The hold side is on from the
  moment of the press, so fast rolls onto the next key count as hold.
- Macro steps: `text` (typed as characters, any layout), `key` (a key or combination), `delay` (ms, up to 10000).
- A changed `devices` list needs an agent restart: `launchctl kickstart -k gui/$(id -u)/com.dq4443.crush80-lock`.

## How it works

The agent opens the Crush80 non-exclusively and reads its raw HID reports, so it sees every key even while
those keys are silenced. Plain remaps, the lock and the Cmd+Mute block are a per-device `hidutil`
`UserKeyMapping`. Every key the agent types for itself (combinations, layer keys and every key used in any layer,
macros, tap-hold layer keys) is mapped to nothing, and the agent posts its output with CGEvent, from layer state
kept in memory. The map itself never changes at runtime except for the lock, the Cmd+Mute block, the
Accessibility grant and config reloads, so a key never goes down under one map and up under another.
Without the Accessibility grant nothing is silenced for the agent, so a missing grant never kills a key.

Why not the alternatives:

- Firmware (VIA) over Bluetooth: the board's Bluetooth HID descriptor has no raw-HID channel, only a 4-byte
  vendor feature report (reads back as zeros), and Wobkey documents VIA as wired and 2.4 GHz only.
- Seizing the device: `IOHIDDeviceOpen` with the seize flag returns `kIOReturnNotPrivileged` unless run as root.
- Karabiner-Elements: it seizes the device behind a DriverKit virtual keyboard, so a wedged driver leaves the
  board dead, and its user agents have been off on this Mac since 2026-10-29. An independent review picked this
  design over a generated Karabiner config. Running both is untested.

## Lighting

Not reachable over Bluetooth. Through the 2.4 GHz dongle (plug it in, hold Fn+4 on the board) or a USB cable,
`crush80 light` talks VIA to the board's RGB matrix (raw HID, usage page 0xFF60, channel 3):

```
crush80 light                                    # brightness, effect, speed, hue, saturation as the board reports them
crush80 light brightness 6                       # 0 to 9, or 50%
crush80 light effect light color blue            # a steady effect, then red orange yellow green cyan blue purple magenta pink white
crush80 light effect breathe speed 2 hue 170 sat 200   # several at once; speed 0 to 4, hue and sat 0 to 255
crush80 light effects                            # the 19 effect names and numbers
crush80 light try                                # step through effects 1 to 18 in bright green; mark the ones that take the colour
crush80 light save                               # keep the current lighting through power off
```

- Nothing is kept until `crush80 light save`; turning the board off and on brings the saved lighting back.
- The dongle and the cable must be in `devices` in the config. A new install lists both: the dongle is
  VID 0x320F, PID 0x5088, and the cable is VID 0x320F, PID 0x5055 (from Wobkey's wired file). An older
  config lists only Bluetooth: add them, then restart the agent.
- Ranges and effect names come from Wobkey's VIA definition for the RGB model (not included
  in this repository; download the zip from wobkey.com/pages/support-for-crush-80; the wired and 2.4G files differ
  only in the product id): brightness 0 to 9, speed 0 to 4, effects 0 off, 1 wave, 2 colour_cloud, 3 vortex,
  4 mix_colour, 5 breathe, 6 light, 7 slowly_off, 8 stone, 9 laser, 10 starry, 11 flowers_open, 12 traverse,
  13 wave_bar, 14 meteor, 15 rain, 16 scan, 17 trigger_colour, 18 center_spread. The file offers the colour
  control on every effect but off.
- Measured on this board (2026-11-09): brightness changes show. Hue and saturation are accepted and read back
  but did not show in effect 1 (wave, a rainbow). Which effects show the colour is not measured yet; `light`
  (6) is the likely steady one.
- The logo and side LEDs are not on VIA. The file lists them as keys only (logo mode, colour, power; side mode,
  colour, power), so they stay on the board's Fn keys.

Without the dongle: the board's own Fn keys (from a third-party guide, check on the board): Fn+Backspace on/off,
Fn+\ cycle mode, Fn+/ solid colour mode, Fn+Up/Down brightness, Fn+Left/Right speed, Fn+Page Up/Page Down hue,
Fn+Home/End saturation.

## Limits

- Bindings beyond plain remaps run on this Mac only, and only while the agent runs.
- Typed output is blocked by secure text fields in some apps (password fields).
- Keys the board handles itself, such as Fn layers, Bluetooth channel switching and LED controls, still work.
- A key held down at the moment of locking keeps working until it is released, then it is dead too.
- Firmware mouse keys (report 4) cannot be mapped.
- A layer key cannot send a bare modifier (a typed modifier would not modify real key presses).
- The agent can type letters, digits, punctuation, F1 to F20, arrows and navigation keys, and six media keys
  (mute, volume up and down, play/pause, next, previous). Other outputs are plain remaps only.
- A toggled layer stays on through a lock; holds and held keys are let go.
- A single-key lock toggle (Pause) cannot also be bound.

## Tests

- `.build/release/logic-tests`: SIMULATED. Synthetic key sequences through the lock, the bindings, the layer
  router, tap-hold, macro recording and the map builder, lighting requests against a simulated board, and
  what the window may ask of the agent (accepted and refused configs, lighting ranges). No HID device.
- `crush80 ui-selftest [--dark] [--size 900x620] [--state locked|offline|nogrant|dongle] [--shot out.png]`:
  the window's real page in the real web view, off screen, with canned state and no agent or keyboard
  (SIMULATED keyboard). Passes when the page asks for its state and raises no error. `scripts/install.sh` runs it.
- `crush80 prove`: REAL keyboard lock proof. Compares raw Crush80 reports with events macOS delivered. Its
  reconnect step is "turn the board off and on" over Bluetooth and "unplug and replug the dongle" on 2.4 GHz.

macOS refuses to create a virtual HID keyboard without an Apple-issued entitlement, so no simulated device
test of the OS path exists.
