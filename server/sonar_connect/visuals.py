"""Loops: short videos (or GIFs) an owner adds for an album, an artist, one
song, or a general pool, played behind Now Playing on every device
(docs/VISUALS_PLAN.md).

Each upload is converted once with ffmpeg into one shape every device can
play: H.264 MP4, no sound, at most 1920x1080 and 30 fps, at most 30 seconds,
plus a still frame. Files live in STATE_DIR/visuals/ with an index,
visuals.json. Every loop belongs to the account that added it; other
accounts can't list, fetch or delete it.

Python standard library only (ffmpeg and ffprobe are separate programs).
"""

from __future__ import annotations

import json
import os
import secrets
import shutil
import subprocess
import tempfile
import threading
import time
from pathlib import Path

KINDS = ("album", "artist", "song", "pool")
MAX_SECONDS = 30
# The same id rules as Navidrome's: short, no path characters.
_ID_CHARS = set("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_")


class VisualsError(Exception):
    """Refused, with the HTTP status the relay answers and a short reason."""

    def __init__(self, status: int, reason: str):
        super().__init__(reason)
        self.status = status
        self.reason = reason


def _valid_id(s: str) -> bool:
    return 0 < len(s) <= 64 and set(s) <= _ID_CHARS


class Visuals:
    def __init__(
        self,
        root: Path,
        ffmpeg: str = "ffmpeg",
        ffprobe: str = "ffprobe",
        max_upload: int = 50 * 1024 * 1024,
        max_total: int = 2 * 1024 * 1024 * 1024,
        timeout: float = 300,
    ):
        self.root = Path(root)
        self.root.mkdir(parents=True, exist_ok=True)
        self.ffmpeg = ffmpeg
        self.ffprobe = ffprobe
        self.max_upload = max_upload
        self.max_total = max_total
        self.timeout = timeout
        self._lock = threading.Lock()
        self._index = self.root / "visuals.json"
        self._items: list[dict] = self._load()

    # --- the index
    def _load(self) -> list[dict]:
        try:
            items = json.loads(self._index.read_text("utf8")).get("visuals", [])
            return [i for i in items if isinstance(i, dict) and _valid_id(str(i.get("id", "")))]
        except (OSError, ValueError):
            return []

    def _save(self) -> None:
        tmp = self._index.with_suffix(".tmp")
        tmp.write_text(json.dumps({"visuals": self._items}, indent=1), "utf8")
        os.replace(tmp, self._index)

    @staticmethod
    def _public(item: dict) -> dict:
        return {k: v for k, v in item.items() if k != "account"}

    def list(self, account: str) -> list[dict]:
        with self._lock:
            return [self._public(i) for i in self._items if i["account"] == account]

    def used(self) -> int:
        with self._lock:
            return sum(int(i.get("bytes", 0)) for i in self._items)

    @property
    def can_convert(self) -> bool:
        return shutil.which(self.ffmpeg) is not None and shutil.which(self.ffprobe) is not None

    def file(self, account: str, visual_id: str, ext: str) -> Path | None:
        """The loop's video ("mp4") or still ("jpg"), if it's this account's."""
        if ext not in ("mp4", "jpg") or not _valid_id(visual_id):
            return None
        with self._lock:
            if not any(i["id"] == visual_id and i["account"] == account for i in self._items):
                return None
        path = self.root / f"{visual_id}.{ext}"
        return path if path.is_file() else None

    # --- adding
    def add(self, account: str, kind: str, target: str, upload: Path) -> dict:
        """Converts [upload] (any video or GIF ffmpeg reads) into a loop for
        [kind] [target]. The upload file is left for the caller to delete."""
        if kind not in KINDS:
            raise VisualsError(400, "kind")
        target = "" if kind == "pool" else target
        if kind != "pool" and not _valid_id(target):
            raise VisualsError(400, "target")
        if not self.can_convert:
            raise VisualsError(503, "no ffmpeg")
        visual_id = secrets.token_hex(8)
        out = self.root / f"{visual_id}.mp4"
        still = self.root / f"{visual_id}.jpg"
        try:
            self._convert(upload, out)
            seconds = self._seconds(out)
            self._still(out, still, at=min(1.0, seconds / 2))
            size = out.stat().st_size + still.stat().st_size
            item = {
                "id": visual_id,
                "account": account,
                "kind": kind,
                "target": target,
                "seconds": round(seconds, 2),
                "bytes": size,
                "created": int(time.time()),
            }
            with self._lock:
                if sum(int(i.get("bytes", 0)) for i in self._items) + size > self.max_total:
                    raise VisualsError(507, "space")
                self._items.append(item)
                self._save()
            return self._public(item)
        except BaseException:
            for f in (out, still):
                f.unlink(missing_ok=True)
            raise

    def _run(self, args: list[str]) -> subprocess.CompletedProcess:
        try:
            return subprocess.run(args, capture_output=True, timeout=self.timeout, check=False)
        except subprocess.TimeoutExpired as e:
            raise VisualsError(422, "took too long") from e

    def _convert(self, src: Path, out: Path) -> None:
        r = self._run([
            self.ffmpeg, "-nostdin", "-y", "-v", "error",
            "-i", str(src),
            "-t", str(MAX_SECONDS),
            # The first video stream only: no sound, subtitles or cover pictures.
            "-map", "0:v:0",
            # Fit within 1920x1080 (never enlarge), even sides for H.264, 30 fps at most.
            "-vf", "scale='min(1920,iw)':'min(1080,ih)':force_original_aspect_ratio=decrease,"
                   "scale=trunc(iw/2)*2:trunc(ih/2)*2,fps='min(30,source_fps)'",
            "-c:v", "libx264", "-preset", "veryfast", "-crf", "23",
            "-pix_fmt", "yuv420p", "-profile:v", "high", "-level", "4.1",
            "-movflags", "+faststart",
            str(out),
        ])
        if r.returncode != 0 or not out.is_file() or out.stat().st_size == 0:
            raise VisualsError(415, "not a video")

    def _seconds(self, path: Path) -> float:
        r = self._run([
            self.ffprobe, "-v", "error", "-show_entries", "format=duration", "-of", "csv=p=0", str(path),
        ])
        try:
            return float(r.stdout.decode().strip())
        except ValueError as e:
            raise VisualsError(415, "not a video") from e

    def _still(self, src: Path, out: Path, at: float) -> None:
        r = self._run([
            self.ffmpeg, "-nostdin", "-y", "-v", "error", "-ss", f"{at:.2f}", "-i", str(src),
            "-frames:v", "1", "-vf", "scale=480:-2", "-q:v", "4", str(out),
        ])
        if r.returncode != 0 or not out.is_file():
            raise VisualsError(415, "not a video")

    # --- removing
    def delete(self, account: str, visual_id: str) -> bool:
        with self._lock:
            item = next((i for i in self._items if i["id"] == visual_id and i["account"] == account), None)
            if item is None:
                return False
            self._items.remove(item)
            self._save()
        for ext in ("mp4", "jpg"):
            (self.root / f"{visual_id}.{ext}").unlink(missing_ok=True)
        return True

    def new_upload_file(self) -> Path:
        """Where an upload is written while it arrives (inside root, so a
        move or delete stays on one disk)."""
        fd, name = tempfile.mkstemp(prefix="upload-", dir=self.root)
        os.close(fd)
        return Path(name)


def from_env(state_dir: str) -> Visuals:
    return Visuals(
        Path(state_dir) / "visuals",
        ffmpeg=os.environ.get("FFMPEG", "ffmpeg"),
        ffprobe=os.environ.get("FFPROBE", "ffprobe"),
        max_upload=int(os.environ.get("VISUALS_MAX_UPLOAD_MB", "50")) * 1024 * 1024,
        max_total=int(os.environ.get("VISUALS_MAX_MB", "2048")) * 1024 * 1024,
    )
