"""
VisionOCR Python wrapper
Requires the `ocr` binary to be built and on your PATH (or set OCR_BIN env var).

    pip install visionocr  # if published
    # or just drop this file next to your script
"""

from __future__ import annotations

import json
import os
import shutil
import subprocess
import tempfile
from dataclasses import dataclass, field
from pathlib import Path
from typing import Iterator, Optional, Union


# ─────────────────────────────────────────────────────────────────────────────
# Configuration
# ─────────────────────────────────────────────────────────────────────────────

def _find_binary() -> str:
    env = os.environ.get("OCR_BIN")
    if env:
        return env
    found = shutil.which("ocr")
    if found:
        return found
    raise RuntimeError(
        "ocr binary not found. "
        "Build with 'swift build -c release' and add .build/release to your PATH, "
        "or set the OCR_BIN environment variable."
    )


# ─────────────────────────────────────────────────────────────────────────────
# Data Classes
# ─────────────────────────────────────────────────────────────────────────────

@dataclass
class TextBlock:
    page: int
    text: str
    confidence: float
    x: float
    y: float
    width: float
    height: float


@dataclass
class OCRResult:
    source_file: str
    page_count: int
    confidence: float
    text: str
    blocks: list[TextBlock] = field(default_factory=list)

    @classmethod
    def _from_json(cls, data: dict) -> "OCRResult":
        blocks = [TextBlock(**b) for b in data.get("blocks", [])]
        return cls(
            source_file=data["sourceFile"],
            page_count=data["pageCount"],
            confidence=data["confidence"],
            text=data["text"],
            blocks=blocks,
        )


# ─────────────────────────────────────────────────────────────────────────────
# Main Client
# ─────────────────────────────────────────────────────────────────────────────

class VisionOCR:
    """
    Python interface to the VisionOCR CLI.

    Parameters
    ----------
    languages : list[str]
        BCP-47 language codes, e.g. ["en-US", "de-DE"].
        Empty list = automatic detection (default).
    fast : bool
        Use fast recognition mode (less accurate).
    min_confidence : float
        Discard blocks below this confidence (0.0–1.0).
    dpi : int
        DPI used when rasterizing PDF pages (default 150).
    include_blocks : bool
        Return per-block bounding box data.
    binary : str | None
        Explicit path to the `ocr` binary.
    """

    def __init__(
        self,
        languages: list[str] | None = None,
        fast: bool = False,
        min_confidence: float = 0.0,
        dpi: int = 150,
        include_blocks: bool = False,
        binary: Optional[str] = None,
    ) -> None:
        self._bin = binary or _find_binary()
        self._languages = languages or []
        self._fast = fast
        self._min_confidence = min_confidence
        self._dpi = dpi
        self._include_blocks = include_blocks

    # ── Single file ──────────────────────────────────────────────────────────

    def extract(self, path: Union[str, Path]) -> OCRResult:
        """
        Extract text from a single file.

        Returns an OCRResult with `.text` and optional `.blocks`.
        """
        path = Path(path).expanduser().resolve()
        if not path.exists():
            raise FileNotFoundError(f"No such file: {path}")

        with tempfile.NamedTemporaryFile(suffix=".json", delete=False) as tmp:
            tmp_path = tmp.name

        try:
            self._run([str(path), "-o", tmp_path, "-f", "json"] + self._flags())
            with open(tmp_path, "r", encoding="utf-8") as f:
                data = json.load(f)
            return OCRResult._from_json(data)
        finally:
            try:
                os.unlink(tmp_path)
            except OSError:
                pass

    def extract_text(self, path: Union[str, Path]) -> str:
        """Convenience wrapper – returns plain text string only."""
        return self.extract(path).text

    # ── Batch / Directory ────────────────────────────────────────────────────

    def extract_directory(
        self,
        input_dir: Union[str, Path],
        output_dir: Union[str, Path],
        recursive: bool = True,
    ) -> list[Path]:
        """
        Process all supported files in *input_dir* and write results to
        *output_dir* (mirroring the directory structure).

        Returns a list of output file paths.
        """
        input_dir = Path(input_dir).expanduser().resolve()
        output_dir = Path(output_dir).expanduser().resolve()
        output_dir.mkdir(parents=True, exist_ok=True)

        flags = self._flags()
        if not recursive:
            flags.append("--no-recursive")

        self._run([str(input_dir), "-o", str(output_dir), "-f", "json"] + flags)

        return list(output_dir.rglob("*.json"))

    # ── Iterator ──────────────────────────────────────────────────────────────

    def iter_directory(
        self,
        input_dir: Union[str, Path],
        recursive: bool = True,
    ) -> Iterator[tuple[Path, OCRResult]]:
        """
        Yield (source_path, OCRResult) for every file in *input_dir*.
        Uses a temporary directory internally; cleans up on completion.
        """
        with tempfile.TemporaryDirectory() as tmp_dir:
            out_paths = self.extract_directory(input_dir, tmp_dir, recursive=recursive)
            for out_path in sorted(out_paths):
                with open(out_path, "r", encoding="utf-8") as f:
                    data = json.load(f)
                result = OCRResult._from_json(data)
                yield Path(result.source_file), result

    # ── Languages ────────────────────────────────────────────────────────────

    @staticmethod
    def supported_languages(binary: Optional[str] = None) -> list[str]:
        """Return all BCP-47 language codes supported by the current system."""
        bin_path = binary or _find_binary()
        proc = subprocess.run(
            [bin_path, "--languages"],
            capture_output=True, text=True, check=True,
        )
        return [line.strip() for line in proc.stdout.splitlines() if line.strip()]

    # ── Internals ────────────────────────────────────────────────────────────

    def _flags(self) -> list[str]:
        flags: list[str] = []
        if self._languages:
            flags += ["-l", ",".join(self._languages)]
        if self._fast:
            flags.append("--fast")
        if self._min_confidence > 0.0:
            flags += ["--min-confidence", str(self._min_confidence)]
        if self._dpi != 150:
            flags += ["--dpi", str(self._dpi)]
        if self._include_blocks:
            flags.append("--blocks")
        return flags

    def _run(self, args: list[str]) -> None:
        cmd = [self._bin] + args
        proc = subprocess.run(cmd, capture_output=True, text=True)
        if proc.returncode != 0:
            raise RuntimeError(
                f"ocr failed (exit {proc.returncode}):\n{proc.stderr.strip()}"
            )


# ─────────────────────────────────────────────────────────────────────────────
# Quick CLI shim for direct Python use
# ─────────────────────────────────────────────────────────────────────────────

if __name__ == "__main__":
    import sys
    import argparse

    parser = argparse.ArgumentParser(
        prog="python ocr.py",
        description="VisionOCR Python wrapper",
    )
    parser.add_argument("input", help="File or directory")
    parser.add_argument("-o", "--output", help="Output file or directory")
    parser.add_argument("-l", "--lang", help="Comma-separated BCP-47 language codes")
    parser.add_argument("--fast", action="store_true")
    parser.add_argument("--json", action="store_true", dest="as_json")
    args = parser.parse_args()

    langs = args.lang.split(",") if args.lang else []
    client = VisionOCR(languages=langs, fast=args.fast, include_blocks=args.as_json)
    inp = Path(args.input)

    if inp.is_dir():
        if not args.output:
            print("error: --output is required for directory input", file=sys.stderr)
            sys.exit(1)
        client.extract_directory(inp, args.output)
    else:
        result = client.extract(inp)
        if args.as_json:
            import dataclasses
            print(json.dumps(dataclasses.asdict(result), indent=2, ensure_ascii=False))
        else:
            text = result.text
            if args.output:
                Path(args.output).write_text(text, encoding="utf-8")
            else:
                print(text, end="")
