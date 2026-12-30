"""Shared settings for Django admin and worker reviews."""
from django.templatetags.static import static

UNFOLD = {
    "SITE_TITLE": "AIRway Admin",
    "SITE_HEADER": "AIRway",
    "SITE_URL": None,
    "THEME": "light",
    "SHOW_BACK_BUTTON": True,
    "BORDER_RADIUS": "0.75rem",
    "STYLES": [lambda request: static("core/console/workspace.css")],
    "SCRIPTS": [lambda request: static("core/console/workspace.js")],
    "COLORS": {
        "primary": {
            "50": "#eff8f3", "100": "#dff1e6", "200": "#bde3cf",
            "300": "#8cc9ae", "400": "#51a580", "500": "#31805e",
            "600": "#246647", "700": "#1d523d", "800": "#193f32",
            "900": "#12352b", "950": "#0e2921",
        },
    },
}
