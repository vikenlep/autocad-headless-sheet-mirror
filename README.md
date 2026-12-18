# AutoCAD Headless Sheet Mirror & Twin-Block Transformation

An AutoLISP + Python headless `accoreconsole.exe` toolkit for **mirroring complex multi-sheet architectural and MEP construction drawings** without backwards block text, broken attributes, or locked-viewport drift.

![Before and After Headless Mirror Comparison](docs/before_after_mirror.png)

---

## Why Native `MIRROR` Breaks Real Construction Sets

1. **`MIRRTEXT=0` ignores fixed text inside blocks**: Static blocks containing `TEXT`, `MTEXT`, `MULTILEADER`, or nested `ATTRIB` entities still flip backwards under standard `MIRROR`.
2. **ActiveX (`vla-get-ActiveDocument`) crashes in headless `accoreconsole.exe`**: Batch pipelines must rely strictly on pure AutoLISP (`entget`/`entmod`/`entupd`) and native commands.
3. **Locked PaperSpace `VIEWPORT`s block `ZOOM` & `entmod`**: DXF flag `16384` prevents viewport translation unless unlocked via `_.-VPORTS _L _OFF`, recentered in `MSPACE` with `CVPORT`, and re-locked.
4. **Far-away `HATCH` seed points corrupt bounding boxes**: Shear-wall and boundary hatches often carry legacy DXF group-code `10` seed coordinates outside the sheet extents.

## Key Engineering Solutions Implemented (`mirror_drawing.lsp`)

- **Twin-Block Synthesis (`_get_or_make_mir_block`)**: Inserts each text-bearing block at a safe scratch coordinate using a `POINT` entity-chain anchor (`_collect_after`), explodes, mirrors with `MIRRTEXT=0`, recursively handles nested text blocks, and binds a clean `MIR_<idx>_<name>` definition.
- **In-Place 2D Reflection Matrix (`_apply_mir_blocks_inplace`)**: Swaps target `INSERT` references to `MIR_*` definitions with exact mirrored insertion X (`2 * axis_x - x`) and negated rotation (`-rot`)—preserving readability with zero geometry drift.
- **Locked Viewport Re-Centering (`_mirror_viewport_center`)**: Safely unlocks, enters `MSPACE`, recenters `CVPORT` via `_.ZOOM _C`, and re-locks the viewport.
- **Outlier-Resistant Bounds (`_ent_center`)**: Filters extreme out-of-sheet hatch seed points before computing entity centroids.

---

## Usage

```bash
python run_mirror.py \
  --input path/to/source_plan.dwg \
  --output path/to/mirrored_plan.dwg \
  --axis-x 0.0 \
  --dwg-version 2010 \
  --accore "C:\Program Files\Autodesk\AutoCAD 2026\accoreconsole.exe"
```

Interactive AutoCAD usage:
1. Run `APPLOAD` -> load `mirror_drawing.lsp`
2. Run command `RUNMIRROR` and enter your vertical mirror axis X coordinate.

---

## Author & Freelance Services

**Kun Li** — AutoCAD Drafting Specialist & CAD Automation Engineer  
- Portfolio: [https://vikenlep.github.io](https://vikenlep.github.io)  
- Email: `vikenlep64@gmail.com`  
- License: [MIT](LICENSE)
