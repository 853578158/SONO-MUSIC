import os
from pathlib import Path
import plistlib
import subprocess
from ds_store import DSStore
from tempfile import mkdtemp


def create_install_image(app, image, scratch):
    def run(*command):
        subprocess.run(command, check=True)

    with (app / "Contents/Info.plist").open("rb") as stream:
        info = plistlib.load(stream)
    scratch.mkdir(parents=True, exist_ok=True)
    stage = Path(mkdtemp(prefix="sono-dmg-", dir=scratch))
    staged_app = stage / app.name
    run("ditto", app, staged_app)
    applications = stage / "Applications"
    applications.symlink_to("/Applications")
    if set(stage.iterdir()) != {staged_app, applications}:
        raise ValueError("Unexpected disk image contents")
    run("python3", Path(__file__).with_name("check-candidate.py"), staged_app)
    working_image = stage.with_suffix(".dmg")
    run("hdiutil", "create", "-volname", "将 SONO 拖入右侧的应用程序文件夹", "-srcfolder", stage,
        "-size", "64m", "-format", "UDRW", working_image)
    mount = Path(mkdtemp(prefix="sono-dmg-mount-", dir=scratch))
    attached = plistlib.loads(subprocess.check_output(["hdiutil", "attach", "-plist", "-nobrowse", working_image]))
    writable_mount = Path(next(item["mount-point"] for item in attached["system-entities"] if "mount-point" in item))
    try:
        bounds = subprocess.check_output(["osascript", "-e",
            'tell application "Finder" to get bounds of window of desktop'], text=True)
        left, top, right, bottom = map(int, bounds.split(","))
        x, y = (left + right - 646) // 2, (top + bottom - 429) // 2
        with DSStore.open(str(writable_mount / ".DS_Store"), "w+") as layout:
            layout["."]["vSrn"] = ("long", 1)
            layout["."]["icvl"] = ("type", b"icnv")
            layout["."]["bwsp"] = {
                "WindowBounds": f"{{{{{x}, {y}}}, {{646, 396}}}}",
                "ShowStatusBar": False, "ShowToolbar": False, "ShowSidebar": False,
                "ShowPathbar": False, "ShowTabView": False, "ContainerShowSidebar": False,
            }
            layout["."]["icvp"] = {
                "viewOptionsVersion": 1, "arrangeBy": "none", "iconSize": 76.0,
                "textSize": 13.0, "labelOnBottom": True, "backgroundType": 0,
            }
            layout[app.name]["Iloc"] = (205, 182)
            layout["Applications"]["Iloc"] = (441, 182)
    finally:
        run("hdiutil", "detach", writable_mount)
    run("hdiutil", "convert", working_image, "-format", "UDZO", "-o", image)
    run("hdiutil", "verify", image)
    run("hdiutil", "attach", "-readonly", "-nobrowse", "-mountpoint", mount, image)
    try:
        shortcut = mount / "Applications"
        if os.readlink(shortcut) != "/Applications" or not shortcut.is_dir():
            raise ValueError("Mounted Applications shortcut is invalid")
        mounted_app = mount / app.name
        run("codesign", "--verify", "--deep", "--strict", mounted_app)
        run("python3", Path(__file__).with_name("check-candidate.py"), mounted_app)
        with (mounted_app / "Contents/Info.plist").open("rb") as stream:
            mounted_info = plistlib.load(stream)
        if any(mounted_info.get(key) != info.get(key) for key in ("CFBundleIdentifier", "CFBundleVersion", "CFBundleShortVersionString")):
            raise ValueError("Mounted disk image application identity differs from candidate")
    finally:
        run("hdiutil", "detach", mount)
