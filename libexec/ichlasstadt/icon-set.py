#!/usr/bin/env python3
import ctypes
import os
import sys


def fail(message, code=1):
    print(f"icon-set.py: {message}", file=sys.stderr)
    sys.exit(code)


if os.environ.get("ICHLASSTADT_INTERNAL") != "1":
    print("icon-set.py — внутренний скрипт; запускайте через ./init.sh",
          file=sys.stderr)
    sys.exit(1)
if len(sys.argv) != 3:
    fail("Использование: icon-set.py ОКНО ФАЙЛ", 2)

try:
    window = int(sys.argv[1], 16)
    with open(sys.argv[2], "rb") as f:
        values = [int(x) for x in f.read().split(b",") if x.strip()]
except (OSError, ValueError) as e:
    fail(str(e))

if len(values) < 2:
    fail("файл значка пуст или повреждён")
width, height = values[0], values[1]
if width <= 0 or height <= 0 or len(values) != 2 + width * height:
    fail("некорректные размеры или число пикселей в файле значка")

try:
    x11 = ctypes.CDLL("libX11.so.6")
except OSError as e:
    fail(f"не удалось загрузить libX11.so.6: {e}")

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
    fail("не удалось открыть X11-дисплей")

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

# 2027-01-01T05:46:39
# sha256: 97870c8c70a4cb185bdb583ba21184aafe3a8a0a6918bed742c4ae0178cfa823
