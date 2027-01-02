#!/usr/bin/env python3
"""TUI-меню Ichlasstadt: вкладки «Софт» и «Игры» с запуском приложений."""

import curses
import os
import re
import subprocess
import sys
import time

ID_RE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._-]*$")
CATEGORIES = (("software", "Софт"), ("games", "Игры"))
STATUS_TIMEOUT = 3.0


def read_app_conf(path):
    name = ""
    comment = ""
    exec_path = ""
    try:
        with open(path, "r", encoding="utf-8") as handle:
            lines = handle.read().splitlines()
    except (OSError, UnicodeDecodeError):
        return None
    for line in lines:
        key, sep, value = line.partition("=")
        if not sep:
            continue
        if key == "name":
            name = value
        elif key == "comment":
            comment = value
        elif key == "exec":
            exec_path = value
    return name, comment, exec_path


def scan(root):
    apps = {}
    for kind, _label in CATEGORIES:
        entries = []
        base = os.path.join(root, "opt", "native", kind)
        try:
            names = sorted(os.listdir(base))
        except OSError:
            names = []
        for ident in names:
            if not ID_RE.match(ident):
                continue
            app_dir = os.path.join(base, ident)
            conf_path = os.path.join(app_dir, "app.conf")
            if not os.path.isfile(conf_path):
                continue
            parsed = read_app_conf(conf_path)
            if parsed is None:
                continue
            name, comment, exec_path = parsed
            if not exec_path or exec_path.startswith("/"):
                continue
            if ".." in exec_path.split("/"):
                continue
            target = os.path.join(app_dir, exec_path)
            if not (os.path.isfile(target) and os.access(target, os.X_OK)):
                continue
            entries.append(
                {
                    "id": ident,
                    "name": name or ident,
                    "comment": comment,
                }
            )
        apps[kind] = entries
    return apps


def safe_addstr(win, row, col, text, attr=0):
    height, width = win.getmaxyx()
    if row < 0 or row >= height or col < 0 or col >= width:
        return
    limit = width - col - 1
    if limit <= 0:
        return
    try:
        win.addstr(row, col, text[:limit], attr)
    except curses.error:
        pass


class Menu:
    def __init__(self, stdscr, root, apps):
        self.stdscr = stdscr
        self.root = root
        self.apps = apps
        self.tab = 0
        self.selected = {kind: 0 for kind, _label in CATEGORIES}
        self.offset = {kind: 0 for kind, _label in CATEGORIES}
        self.status = ""
        self.status_attr = 0
        self.status_until = 0.0

        curses.curs_set(0)
        self.stdscr.keypad(True)
        # Не задаём номера ANSI-цветов: в светлых темах терминала они могут
        # давать серый текст на белом. Инверсия использует цветовую пару
        # терминала по умолчанию и всегда сохраняет контраст.
        if curses.has_colors():
            curses.start_color()
            try:
                curses.use_default_colors()
            except curses.error:
                pass
        self.tab_active_attr = curses.A_REVERSE | curses.A_BOLD
        self.selected_attr = curses.A_REVERSE | curses.A_BOLD
        self.error_attr = curses.A_BOLD

    def draw(self):
        self.stdscr.erase()
        height, width = self.stdscr.getmaxyx()
        if height < 6 or width < 24:
            safe_addstr(
                self.stdscr,
                0,
                0,
                "Терминал слишком мал для меню.",
                curses.A_BOLD,
            )
            self.stdscr.refresh()
            return

        safe_addstr(self.stdscr, 0, 1, "Ichlasstadt", curses.A_BOLD)
        col = 1 + len("Ichlasstadt") + 2
        for index, (_kind, label) in enumerate(CATEGORIES):
            tab_text = f" {label} "
            attr = self.tab_active_attr if index == self.tab else curses.A_BOLD
            safe_addstr(self.stdscr, 0, col, tab_text, attr)
            col += len(tab_text) + 2

        try:
            self.stdscr.hline(1, 1, curses.ACS_HLINE, width - 2)
        except curses.error:
            pass

        kind, _label = CATEGORIES[self.tab]
        entries = self.apps[kind]
        body_top = 2
        body_rows = height - 4
        if body_rows < 1:
            body_rows = 1

        if not entries:
            safe_addstr(
                self.stdscr,
                body_top,
                2,
                "(ничего не установлено)",
                curses.A_DIM,
            )
        else:
            selected = self.selected[kind]
            if selected >= len(entries):
                selected = len(entries) - 1
            if selected < 0:
                selected = 0
            self.selected[kind] = selected

            offset = self.offset[kind]
            if selected < offset:
                offset = selected
            if selected >= offset + body_rows:
                offset = selected - body_rows + 1
            if offset < 0:
                offset = 0
            max_offset = max(0, len(entries) - body_rows)
            if offset > max_offset:
                offset = max_offset
            self.offset[kind] = offset

            row_width = max(1, width - 4)
            for row_index in range(body_rows):
                index = offset + row_index
                if index >= len(entries):
                    break
                app = entries[index]
                text = f"  {app['name']}"
                if app["comment"]:
                    text += f" — {app['comment']}"
                if index == selected:
                    text = text[:row_width].ljust(row_width)
                    safe_addstr(
                        self.stdscr,
                        body_top + row_index,
                        2,
                        text,
                        self.selected_attr,
                    )
                else:
                    safe_addstr(self.stdscr, body_top + row_index, 2, text)

        if self.status:
            safe_addstr(
                self.stdscr, height - 2, 2, self.status, self.status_attr
            )

        help_text = (
            "↑↓/j k выбор  PgUp/PgDn  Home/End  "
            "Tab/←→ вкладки  Enter запуск  q/й/Esc выход"
        )
        safe_addstr(self.stdscr, height - 1, 1, help_text, curses.A_DIM)
        self.stdscr.refresh()

    def set_status(self, text, attr):
        self.status = text
        self.status_attr = attr
        self.status_until = time.monotonic() + STATUS_TIMEOUT if text else 0.0

    def clear_status(self):
        self.set_status("", 0)

    def expire_status(self):
        if self.status and time.monotonic() >= self.status_until:
            self.clear_status()

    def status_timeout_ms(self):
        if not self.status:
            return -1
        remaining = self.status_until - time.monotonic()
        if remaining <= 0:
            return 0
        return max(1, int(remaining * 1000) + 1)

    def launch(self):
        kind, _label = CATEGORIES[self.tab]
        entries = self.apps[kind]
        if not entries:
            return
        app = entries[self.selected[kind]]
        native = os.path.join(
            self.root, "usr", "libexec", "ichlasstadt", "native.sh"
        )
        try:
            result = subprocess.run(
                [native, kind, app["id"]],
                cwd=self.root,
                stdout=subprocess.PIPE,
                stderr=subprocess.PIPE,
                text=True,
                check=False,
            )
        except OSError as error:
            self.set_status(
                f"Не удалось запустить: {app['name']} — {error}",
                self.error_attr,
            )
            return

        if result.returncode == 0:
            log_path = f"var/opt/native/{kind}/{app['id']}/{app['id']}.log"
            self.set_status(
                f"Запущено: {app['name']} · Журнал: {log_path}",
                curses.A_BOLD,
            )
        else:
            lines = (result.stderr or result.stdout).strip().splitlines()
            detail = lines[-1] if lines else f"код {result.returncode}"
            self.set_status(
                f"Не удалось запустить: {app['name']} — {detail}",
                self.error_attr,
            )

    def move(self, delta):
        kind, _label = CATEGORIES[self.tab]
        count = len(self.apps[kind])
        if count == 0:
            return
        current = self.selected[kind]
        current = max(0, min(count - 1, current + delta))
        self.selected[kind] = current

    def switch_tab(self, delta):
        self.tab = (self.tab + delta) % len(CATEGORIES)
        self.clear_status()

    def handle_key(self, key):
        if isinstance(key, str):
            if key == "\x1b":
                return False
            if key == "\t":
                self.switch_tab(1)
                return True
            if key in ("\n", "\r"):
                self.launch()
                return True
            low = key.lower()
            if low in ("q", "й"):
                return False
            if low == "k":
                self.move(-1)
            elif low == "j":
                self.move(1)
            return True

        if key in (9, curses.KEY_RIGHT):
            self.switch_tab(1)
        elif key in (curses.KEY_BTAB, curses.KEY_LEFT):
            self.switch_tab(-1)
        elif key in (curses.KEY_UP, ord("k")):
            self.move(-1)
        elif key in (curses.KEY_DOWN, ord("j")):
            self.move(1)
        elif key == curses.KEY_PPAGE:
            _kind, _label = CATEGORIES[self.tab]
            height, _width = self.stdscr.getmaxyx()
            self.move(-max(1, height - 4))
        elif key == curses.KEY_NPAGE:
            _kind, _label = CATEGORIES[self.tab]
            height, _width = self.stdscr.getmaxyx()
            self.move(max(1, height - 4))
        elif key == curses.KEY_HOME:
            kind, _label = CATEGORIES[self.tab]
            self.selected[kind] = 0
        elif key == curses.KEY_END:
            kind, _label = CATEGORIES[self.tab]
            self.selected[kind] = max(0, len(self.apps[kind]) - 1)
        elif key in (10, 13, curses.KEY_ENTER):
            self.launch()
        return True

    def run(self):
        while True:
            self.expire_status()
            self.draw()
            self.stdscr.timeout(self.status_timeout_ms())
            try:
                key = self.stdscr.get_wch()
                if key == -1:
                    continue
            except KeyboardInterrupt:
                break
            except curses.error:
                continue
            if not self.handle_key(key):
                break
        self.stdscr.timeout(-1)


def main():
    if os.environ.get("ICHLASSTADT_INTERNAL") != "1":
        print(
            "menu.py — внутренний скрипт; запускайте через ./init.sh",
            file=sys.stderr,
        )
        return 1
    root = sys.argv[1] if len(sys.argv) > 1 else os.getcwd()
    apps = scan(root)
    if not any(apps[kind] for kind, _label in CATEGORIES):
        print("Установленных программ и игр нет.")
        return 0
    try:
        curses.wrapper(lambda stdscr: Menu(stdscr, root, apps).run())
    except curses.error as error:
        print(f"menu.py: ошибка терминала: {error}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())

# 2027-01-02T17:17:23
# sha256: 907e74ae925034e7d8494df9d2bb65564dac0aa1720e2accec30bfbd76260d46
