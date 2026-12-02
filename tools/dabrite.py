"""Dab Rite GO BLE protocol (decoded from IR Sync 1.0.3, com.irconnect.app).

Service 0xFF00
  FF01  notify   device -> host: 7-byte temperature frames, 18-byte settings responses
  FF02  write    host -> device: 18-byte query / set commands (app also listens to FF02 notify)

Checksum (all frames): sum of every byte except the checksum byte, & 0xFF.

Temperature frame (7 bytes, ~2 Hz):  FE FD <hi> <lo> <chk> 0D 0A   value = u16 BE, whole deg C, 0 = no reading

Command / response (18 bytes):
  [0..1]  EE ED (host->device)  or  FE FD (device->host)
  [2]     A0 = query, A5 = set
  [3]     ledSwitch (options): bit0 guide light on, bit1 guide light 100% (else 50%),
                      bit2 light alerts, bits4-5 (0x30) dunk alarm, bit6 screen upright,
                      bit7 sound alerts
  [4]     tempClass:  bit7 = screen in F;  bits0-1 = active preset (0 lo, 1 md, 2 hi, 3 ap)
  [5..14] five u16 BE temps in the screen unit (0-999): lo, md, hi, ap, dunk
  [15]    checksum
  [16..17] 0D 0A
A query is all zeros after A0.
"""
from dataclasses import dataclass, field

SERVICE = "0000ff00-0000-1000-8000-00805f9b34fb"
FF01 = "0000ff01-0000-1000-8000-00805f9b34fb"
FF02 = "0000ff02-0000-1000-8000-00805f9b34fb"
CMD_QUERY = 0xA0
CMD_SET = 0xA5
PRESETS = ["lo", "md", "hi", "ap"]
TEMP_KEYS = ["lo", "md", "hi", "ap", "dunk"]


def checksum(buf, idx):
    return sum(b for i, b in enumerate(buf) if i != idx) & 0xFF


@dataclass
class Settings:
    use_fahrenheit: bool = True
    active_preset: str = "lo"
    laser_enabled: bool = False
    laser_brightness: int = 50
    internal_led_enabled: bool = False
    dunk_alarm_enabled: bool = False
    oled_normal_orientation: bool = True
    beep_enabled: bool = True
    temperatures: dict = field(default_factory=dict)  # deg C
    raw_led_switch: int = 0
    raw_temp_class: int = 0

    def temp_class(self):
        return (0x80 if self.use_fahrenheit else 0) | PRESETS.index(self.active_preset)

    def led_switch(self):
        v = 0
        v |= 0x01 if self.laser_enabled else 0
        v |= 0x02 if self.laser_brightness == 100 else 0
        v |= 0x04 if self.internal_led_enabled else 0
        v |= 0x30 if self.dunk_alarm_enabled else 0
        v |= 0x40 if self.oled_normal_orientation else 0
        v |= 0x80 if self.beep_enabled else 0
        return v


def build_query():
    m = bytearray(18)
    m[0:3] = b"\xEE\xED" + bytes([CMD_QUERY])
    m[16:18] = b"\r\n"
    m[15] = checksum(m, 15)
    return bytes(m)


def build_set(s: Settings):
    m = bytearray(18)
    m[0:5] = bytes([0xEE, 0xED, CMD_SET, s.led_switch(), s.temp_class()])
    for i, k in enumerate(TEMP_KEYS):
        t = round(s.temperatures[k])
        if not 0 <= t <= 999:
            raise ValueError(f"{k} temp {t} out of range 0-999 C")
        m[5 + 2 * i] = (t >> 8) & 0xFF
        m[6 + 2 * i] = t & 0xFF
    m[16:18] = b"\r\n"
    m[15] = checksum(m, 15)
    return bytes(m)


def parse_settings(b: bytes) -> Settings:
    led, tc = b[3], b[4]
    return Settings(
        use_fahrenheit=bool(tc & 0x80),
        active_preset=PRESETS[tc & 0x03],
        laser_enabled=bool(led & 0x01),
        laser_brightness=100 if led & 0x02 else 50,
        internal_led_enabled=bool(led & 0x04),
        dunk_alarm_enabled=(led & 0x30) == 0x30,
        oled_normal_orientation=bool(led & 0x40),
        beep_enabled=bool(led & 0x80),
        temperatures={k: (b[5 + 2 * i] << 8) | b[6 + 2 * i] for i, k in enumerate(TEMP_KEYS)},
        raw_led_switch=led,
        raw_temp_class=tc,
    )


def parse_frame(b: bytes):
    """Returns ('temp', deg_c) | ('settings', cmd, Settings) | ('bad', reason)."""
    if len(b) == 7 and b[:2] == b"\xFE\xFD" and b[5:] == b"\r\n":
        if checksum(b, 4) != b[4]:
            return ("bad", "temp checksum")
        return ("temp", (b[2] << 8) | b[3])
    if len(b) == 18 and b[:2] == b"\xFE\xFD" and b[16:] == b"\r\n":
        if b[2] not in (CMD_QUERY, CMD_SET):
            return ("bad", f"unknown cmd {b[2]:#x}")
        if checksum(b, 15) != b[15]:
            return ("bad", "settings checksum")
        return ("settings", b[2], parse_settings(b))
    return ("bad", f"unrecognised {b.hex()}")


def split_packets(data: bytes):
    """FF01 notifications can carry several frames back to back; split on 0D 0A."""
    out, cur = [], bytearray()
    for i, x in enumerate(data):
        cur.append(x)
        if len(cur) >= 7 and cur[-2:] == b"\r\n" and len(cur) in (7, 18):
            out.append(bytes(cur))
            cur = bytearray()
    if cur:
        out.append(bytes(cur))
    return out


def c_to_f(c):
    return c * 9 / 5 + 32


if __name__ == "__main__":
    q = build_query()
    print("query:", q.hex(" "))
    # self-check against frames captured 2026-11-30
    for h in ["fefd0000120d0a", "fefd01465 90d0a".replace(" ", ""), "fefd00abbd0d0a"]:
        print(h, parse_frame(bytes.fromhex(h)))
