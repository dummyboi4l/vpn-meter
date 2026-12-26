# Run from the repository root with dmgbuild. The app is extracted from the verified ZIP.
import os

app = os.path.abspath(defines["app"])
files = [app]
symlinks = {"Applications": "/Applications"}
icon = os.path.abspath("macos/Meter.icns")
icon_locations = {"VPN Meter.app": (152, 188), "Applications": (488, 188)}
window_rect = ((240, 160), (640, 350))
icon_size = 104
text_size = 14
background = os.path.abspath("tools/install.png")
show_status_bar = show_tab_view = show_toolbar = show_pathbar = False
default_view = "icon-view"
format = "UDZO"

