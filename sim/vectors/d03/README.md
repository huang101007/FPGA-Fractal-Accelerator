# D-03 vector handoff

Spec S1.0 RC1, collaboration rev3. Python standard library only.
Generator D03-v1: MT19937 (Python random.Random) with explicit getrandbits(32)
rejection sampling; 1000 independent one-pixel frames per seed 7, 42, 2026.
Each row in points.csv corresponds to its own case directory, with ID 0,
raw signed Q4.20 cx/cy and its own M in 1..256 (W=24).
Do not combine different M into one frame. Arduino/RTL stimulus is not included.

From repository root:
    python scripts/verify/run.py vectors --case d03
    python scripts/verify/run.py vectors --case d03 --check
    python -m unittest discover -s python/tests -v

Output is a sibling directory named <repository-name>-D03-vectors by default;
use --output <directory> to choose another location. --check reads existing
files and compares their bytes to reproducibly calculated expected values.
Keep full generated directories outside Git. This handoff contains only
manifest (all complete dataset summaries and SHA-256), T3 expectations,
three representative T1 cases and traces, small T2 shapes and the round case.
For B: regenerate the complete dataset; use t1/seed_<seed>/points.csv and
each point directory's config.json/task.hex/result.hex. The sample_trace.csv
recomputes the selected packet. round_id5_trace.csv is a packet example ONLY,
not a valid 1x1 frame (directed/round instead uses ID 0).
For A/C: shape config and last_id/last_bram_byte_offset in manifest.json
use I2 row-major order; 256x256 ends at ID 65535 and byte offset 262140.
T3 configuration checks are Python-only, and the three AXI protocol scenarios
remain NOT_RUN until hardware simulation. No RTL or board tests are claimed.

Tested with Python 3.12.16. All 3000 random cases generated and read back,
all 6 T2 frames, 10 directed cases, and 3 research window summaries match.
