#!/bin/bash
# Runs scheduler/host scripts and verifies rendered pixels.
#
#   ./tests/run.sh
#
# Requires a display (X11 or Wayland) for the wgpu surface; on a headless box
# use a virtual display: `xvfb-run -a ./tests/run.sh`.

set -euo pipefail

here=$(cd -- "$(dirname -- "$0")" && pwd)
root=$(cd -- "$here/.." && pwd)
out=${OUT:-/tmp/inhaler-host-test.png}

cd "$root"

cargo build --quiet

./target/debug/inhaler_host shot tests/pixels.luau --out "$out" --frames 1

scheduler_output=$(timeout 15s ./target/debug/inhaler_host run tests/scheduler.luau 2>&1)
if ! grep -Fq "scheduler tests: ok" <<<"$scheduler_output"; then
	echo "$scheduler_output" >&2
	echo "FAIL scheduler integration tests" >&2
	exit 1
fi
echo "  ok frame scheduler, tween interpolation, and completion"

service_output=$(timeout 15s ./target/debug/inhaler_host run tests/services.luau 2>&1 || true)
if ! grep -Fq "services: ok" <<<"$service_output"; then
	echo "$service_output" >&2
	echo "FAIL GetService surface tests" >&2
	exit 1
fi
echo "  ok simulated Roblox GetService API"

window_output=$(RUST_LOG=info timeout 20s ./target/debug/inhaler_host run tests/screen_windows.luau 2>&1)
screen_window_count=$(grep -c "host window for ScreenGui" <<<"$window_output" || true)
if [ "$screen_window_count" -ne 2 ]; then
	echo "$window_output" >&2
	echo "FAIL expected one host window per ScreenGui, got $screen_window_count" >&2
	exit 1
fi
echo "  ok one host window per ScreenGui"

if [ -f "$root/../workspace/iy.luau" ]; then
	iy_drag_output=$(RUST_LOG=error timeout 30s ./target/debug/inhaler_host run tests/infiniteyield_drag.luau 2>&1) || {
		echo "$iy_drag_output" >&2
		exit 1
	}
	if ! grep -Fq "iy-drag-test: ok" <<<"$iy_drag_output"; then
		echo "$iy_drag_output" >&2
		echo "FAIL Infinite Yield GUI drag integration test" >&2
		exit 1
	fi
	echo "  ok Infinite Yield GUI drag"
else
	echo "  skip Infinite Yield GUI drag (workspace/iy.luau not installed)"
fi

im=""
if command -v magick >/dev/null 2>&1; then
	im=magick
elif command -v convert >/dev/null 2>&1; then
	im=convert
fi

if [ -z "$im" ]; then
	echo "pixels: skipped (install ImageMagick to verify)"
	echo "host tests: ok"
	exit 0
fi

# pixel R G B at X,Y -> prints "r g b"
pixel() {
	"$im" "$out" -format "%[fx:round(255*u.p{$1,$2}.r)] %[fx:round(255*u.p{$1,$2}.g)] %[fx:round(255*u.p{$1,$2}.b)]" info:
}

# assert_pixel LABEL X Y R G B [TOL]
assert_pixel() {
	local label=$1 x=$2 y=$3 want_r=$4 want_g=$5 want_b=$6 tol=${7:-16}
	local got r g b
	got=$(pixel "$x" "$y")
	read -r r g b <<<"$got"

	local dr=$((r - want_r)) dg=$((g - want_g)) db=$((b - want_b))
	[ $dr -lt 0 ] && dr=$((-dr))
	[ $dg -lt 0 ] && dg=$((-dg))
	[ $db -lt 0 ] && db=$((-db))

	if [ $dr -gt $tol ] || [ $dg -gt $tol ] || [ $db -gt $tol ]; then
		echo "FAIL $label at ($x,$y): got $r,$g,$b want $want_r,$want_g,$want_b" >&2
		exit 1
	fi

	echo "  ok $label ($r,$g,$b)"
}

echo "pixels:"
assert_pixel square 120 90 240 40 40
assert_pixel circle 300 90 40 110 240
assert_pixel background 10 190 24 26 32
assert_pixel shape-after-text 920 420 20 220 80
assert_pixel image-fit 1120 210 255 0 0
assert_pixel image-tile 1150 205 255 0 0
assert_pixel ui-gradient-start 503 520 255 0 0
assert_pixel ui-gradient-end 617 520 0 0 255
assert_pixel ui-stroke-border 650 520 255 220 20
assert_pixel textbox-focus-caret 753 515 255 255 255
assert_pixel textbox-selection 751 515 42 87 158
assert_pixel scrollbar-thumb 1194 310 20 160 240
assert_pixel scroll-moved-row 1030 340 30 200 90
assert_pixel ui-list-sorted-first 445 305 20 220 80
assert_pixel ui-list-aligned-second 445 330 240 40 40
assert_pixel invisible-gui-hidden 1010 410 24 26 32
assert_pixel disabled-screengui-hidden 1070 410 24 26 32

echo "host tests: ok"
