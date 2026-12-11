#!/bin/bash
# The frontend half of the tests: the package, as Chimera loads it, playing
# Godot's "Dodge the Creeps" demo (tests/dodge-the-creeps.pck, MIT) - so it
# needs no game of anyone's and runs anywhere.
#
# - chimera-run (the engine, no window): a movie from a file and the same
#   movie in a hand-written project, and that project with a file of a
#   kind no list names in the files slot. The last picture must be the
#   native reference's (run-native) at that frame.
# - Chimera's window, run headless (no display needed): the same project
#   opened and played through Lua, its last picture compared with the
#   reference's; and the package's bindings becoming Chimera's defaults.
#
# Nothing is written under the Chimera checkout: the window's settings, its
# cache and recovery files, the Base path and the sandbox's log are all in
# build/frontend.
#
# Usage: tests/run-frontend.sh --chimera-root <chimera checkout> [-m <miniBox dir>]
# Needs: the native reference built (waterbox/build-godot.sh native and
# waterbox/link-core.sh native), and
# Chimera built (its window and chimera-run).
set -u

here="$(cd "$(dirname "$0")" && pwd)"
root="$(cd "$here/.." && pwd)"
wb="$root/waterbox"
chimera_root=""
mb="${MINIBOX_DIR:-}"
while [ $# -gt 0 ]; do
	case "$1" in
		--chimera-root) chimera_root="$2"; shift ;;
		-m) mb="$2"; shift ;;
		*) echo "unknown option: $1" >&2; exit 2 ;;
	esac
	shift
done
[ -n "$chimera_root" ] && [ -d "$chimera_root" ] || { echo "say where Chimera is: --chimera-root <chimera checkout>" >&2; exit 2; }
chimera_root="$(cd "$chimera_root" && pwd)"
[ -n "$mb" ] || mb="$chimera_root/extern/chimera-common-minibox"

chimera_exe="$chimera_root/build/meson-linux/source/ui/chimera"
crun="$chimera_root/build/meson-linux/chimera-run"
rn="$root/build/native/run-native"
game="$here/dodge-the-creeps.pck"
work="$root/build/frontend"
rm -rf "$work"
mkdir -p "$work/data" "$work/native"

ok=0
failed=0
skipped=0
report() {
	printf "%-22s %-6s %s\n" "$1" "$2" "$3"
	case "$2" in PASS) ok=$((ok+1)) ;; SKIP) skipped=$((skipped+1)) ;; *) failed=$((failed+1)) ;; esac
}
printf "%-22s %-6s %s\n" "Check" "Result" "Detail"
printf "%-22s %-6s %s\n" "-----" "------" "------"

[ -x "$rn" ] || { echo "the native reference is not built: $rn (waterbox/link-core.sh native)" >&2; exit 1; }

# ---------------------------------------------------------------- the package
if bash "$wb/build-package.sh" -m "$mb" -o "$work/pkg" > "$work/package.log" 2>&1; then
	report "package" PASS "$(grep 'package sha1' "$work/package.log")"
else
	report "package" FAIL "see build/frontend/package.log"; echo; echo "$ok ok, $failed failed"; exit 1
fi
pkg="$work/pkg/godot47.chimeraCore"

# The movie: Enter starts the game at frame 130, Left moves the player from
# 200 to 260, the mouse goes to the window's middle-left at 240. The last
# frame is 299, while creeps are on the screen.
frames=300
cp "$game" "$work/native/"
printf '{"pack":["%s"]}' "$(basename "$game")" > "$work/native/slots"
printf '{}' > "$work/native/settings"
"$rn" "$work/native" --frames "$frames" --press 130:KeyEnter:2 --press 200:KeyLeft:60 --press 240:mx=16000,my=32768:1 \
	--screenshot "$((frames - 1)):$work/native.last.tga" > "$work/native.txt" 2> "$work/native.err"
mkdir -p "$work/proj"
cp "$game" "$work/proj/"
python3 "$here/make-project.py" "$pkg" "$work/proj/test.chimeraProject" "$frames" \
	"press=Key Enter:130:2" "press=Key Left:200:60" "axis=Mouse X:240:16000" log="$work/test.log" \
	-- "pack=$work/proj/$(basename "$game")"

# ---------------------------------------------------------------- chimera-run
if [ ! -x "$crun" ]; then
	report "engine" SKIP "no chimera-run at $crun"
else
	# a game runs only in a project (Chimera, 2026-10-26): the game and the movie
	# made into one by chimera-run
	( cd "$work" && "$crun" --new-project "$work/movie.chimeraProject" "$pkg" "$game" test.log > "$work/movie.make.log" 2>&1 \
		&& timeout 900 "$crun" --project "$work/movie.chimeraProject" "$pkg" --files "$(dirname "$game")" --frames "$frames" \
		--screenshot "$((frames - 1))=$work/run.last.tga" --meta "$work/run.meta" > "$work/run.log" 2>&1 )
	if grep -q '^status=OK' "$work/run.meta" 2>/dev/null &&
	   python3 "$here/compare-pictures.py" "$work/native.last.tga" "$work/run.last.tga" > "$work/run.pic" 2>&1; then
		report "engine:movie" PASS "$frames frames from a movie made into a project (the game started, the player moved): the last picture is the reference's, $(cat "$work/run.pic")"
	else
		report "engine:movie" FAIL "$(grep -m1 detail= "$work/run.meta" 2>/dev/null) $(cat "$work/run.pic" 2>/dev/null) (build/frontend/run.log)"
	fi

	( cd "$work" && timeout 900 "$crun" --project "$work/proj/test.chimeraProject" "$pkg" --files "$work/proj" --frames "$frames" \
		--screenshot "$((frames - 1))=$work/proj.last.tga" --meta "$work/proj.meta" > "$work/proj.log" 2>&1 )
	if grep -q '^status=OK' "$work/proj.meta" 2>/dev/null &&
	   python3 "$here/compare-pictures.py" "$work/native.last.tga" "$work/proj.last.tga" > "$work/proj.pic" 2>&1; then
		report "engine:project" PASS "the same movie in a project, the pack in its slot: the same last picture"
	else
		report "engine:project" FAIL "$(grep -m1 detail= "$work/proj.meta" 2>/dev/null) $(cat "$work/proj.pic" 2>/dev/null) (build/frontend/proj.log)"
	fi

	# A Turbo seek runs frames without drawing them and stores states on the
	# way: each must be the same bytes as a state stored after the same frames
	# drawn (Chimera's turbo states check; the picture handed out and the
	# drawing switch are in no state, and the frame is read back either way)
	( cd "$work" && timeout 900 "$crun" --project "$work/proj/test.chimeraProject" "$pkg" --files "$work/proj" \
		--check-turbo-states 150,250,299 > "$work/turbo.log" 2>&1 )
	turbo_rc=$?
	if [ "$turbo_rc" -eq 0 ] && [ "$(grep -c '^turbo-states frame [0-9]*: the same' "$work/turbo.log")" -eq 3 ]; then
		report "engine:turbo-states" PASS "states at frames 150, 250 and 299 of the project (the game started, creeps on the screen) are the same bytes drawn or not; $(grep -m1 '^turbo-states: ' "$work/turbo.log" | sed 's/^turbo-states: //')"
	else
		report "engine:turbo-states" FAIL "$(grep '^turbo-states frame' "$work/turbo.log" | cut -c1-200 | paste -sd';' -) $(grep -m3 '^turbo-states   0x' "$work/turbo.log" | sed 's/^turbo-states   //' | paste -sd';' -) (build/frontend/turbo.log)"
	fi

	# The "Other files beside the game" slot takes a file of any kind
	# (chimera issue 567): a game may ask the player for a file of their own
	# to put beside it, with an extension no list here could know (Super
	# Mario Bros. Remastered reads a .nes ROM from its folder). The stand-in
	# is made here, so it is free: Chimera must make the project with it and
	# hand it to the core, and the game must play as it did without it.
	mkdir -p "$work/anyfile"
	cp "$game" "$work/anyfile/"
	head -c 40976 /dev/zero | tr '\0' 'S' > "$work/anyfile/stand-in.nes"
	python3 "$here/make-project.py" "$pkg" "$work/anyfile/test.chimeraProject" "$frames" \
		"press=Key Enter:130:2" "press=Key Left:200:60" "axis=Mouse X:240:16000" \
		-- "pack=$work/anyfile/$(basename "$game")" "files=$work/anyfile/stand-in.nes"
	( cd "$work" && timeout 900 "$crun" --project "$work/anyfile/test.chimeraProject" "$pkg" --files "$work/anyfile" --frames "$frames" \
		--screenshot "$((frames - 1))=$work/anyfile.last.tga" --meta "$work/anyfile.meta" > "$work/anyfile.log" 2>&1 )
	if grep -q '^status=OK' "$work/anyfile.meta" 2>/dev/null &&
	   python3 "$here/compare-pictures.py" "$work/native.last.tga" "$work/anyfile.last.tga" > "$work/anyfile.pic" 2>&1; then
		report "engine:any-file" PASS "the project also holds stand-in.nes in the files slot: it is taken, and the game plays to the same last picture"
	else
		report "engine:any-file" FAIL "$(grep -m1 detail= "$work/anyfile.meta" 2>/dev/null) $(cat "$work/anyfile.pic" 2>/dev/null) (build/frontend/anyfile.log)"
	fi
fi

# ---------------------------------------------------------------- Chimera itself
if [ ! -x "$chimera_exe" ]; then
	report "window" SKIP "Chimera's window is not built ($chimera_exe)"
	echo; echo "$ok ok, $failed failed, $skipped skipped"; [ "$failed" -eq 0 ]; exit
fi
# the window run headless: the cores installed in the checkout, its settings,
# cache and recovery files the run's own, and nothing carried over from a
# Chimera installed on this machine
export ALSOFT_DRIVERS=null CHIMERA_CORES_DIR="$chimera_root/build/Cores" CHIMERA_QT_CACHE="$work/qt-cache" CHIMERA_QT_RECOVERY="$work/qt-recovery" \
	CHIMERA_QT_HASHES="$work/qt-file-hashes.txt" CHIMERA_QT_CHIMERA_SETTINGS="$work/no-chimera-config.ini"
export MINIBOX_LOG="$work/minibox.log"

# settings of its own, with the Base path (and so every folder Chimera
# writes by default) in the work dir
config="$work/settings.json"
python3 -c 'import json, sys; json.dump({"paths.base": sys.argv[2]}, open(sys.argv[1], "w"), indent=2)' "$config" "$work"

gui() {
	# gui <tag> <config> <project> <frames>
	local tag="$1" cfg="$2" project="$3" nframes="$4"
	mkdir -p "$work/$tag"
	printf 'frames=%s\nmeta=%s\nshot=%s\n' "$nframes" "$work/$tag/meta.txt" "$work/$tag/last.png" > "$work/$tag/job.txt"
	( cd "$work" && MINIHAWK_JOB="$work/$tag/job.txt" timeout 900 "$chimera_exe" --headless "--config=$cfg" \
		"--core=$pkg" "--project=$project" "--lua=$here/frontend.lua" ) > "$work/$tag.log" 2>&1
}
meta() { sed -n "s/^$2=//p" "$work/$1/meta.txt" 2>/dev/null; }

# the movie's last frame is shown after frame 299 has run: the window has
# advanced 300 frames
gui gui "$config" "$work/proj/test.chimeraProject" "$frames"
if [ "$(meta gui status)" = "OK" ] && python3 "$here/compare-pictures.py" "$work/native.last.tga" "$work/gui/last.png" > "$work/gui.pic" 2>&1; then
	report "window:project" PASS "the project opened in Chimera: after $(meta gui frames) frames, $(meta gui width)x$(meta gui height), the picture is the reference's"
else
	report "window:project" FAIL "status $(meta gui status) $(meta gui detail); $(cat "$work/gui.pic" 2>/dev/null) (build/frontend/gui.log)"
fi

# the bindings the package ships are the machine's when nobody changed them
# (the window keeps only the keys a person changed; fresh settings have none)
mkdir -p "$work/keys"
printf 'out=%s/keys/controls.json\nmeta=%s/keys/meta.txt\n' "$work" "$work" > "$work/keys/job.txt"
( cd "$work" && MINIHAWK_JOB="$work/keys/job.txt" timeout 900 "$chimera_exe" --headless "--config=$work/settings.keys.json" \
	"--core=$pkg" "--project=$work/proj/test.chimeraProject" "--lua=$here/dump-controls.lua" ) > "$work/keys.log" 2>&1
if grep -q "^status=OK" "$work/keys/meta.txt" 2>/dev/null && python3 "$here/check-keybinds.py" "$work/keys/controls.json" "$wb/default_keybinds.json" "Godot" "Key Enter" > "$work/keys.txt" 2>&1; then
	report "window:keybinds" PASS "$(cat "$work/keys.txt")"
else
	report "window:keybinds" FAIL "$(head -1 "$work/keys.txt" 2>/dev/null) (build/frontend/keys.log)"
fi

echo
echo "$ok ok, $failed failed, $skipped skipped"
[ "$failed" -eq 0 ]
