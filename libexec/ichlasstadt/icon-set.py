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

class XErrorEvent(ctypes.Structure):
    _fields_ = [
        ("type", ctypes.c_int),
        ("display", ctypes.c_void_p),
        ("resourceid", ctypes.c_ulong),
        ("serial", ctypes.c_ulong),
        ("error_code", ctypes.c_ubyte),
        ("request_code", ctypes.c_ubyte),
        ("minor_code", ctypes.c_ubyte),
    ]


XErrorHandler = ctypes.CFUNCTYPE(
    ctypes.c_int, ctypes.c_void_p, ctypes.POINTER(XErrorEvent))


def x_error_handler(_display, event):
    global x_error_code
    x_error_code = event.contents.error_code
    return 0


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
x11.XSync.argtypes = [ctypes.c_void_p, ctypes.c_int]
x11.XSync.restype = ctypes.c_int
x11.XSetErrorHandler.argtypes = [XErrorHandler]
x11.XSetErrorHandler.restype = ctypes.c_void_p
x11.XCloseDisplay.argtypes = [ctypes.c_void_p]

display = x11.XOpenDisplay(None)
if not display:
    fail("не удалось открыть X11-дисплей")

x_error_code = 0
handler = XErrorHandler(x_error_handler)
x11.XSetErrorHandler(handler)

ok = 0
try:
    atom = x11.XInternAtom(display, b"_NET_WM_ICON", 0)
    cardinal = x11.XInternAtom(display, b"CARDINAL", 0)
    data = (ctypes.c_ulong * len(values))(*values)
    ok = x11.XChangeProperty(display, window, atom, cardinal, 32, 0,
                             data, len(values))
    x11.XSync(display, 0)
finally:
    x11.XCloseDisplay(display)

if x_error_code == 3:  # BadWindow: окно успело закрыться
    fail(f"окно {sys.argv[1]} уже закрыто", 3)
if x_error_code:
    fail("ошибка X11 при установке иконки (код %d)" % x_error_code)
if not ok:
    fail("не удалось установить свойство _NET_WM_ICON")

sys.exit(0)

# 2027-01-02T13:56:20
# sha256: 06a76f8bef9c975bb49aee73388e15debab91a1027dfb3dc25e038194a093587
