#!/usr/bin/env python3
"""Minimal fake Marstek Venus E for testing the app without a battery.

Answers the read-only Local API methods over UDP like a Venus E (hardware v2, firmware 154).
Run it on your Mac, then in the Simulator set the battery IP to 127.0.0.1 (port 30000).

    python3 Tools/fake_battery.py [--port 30000] [--drop 0.2] [--delay 0.3] [--v3]

--drop   probability of silently ignoring a request (exercise timeouts/retries)
--delay  seconds to wait before answering
--v3     answer like a Venus E 3.0 on firmware 139 (scaled temperature/capacity)
"""
import argparse
import json
import math
import random
import socket
import time

parser = argparse.ArgumentParser()
parser.add_argument("--host", default="0.0.0.0")
parser.add_argument("--port", type=int, default=30000)
parser.add_argument("--drop", type=float, default=0.0)
parser.add_argument("--delay", type=float, default=0.2)
parser.add_argument("--v3", action="store_true")
args = parser.parse_args()


def state():
    phase = time.time() / 900 * 2 * math.pi  # 15-minute cycle
    soc = round(55 + 35 * math.sin(phase))
    power = round(1100 * math.cos(phase) / 10) * 10  # + = charging
    return soc, power


def result_for(method):
    soc, power = state()
    if method == "Marstek.GetDevice":
        return {"device": "VenusE 3.0" if args.v3 else "VenusE", "ver": 139 if args.v3 else 154,
                "ble_mac": "a1b2c3d4e5f6", "wifi_mac": "f6e5d4c3b2a1", "wifi_name": "FakeWiFi", "ip": "127.0.0.1"}
    if method == "ES.GetStatus":
        return {"id": 0, "bat_soc": soc, "bat_cap": 5120, "pv_power": 0, "ongrid_power": round(power * 1.04),
                "offgrid_power": 0, "bat_power": power, "total_pv_energy": 0,
                "total_grid_output_energy": 2548, "total_grid_input_energy": 3273, "total_load_energy": 0}
    if method == "Bat.GetStatus":
        remaining = soc / 100 * 5120
        return {"id": 0, "soc": str(soc), "charg_flag": True, "dischrg_flag": True,
                "bat_temp": 255 if args.v3 else 25.5,
                "bat_capacity": round(remaining / 10, 1) if args.v3 else round(remaining),
                "rated_capacity": 5120}
    if method == "ES.GetMode":
        return {"id": 0, "mode": "Auto", "ongrid_power": round(power * 1.04), "offgrid_power": 0,
                "bat_soc": soc, "ct_state": 0}
    return None


sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
sock.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
sock.bind((args.host, args.port))
print(f"Fake Venus E listening on {args.host}:{args.port} (UDP). Ctrl-C to stop.")

while True:
    data, addr = sock.recvfrom(4096)
    try:
        request = json.loads(data)
        rid, method = request.get("id"), request.get("method")
    except (ValueError, AttributeError):
        print(f"{addr}: not JSON, ignored")
        continue
    if random.random() < args.drop:
        print(f"{addr}: {method} id={rid} -> dropped")
        continue
    time.sleep(args.delay)
    result = result_for(method)
    if result is None:
        reply = {"id": rid, "src": "VenusE-fake", "error": {"code": -32601, "message": "Method not found"}}
    else:
        reply = {"id": rid, "src": "VenusE-fake", "result": result}
    sock.sendto(json.dumps(reply).encode(), addr)
    print(f"{addr}: {method} id={rid} -> {'error' if result is None else 'ok'}")
