# Needs just 1.55.0 or newer: an older just stops here, on "Unknown setting".
set minimum-version := '1.55.0'
set lazy
set dotenv-load

# Tools
_iverilog := require("iverilog")
_vvp      := require("vvp")
_yosys    := require("yosys")
_verilator := require("verilator")
_nextpnr   := require("nextpnr-himbaechel")
_python    := require("tabbypy3")  # oss-cad-suite's own Python

# Paths
_build_dir     := justfile_directory() / "build"
_sim_dir       := _build_dir / "sim"         # simulating the RTL
_synth_dir     := _build_dir / "synth-fpga"  # synthesis, and simulating its netlist
_rtl_dir       := justfile_directory() / "rtl"
_script_dir    := justfile_directory() / "scripts"
_testbench_dir := justfile_directory() / "testbench"
_programs_dir  := justfile_directory() / "test_programs"

# Global configuration macros; passed ahead of all RTL so every file sees them
_config_defines := _rtl_dir / "config_defines.vh"

# Packages: rtl/ahb/pkg/ahb_pkg.sv, then every rtl/cpu/pkg/*.sv; passed after
# the defines and before the RTL that imports them. In rtl/cpu/pkg/, cpu_pkg
# comes first, then any others in alphabetical order by file name, so a package
# that imports another (other than ahb_pkg or cpu_pkg) must sort after it. Each
# path is quoted, since the path may have spaces in it.
_packages := '"' + _rtl_dir / "ahb" / "pkg" / "ahb_pkg.sv" + '" "' + _rtl_dir / "cpu" / "pkg" / "cpu_pkg.sv" + '"' + shell('
  for f in "$1"/*.sv; do
    [ "${f##*/}" = cpu_pkg.sv ] || printf " \"%s\"" "$f"
  done', _rtl_dir / "cpu" / "pkg")

# The RTL is rtl/*.sv and rtl/*/*.sv (top_level, then rtl/cpu/, rtl/ahb/,
# rtl/apb/, and any folder of your own; a folder inside one of those isn't
# compiled). Leave CORE unset (it's for a repo that keeps more than one
# cpu_core.sv, each in its own rtl/cpu/<CORE>/, e.g. `CORE=fast just
# test-programs`; an environment variable rather than a just variable, so
# recipes that run `just` again keep it).
_core := env("CORE", "")
_core_rtl := if _core == "" { "" } else { '"' + _rtl_dir / "cpu" / _core + '"/*.sv' }
_rtl := '"' + _rtl_dir + '"/*.sv "' + _rtl_dir + '"/*/*.sv ' + _core_rtl

# Extra iverilog flags for `just test` (e.g. `-D` defines), from the
# environment or an optional .env file next to this justfile
_sim_defines := env("SIM_DEFINES", "")

# More iverilog flags for `just test`: _test-program sets this to a test
# program's memory sizes, if it has its own (see _mem-sizes). They go ahead of
# _sim_defines, which may name a file: on some systems, iverilog takes no more
# flags after the first file name.
_sim_params := ""

# The simulator that runs test programs (test-program, test-programs, and
# the -synth recipes): Verilator, unless SIM=icarus. Verilator runs them far
# faster than Icarus (about 30 times on the RTL, 200 times on the netlist).
# It has no X: every variable starts at a random value, a different set with
# SEED=<n> (e.g. `SEED=2 just test-programs`), so a register a core forgets
# to reset can make a run go differently from one seed to another. `just test
# <tb>` (the module testbenches) always uses Icarus.
_sim  := env("SIM", "verilator")
_seed := env("SEED", "1")

# Verilator's flags: --binary builds a simulator program, --timing runs
# program_tb's delays (#), and x-assign/x-initial (with the run's
# rand+reset) start every variable at a random value. Warnings are left to
# `just lint`.
_vl_flags     := "--binary --timing -O3 -j 0 --x-assign unique --x-initial unique -Wno-fatal -Wno-lint -Wno-style"
_vl_run_flags := "+verilator+rand+reset+2 +verilator+seed+" + _seed

# The memory profile test programs run on (rtl/ahb/mem_profile.sv): MEM_PROFILE
# if it's set (mram, sdram, qspi, or none for memory that never waits), or else
# qspi. A `+MEM_PROFILE=<name>` on a recipe's command line overrides it.
_profile := env("MEM_PROFILE", "qspi")

# Random wait states (see rtl/ahb/ahb_mem.sv) on every run, for whole sets of
# programs: MEM_WAITS=<percent> (e.g. `MEM_WAITS=30 just test-programs`) adds
# +MEM_WAITS=<percent>, and MEM_WAIT_SEED=<n> +MEM_WAIT_SEED=<n>. A plusarg on
# a recipe's own command line overrides them.
_mem_waits := env("MEM_WAITS", "")
_mem_wait_seed := env("MEM_WAIT_SEED", "")
_wait_args := (if _mem_waits == "" { "" } else { "+MEM_WAITS=" + _mem_waits }) + \
              (if _mem_wait_seed == "" { "" } else { " +MEM_WAIT_SEED=" + _mem_wait_seed })

# The gate-level simulator's name in build/synth-fpga/ (one per simulator)
_synth_sim := if _sim == "icarus" { "program_tb_synth" } else { "program_tb_synth_vl" }

# Variables
family_yosys := "gw2a"

# Instructor only recipes
import? 'instructor.just'

# If you'd like to define additional recipies, use your own justfile
import? 'student.just'

_default:
  @just --list

_prep:
  # Creating temporary build directories
  mkdir -p "{{_sim_dir}}" "{{_synth_dir}}"

# Library directories of the FPGA's cells (scripts/gowin_lib.py), one file
# per cell, which a tool reads only for a module nothing else defines.
# Simulation and lint get the models (-y models), synthesis gets stubs
# (-y stubs).
_gowin_models := _build_dir / "gowin-lib" / "models"
_gowin_stubs  := _build_dir / "gowin-lib" / "stubs"

_gowin-lib:
  @"{{_python}}" "{{_script_dir / "gowin_lib.py"}}" "{{_gowin_models}}" "{{_gowin_stubs}}"

# Any args are passed on to vvp (e.g. plusargs). They're passed as the shell's
# positional arguments ("$@", after `shift` drops `top`), not pasted into the
# command, so one with a space in it (a path) stays one argument.

# Build and run testbench/<top>.sv
[group("Simulation")]
[working-directory: 'build/sim']
[positional-arguments]
test top *args: _prep _gowin-lib
  "{{_iverilog}}" \
    -o {{top}} \
    -g2012 \
    -s {{top}} \
    -y "{{_gowin_models}}" \
    {{_sim_params}} \
    {{_sim_defines}} \
    "{{_config_defines}}" \
    {{_packages}} \
    {{_rtl}} \
    "{{_testbench_dir / (top + ".sv")}}" \
  && shift && "{{_vvp}}" {{top}} "$@"

# Test programs are grouped by difficulty level, `test_programs/level<N>/`. A
# test program is named by its path from `test_programs/`, e.g.
# `level0/01_fifteenNops`, a directory which holds `fifteenNops.imem` and
# friends (see testbench/program_tb.sv). Recipes below use the path to those
# files without the extension, e.g. `test_programs/level0/01_fifteenNops/fifteenNops`:
#
#   _programs_dir / program / replace_regex(program, '^(.*/)?[0-9]+_', '')
#
# The public recipes also take the path as tab completion writes it, e.g.
# `test_programs/level0/01_fifteenNops/`: they strip a leading `test_programs/`
# and a trailing `/`, then hand the name to a private recipe that does the work.
_path_extras := '^(\./)?test_programs/|/+$'

# Writes build/sim/<name>.trace and build/sim/<name>.after.dmem, then checks the
# run (as check-program does), so the last line says PASSED or FAILED. Any args
# are passed on to the simulator (e.g. +MAX_CYCLES=100).
#
# Recipes that pass args on do it by running `just` with "$@" (see `test`),
# not as a dependency: just joins a dependency's variadic args into one, so
# `+MAX_CYCLES=100 +RUNS=2` would reach vvp as a single argument.

# Run one test program on the whole core, and check its output
[group("Test programs")]
[positional-arguments]
[no-exit-message]
test-program program *args:
  shift && just _test-program "{{replace_regex(program, _path_extras, '')}}" "$@"
  just _check-program "{{replace_regex(program, _path_extras, '')}}" "{{_sim_dir}}"

# Runs the program, resets the core (not memory) when it halts, and runs it
# again: a core must start over cleanly from reset, not only from power-up. The
# PCs must be the expected ones once per run, and memory must end the same.

# Run one test program twice, with a reset between, and check its output
[group("Test programs")]
[positional-arguments]
[no-exit-message]
test-program-restart program *args:
  shift && just _test-program "{{replace_regex(program, _path_extras, '')}}" +RUNS=2 "$@"
  just _check-program "{{replace_regex(program, _path_extras, '')}}" "{{_sim_dir}}" 2

[positional-arguments]
_test-program program *args: (_build-submit program) (_require-program program)
  #!/usr/bin/env bash
  set -euo pipefail
  shift
  test="{{_programs_dir / program / replace_regex(program, '^(.*/)?[0-9]+_', '')}}"
  if [ "{{_sim}}" = icarus ]; then
    params=$(just _mem-sizes "{{program}}")
    just _sim_params="$params" test program_tb "+TEST=$test" "$@" "+MEM_PROFILE={{_profile}}" {{_wait_args}} \
      $(just _stress-limit "{{program}}")
  else
    simulator=$(just _vl-rtl "{{program}}")
    cd "{{_sim_dir}}"
    "$simulator" "+TEST=$test" {{_vl_run_flags}} "$@" "+MEM_PROFILE={{_profile}}" {{_wait_args}} $(just _stress-limit "{{program}}")
  fi

# Build program_tb with Verilator, for a program's memory sizes (see
# _mem-sizes) and the current CORE and SIM_DEFINES, unless it's already built
# from the current sources, and print the simulator's path. Each combination
# has its own build, build/sim/verilator/rtl_<checksum of its flags>/.
[working-directory: 'build/sim']
_vl-rtl program: _prep _gowin-lib
  #!/usr/bin/env bash
  set -euo pipefail
  params=$(just _mem-sizes "{{program}}" | sed 's/-Pprogram_tb\./-G/g')
  key=$(printf '%s|%s|%s' "{{_core}}" "$params" "{{_sim_defines}}" | cksum | cut -d ' ' -f 1)
  dir="verilator/rtl_$key"
  simulator="$PWD/$dir/program_tb"
  # Rebuild when the RTL, the testbench, the cell models (scripts/) or this justfile changed.
  if [ -x "$simulator" ] && [ -z "$(find "{{_rtl_dir}}" "{{_testbench_dir}}" "{{_script_dir}}" \
      "{{justfile()}}" -newer "$simulator" -print -quit)" ]; then
    echo "$simulator"
    exit 0
  fi
  echo "Building the simulator with Verilator (log: build/sim/$dir/build.log)" >&2
  # Verilator can't build in a directory whose path has a space in it
  # (verilated.mk stops), so then the build directory is a link to one
  # in /tmp, named after its real path. (A reboot empties /tmp, and the
  # next run builds again.)
  if [[ "$PWD" == *" "* ]]; then
    tmp="/tmp/cse141-verilator-$(printf '%s' "$PWD/$dir" | cksum | cut -d ' ' -f 1)"
    mkdir -p "$tmp" "$(dirname "$dir")"
    if [ ! -L "$dir" ]; then
      rm -rf "$dir"
      ln -s "$tmp" "$dir"
    fi
  fi
  mkdir -p "$dir"
  if ! "{{_verilator}}" {{_vl_flags}} --top-module program_tb -Mdir "$dir" -o program_tb \
      -y "{{_gowin_models}}" $params {{_sim_defines}} "{{_config_defines}}" {{_packages}} {{_rtl}} \
      "{{_testbench_dir / "program_tb.sv"}}" > "$dir/build.log" 2>&1; then
    grep '^%Error' "$dir/build.log" >&2 || tail -n 20 "$dir/build.log" >&2
    exit 1
  fi
  echo "$simulator"

# The programs in submit/ (your stress programs) are built from
# their source every time they run: from <name>.c
# with `compile`, or from <name>.s with `assemble`. So their .imem is never
# out of date, and isn't committed. Other programs run the .imem they have.
# (BUILD_SUBMIT=0 skips the build, for runs that share one already built.)
_build-submit program:
  #!/usr/bin/env bash
  set -euo pipefail
  case "{{program}}" in
    submit/*) ;;
    *) exit 0 ;;
  esac
  if [ "${BUILD_SUBMIT:-1}" = 0 ]; then
    exit 0
  fi
  base="{{_programs_dir / program / replace_regex(program, '^(.*/)?[0-9]+_', '')}}"
  if [ -f "$base.c" ]; then
    just compile "{{program}}"
  elif [ -f "$base.s" ]; then
    just assemble "{{program}}"
  fi

# A stress program (submit/stress/) must halt within 1,000,000 cycles (see the
# website): this prints the plusarg that stops it there, or nothing for any
# other program.
_stress-limit program:
  #!/usr/bin/env bash
  case "{{program}}" in
    submit/stress/*) echo "+MAX_CYCLES=1000000" ;;
  esac

# Memory is 32 KiB of Code and 16 KiB of SRAM, unless a test program says it
# needs something else with a <name>.mem_sizes file next to its .imem: one line per memory,
# naming one of program_tb's parameters and its size in bytes, e.g.
#
#   CODE_SIZE=4096
#
# (`//` comments and blank lines are allowed). Memory sizes are fixed when the
# simulator is built, so this prints the iverilog flags that build program_tb
# with them, e.g. `-Pprogram_tb.CODE_SIZE=4096`, or nothing if there's no file
# (Verilator's, `-GCODE_SIZE=4096`, are made from these).
_mem-sizes program:
  #!/usr/bin/env bash
  file="{{_programs_dir / program / replace_regex(program, '^(.*/)?[0-9]+_', '')}}.mem_sizes"
  if [ ! -f "$file" ]; then
    exit 0
  fi
  flags=()
  while read -r line || [ -n "$line" ]; do
    if [[ "$line" == //* || -z "$line" ]]; then
      continue
    fi
    if [[ ! "$line" =~ ^[A-Z_]+=[0-9]+$ ]]; then
      echo "error: $file: expected a line like CODE_SIZE=4096, not '$line'" >&2
      exit 1
    fi
    flags+=("-Pprogram_tb.$line")
  done < "$file"
  echo "${flags[@]}"

# Stop with a short error if `program` doesn't name a test program (it has no
# .imem), rather than leaving the simulator's error buried in its output.
_require-program program:
  #!/usr/bin/env bash
  imem="{{_programs_dir / program / replace_regex(program, '^(.*/)?[0-9]+_', '')}}.imem"
  if [ ! -f "$imem" ]; then
    echo "error: no test program '{{program}}' (missing $imem)" >&2
    echo "Name a program by its path under test_programs/. The programs are:" >&2
    for dir in "{{_programs_dir}}"/*/*/ "{{_programs_dir}}"/submit/*/*/; do
      program="${dir#"{{_programs_dir}}/"}"
      program="${program%/}"
      if [ -d "$dir" ] && [[ "$program" != submit/* || "$program" == submit/*/* ]]; then
        echo "  $program" >&2
      fi
    done
    exit 1
  fi

# Checks each expected file that exists, then prints PASSED or FAILED. The trace
# itself isn't checked: when a core fetches is up to its designer. What is
# checked is the .pcs file, made here from the trace: the instructions that
# reached execute, in order, from the first instruction (where the reset
# vector points) to the halt. (A line `pc=<address> optional` is an
# instruction that took an exception in place of running, such as SVC: it may
# be there or not.) When each one gets there is up to the core: cycles with no
# instruction in execute (pc_o 32'hFFFF_FFFF) are skipped, and the same PC for
# several cycles in a row counts once, so a core can stall (or take several
# cycles for an instruction with several steps), and its warmup can be a run
# of 0s or of FFFF_FFFF (address 0 is the vector table, never an
# instruction). Cycles before the first instruction are ignored.
#
# The other expected files:
#   .results.dmem   some of SRAM's bytes, in .after.dmem's format: each must be
#                   in the .after.dmem, and the rest of SRAM isn't checked (a C
#                   program's stack holds whatever the registers it saves held,
#                   which differs from core to core).
#   .after.dmem     (older programs) checked the same way. A cache writes
#                   whole lines back, bytes the program never stored included,
#                   so the bytes written can't be checked exactly any more.
#                   (Nor is a .bus: a cache's stores reach the bus later, and
#                   as lines.)
#   .led_on         the range COUNT must be in when the LEDs first turn on (a
#                   write to them with any of bits 5:0 set), checked against
#                   program_tb's .leds; with a third number, only that LED
#                   counts, and the others may go on and off before it.
#   .counter_limit  one number (e.g. 250): the program may only read the
#                   cycle counter, and only while COUNT is at most that,
#                   checked against program_tb's .counter.
#   .state          the trace plus registers and flags: only written, and
#                   checked, with DUMP_STATE (see testbench/program_tb.sv).
#
# With `runs` above 1 (test-program-restart), each `reset` line in the trace
# starts over, and the expected PCs are expected once per run.

# Compare a test program's output (from test-program) with its expected files
[group("Test programs")]
check-program program output_dir=_sim_dir: \
  (_check-program replace_regex(program, _path_extras, '') output_dir)

# (no-exit-message: its last line is the verdict, not just's own error.)
[no-exit-message]
_check-program program output_dir runs="1": (_require-program program)
  #!/usr/bin/env bash
  name="{{replace_regex(program, '^(.*/)?[0-9]+_', '')}}"
  status=0
  checked=0
  # The instructions that reached execute, in order: the trace's PC column from
  # the first instruction on (not a warmup of 0s or of ffffffff), without the
  # cycles with no instruction in execute (pc=ffffffff), and with each run of
  # the same PC (an instruction held in execute) as one line. A cycle with two
  # instructions in execute (a `pc2=` after the `pc=`) gives both, the older
  # (pc) first; an instruction counts once while it stays in execute, as pc
  # or as pc2 (it's skipped if it was in the last cycle that had any). Each
  # line ends with its first cycle, for the failure message. A `reset` line
  # starts over.
  awk '$1 == "reset" { started = 0; last = ""; last2 = ""; next }
       { pc = tolower($3); pc2 = tolower($4); sub(/^pc2=/, "pc=", pc2)
         if (tolower($4) !~ /^pc2=/) pc2 = "" }
       !started && (pc == "pc=00000000" || pc == "pc=ffffffff") { next }
       { started = 1 }
       pc == "pc=ffffffff" && pc2 == "" { next }
       { cycle = $2; sub(/:$/, "", cycle)
         if (pc != "pc=ffffffff" && pc != last && pc != last2) print pc, "// cycle", cycle
         if (pc2 != "" && pc2 != last && pc2 != last2) print pc2, "// cycle", cycle
         last = pc; last2 = pc2 }' \
    "{{output_dir}}/$name.trace" > "{{output_dir}}/$name.pcs"
  # The core must have halted: program_tb ends the halt cycle's line with
  # `halt`. (Without this, a missing halt_o would show up only as an extra
  # cycle after the last expected PC, which says less about what's wrong.)
  if tail -n 1 "{{output_dir}}/$name.trace" | grep -q ' halt$'; then
    echo "PASS  $name.trace (halted)"
  else
    echo "FAIL  $name.trace: the core never asserted halt_o"
    status=1
  fi
  checked=$((checked + 1))
  files=("$name.pcs" "$name.after.dmem" "$name.results.dmem" "$name.led_on" "$name.counter_limit")
  if [[ "{{_sim_defines}}" == *DUMP_STATE* ]]; then
    files+=("$name.state")
  fi
  for file in "${files[@]}"; do
    expected="{{_programs_dir / program}}/$file"
    if [[ "$file" == *.led_on ]]; then
      actual="{{output_dir}}/$name.leds"
    elif [[ "$file" == *.results.dmem ]] || [[ "$file" == *.after.dmem ]]; then
      actual="{{output_dir}}/$name.after.dmem"
    elif [[ "$file" == *.counter_limit ]]; then
      actual="{{output_dir}}/$name.counter"
    else
      actual="{{output_dir}}/$file"
    fi
    # Every program of yours in submit/ (submit/stress/, and week 8's
    # submit/exceptions/) is checked on the same pass word, the one in its
    # group's passWord.results.dmem, whatever its own files say.
    if [[ "{{program}}" == submit/*/* ]] && [[ "$file" == *.results.dmem ]]; then
      group="{{program}}"
      group="${group#submit/}"
      group="${group%%/*}"
      expected="{{_programs_dir}}/submit/$group/passWord.results.dmem"
    fi
    if [ ! -f "$expected" ]; then
      echo "SKIP  $file (no expected file)"
      continue
    fi
    checked=$((checked + 1))
    if [[ "$file" == *.pcs ]]; then
      # The same PCs in the same order (once per run), reporting the first
      # difference and its cycle in the trace.
      if awk -v runs="{{runs}}" 'FNR == NR {
                if ($0 ~ /^\/\// || $0 ~ /^[[:space:]]*$/) next
                want[++n] = $1; optional[n] = ($2 == "optional"); next
              }
              { got[++m] = $1; cycle[m] = $4 }
              END {
                once = n
                for (r = 2; r <= runs; r++) for (i = 1; i <= once; i++) {
                  want[++n] = want[i]; optional[n] = optional[i]
                }
                # An `optional` PC (an instruction that took an exception in place of
                # running, such as SVC) may be there or not.
                j = 1
                for (i = 1; i <= n; i++) {
                  if (j <= m && got[j] == want[i]) { j++; continue }
                  if (optional[i]) continue
                  if (j > m) printf "instruction %d: expected %s, got nothing\n", j, want[i]
                  else printf "instruction %d: expected %s, got %s at cycle %s\n", j, want[i], got[j], cycle[j]
                  exit 1
                }
                if (j <= m) { printf "instruction %d: expected nothing, got %s at cycle %s\n", j, got[j], cycle[j]; exit 1 }
              }' "$expected" "$actual"; then
        echo "PASS  $file"
      else
        echo "FAIL  $file"
        status=1
      fi
      continue
    fi
    if [[ "$file" == *.led_on ]]; then
      # Two numbers, e.g. `1000 1010`: the first write that turns an LED on
      # must happen with COUNT in that range, in every run. A third, e.g.
      # `1000 1000 5`, makes it the first write that turns that LED on.
      if awk 'function hexdigit(c) { return index("0123456789abcdef", tolower(c)) - 1 }
              function run_done() {
                runs++
                if (!found) { print "run " runs ": no write turned " what " on"; bad = 1 }
                else if (count < lo || count > hi) {
                  printf "run %d: %s first turned on with COUNT=%d, not %d to %d\n", runs, what, count, lo, hi
                  bad = 1
                } else printf "run %d: %s first turned on with COUNT=%d (%d to %d)\n", runs, what, count, lo, hi
                found = 0
              }
              FNR == NR {
                if ($0 ~ /^\/\// || $0 ~ /^[[:space:]]*$/) next
                lo = $1; hi = $2; led = $3; what = (led == "" ? "the LEDs" : "LED " led); next
              }
              $1 == "reset" { run_done(); next }
              $1 == "write" && !found {
                # Bits 5:0: the last two hex digits, mod 64.
                v = $2
                low = hexdigit(substr(v, length(v) - 1, 1)) * 16 + hexdigit(substr(v, length(v), 1))
                if (led == "") on = (low % 64 != 0)
                else on = (int(low / 2 ^ led) % 2 == 1)
                if (on) { found = 1; count = $3; sub(/^COUNT=/, "", count); count += 0 }
              }
              END { run_done(); exit bad }' "$expected" "$actual"; then
        echo "PASS  $file"
      else
        echo "FAIL  $file"
        status=1
      fi
      continue
    fi
    if [[ "$file" == *.results.dmem ]] || [[ "$file" == *.after.dmem ]]; then
      # Each listed byte must be in the .after.dmem, with that value.
      if awk 'FNR == NR {
                if ($0 ~ /^\/\// || $0 ~ /^[[:space:]]*$/) next
                want[tolower($1)] = tolower($2); order[++n] = tolower($1); next
              }
              { got[tolower($1)] = tolower($2) }
              END {
                for (i = 1; i <= n; i++) {
                  a = order[i]
                  if (!(a in got)) { printf "%s: expected %s, got X (never written to memory: still in a cache?)\n", a, want[a]; bad = 1 }
                  else if (got[a] != want[a]) { printf "%s: expected %s, got %s\n", a, want[a], got[a]; bad = 1 }
                }
                exit bad
              }' "$expected" "$actual"; then
        echo "PASS  $file"
      else
        echo "FAIL  $file"
        status=1
      fi
      continue
    fi
    if [[ "$file" == *.counter_limit ]]; then
      # Only reads of the counter, each with COUNT at most the limit.
      if awk 'FNR == NR {
                if ($0 ~ /^\/\// || $0 ~ /^[[:space:]]*$/) next
                limit = $1 + 0; next
              }
              $1 == "reset" { next }
              {
                count = $3; sub(/^COUNT=/, "", count); count += 0
                if ($1 != "read") { printf "a write to the counter (offset %s) with COUNT=%d: only reads are allowed\n", $2, count; bad = 1 }
                else if (count > limit) { printf "a read of the counter with COUNT=%d: only up to %d is allowed\n", count, limit; bad = 1 }
              }
              END { exit bad }' "$expected" "$actual"; then
        echo "PASS  $file"
      else
        echo "FAIL  $file"
        status=1
      fi
      continue
    fi
    if [[ "$file" == *.bus ]]; then
      # The same stores and device loads once per run, with program_tb's
      # `reset` line between runs (test-program-restart). Fetches and
      # normal loads (Code, SRAM) are listed but not checked: a core may
      # repeat a normal load, or start one early.
      normal_load='^(fetch|read +addr=[^ ]+ [(]normal[)])'
      grep -v -E -e '^//' -e '^[[:space:]]*$' -e "$normal_load" "$expected" > "$actual.once" || true
      cp "$actual.once" "$actual.expected"
      for ((r = 2; r <= {{runs}}; r++)); do
        { echo reset; cat "$actual.once"; } >> "$actual.expected"
      done
      grep -v -E "$normal_load" "$actual" > "$actual.checked" || true
      if diff "$actual.expected" "$actual.checked"; then
        echo "PASS  $file"
      else
        echo "FAIL  $file (expected <, got >)"
        status=1
      fi
      continue
    fi
    # Expected files may have comments (`//`) and blank lines; ignore them.
    if diff <(grep -v -e '^//' -e '^[[:space:]]*$' "$expected") "$actual"; then
      echo "PASS  $file"
    else
      echo "FAIL  $file (expected <, got >)"
      status=1
    fi
  done
  # How the core did: the instructions it ran (the PCs above, so a loop counts
  # every time around), the cycles it took (every cycle in the trace, from the
  # first out of reset through the halt), and the CPI. Only for a single run.
  if [ "{{runs}}" = 1 ]; then
    # (FILENAME, not FNR == NR: with nothing in the .pcs, every line is the trace's.)
    awk 'FILENAME == ARGV[1] { instructions++; next }
         $1 == "cycle" { cycles++ }
         END {
           printf "STATS %d instruction%s, %d cycles, CPI %.2f\n", instructions,
                  (instructions == 1 ? "" : "s"), cycles, (instructions ? cycles / instructions : 0)
         }' "{{output_dir}}/$name.pcs" "{{output_dir}}/$name.trace"
  fi
  # The verdict, in color when it's going to a terminal (not a log file).
  green="" red="" yellow="" normal=""
  if [ -t 1 ]; then
    green="{{BOLD + GREEN}}" red="{{BOLD + RED}}" yellow="{{BOLD + YELLOW}}" normal="{{NORMAL}}"
  fi
  if [ "$status" -ne 0 ]; then
    echo "${red}FAILED${normal}  {{program}}"
  elif [ "$checked" -eq 0 ]; then
    echo "${yellow}NOT CHECKED${normal}  {{program}} (no expected files)"
  else
    echo "${green}PASSED${normal}  {{program}}"
  fi
  exit $status

# Assembly programs: test_programs/<group>/NN_<name>/<name>.s (e.g. a
# stress program, submit/stress/02_conflicts/conflicts.s). `just assemble
# <program>` builds one into its <name>.imem, which `test-program` runs like
# any other. It's linked (startup/asm.ld) after the vector table
# (startup/vectors.s), which starts it at reset, with SP at 0x2000_4000. A
# handler is a global function with the handler's name (see vectors.s);
# Default_Handler, which halts, is every other. The program ends with `udf #0`
# (the halt). The .imem gets the .s file's header comment (its leading `@`
# lines), then the vector table and one instruction per line, with its
# disassembly as a comment (scripts/c_imem.py).

_arm_as  := require("arm-none-eabi-as")
_arm_ld  := require("arm-none-eabi-ld")
_asm_dir := _build_dir / "asm"
_startup_dir := justfile_directory() / "startup"

# Build an assembly program's .imem from its .s
[group("Test programs")]
assemble program: _prep
  #!/usr/bin/env bash
  set -euo pipefail
  program="{{replace_regex(program, _path_extras, '')}}"
  name=$(basename "$program" | sed 's/^[0-9]*_//')
  base="{{_programs_dir}}/$program/$name"
  if [ ! -f "$base.s" ]; then
    echo "error: no $base.s" >&2
    exit 1
  fi
  mkdir -p "{{_asm_dir}}"
  out="{{_asm_dir}}/$(echo "$program" | tr / _)"
  "{{_arm_as}}" -mcpu=cortex-m0 -o "$out.vectors.o" "{{_startup_dir / "vectors.s"}}"
  "{{_arm_as}}" -mcpu=cortex-m0 -o "$out.o" "$base.s"
  "{{_arm_ld}}" -T "{{_startup_dir / "asm.ld"}}" -o "$out.elf" "$out.vectors.o" "$out.o"
  "{{_arm_objcopy}}" -O binary "$out.elf" "$out.bin"
  "{{_arm_objdump}}" -d -z "$out.elf" > "$out.dis"
  "{{_python}}" "{{_script_dir / "c_imem.py"}}" "$base.s" "$out.bin" "$out.dis" "$base.imem.$$"
  # (Written whole, then renamed: several runs may build one program at once.)
  mv "$base.imem.$$" "$base.imem"
  echo "Wrote $base.imem"

# C programs: test_programs/<group>/NN_<name>/<name>.c (e.g. a stress program,
# submit/stress/01_strides/strides.c). `just compile <program>` builds one into its <name>.imem, which
# `test-program` runs like any other. gcc compiles it at -Os (small code) with no
# C library (-ffreestanding -nostdlib -nostartfiles), and
# links it with:
#   c/startup.s  at address 0: copies the initialized globals to SRAM, zeroes
#                the rest, calls main, and halts when main returns;
#   c/link.ld    where everything goes (see its comments);
#   c/lib.c      memcpy and memset, which gcc calls on its own (to copy or zero
#                a big struct or array);
#   libgcc       (-lgcc) the helpers gcc calls for what the core has no
#                instruction for, such as / and %.
# -ffunction-sections and --gc-sections leave out whatever the program doesn't
# use. The .imem's header is the .c file's leading `//` lines, and each
# instruction has its disassembly in a comment (scripts/c_imem.py).

_arm_gcc     := require("arm-none-eabi-gcc")
_arm_objcopy := require("arm-none-eabi-objcopy")
_arm_objdump := require("arm-none-eabi-objdump")
_c_dir       := justfile_directory() / "c"
_c_build_dir := _build_dir / "c"

# Build a C program's .imem from its .c
[group("Test programs")]
compile program: _prep
  #!/usr/bin/env bash
  set -euo pipefail
  program="{{replace_regex(program, _path_extras, '')}}"
  name=$(basename "$program" | sed 's/^[0-9]*_//')
  base="{{_programs_dir}}/$program/$name"
  if [ ! -f "$base.c" ]; then
    echo "error: no $base.c" >&2
    exit 1
  fi
  out="{{_c_build_dir}}/$(echo "$program" | tr / _)"
  mkdir -p "{{_c_build_dir}}"
  "{{_arm_gcc}}" -mcpu=cortex-m0 -mthumb -Os \
    -ffreestanding -nostdlib -nostartfiles \
    -ffunction-sections -fdata-sections -Wl,--gc-sections \
    -Wall -Wextra \
    -T "{{_c_dir / "link.ld"}}" -o "$out.elf" \
    "{{_startup_dir / "vectors.s"}}" "{{_c_dir / "startup.s"}}" "{{_c_dir / "lib.c"}}" "$base.c" -lgcc
  "{{_arm_objcopy}}" -O binary "$out.elf" "$out.bin"
  "{{_arm_objdump}}" -d -z "$out.elf" > "$out.dis"
  "{{_python}}" "{{_script_dir / "c_imem.py"}}" "$base.c" "$out.bin" "$out.dis" "$base.imem.$$"
  # (Written whole, then renamed: several runs may build one program at once.)
  mv "$base.imem.$$" "$base.imem"
  echo "Wrote $base.imem ($(wc -c < "$out.bin" | tr -d ' ') bytes of Code)"

# Each program's full output goes to build/sim/<program>.log (e.g.
# build/sim/level0/01_fifteenNops.log). Each line also gives the program's
# instructions, cycles, and CPI (see check-program). The benchmarks have
# week 10's cycle budgets for the mram, sdram and qspi profiles (none has
# none), in a <name>.<profile>.budget file next to the program: `simple
# <cycles>` and `good <cycles>` lines, and for a public benchmark `uncached
# <cycles>` (`//` comments and blank lines allowed). The last lines say
# whether every benchmark passed, and which budgets every one is within, on
# the memory profile the programs ran on.

# Run and check every test program
[group("Test programs")]
test-programs: _prep
  #!/usr/bin/env bash
  # Ctrl-c only stops the program that's running (bash carries on, since
  # `just` exits rather than dying of the signal), so stop the loop here.
  trap 'echo "Interrupted"; exit 130' INT QUIT TERM
  # PASS/FAIL in color when they're going to a terminal.
  green="" red="" normal=""
  if [ -t 1 ]; then
    green="{{BOLD + GREEN}}" red="{{BOLD + RED}}" normal="{{NORMAL}}"
  fi
  failed=0
  totals=""  # one line per program: set, passed (1/0), cycles, then its uncached, simple, good (or -)
  for dir in "{{_programs_dir}}"/*/*/ "{{_programs_dir}}"/submit/*/*/; do
    # A program is named by its path under test_programs/. Your own programs in
    # submit/ are a level deeper (submit/stress/NN_<name>), so submit/stress
    # itself isn't one (and the second glob may match nothing).
    program="${dir#"{{_programs_dir}}/"}"
    program="${program%/}"
    if [ ! -d "$dir" ] || [[ "$program" == submit/* && "$program" != submit/*/* ]]; then
      continue
    fi
    log="{{_sim_dir}}/$program.log"
    mkdir -p "$(dirname "$log")"
    if just test-program "$program" > "$log" 2>&1; then
      verdict="${green}PASS${normal}" passed=1
    else
      verdict="${red}FAIL${normal}" passed=0
      failed=$((failed + 1))
    fi
    # e.g. `STATS 14 instructions, 16 cycles, CPI 1.14`
    stats=$(grep '^STATS ' "$log" | tail -n 1 | sed 's/^STATS //')
    name=$(basename "$program" | sed 's/^[0-9]*_//')
    # The budgets on this profile, if it's a benchmark
    budget_file="$dir$name.{{_profile}}.budget"
    uncached="" simple="" good=""
    if [ -f "$budget_file" ]; then
      uncached=$(awk '$1 == "uncached" { print $2 }' "$budget_file")
      simple=$(awk '$1 == "simple" { print $2 }' "$budget_file")
      good=$(awk '$1 == "good" { print $2 }' "$budget_file")
    fi
    cycles=$(echo "$stats" | sed -n 's/.* \([0-9]*\) cycles, CPI.*/\1/p')
    if [ "$passed" = 1 ]; then
      budgets=""
      if [ -n "$simple" ]; then
        budgets="  budgets: simple $simple, good $good${uncached:+ (uncached $uncached)}"
      fi
      echo "$verdict  $program  ($stats)$budgets"
    else
      echo "$verdict  $program  (see $log)"
    fi
    set=public
    for source in "$dir"*.s "$dir"*.c; do
      if [ -f "$source" ] && head -n 1 "$source" | grep -q -E '^(@|//) Hidden'; then
        set=private
      fi
    done
    if [ -n "$simple" ]; then
      totals="$totals$set $passed ${cycles:-0} ${uncached:--} $simple $good"$'\n'
    fi
  done
  # Per set: every benchmark in it passes, and which budgets every one is
  # within (each benchmark against its own).
  echo "$totals" | awk -v profile="{{_profile}}" 'NF == 6 {
      s = $1; sets[s] = 1; count[s]++
      if (!$2) failing[s]++
      if ($4 != "-") { has_uncached[s] = 1; if ($3 >= $4) slow[s]++ }
      if ($3 > $5) over_simple[s]++
      if ($3 > $6) over_good[s]++
    }
    function within(n, total) {
      return n ? sprintf("%d of %d over", n, total) : "every one within"
    }
    END {
      for (k = 1; k <= 2; k++) {
        s = (k == 1 ? "public" : "private")
        if (!(s in sets)) continue
        line = sprintf("%s benchmarks (%d) on %s:", (k == 1 ? "Public" : "Private"), count[s], profile)
        if (failing[s]) {
          line = line sprintf(" %d failing", failing[s])
        } else {
          if (has_uncached[s])
            line = line (slow[s] ? sprintf(" %d of %d not faster than uncached;", slow[s], count[s]) \
                                 : " every one faster than uncached;")
          line = line " simple budget: " within(over_simple[s], count[s]) ";"
          line = line " good budget: " within(over_good[s], count[s])
        }
        print line
      }
    }'
  if [ "$failed" -ne 0 ]; then
    echo "${red}$failed test program(s) failed${normal}"
    exit 1
  fi
  echo "${green}All test programs passed{{ if _core == "" { "" } else { " (" + _core + " core)" } }}, on the {{_profile}} memory profile${normal}"

# The default top is cpu_core, not top_level: nothing in the RTL writes IMEM
# (the testbench loads it), so synthesizing top_level sees no instructions and
# optimizes the whole core away.

# Run design synthesis
[group("Synthesis")]
[working-directory: 'build/synth-fpga']
synthesize top="cpu_core": _prep _gowin-lib
  "{{_yosys}}" \
    --logfile "1_yosys.log" \
    --tcl-scriptfile "{{_script_dir / "synth.tcl"}}" -- \
      --family {{family_yosys}} \
      --top {{top}} \
      --json_netlist "1_synth_netlist.json" \
      --verilog_netlist "1_synth_netlist.v" \
      --stat_log "1_synth_stat.json" \
      -y "{{_gowin_stubs}}" \
      "{{_config_defines}}" \
      {{_packages}} \
    {{_rtl}}

# Print your core's FPGA area
[group("Synthesis")]
area: synthesize
  "{{_python}}" "{{_script_dir / "area.py"}}" "{{_synth_dir / "1_synth_stat.json"}}"

# Builds the whole system for the Tang Nano 20K FPGA (scripts/fmax_top.sv:
# top_level, so your cpu_core and cycle_counter with the bus, the APB bridge,
# the LEDs, and memory in block RAM), places and routes it `seeds` times (each a different
# placement), and estimates the shortest clock period from the delays. It
# takes a few minutes per seed. It's an estimate, for comparing your own
# designs: see scripts/fmax.py for what it does and how far to trust it.
# Output goes to build/fmax/.

# Estimate the fastest clock your core can run at on the FPGA
[group("Synthesis")]
[arg("seeds", pattern='[1-9][0-9]*')]
fmax seeds="2": _prep
  "{{_python}}" "{{_script_dir / "fmax.py"}}" "{{_build_dir / "fmax"}}" {{seeds}} \
    "{{_config_defines}}" {{_packages}} {{_rtl}} "{{_script_dir / "fmax_top.sv"}}"

# Estimate the fastest clock with one particular seed (e.g. one you found with `just fmax <seeds>`)
[group("Synthesis")]
[arg("seed", pattern='[1-9][0-9]{0,8}')]
fmax-seed seed: _prep
  "{{_python}}" "{{_script_dir / "fmax.py"}}" "{{_build_dir / "fmax"}}" --seed "{{seed}}" \
    "{{_config_defines}}" {{_packages}} {{_rtl}} "{{_script_dir / "fmax_top.sv"}}"

# The recipes below run test programs on the synthesized core, to check that
# it behaves the same as the RTL. The simulator is program_tb and top_level as
# usual, but with cpu_core replaced by its netlist (and simulation models of
# the FPGA's cells: yosys's, plus ours in scripts/). SIM_DEFINES isn't used:
# DUMP_STATE looks inside the core by name, and those names don't survive
# synthesis. The checks are the usual ones (.pcs, .after.dmem, .bus,
# .led_on). Only cpu_core is synthesized: the rest of the system (memory, the
# bus, the peripherals, your cycle_counter) is simulated from its RTL. All
# output goes to build/synth-fpga/.

# Simulation models of the cells in the netlist (the FPGA's LUTs, flip-flops, ...)
_yosys_share := shell(quote(_yosys + '-config') + ' --datdir')
_cells_sim   := _yosys_share / "gowin" / "cells_sim.v"

# iverilog can abort ("Assertion failed: (net), function ivl_nexus_ptrs") on a
# module with an `always @*` block that is instantiated with the same wire on
# two inputs (iverilog issue #1291). The model of the FPGA's adder cell, ALU,
# is such a module, and whether a netlist sets the bug off is luck. A block
# that lists its inputs is fine, so _build-synth compiles a copy of the models
# with ALU's `always @*` replaced by this. If a new yosys changes the model so
# the replacement matches nothing, the build stops rather than risk the abort.
_alu_inputs := "always @(I0 or I1 or I3)"

# cells_sim.v has no models of the FPGA's DSP multipliers (MULT9X9, MULT18X18,
# MULT36X36), which synthesis uses for a `*`. So _build-synth appends
# scripts/gowin_dsp_sim.v's to its copy, unless a newer yosys has its own.
#
# Nor does it have working models of the FPGA's block RAM, which synthesis can
# use for a memory read on the clock: SP and SPX9 are empty, and SDPB, SDPX9B,
# DPB and DPX9B are missing. So _build-synth renames the two empty ones in its
# copy and appends scripts/gowin_bram_sim.v's.
#
# First, scripts/gowin_cells.py checks the netlist: if it has a cell that the
# simulation has no checked model for (or one set up in a way the model
# doesn't cover), the build stops and names it, rather than simulate it wrong.
# If it has one that simulates right but that a board gets wrong (when
# gowin_cells.py's OPEN_TOOL_FAULTS is 'warn'), it prints a warning, and the
# recipes that run programs print it again at the end, where it can be seen.

# Synthesize cpu_core and build program_tb around the netlist
_build-synth: synthesize
  "{{_python}}" "{{_script_dir / "gowin_cells.py"}}" "{{_synth_dir / "1_synth_netlist.json"}}"
  sed -e '/^module ALU /,/^endmodule/ s/always @\*/{{_alu_inputs}}/' \
    -e 's/^module SP (/module SP_yosys_placeholder (/' \
    -e 's/^module SPX9 (/module SPX9_yosys_placeholder (/' \
    "{{_cells_sim}}" > "{{_synth_dir}}/cells_sim.v"
  @grep -qF '{{_alu_inputs}}' "{{_synth_dir}}/cells_sim.v" || { \
    echo "error: can't build the gate-level simulator: yosys's model of the ALU cell" >&2; \
    echo "  ({{_cells_sim}}) has changed, so the justfile's _alu_inputs no longer applies." >&2; \
    echo "" >&2; \
    echo "Students: if you see this error message, please let an instructor know. This isn't a" >&2; \
    echo "problem with your design, it's a limitation of our build scripts, and we will fix the" >&2; \
    echo "infrastructure. Be sure to send us the git commit where you got this error." >&2; \
    exit 1; }
  @grep -q '^module SP_yosys_placeholder (' "{{_synth_dir}}/cells_sim.v" && \
    grep -q '^module SPX9_yosys_placeholder (' "{{_synth_dir}}/cells_sim.v" && \
    ! grep -q '^module SDPB' "{{_synth_dir}}/cells_sim.v" || { \
    echo "error: can't build the gate-level simulator: yosys's models of the block RAM" >&2; \
    echo "  ({{_cells_sim}}) have changed, so scripts/gowin_bram_sim.v may no longer fit." >&2; \
    echo "" >&2; \
    echo "Students: if you see this error message, please let an instructor know. This isn't a" >&2; \
    echo "problem with your design, it's a limitation of our build scripts, and we will fix the" >&2; \
    echo "infrastructure. Be sure to send us the git commit where you got this error." >&2; \
    exit 1; }
  grep -q '^module MULT9X9' "{{_synth_dir}}/cells_sim.v" || \
    cat "{{_script_dir / "gowin_dsp_sim.v"}}" >> "{{_synth_dir}}/cells_sim.v"
  cat "{{_script_dir / "gowin_bram_sim.v"}}" >> "{{_synth_dir}}/cells_sim.v"
  just _compile-synth {{_synth_sim}}

# Build program_tb around the netlist as `simulator`, with any more iverilog
# flags (a test program's memory sizes, from _mem-sizes). GATE_LEVEL_SIM
# makes memory read 0, not X, where it has nothing to give (see
# ahb_mem.sv), as a real FPGA's memory does. With Verilator, the simulator
# is built in verilator/<simulator>/, and `simulator` is a link to it.
[working-directory: 'build/synth-fpga']
_compile-synth simulator *params:
  #!/usr/bin/env bash
  set -euo pipefail
  sources=(
    "{{_config_defines}}" {{_packages}}
    "cells_sim.v" "1_synth_netlist.v"
    "{{_rtl_dir / "ahb" / "ahb_mem.sv"}}"
    "{{_rtl_dir / "ahb" / "mem_profile.sv"}}"
    "{{_rtl_dir / "ahb" / "ahb_interconnect.sv"}}"
    "{{_rtl_dir / "ahb" / "ahb_to_apb.sv"}}"
    "{{_rtl_dir / "apb" / "led_apb.sv"}}"
    "{{_rtl_dir / "apb" / "cycle_counter.sv"}}"
    "{{_rtl_dir / "top_level.sv"}}"
    "{{_testbench_dir / "program_tb.sv"}}"
  )
  if [ "{{_sim}}" = icarus ]; then
    "{{_iverilog}}" -o {{simulator}} -g2012 -DGATE_LEVEL_SIM -s program_tb {{params}} "${sources[@]}"
  else
    dir="verilator/{{simulator}}"
    echo "Building the gate-level simulator with Verilator (log: build/synth-fpga/$dir/build.log)" >&2
    # Verilator can't build in a directory whose path has a space in it
    # (verilated.mk stops), so then the build directory is a link to one
    # in /tmp, named after its real path. (A reboot empties /tmp, and the
    # next run builds again.)
    if [[ "$PWD" == *" "* ]]; then
      tmp="/tmp/cse141-verilator-$(printf '%s' "$PWD/$dir" | cksum | cut -d ' ' -f 1)"
      mkdir -p "$tmp" "$(dirname "$dir")"
      if [ ! -L "$dir" ]; then
        rm -rf "$dir"
        ln -s "$tmp" "$dir"
      fi
    fi
    mkdir -p "$dir"
    if ! "{{_verilator}}" {{_vl_flags}} -DGATE_LEVEL_SIM --top-module program_tb -Mdir "$dir" \
        -o program_tb $(echo "{{params}}" | sed 's/-Pprogram_tb\./-G/g') "${sources[@]}" \
        > "$dir/build.log" 2>&1; then
      grep '^%Error' "$dir/build.log" >&2 || tail -n 20 "$dir/build.log" >&2
      exit 1
    fi
    ln -sf "$dir/program_tb" {{simulator}}
  fi

# Run one test program on the simulator from _build-synth, and check it (args:
# as in `test`)
[working-directory: 'build/synth-fpga']
[positional-arguments]
_run-synth program *args: (_build-submit program)
  #!/usr/bin/env bash
  set -euo pipefail
  shift
  # A program with its own memory sizes (see _mem-sizes) runs on its own
  # simulator, e.g. program_tb_synth_CODE_SIZE_4096, built the first time
  # it's needed after _build-synth.
  simulator={{_synth_sim}}
  params=$(just _mem-sizes "{{program}}")
  if [ -n "$params" ]; then
    simulator="{{_synth_sim}}_$(echo $params | sed 's/-Pprogram_tb\.//g; s/[ =]/_/g')"
    if [ ! "$simulator" -nt {{_synth_sim}} ]; then
      just _compile-synth "$simulator" $params
    fi
  fi
  test="{{_programs_dir / program / replace_regex(program, '^(.*/)?[0-9]+_', '')}}"
  if [ "{{_sim}}" = icarus ]; then
    "{{_vvp}}" "$simulator" "+TEST=$test" "$@" "+MEM_PROFILE={{_profile}}" {{_wait_args}} $(just _stress-limit "{{program}}")
  else
    "./$simulator" "+TEST=$test" {{_vl_run_flags}} "$@" "+MEM_PROFILE={{_profile}}" {{_wait_args}} $(just _stress-limit "{{program}}")
  fi
  SIM_DEFINES="" just check-program "{{program}}" "{{_synth_dir}}"

# Run and check one test program on the synthesized core
[group("Synthesis")]
[positional-arguments]
[no-exit-message]
test-program-synth program *args: \
  (_build-submit replace_regex(program, _path_extras, '')) \
  (_require-program replace_regex(program, _path_extras, '')) \
  _build-synth
  shift && just _run-synth "{{replace_regex(program, _path_extras, '')}}" "$@"; status=$?; \
    "{{_python}}" "{{_script_dir / "gowin_cells.py"}}" --warnings "{{_synth_dir / "1_synth_netlist.json"}}"; \
    exit $status

# Each program's full output goes to build/synth-fpga/<program>.log.

# Run and check every test program on the synthesized core
[group("Synthesis")]
test-programs-synth: _build-synth
  #!/usr/bin/env bash
  # Ctrl-c only stops the program that's running (bash carries on, since
  # `just` exits rather than dying of the signal), so stop the loop here.
  trap 'echo "Interrupted"; exit 130' INT QUIT TERM
  # PASS/FAIL in color when they're going to a terminal.
  green="" red="" normal=""
  if [ -t 1 ]; then
    green="{{BOLD + GREEN}}" red="{{BOLD + RED}}" normal="{{NORMAL}}"
  fi
  failed=0
  for dir in "{{_programs_dir}}"/*/*/ "{{_programs_dir}}"/submit/*/*/; do
    # A program is named by its path under test_programs/. Your own programs in
    # submit/ are a level deeper (submit/stress/NN_<name>), so submit/stress
    # itself isn't one (and the second glob may match nothing).
    program="${dir#"{{_programs_dir}}/"}"
    program="${program%/}"
    if [ ! -d "$dir" ] || [[ "$program" == submit/* && "$program" != submit/*/* ]]; then
      continue
    fi
    log="{{_synth_dir}}/$program.log"
    mkdir -p "$(dirname "$log")"
    if just _run-synth "$program" > "$log" 2>&1; then
      echo "${green}PASS${normal}  $program"
    else
      echo "${red}FAIL${normal}  $program  (see $log)"
      failed=$((failed + 1))
    fi
    # Show the run's warnings (from the FPGA cells' models, say), which would
    # otherwise be lost among the log's lines.
    grep -i 'warning' "$log" | sed 's/^/      /' || true
  done
  "{{_python}}" "{{_script_dir / "gowin_cells.py"}}" --warnings "{{_synth_dir / "1_synth_netlist.json"}}"
  if [ "$failed" -ne 0 ]; then
    echo "${red}$failed test program(s) failed on the synthesized core${normal}"
    exit 1
  fi
  echo "${green}All test programs passed on the synthesized core{{ if _core == "" { "" } else { " (" + _core + " core)" } }}, on the {{_profile}} memory profile${normal}"

# Run static lint checks
[group("Lint")]
[working-directory: 'build']
lint top="top_level": _prep _gowin-lib
  "{{_verilator}}" \
    --lint-only \
    -Wall \
    --top-module {{top}} \
    -y "{{_gowin_models}}" \
    "{{_gowin_models / "lint_off.vlt"}}" \
    "{{_config_defines}}" \
    {{_packages}} \
    {{_rtl}}

# Clean up generated files
clean:
  rm -rf "{{_build_dir}}"
