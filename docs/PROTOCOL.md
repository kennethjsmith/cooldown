# Dab Rite GO Bluetooth protocol

Notes on how the Dab Rite GO talks over Bluetooth Low Energy, worked out by watching the device and
cross-checking against the behaviour of the official IR Sync app. Verified on a GO model TD5322A with
firmware V3.1.2. Nothing here is official; use at your own risk.

## Connection

- Advertised name: `Dab Rite GO BLE`. No pairing, bonding or PIN.
- The GO accepts one connection at a time. If the IR Sync app is connected, nothing else can be.
- Device Information service `180A`: model number `2A24` (e.g. `TD5322A`), firmware `2A28` (e.g. `V3.1.2`).
- Service `FF00`:
  - `FF01`: read / notify, device → host (temperatures and settings replies)
  - `FF02`: write / write-without-response, host → device (commands)
- Wait about a second after subscribing to `FF01` before the first command; earlier ones are ignored.
  Replies usually arrive within 0.5 s.
- The GO switches itself off after 5 minutes without a button press, even while connected.

## Framing

Every frame ends `0D 0A`. The checksum byte is the sum of all the other bytes (including the trailing
`0D 0A`), `& 0xFF`. Several frames can arrive in one notification, so parse as a stream and resync on `FE FD`.

## Temperature (`FF01`, about 2 per second)

    FE FD hi lo chk 0D 0A

`hi lo` is a big-endian unsigned 16-bit value in **whole °C**, whatever unit the screen shows. `0` means no
reading: the screen shows LOW. The GO's lowest reading is 95 °C (203 °F); anything cooler is reported as 0.

Taking the quartz away makes the reading jump straight to 0, while quartz cooling in place creeps down to
95 °C first, so the two are easy to tell apart.

## Settings: query and set

Written to `FF02`; the reply arrives on `FF01` with header `FE FD` (often right after a temperature frame).

    EE ED cmd  opt  unit  loH loL  mdH mdL  hiH hiL  apH apL  dkH dkL  chk 0D 0A      (18 bytes)

- `cmd`: `A0` = query (every following byte before the checksum is `00`; checksum `92`),
  `A5` = set. A set is echoed back with what the GO stored.
- **Byte 3, options:**

  | Bit | Meaning |
  |---|---|
  | 0 | LED guide light on |
  | 1 | Guide light at 100 % (else 50 %) |
  | 2 | Light alerts |
  | 4–5 (`0x30`) | Dunk alarm |
  | 6 | Screen upright (clear = upside down) |
  | 7 | **Sound alerts**: the GO beeps at its active preset and dunk temperatures |

- **Byte 4, unit and preset:** bit 7 = screen in °F; bits 0–1 = active preset (0 Low, 1 Medium, 2 High,
  3 AP). The GO keeps only these bits.
- Five temperatures, big-endian u16, **in the screen's unit**: Low, Medium, High, AP (the preset only the
  app can select), Dunk. Range 0–999. Change the unit and the presets need converting too.
- Factory settings: options `0xF7`, unit/preset `0x81` (°F, Medium), 500 / 540 / 580 / 550 / 250 °F.

Always write back the values you read for anything you aren't changing. Clearing an unknown bit can, for
example, turn the screen upside down.

The IR Sync app keeps its own copy of these settings for each device and writes it back to the GO every time
the phone connects, so changes made elsewhere can be undone by opening the phone app.

The GO's own buttons change some of the same settings: the right button cycles Low / Medium / High (it
can't select AP), a right-button hold toggles the sounds, and so on. See the README.

## Dab Rite Pro (untested)

From the IR Sync app, the Pro uses the same service and characteristics and the same 7-byte temperature
frame (possibly in °F rather than °C). Its settings are different: a 22-byte query (`EE ED A5`, 17 zero
bytes, `0D 0A`) and a 22-byte reply split over two notifications, covering dab and dunk alarms, volume, key
tone, sound choices, colours, unit and bowl type. Cooldown doesn't support the Pro yet.

## Tools

`tools/` has the Python scripts (using [bleak](https://github.com/hbldh/bleak)) used to work this out:

- `dabrite.py`: the protocol (frames, checksums, settings encode/decode)
- `session.py [seconds] [file.csv]`: records the temperature stream to CSV
- `dabd.py <command-file>`: holds the connection, logs everything and runs `query` / `set …` / `raw …`
  commands written to a file

They find the GO by name; set `GO_ADDRESS` to connect to a specific one.
