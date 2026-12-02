"""Interactive Dab Rite GO daemon: holds the BLE link, logs everything, executes commands from a file.

Commands (one per line, written to CMD file; file is consumed):
  query
  set [tc=0x..] [led=0x..] [lo=N] [md=N] [hi=N] [ap=N] [dunk=N]   (unspecified fields = last read values, raw)
  raw <hex>          (18-byte message; checksum byte recomputed)
  quit
"""
import asyncio
import os
import sys
import time
from datetime import datetime
from bleak import BleakClient, BleakScanner
import dabrite as d

NAME = "Dab Rite GO BLE"
ADDR = os.environ.get("GO_ADDRESS", "")  # optional: a known address, else found by name
CMD = sys.argv[1]
TOTAL = float(sys.argv[2]) if len(sys.argv) > 2 else 1800

last_raw = None  # last 18-byte settings response
resp_evt = asyncio.Event()


def log(*a):
    print(f"{datetime.now():%H:%M:%S.%f}"[:-3], *a, flush=True)


def checksummed(m: bytearray):
    m[15] = d.checksum(m, 15)
    return bytes(m)


def build_set_from(base: bytes, **kw):
    m = bytearray(18)
    m[0:3] = b"\xEE\xED\xA5"
    m[3] = kw.get("led", base[3])  # options byte
    m[4] = kw.get("tc", base[4])   # unit/preset byte
    for i, k in enumerate(d.TEMP_KEYS):
        v = kw.get(k, (base[5 + 2 * i] << 8) | base[6 + 2 * i])
        m[5 + 2 * i], m[6 + 2 * i] = (v >> 8) & 0xFF, v & 0xFF
    m[16:18] = b"\r\n"
    return checksummed(m)


async def send(c, msg: bytes, label):
    global last_raw
    resp_evt.clear()
    for attempt in range(1, 6):
        log(f"TX {label} #{attempt}: {msg.hex(' ')}")
        try:
            await c.write_gatt_char(d.FF02, msg, response=True)
        except Exception as e:
            log("  write error:", e)
            try:
                await c.write_gatt_char(d.FF02, msg, response=False)
            except Exception as e2:
                log("  write-no-resp error:", e2)
        try:
            await asyncio.wait_for(resp_evt.wait(), 0.8 if msg[2] == 0xA0 else 2.0)
            return True
        except asyncio.TimeoutError:
            await asyncio.sleep(0.1)
    log(f"  no response to {label}")
    return False


async def session(dev, end):
    global last_raw
    buf = bytearray()
    disc = asyncio.Event()

    def on(src):
        def f(_, data):
            global last_raw
            nonlocal buf
            data = bytes(data)
            if data != bytes.fromhex("fefd0000120d0a"):
                pass
            for pkt in d.split_packets(data):
                r = d.parse_frame(pkt)
                if r[0] == "temp":
                    if r[1]:
                        log(f"[{src}] temp {r[1]} C / {d.c_to_f(r[1]):.0f} F")
                elif r[0] == "settings":
                    last_raw = pkt
                    s = r[2]
                    log(f"[{src}] RX {'QUERY' if r[1] == 0xA0 else 'SET'} reply: {pkt.hex(' ')}")
                    log(f"    tc=0x{s.raw_temp_class:02x} led=0x{s.raw_led_switch:02x} temps={s.temperatures} "
                        f"preset={s.active_preset} F={s.use_fahrenheit} beep={s.beep_enabled} dunkAlarm={s.dunk_alarm_enabled} "
                        f"laser={s.laser_enabled}/{s.laser_brightness} led={s.internal_led_enabled} oledNormal={s.oled_normal_orientation}")
                    resp_evt.set()
                else:
                    log(f"[{src}] OTHER {pkt.hex(' ')}  {r}")
        return f

    async with BleakClient(dev, timeout=20.0, disconnected_callback=lambda _: disc.set()) as c:
        log("connected")
        await c.start_notify(d.FF01, on("FF01"))
        await c.start_notify(d.FF02, on("FF02"))
        await asyncio.sleep(1.0)
        await send(c, d.build_query(), "query")
        next_keepalive = time.time() + 60
        while time.time() < end and not disc.is_set():
            await asyncio.sleep(0.2)
            if time.time() > next_keepalive:
                await send(c, d.build_query(), "keepalive query")
                next_keepalive = time.time() + 60
            if not os.path.exists(CMD):
                continue
            lines = open(CMD).read().strip().splitlines()
            os.remove(CMD)
            for line in lines:
                parts = line.split()
                if not parts:
                    continue
                log(f"CMD {line}")
                if parts[0] == "query":
                    await send(c, d.build_query(), "query")
                elif parts[0] == "set":
                    if last_raw is None:
                        log("  no settings read yet")
                        continue
                    kw = {}
                    for p in parts[1:]:
                        k, v = p.split("=")
                        kw[k] = int(v, 0)
                    await send(c, build_set_from(last_raw, **kw), "set")
                elif parts[0] == "raw":
                    m = bytearray(bytes.fromhex("".join(parts[1:])))
                    await send(c, checksummed(m), "raw")
                elif parts[0] == "quit":
                    return True
        if disc.is_set():
            log("disconnected")
    return False


async def main():
    end = time.time() + TOTAL
    while time.time() < end:
        log("waiting for device (pairing mode)...")
        dev = await BleakScanner.find_device_by_filter(
            lambda x, a: x.address == ADDR or (a.local_name or x.name) == NAME, timeout=60)
        if not dev:
            continue
        try:
            if await session(dev, end):
                break
        except Exception as e:
            log(f"session error: {type(e).__name__}: {e}")
    log("daemon exit")


asyncio.run(main())
