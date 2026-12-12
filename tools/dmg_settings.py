# dmgbuild settings for the BiruVideoAI installer.
# Called by scripts/make_dmg.sh with -D app=... -D background=... -D volume_icon=...
# `defines` is provided by dmgbuild.
import os.path

app = defines["app"]  # noqa: F821
app_name = os.path.basename(app)

format = "ULFO"            # LZFSE, macOS 10.11+
filesystem = "HFS+"
files = [app]
# Named as the background text says ("Arrastra BiruVideoAI a Aplicaciones").
symlinks = {"Aplicaciones": "/Applications"}
# No hide_extensions: it sets FinderInfo on the bundle, which fails strict code-signature
# checks. Finder already hides ".app" by default.
icon = defines["volume_icon"]  # noqa: F821
background = defines["background"]  # noqa: F821  (TIFF with @1x and @2x)

window_rect = ((200, 140), (640, 400))
default_view = "icon-view"
show_status_bar = False
show_tab_view = False
show_toolbar = False
show_pathbar = False
show_sidebar = False
include_icon_view_settings = True

icon_size = 128
text_size = 13
arrange_by = None
icon_locations = {
    app_name: (160, 190),
    "Aplicaciones": (480, 190),
}
