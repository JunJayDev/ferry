#!/usr/bin/env python3
"""Keeps a Deskflow server's links to the host right while Ferry's stage comes and goes.

Deskflow takes a computer's screen to be the box around all its displays, and
a link names a part of an edge in percent of that box. While Ferry has a
window over, the host's desktop also holds Ferry's stage, so the host's own
screen is only a part of the box, a different part for every size of stage.
Ferry runs this script whenever that changes (see Sources/Ferry/DesktopCommand.swift);
it writes the percentages of the moment into every link that names the host,
and has Deskflow read its settings again.

    defaults write com.whyeung.ferry hostDesktopCommand \\
        "/path/to/Scripts/deskflow-follow.py --config ~/Library/Deskflow/deskflow-server.conf --screen MacMini"

--screen is the host's name in the Deskflow settings. Links are rewritten in
the "links" section only, and only their intervals for that screen:

    MacBook:
        down(58.21,81.42) = MacMini(0,44.13)     <- the part after "MacMini"
    MacMini:
        up(0,44.13) = MacBook(58.21,81.42)       <- the part after "up"

A link through the screen's top or bottom edge gets FERRY_ACROSS_FROM/TO, one
through its left or right edge FERRY_DOWN_FROM/TO. Everything else in the
file stays as it is. The first time, the file is copied to
<config>.before-ferry.

Deskflow 1.27 reads its settings only when it starts (its server ends on
SIGHUP instead of reading them again), so after a change the Deskflow app is
quit and opened again, hidden: mouse and keyboard sharing stops for a few
seconds. --no-restart leaves that out; --dry-run prints the file it would
write and touches nothing. Nothing is done when the values are already there,
and Deskflow is not opened when it was not running.
"""
import argparse
import os
import re
import shutil
import subprocess
import sys
import time

ACROSS = {"up", "down"}
DOWN = {"left", "right"}
NUMBER = r"\d+(?:\.\d+)?"
LINK = re.compile(
    r"^(?P<indent>\s*)(?P<edge>up|down|left|right)(?P<own>\(\s*" + NUMBER + r"\s*,\s*" + NUMBER + r"\s*\))?"
    r"(?P<equals>\s*=\s*)(?P<target>[^\s(#]+)(?P<theirs>\(\s*" + NUMBER + r"\s*,\s*" + NUMBER + r"\s*\))?(?P<rest>.*)$")
HEADER = re.compile(r"^\s*(?P<name>[^\s:#][^:#]*):\s*(#.*)?$")


def percent(value):
    """A percentage as Deskflow's files write it: no trailing zeros."""
    text = f"{float(value):.2f}".rstrip("0").rstrip(".")
    return text or "0"


def rewrite(text, screen, across, down):
    """The settings with every interval on `screen` set to `across` (links
    through its top and bottom edge) or `down` (left and right)."""
    def interval(edge):
        low, high = across if edge in ACROSS else down
        return f"({percent(low)},{percent(high)})"

    out = []
    in_links = False
    current = None
    for line in text.split("\n"):
        stripped = line.strip()
        if stripped.startswith("section:"):
            in_links = stripped.split(":", 1)[1].strip() == "links"
            current = None
        elif stripped == "end":
            in_links = False
        elif in_links and not stripped.startswith("#"):
            header = HEADER.match(line)
            link = LINK.match(line)
            if link:
                own, theirs = link["own"] or "", link["theirs"] or ""
                if current == screen:
                    own = interval(link["edge"])
                if link["target"] == screen:
                    # Leaving a screen downwards arrives on the other's top edge, and so on:
                    # both are edges that run across, or both edges that run down.
                    theirs = interval(link["edge"])
                line = f'{link["indent"]}{link["edge"]}{own}{link["equals"]}{link["target"]}{theirs}{link["rest"]}'
            elif header:
                current = header["name"].strip()
        out.append(line)
    return "\n".join(out)


def restart_deskflow():
    """Quits the Deskflow app and opens it again, hidden. Returns what happened."""
    def running(pattern):
        return subprocess.run(["pgrep", "-f", pattern], capture_output=True).returncode == 0

    app = "/Applications/Deskflow.app"
    gui = app + "/Contents/MacOS/Deskflow"
    if not running(gui):
        return "Deskflow is not running; it reads the new values when it is opened"
    subprocess.run(["pkill", "-TERM", "-f", gui])
    for _ in range(40):
        if not running(gui):
            break
        time.sleep(0.1)
    else:
        return "Deskflow did not quit; the new values wait for its next start"
    subprocess.run(["pkill", "-TERM", "-f", app + "/Contents/MacOS/deskflow-core"])
    time.sleep(0.3)
    subprocess.run(["open", "-g", "-j", "-a", app])
    return "Deskflow restarted"


def main():
    parser = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    parser.add_argument("--config", required=True)
    parser.add_argument("--screen", required=True)
    parser.add_argument("--no-restart", action="store_true")
    parser.add_argument("--dry-run", action="store_true")
    args = parser.parse_args()

    try:
        across = (float(os.environ["FERRY_ACROSS_FROM"]), float(os.environ["FERRY_ACROSS_TO"]))
        down = (float(os.environ["FERRY_DOWN_FROM"]), float(os.environ["FERRY_DOWN_TO"]))
    except (KeyError, ValueError):
        sys.exit("FERRY_ACROSS_FROM/TO and FERRY_DOWN_FROM/TO must be set; Ferry sets them when it runs this script")
    if not (0 <= across[0] < across[1] <= 100 and 0 <= down[0] < down[1] <= 100):
        sys.exit(f"not a part of an edge: across {across}, down {down}")

    path = os.path.expanduser(args.config)
    with open(path, encoding="utf-8") as file:
        before = file.read()
    after = rewrite(before, args.screen, across, down)
    if args.dry_run:
        sys.stdout.write(after)
        return
    if after == before:
        print(f"{args.screen}: already {percent(across[0])}–{percent(across[1])} % across, nothing to do")
        return
    backup = path + ".before-ferry"
    if not os.path.exists(backup):
        shutil.copy2(path, backup)
    temporary = path + ".ferry-tmp"
    with open(temporary, "w", encoding="utf-8") as file:
        file.write(after)
    os.replace(temporary, path)
    outcome = "not restarted" if args.no_restart else restart_deskflow()
    print(f"{args.screen}: now {percent(across[0])}–{percent(across[1])} % across, "
          f"{percent(down[0])}–{percent(down[1])} % down; {outcome}")


if __name__ == "__main__":
    main()
