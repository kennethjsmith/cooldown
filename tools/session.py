"""Log Dab Rite GO temps to CSV for a duration, reconnecting if the link drops.
Raw value = whole degrees C (confirmed against the device screen 2026-11-30)."""
import asyncio
import csv
import os
import sys
import time
from datetime import datetime
from bleak import BleakClient, BleakScanner

NAME = "Dab Rite GO BLE"
ADDR = os.environ.get("GO_ADDRESS", "")  # optional: a known address, else found by name
FF01 = "0000ff01-0000-1000-8000-00805f9b34fb"
FF02 = "0000ff02-0000-1000-8000-00805f9b34fb"
TOTAL = float(sys.argv[1]) if len(sys.argv) > 1 else 600
OUT = sys.argv[2] if len(sys.argv) > 2 else "session.csv"


def decode(b: bytes):
    if len(b) == 7 and b[0] == 0xFE and b[1] == 0xFD and b[5:] == b"\r\n":
        if ((b[2] + b[3] + 0x12) & 0xFF) == b[4]:
            return (b[2] << 8) | b[3]
    return None


async def main():
    end = time.time() + TOTAL
    f = open(OUT, "w", newline="")
    w = csv.writer(f)
    w.writerow(["time", "temp_c", "temp_f", "raw_hex"])
    while time.time() < end:
        dev = await BleakScanner.find_device_by_filter(
            lambda d, a: d.address == ADDR or (a.local_name or d.name) == NAME,
            timeout=min(30, max(1, end - time.time())))
        if not dev:
            continue
        print(f"{datetime.now():%H:%M:%S} connected", flush=True)
        gone = asyncio.Event()

        def on01(_, data):
            ts = datetime.now()
            v = decode(bytes(data))
            if v is None:
                print(f"{ts:%H:%M:%S.%f} raw {data.hex()}", flush=True)
                w.writerow([ts.isoformat(timespec="milliseconds"), "", "", data.hex()])
            else:
                tf = v * 9 / 5 + 32
                w.writerow([ts.isoformat(timespec="milliseconds"), v, round(tf), data.hex()])
                if v:
                    print(f"{ts:%H:%M:%S} {v:4d} °C  {tf:5.0f} °F", flush=True)
            f.flush()

        def on02(_, data):
            print(f"{datetime.now():%H:%M:%S} FF02 {data.hex()} {bytes(data)!r}", flush=True)

        try:
            async with BleakClient(dev, timeout=20.0, disconnected_callback=lambda _: gone.set()) as c:
                await c.start_notify(FF01, on01)
                await c.start_notify(FF02, on02)
                try:
                    await asyncio.wait_for(gone.wait(), timeout=max(0, end - time.time()))
                except asyncio.TimeoutError:
                    pass
        except Exception as e:
            print(f"{datetime.now():%H:%M:%S} error: {type(e).__name__}: {e}", flush=True)
        if gone.is_set():
            print(f"{datetime.now():%H:%M:%S} disconnected", flush=True)
    f.close()
    print("done")


asyncio.run(main())
