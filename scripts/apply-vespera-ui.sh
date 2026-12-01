#!/usr/bin/env bash
set -euo pipefail

ROM_ROOT="$(pwd)"
DEVICE_DIR="device/samsung/a21s"
OVERLAY_DIR="${DEVICE_DIR}/overlay"

SYSTEMUI_RES_DIR="frameworks/base/packages/SystemUI/res/values"
CORE_RES_DIR="frameworks/base/core/res/res/values"
CORE_RES_NIGHT_DIR="frameworks/base/core/res/res/values-night"

if [[ ! -d "frameworks/base" || ! -d "${DEVICE_DIR}" ]]; then
    echo "ERROR: Must be run from the Android ROM root containing frameworks/base and device/samsung/a21s (cwd: ${ROM_ROOT})." >&2
    exit 1
fi

if ! command -v python3 >/dev/null 2>&1; then
    echo "ERROR: python3 is required to verify frameworks/base XML resources." >&2
    exit 1
fi

echo "==> Applying Stage 1 Vespera UI overlays in ${ROM_ROOT}"

python3 - "${SYSTEMUI_RES_DIR}" "${CORE_RES_DIR}" "${CORE_RES_NIGHT_DIR}" "${OVERLAY_DIR}" <<'PYEOF'
import glob
import os
import sys
import xml.etree.ElementTree as ET

systemui_res_dir, core_res_dir, core_res_night_dir, overlay_dir = sys.argv[1:5]

VALUE_TAGS = {"integer", "bool", "color", "dimen"}
SKIP_PREFIXES = ("public", "symbols", "attrs", "styles", "themes", "overlayable")


def load_declared_resources(res_dir: str) -> dict[str, tuple[str, dict[str, str]]]:
    """Scan resource value XMLs in res_dir and return name -> (tag, attrib) map."""
    found: dict[str, tuple[str, dict[str, str]]] = {}
    if not os.path.isdir(res_dir):
        return found

    for path in sorted(glob.glob(os.path.join(res_dir, "*.xml"))):
        basename = os.path.basename(path)
        if any(basename.startswith(prefix) or f"_{prefix}" in basename for prefix in SKIP_PREFIXES):
            continue
        try:
            tree = ET.parse(path)
        except ET.ParseError as exc:
            print(f"[WARN] Skipping unparseable XML {path}: {exc}")
            continue

        root = tree.getroot()
        if root.tag != "resources":
            continue

        for elem in root:
            if not isinstance(elem.tag, str):
                continue
            name = elem.attrib.get("name")
            if not name:
                continue
            if elem.tag in VALUE_TAGS:
                found.setdefault(name, (elem.tag, dict(elem.attrib)))
            elif elem.tag == "item" and elem.attrib.get("type") in VALUE_TAGS:
                found.setdefault(name, ("item", dict(elem.attrib)))
    return found


def build_verified_entries(
    declared: dict[str, tuple[str, dict[str, str]]],
    specs: list[tuple[str, str, set[str], str]],
    label: str,
) -> list[tuple[str, dict[str, str], str]]:
    """Filter requested overlay specs against resources verified in frameworks/base."""
    entries: list[tuple[str, dict[str, str], str]] = []
    for name, value, allowed_types, default_tag in specs:
        match = declared.get(name)
        if match is None:
            print(f"[SKIP] {name} not found in {label} (preventing aapt2 error)")
            continue

        orig_tag, orig_attrib = match
        res_type = orig_attrib.get("type") if orig_tag == "item" else orig_tag
        if res_type not in allowed_types:
            print(f"[SKIP] {name} has unexpected type '{res_type}' in {label}")
            continue

        if orig_tag == "item":
            attrs = {"name": name}
            if "format" in orig_attrib:
                attrs["format"] = orig_attrib["format"]
            attrs["type"] = res_type
            tag = "item"
        else:
            attrs = {"name": name}
            tag = default_tag

        print(f"[OK] Verified {name} ({res_type}) -> {value}")
        entries.append((tag, attrs, value))
    return entries


def upsert_overlay_xml(target_path: str, entries: list[tuple[str, dict[str, str], str]]) -> None:
    """Create or idempotently update an Android resource overlay XML file."""
    if not entries:
        print(f"[SKIP] No verified entries for {target_path}; file not written.")
        return

    os.makedirs(os.path.dirname(target_path), exist_ok=True)
    if os.path.exists(target_path):
        root = ET.parse(target_path).getroot()
    else:
        root = ET.Element("resources")

    for tag, attrs, value in entries:
        name = attrs["name"]
        existing = next(
            (child for child in root if child.attrib.get("name") == name),
            None,
        )
        if existing is not None:
            existing.tag = tag
            existing.attrib.clear()
            existing.attrib.update(attrs)
            existing.text = value
        else:
            child = ET.SubElement(root, tag, attrs)
            child.text = value

    if hasattr(ET, "indent"):
        ET.indent(root, space="    ")

    xml_bytes = ET.tostring(root, encoding="utf-8")
    content = '<?xml version="1.0" encoding="utf-8"?>\n' + xml_bytes.decode("utf-8") + "\n"
    with open(target_path, "w", encoding="utf-8", newline="\n") as fh:
        fh.write(content)
    print(f"[WRITE] {target_path} ({len(entries)} entries)")


systemui_declared = load_declared_resources(systemui_res_dir)
core_declared = load_declared_resources(core_res_dir)
core_night_declared = load_declared_resources(core_res_night_dir)

systemui_entries = build_verified_entries(
    systemui_declared,
    [
        ("quick_settings_num_columns", "4", {"integer"}, "integer"),
        ("quick_settings_max_rows", "3", {"integer"}, "integer"),
    ],
    "frameworks/base/packages/SystemUI/res/values",
)
upsert_overlay_xml(
    os.path.join(overlay_dir, "frameworks/base/packages/SystemUI/res/values/config.xml"),
    systemui_entries,
)

core_config_entries = build_verified_entries(
    core_declared,
    [
        ("config_wallpaperMaxScale", "1.0", {"dimen"}, "dimen"),
        ("config_enableBlurBehind", "true", {"bool"}, "bool"),
    ],
    "frameworks/base/core/res/res/values",
)
upsert_overlay_xml(
    os.path.join(overlay_dir, "frameworks/base/core/res/res/values/config.xml"),
    core_config_entries,
)

neutral_color_specs = [
    ("system_neutral1_900", "#121212", {"color"}, "color"),
    ("system_neutral1_1000", "#000000", {"color"}, "color"),
]
core_color_entries = build_verified_entries(
    core_declared,
    neutral_color_specs,
    "frameworks/base/core/res/res/values",
)
upsert_overlay_xml(
    os.path.join(overlay_dir, "frameworks/base/core/res/res/values/colors.xml"),
    core_color_entries,
)

core_night_color_entries = build_verified_entries(
    core_night_declared,
    neutral_color_specs,
    "frameworks/base/core/res/res/values-night",
)
upsert_overlay_xml(
    os.path.join(overlay_dir, "frameworks/base/core/res/res/values-night/colors.xml"),
    core_night_color_entries,
)
PYEOF

# Wire device/samsung/a21s/overlay into device.mk as PRODUCT_PACKAGE_OVERLAYS so it
# overrides common overlays without altering a21s-common.
DEVICE_MK="${DEVICE_DIR}/device.mk"
if [[ -f "${DEVICE_MK}" ]] && ! grep -Eq '^[^#]*([[:space:]/]|^)overlay([[:space:]]|$)' "${DEVICE_MK}" "${DEVICE_DIR}/BoardConfig.mk" "${DEVICE_DIR}/lineage_a21s.mk" 2>/dev/null; then
    printf '\n# Vespera UI Overlays\nPRODUCT_PACKAGE_OVERLAYS += $(LOCAL_PATH)/overlay\n' >> "${DEVICE_MK}"
    echo "[WIRE] Added PRODUCT_PACKAGE_OVERLAYS += \$(LOCAL_PATH)/overlay to ${DEVICE_MK}"
else
    echo "[OK] Overlay directory already referenced in device tree makefiles"
fi

# Append blur properties idempotently to device/samsung/a21s/system.prop.
SYSTEM_PROP="${DEVICE_DIR}/system.prop"
touch "${SYSTEM_PROP}"

upsert_prop() {
    local key="$1"
    local val="$2"
    local file="$3"
    python3 - "${key}" "${val}" "${file}" <<'PYEOF'
import sys

key, val, path = sys.argv[1:4]
with open(path, "r", encoding="utf-8") as fh:
    lines = fh.read().splitlines()

updated = False
out = []
for line in lines:
    if line.startswith(f"{key}="):
        out.append(f"{key}={val}")
        updated = True
    else:
        out.append(line)

if not updated:
    out.append(f"{key}={val}")

with open(path, "w", encoding="utf-8", newline="\n") as fh:
    fh.write("\n".join(out) + "\n")
PYEOF
    echo "[PROP] ${key}=${val} -> ${file}"
}

upsert_prop "ro.surface_flinger.supports_background_blur" "1" "${SYSTEM_PROP}"
upsert_prop "ro.sf.blurs_are_expensive" "1" "${SYSTEM_PROP}"

# Wire system.prop into BoardConfig.mk only if not already included.
BOARD_CONFIG="${DEVICE_DIR}/BoardConfig.mk"
if [[ ! -f "${BOARD_CONFIG}" ]]; then
    echo "ERROR: Expected ${BOARD_CONFIG} not found." >&2
    exit 1
fi

if ! grep -Eq '^[^#]*system\.prop' "${BOARD_CONFIG}"; then
    if grep -Eq '^[^#]*DEVICE_PATH' "${BOARD_CONFIG}"; then
        printf '\nTARGET_SYSTEM_PROP += $(DEVICE_PATH)/system.prop\n' >> "${BOARD_CONFIG}"
        echo "[WIRE] Added TARGET_SYSTEM_PROP += \$(DEVICE_PATH)/system.prop to ${BOARD_CONFIG}"
    else
        printf '\nTARGET_SYSTEM_PROP += device/samsung/a21s/system.prop\n' >> "${BOARD_CONFIG}"
        echo "[WIRE] Added TARGET_SYSTEM_PROP += device/samsung/a21s/system.prop to ${BOARD_CONFIG}"
    fi
else
    echo "[OK] system.prop already referenced in ${BOARD_CONFIG}"
fi

echo "==> Stage 1 Vespera UI overlays applied successfully."
