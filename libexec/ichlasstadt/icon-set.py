#!/usr/bin/env python3
import ctypes
import sys

if len(sys.argv) != 3:
    sys.exit(2)

window = int(sys.argv[1], 16)
with open(sys.argv[2], "rb") as f:
    values = [int(x) for x in f.read().split(b",")]

x11 = ctypes.CDLL("libX11.so.6")
x11.XOpenDisplay.argtypes = [ctypes.c_char_p]
x11.XOpenDisplay.restype = ctypes.c_void_p
x11.XInternAtom.argtypes = [ctypes.c_void_p, ctypes.c_char_p, ctypes.c_int]
x11.XInternAtom.restype = ctypes.c_ulong
x11.XChangeProperty.argtypes = [
    ctypes.c_void_p, ctypes.c_ulong, ctypes.c_ulong, ctypes.c_ulong,
    ctypes.c_int, ctypes.c_int, ctypes.POINTER(ctypes.c_ulong), ctypes.c_int,
]
x11.XChangeProperty.restype = ctypes.c_int
x11.XFlush.argtypes = [ctypes.c_void_p]
x11.XCloseDisplay.argtypes = [ctypes.c_void_p]

display = x11.XOpenDisplay(None)
if not display:
    sys.exit(1)

ok = 0
try:
    atom = x11.XInternAtom(display, b"_NET_WM_ICON", 0)
    cardinal = x11.XInternAtom(display, b"CARDINAL", 0)
    data = (ctypes.c_ulong * len(values))(*values)
    ok = x11.XChangeProperty(display, window, atom, cardinal, 32, 0,
                             data, len(values))
    x11.XFlush(display)
finally:
    x11.XCloseDisplay(display)

sys.exit(0 if ok else 1)

# 2026-12-31T19:51:11
# sha256: 30c650eec69b0d29aad82cff8f5ec4e6034c9a0657c999441b1800986e06b597
