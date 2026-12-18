#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
Headless AutoCAD Sheet Mirror Runner (accoreconsole.exe).

Copies the input DWG to an isolated temporary directory, runs mirror_drawing.lsp
headlessly around the specified vertical mirror axis, saves back to the requested
AutoCAD DWG release format, and guarantees clean exit via _.QUIT _Y + hard timeout.

Author: Kun Li <vikenlep64@gmail.com>
License: MIT
"""

from __future__ import annotations

import argparse
import os
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(
        description="Mirror an AutoCAD DWG headlessly with twin-block text preservation."
    )
    parser.add_argument("--input", required=True, help="Source .dwg path")
    parser.add_argument("--output", required=True, help="Destination .dwg path")
    parser.add_argument(
        "--axis-x",
        type=float,
        default=0.0,
        help="Vertical mirror axis X coordinate in ModelSpace (default: 0.0)",
    )
    parser.add_argument(
        "--dwg-version",
        default="2010",
        help="Target SAVEAS DWG format version (e.g. 2010, 2018; default: 2010)",
    )
    parser.add_argument(
        "--accore",
        default=os.environ.get("ACCORE_EXE", ""),
        help="Path to accoreconsole.exe (or set ACCORE_EXE env var)",
    )
    parser.add_argument(
        "--timeout",
        type=int,
        default=120,
        help="Subprocess timeout in seconds (default: 120)",
    )
    args = parser.parse_args(argv)

    in_dwg = Path(args.input).resolve()
    out_dwg = Path(args.output).resolve()
    lsp_src = Path(__file__).resolve().parent / "mirror_drawing.lsp"
    accore = Path(args.accore) if args.accore else None

    if not in_dwg.is_file():
        print(f"Error: input DWG not found: {in_dwg}", file=sys.stderr)
        return 1
    if not lsp_src.is_file():
        print(f"Error: mirror_drawing.lsp not found next to script", file=sys.stderr)
        return 1
    if not accore or not accore.is_file():
        print(
            "Error: accoreconsole.exe not found. Pass --accore <path> or set ACCORE_EXE.",
            file=sys.stderr,
        )
        return 1

    with tempfile.TemporaryDirectory(prefix="cad_mirror_") as td:
        tmp = Path(td)
        work_dwg = tmp / "work.dwg"
        tmp_out = tmp / "mirrored_out.dwg"
        tmp_lsp = tmp / "mirror_drawing.lsp"
        scr_path = tmp / "run.scr"

        shutil.copy2(in_dwg, work_dwg)
        shutil.copy2(lsp_src, tmp_lsp)
        lsp_fwd = tmp_lsp.as_posix()
        out_fwd = tmp_out.as_posix()

        scr_code = (
            f"SECURELOAD 0\n"
            f'(load "{lsp_fwd}")\n'
            f"(RUNMIRROR_AXIS {args.axis_x})\n"
            f"_.SAVEAS\n"
            f"{args.dwg_version}\n"
            f"{out_fwd}\n"
            f"_.QUIT _Y\n"
        )
        scr_path.write_text(scr_code, encoding="ascii")

        proc = subprocess.run(
            [str(accore), "/i", str(work_dwg), "/s", str(scr_path)],
            stdin=subprocess.DEVNULL,
            capture_output=True,
            timeout=args.timeout,
        )
        stdout = proc.stdout.decode("utf-8", errors="replace")
        stderr = proc.stderr.decode("utf-8", errors="replace")
        print(f"accoreconsole returncode: {proc.returncode}")
        if not tmp_out.is_file():
            print("Mirror failed -- output DWG not produced.", file=sys.stderr)
            print(stdout[-1200:], file=sys.stderr)
            print(stderr[-600:], file=sys.stderr)
            return 1

        out_dwg.parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(tmp_out, out_dwg)
        print(f"Saved mirrored DWG ({out_dwg.stat().st_size:,} bytes): {out_dwg}")

    return 0


if __name__ == "__main__":
    raise SystemExit(main())
