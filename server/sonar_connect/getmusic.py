"""Get music downloads, run here instead of in the app.

An app hands over an album (or some of its songs) and can then be closed:
this finds the copies on Soulseek through Soulbeet, asks the best sharer,
moves on to the next when one doesn't answer, sees the import through
(answering beets when it isn't sure which release it is) and has Navidrome
scan. Every device on the account is told how it goes.

Python standard library only, a small WebSocket reader included: Soulbeet
reports progress on a WebSocket and nowhere else.

The app sends its Soulbeet login cookie along with each album. It's held in
memory while the album downloads, only ever sent to SOULBEET_URL, and never
logged; nor are the names of albums or sharers. Nothing is written to disk:
restarting the relay forgets the downloads it was seeing through.
"""

from __future__ import annotations

import base64
import json
import os
import re
import secrets
import select
import socket
import struct
import threading
import time
import urllib.error
import urllib.parse
import urllib.request
from dataclasses import dataclass

DISCOVER_PATH = "/music-discover"
MIN_SCORE = 0.9  # Below this a copy is a guess (source_pick.dart).
MIN_SONG_SCORE = 0.7  # What Soulbeet's own pick asks of one.
MAX_COPIES = 8
MAX_ACTIVE = 20
MAX_KEPT = 50
MAX_LOOKS = 12  # Searches ahead of a download, per LOOK_WINDOW, per account.
LOOK_WINDOW = 220.0  # Soulbeet makes searches wait past 35 in this long.
OTHER_MUSIC = (
    "This copy looks like other music with the same name, so it wasn't filed. Remove it, or pick a match."
)
ACTIVE = ("finding", "downloading", "importing")


@dataclass
class Timing:
    """Seconds, all of them; tests shorten them."""

    # Sharers who answer do within 7 s; those who hadn't by 15 never did
    # (every download in slskd's log, 2026-12-22). Left alone, slskd asks a
    # silent one three times, about a minute, before giving up.
    answer: float = 15.0
    search: float = 45.0
    poll: float = 1.0
    results_kept: float = 300.0
    silent_kept: float = 86400.0
    lookup_retry: float = 30.0
    retry_patience: float = 30.0
    reconnect: float = 2.0
    reconnect_for: float = 120.0
    idle: float = 2700.0
    tell_every: float = 2.0
    finished_kept: float = 86400.0
    scan_again: float = 11.0
    tick: float = 0.5


class SoulbeetError(Exception):
    """Soulbeet said no, or couldn't be reached. The text is for the user."""


class FeedClosed(Exception):
    pass


# ---- Talking to Soulbeet ---------------------------------------------------------


def valid_token(token) -> bool:
    return isinstance(token, str) and re.fullmatch(r"[A-Za-z0-9._~+/=-]{1,4096}", token) is not None


class Soulbeet:
    """Soulbeet, as one of its logins."""

    def __init__(self, url: str, token: str):
        self.url = url.rstrip("/")
        self.token = token

    def call(self, method: str, path: str, body=None, timeout: float = 30.0):
        request = urllib.request.Request(
            self.url + path,
            method=method,
            data=None if body is None else json.dumps(body).encode(),
            headers={"Content-Type": "application/json", "Cookie": f"auth_token={self.token}"},
        )
        try:
            with urllib.request.urlopen(request, timeout=timeout) as r:
                raw = r.read()
        except urllib.error.HTTPError as e:
            with e:
                text = e.read(400).decode("utf-8", "replace").strip()
            if e.code == 401:
                raise SoulbeetError("Soulbeet logged you out. Try again.") from None
            raise SoulbeetError(text[:200] or f"Soulbeet said no ({e.code}).") from None
        except (OSError, ValueError):
            raise SoulbeetError("The server can't reach Soulbeet.") from None
        try:
            return json.loads(raw) if raw else None
        except ValueError:
            raise SoulbeetError("Soulbeet sent something unexpected.") from None

    def feed(self) -> Feed:
        return Feed(self.url, self.token)


class Feed:
    """Soulbeet's live download events: just enough of a WebSocket client to
    read them (RFC 6455)."""

    def __init__(self, url: str, token: str, timeout: float = 20.0):
        parts = urllib.parse.urlsplit(url)
        host = parts.hostname or ""
        port = parts.port or 80
        self._buffer = b""
        self._message = b""
        try:
            self._sock = socket.create_connection((host, port), timeout=timeout)
        except OSError:
            raise FeedClosed("unreachable") from None
        try:
            key = base64.b64encode(secrets.token_bytes(16)).decode()
            self._sock.sendall(
                (
                    f"GET {parts.path}/api/downloads/updates HTTP/1.1\r\n"
                    f"Host: {host}:{port}\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n"
                    f"Sec-WebSocket-Key: {key}\r\nSec-WebSocket-Version: 13\r\n"
                    f"Cookie: auth_token={token}\r\n\r\n"
                ).encode()
            )
            while b"\r\n\r\n" not in self._buffer:
                self._receive()
            head, self._buffer = self._buffer.split(b"\r\n\r\n", 1)
            if b" 101 " not in head.split(b"\r\n", 1)[0] + b" ":
                raise FeedClosed("refused")
        except FeedClosed:
            self.close()
            raise
        except OSError:
            self.close()
            raise FeedClosed("dropped") from None

    def close(self) -> None:
        try:
            self._sock.close()
        except OSError:
            pass

    def _receive(self) -> None:
        data = self._sock.recv(65536)
        if not data:
            raise FeedClosed("closed")
        self._buffer += data

    def _frame(self):
        """One whole frame off the buffer, or None until it's all here."""
        b = self._buffer
        if len(b) < 2:
            return None
        size, at = b[1] & 0x7F, 2
        if size == 126:
            if len(b) < 4:
                return None
            size, at = struct.unpack(">H", b[2:4])[0], 4
        elif size == 127:
            if len(b) < 10:
                return None
            size, at = struct.unpack(">Q", b[2:10])[0], 10
        if len(b) < at + size:
            return None
        self._buffer = b[at + size :]
        return bool(b[0] & 0x80), b[0] & 0x0F, b[at : at + size]

    def _pong(self, payload: bytes) -> None:
        mask = secrets.token_bytes(4)
        masked = bytes(c ^ mask[i % 4] for i, c in enumerate(payload[:125]))
        self._sock.sendall(bytes([0x8A, 0x80 | len(masked)]) + mask + masked)

    def next(self, timeout: float):
        """The next event, or None when there's none within [timeout]."""
        end = time.monotonic() + timeout
        try:
            while True:
                frame = self._frame()
                if frame is None:
                    left = end - time.monotonic()
                    if left <= 0 or not select.select([self._sock], [], [], left)[0]:
                        return None
                    self._receive()
                    continue
                last, kind, payload = frame
                if kind == 8:
                    raise FeedClosed("closed")
                if kind == 9:
                    self._pong(payload)
                elif kind in (0, 1, 2):
                    self._message += payload
                    if last:
                        message, self._message = self._message, b""
                        try:
                            event = json.loads(message)
                        except ValueError:
                            continue
                        if isinstance(event, dict):
                            return event
        except OSError:
            raise FeedClosed("dropped") from None


# ---- Choosing a copy (lib/data/soulbeet/source_pick.dart) ---------------------------


def plain_name(s) -> str:
    return "".join(c for c in str(s or "").lower() if c.isalnum())


def same_name(a: str, b: str) -> bool:
    """The same [plain_name], or one a longer form of the other."""
    return a == b or (len(a) >= 4 and len(b) >= 4 and (a.startswith(b) or b.startswith(a)))


def _number(v) -> float:
    return v if isinstance(v, (int, float)) and not isinstance(v, bool) else 0


def seconds_of(track: dict) -> float:
    """A song's length: Soulbeet says "04:41", Deezer 281."""
    v = track.get("duration")
    if isinstance(v, str) and re.fullmatch(r"\d+(:\d+)*", v):
        total = 0
        for part in v.split(":"):
            total = total * 60 + int(part)
        return total
    return _number(v)


class Copy:
    """One person's copy of an album, as a search found it."""

    def __init__(self, group: dict):
        self.items = [i for i in group.get("items") or [] if isinstance(i, dict) and i.get("id")]
        self.user = str(group.get("source") or "")
        self.title = plain_name(group.get("title"))
        self.quality = str(group.get("quality") or "").lower()
        self.score = _number(group.get("score"))
        self.count = _number(group.get("item_count"))
        try:
            about = json.loads(self.items[0].get("backend_data") or "{}") if self.items else {}
        except (TypeError, ValueError):
            about = {}
        about = about if isinstance(about, dict) else {}
        self.free = about.get("hasFreeUploadSlot") is True
        self.queue = _number(about.get("queueLength"))
        self.speed = _number(about.get("uploadSpeed"))

    @property
    def lossless(self) -> bool:
        return self.quality in ("flac", "alac", "wav")

    @property
    def ready(self) -> bool:
        """Says it can send now."""
        return self.free and self.queue == 0

    def order(self) -> tuple:
        """Best first: free now, a short queue, fast, a good match, no extras."""
        return (not self.free, self.queue, -self.speed, -self.score, self.count)

    def file_for(self, song: dict) -> dict | None:
        want = plain_name(song.get("title"))
        titles = [(plain_name(i.get("title")), i) for i in self.items]
        found = next((i for t, i in titles if t == want), None)
        return found or next((i for t, i in titles if same_name(t, want)), None)


def _same_length(song: dict, item: dict) -> bool:
    """Within 15 seconds or a tenth, when both are known."""
    want, have = seconds_of(song), _number(item.get("duration"))
    off = abs(want - have)
    return want <= 0 or have <= 0 or off <= 15 or off * 10 <= want


def is_copy_of(copy: Copy, tracks: list[dict]) -> bool:
    """Has at least one of the songs, and each it has plays about as long: a
    score alone took a 7 minute song for a 90 second one with its name."""
    if not tracks:
        return True
    pairs = [(t, copy.file_for(t)) for t in tracks]
    found = [(t, f) for t, f in pairs if f is not None]
    return bool(found) and all(_same_length(t, f) for t, f in found)


def album_copies(groups: list[dict], tracks: list[dict], silent=lambda _: False) -> list[tuple[Copy, list[dict]]]:
    """Whole copies to try, best first: the lossless ones before the rest,
    and those from someone [silent] lately after the others like them."""
    good = [
        c
        for c in map(Copy, groups)
        if c.items and c.score >= MIN_SCORE and (not tracks or c.count >= len(tracks)) and is_copy_of(c, tracks)
    ]
    good.sort(key=lambda c: (not c.lossless, silent(c.user), *c.order()))
    return [(c, c.items) for c in good]


def song_copies(
    groups: list[dict], songs: list[dict], album: str, silent=lambda _: False
) -> list[tuple[Copy, list[dict]]]:
    """Copies with every one of [songs], just those files, best first. One
    from [album] itself comes before one from a compilation, which beets may
    file the song as."""
    want = plain_name(album)
    good = []
    for c in map(Copy, groups):
        if c.score < MIN_SONG_SCORE:
            continue
        files = [c.file_for(s) for s in songs]
        if files and all(f is not None and _same_length(s, f) for s, f in zip(songs, files)):
            good.append((c, files))
    good.sort(
        key=lambda p: (
            not (want and same_name(p[0].title, want)),
            not p[0].lossless,
            silent(p[0].user),
            *p[0].order(),
        )
    )
    return good


def match_is_album(match: dict, album: dict) -> bool:
    return same_name(plain_name(match.get("title")), plain_name(album.get("title"))) and same_name(
        plain_name(match.get("artist")), plain_name(album.get("artist"))
    )


# ---- Searching ------------------------------------------------------------------


class Search:
    """Copies of an album (or of some songs), looked for on its own thread so
    that it can start before anyone presses Download."""

    def __init__(self, soulbeet: Soulbeet, album: dict, names: list[str], songs: list[dict], timing: Timing):
        self.soulbeet = soulbeet
        self.album = album
        self.names = names or [str(album.get("artist") or "")]
        self.songs = songs
        self.timing = timing
        self.groups: list[dict] = []
        self.failed = False
        self.finished: float | None = None
        self._change = threading.Condition()
        threading.Thread(target=self._run, daemon=True).start()

    @property
    def stale(self) -> bool:
        """Too old to use: sharers come and go."""
        return self.finished is not None and (
            self.failed or not self.groups or time.monotonic() - self.finished > self.timing.results_kept
        )

    def _run(self) -> None:
        try:
            for name in self.names:
                self._one(name)
                if self.groups:
                    break
        except SoulbeetError:
            self.failed = True
        finally:
            with self._change:
                self.finished = time.monotonic()
                self._change.notify_all()

    def _one(self, artist: str) -> None:
        search = self.soulbeet.call(
            "POST",
            "/api/download/search/start",
            {"data": {"album": {**self.album, "artist": artist}, "tracks": self.songs, "backend": None}},
        )
        end = time.monotonic() + self.timing.search
        while time.monotonic() < end:
            r = self.soulbeet.call(
                "POST", "/api/download/search/poll", {"input": {"search_id": search, "backend": None}}
            )
            r = r if isinstance(r, dict) else {}
            groups = [g for g in r.get("groups") or [] if isinstance(g, dict)]
            if groups:  # A poll with nothing new comes back empty.
                with self._change:
                    self.groups = groups
                    self._change.notify_all()
            if r.get("state") != "InProgress":
                return
            time.sleep(self.timing.poll)

    def wait(self, enough, stopped) -> list[dict]:
        """What was found, once the search ends or it's [enough]."""
        with self._change:
            while self.finished is None and not stopped() and not (self.groups and enough(self.groups)):
                self._change.wait(self.timing.tick)
            return self.groups


# ---- One download ---------------------------------------------------------------


def _kind(file: dict) -> str:
    state = file.get("state")
    if isinstance(state, dict) and len(state) == 1:
        return next(iter(state))
    return state if isinstance(state, str) else ""


_SHOWN = (
    "id source item size transferred state percent speed error backend batch_id batch_label "
    "local_path retryable can_choose_import"
).split()


class Job:
    """An album on its way into the library, seen through by one thread."""

    def __init__(self, owner: GetMusic, account: str, job_id: str, soulbeet: Soulbeet, ask: dict):
        self.owner = owner
        self.account = account
        self.id = job_id
        self.soulbeet = soulbeet
        self.album: dict = ask["album"]
        self.names: list[str] = ask["names"]
        self.tracks: list[dict] = ask["tracks"]
        self.songs: list[dict] = ask["songs"]
        self.chosen: dict | None = ask["chosen"]
        self.release: str | None = ask["release"]
        self.show: dict = ask["show"]
        self.started = time.time()
        self.ended: float | None = None
        self.phase = "finding"
        self.source: str | None = None
        self.quality: str | None = None
        self.error: str | None = None
        self.other_music = False
        self.retried_release = False
        self.retried_lookup = False
        self.no_answer = 0
        self.files: dict[str, dict] = {}
        self._ids: set[str] = set()
        self._batch: str | None = None
        self._feed: Feed | None = None
        self._told = 0.0
        self._said: dict | None = None
        self.timing = owner.timing

    # --- what the apps see

    def public(self) -> dict:
        return {
            "id": self.id,
            "phase": self.phase,
            "source": self.source,
            "quality": self.quality,
            "error": self.error,
            "other_music": self.other_music,
            "retried_release": self.retried_release,
            "no_answer": self.no_answer,
            "started": int(self.started * 1000),
            "show": self.show,
            "songs": self.songs,
            "release": self.release,
            "files": [{k: f.get(k) for k in _SHOWN} for f in list(self.files.values())],
        }

    @property
    def active(self) -> bool:
        return self.phase in ACTIVE

    @property
    def cancelled(self) -> bool:
        return self.phase == "cancelled"

    def _set(self, phase: str | None = None, **about) -> None:
        """Changes and tells; a cancelled download stays cancelled."""
        with self.owner.lock:
            if self.cancelled:
                return
            before = (self.phase, self.source, self.error, self.no_answer)
            for k, v in about.items():
                setattr(self, k, v)
            if phase is not None:
                self.phase = phase
                self.ended = None if phase in ACTIVE else time.monotonic()
            now = time.monotonic()
            if before == (self.phase, self.source, self.error, self.no_answer):
                if now - self._told < self.timing.tell_every:
                    return
                if self._said == self.public():
                    return  # Waiting in someone's queue: nothing new to say.
            self._told, self._said = now, self.public()
        self.owner.tell(self)

    # --- running

    def start(self) -> None:
        threading.Thread(target=self._guard, args=(self._download,), daemon=True).start()

    def import_again(self, choice) -> bool:
        """Imports what's here again, the way the user chose."""
        with self.owner.lock:
            if self.active or self.cancelled or self.phase == "imported" or not self.files:
                return False
            kept = self._kept() or next(iter(self.files.values()))
            before = self.phase
            self.phase, self.error, self.ended = "importing", None, None
        self.owner.tell(self)

        def run() -> None:
            self._open_feed()
            try:
                outcome = self._reimport(kept, choice)
            except SoulbeetError as e:
                return self._set(before, error=str(e))
            self._see_import_through(outcome)

        threading.Thread(target=self._guard, args=(run,), daemon=True).start()
        return True

    def _guard(self, run) -> None:
        try:
            run()
        except SoulbeetError as e:
            self._set("failed", error=str(e))
        except FeedClosed:
            self._set("failed", error="Soulbeet stopped answering.")
        except Exception as e:  # noqa: BLE001 - a bug must not leave it "downloading" forever
            self.owner.log(f"getmusic: failed: {type(e).__name__}")
            self._set("failed", error="Something went wrong on the server.")
        if self._feed is not None:
            self._feed.close()
        if self.cancelled:
            self._stop_files()

    def _open_feed(self) -> None:
        if self._feed is not None:
            self._feed.close()
        end = time.monotonic() + self.timing.reconnect_for
        while True:
            try:
                self._feed = self.soulbeet.feed()
                return
            except FeedClosed:
                if self.cancelled or time.monotonic() > end:
                    raise
                time.sleep(self.timing.reconnect)

    def _download(self) -> None:
        folder = self._folder()
        if self.chosen is not None:
            copies = [(Copy(self.chosen), self.chosen["items"])]
        else:
            copies = self._copies()
        if self.cancelled:
            return
        self._open_feed()  # Before anything is queued, to miss nothing.
        self._see_import_through(self._ask_around(folder, copies) if copies else self._soulbeets_pick(folder))

    def _folder(self) -> dict:
        folders = self.soulbeet.call("GET", "/api/folders") or []
        for f in folders:
            if isinstance(f, dict) and f.get("path") != DISCOVER_PATH:
                return f
        return self.soulbeet.call("POST", "/api/folders", {"name": "Music", "path": "/music"})

    def _copies(self) -> list[tuple[Copy, list[dict]]]:
        """Copies to try, best first. Empty when none is sure enough: Soulbeet
        picks then."""

        silent = self.owner.was_silent

        def pick(groups):
            if self.songs:
                return song_copies(groups, self.songs, str(self.album.get("title") or ""), silent)
            return album_copies(groups, self.tracks, silent)

        def enough(groups):
            return any(c.lossless and c.ready and not silent(c.user) for c, _ in pick(groups))

        # Songs: a copy of the album found when it was opened will do.
        search = self.owner.search(self, songs=False, only_if_known=bool(self.songs))
        copies = pick(search.wait(enough, lambda: self.cancelled)) if search else []
        if self.songs and not copies and not self.cancelled:
            search = self.owner.search(self, songs=True)
            copies = pick(search.wait(enough, lambda: self.cancelled))
        if not copies and not self.cancelled and not search.groups and not search.failed:
            what = "this album" if not self.songs else "this song" if len(self.songs) == 1 else "these songs"
            raise SoulbeetError(f"Nobody on Soulseek is sharing {what} right now. Try again later.")
        return copies[:MAX_COPIES]

    def _ask_around(self, folder: dict, copies) -> str:
        """Downloads from the first sharer who sends."""
        asked: set[str] = set()
        error = None
        for n, (copy, items) in enumerate(copies):
            if copy.user in asked:
                continue
            asked.add(copy.user)
            others = any(c.user not in asked for c, _ in copies[n + 1 :])
            self._set("downloading", source=copy.user, quality=copy.quality or None, files={})
            try:
                self._queue(folder, items)
            except SoulbeetError as e:
                error = str(e)
                continue
            if self.cancelled:
                return "cancelled"
            # Someone with a queue is waited for; so is the only one there is.
            outcome = self._follow(self.timing.answer if copy.ready and others else None)
            if outcome == "silent":
                self._stop_files()
                self.owner.silent(copy.user)
                self._set(no_answer=self.no_answer + 1)
                continue
            if outcome != "failed":
                return outcome
            error = self._why()
        if len(asked) > 1:
            error = f"{len(asked)} people share it, but none of them sent it. Try again later."
        raise SoulbeetError(error or "It didn't download.")

    def _queue(self, folder: dict, items: list[dict]) -> None:
        reply = self.soulbeet.call(
            "POST",
            "/api/downloads/queue",
            {"req": {"items": items, "target_folder": folder.get("path"), "backend": None}},
        )
        ids, failure = set(), None
        for q in reply if isinstance(reply, list) else []:
            status = q.get("status") if isinstance(q, dict) else None
            if status in ("Enqueued", "AlreadyInFlight") and q.get("id"):
                ids.add(q["id"])
                self.files.setdefault(
                    q["id"],
                    {
                        "id": q["id"],
                        "source": q.get("source"),
                        "item": q.get("item"),
                        "size": q.get("size"),
                        "transferred": 0,
                        "state": "Queued",
                    },
                )
            elif isinstance(status, dict) and status.get("Failed"):
                failure = failure or str(status["Failed"])
        if not ids:
            raise SoulbeetError(failure or "Nothing was queued.")
        self._ids, self._batch = ids, None
        # Said at once: apps tell others' files on Soulbeet's feed by these.
        self.owner.tell(self)

    def _soulbeets_pick(self, folder: dict) -> str:
        """No copy is sure enough to pick here: Soulbeet searches and picks."""
        reply = self.soulbeet.call(
            "POST",
            "/api/auto-download",
            {
                "req": {
                    "query": {"album": self.album, "tracks": self.songs, "backend": None},
                    "folder_id": folder.get("id"),
                    "folder_path": folder.get("path"),
                }
            },
        )
        accepted = reply.get("Accepted") if isinstance(reply, dict) else None
        if not isinstance(accepted, dict) or not accepted.get("batch_id"):
            why = reply.get("Error") if isinstance(reply, dict) else None
            raise SoulbeetError(str(why or "Soulbeet couldn't start the download."))
        self._ids, self._batch = set(), accepted["batch_id"]
        self._set("downloading", files={})
        outcome = self._follow(None)
        if outcome == "failed":
            raise SoulbeetError(self._why())
        return outcome

    # --- following it

    def _why(self) -> str:
        for f in self.files.values():
            state = f.get("state")
            why = f.get("error") or (state.get("Failed") if isinstance(state, dict) else None)
            if why:
                return str(why)[:300]
        return self.error or "It didn't download."

    def _kept(self) -> dict | None:
        """A file of an import that failed: Soulbeet kept them all, so only
        the import needs trying again."""
        for f in self.files.values():
            if _kind(f) == "Failed" and f.get("retryable") and f.get("local_path"):
                return f
        return None

    def _take(self, event: dict) -> bool:
        """Notes what [event] says about this download; false if it's about others."""
        replaced = event.get("Replaced")
        rows = event.get("Progress")
        if isinstance(replaced, dict) and isinstance(replaced.get("entry"), dict):
            entry = replaced["entry"]
            if self._batch is None or entry.get("batch_id") != self._batch:
                return False
            old = replaced.get("previous_item")
            self.files = {k: f for k, f in self.files.items() if f.get("item") != old}
            self._ids.add(entry.get("id"))
            rows = [entry]
        auto = event.get("AutoDownload")
        if isinstance(auto, dict) and len(auto) == 1:
            what, about = next(iter(auto.items()))
            if not isinstance(about, dict) or self._batch is None or about.get("batch_id") != self._batch:
                return False
            if what == "PickedSource":
                self.source, self.quality = about.get("source"), str(about.get("quality") or "").lower() or None
            elif what == "Failed":
                raise SoulbeetError(str(about.get("error") or "Soulbeet couldn't download it."))
            elif what == "FallbackToManual":
                raise SoulbeetError("No copy matched well enough. Try Choose source.")
            return True
        mine = False
        for f in rows if isinstance(rows, list) else []:
            if not isinstance(f, dict) or not f.get("id"):
                continue
            batch = f.get("batch_id")
            if f["id"] not in self._ids and (self._batch is None or batch != self._batch):
                continue
            mine = True
            self._ids.add(f["id"])
            self._batch = self._batch or batch
            # Being cancelled is said without the sizes known before.
            known = self.files.get(f["id"], {}) if _kind(f) == "Cancelled" else {}
            self.files = {**self.files, f["id"]: {**f, **{k: known[k] for k in ("size", "batch_id") if known.get(k)}}}
            if _kind(f) != "Cancelled":
                self.source = f.get("source") or self.source
        return mine

    def _follow(self, answer: float | None, retry: bool = False) -> str:
        """Watches until it's imported, skipped (beets isn't sure), failed,
        import_failed (the files are kept), cancelled, or silent: nothing
        came within [answer] seconds. After a [retry], how the import before
        it ended is still being said for a moment."""
        began = heard = time.monotonic()
        while True:
            if self.cancelled:
                return "cancelled"
            try:
                event = self._feed.next(self.timing.tick)
            except FeedClosed:
                if self.cancelled:
                    return "cancelled"
                self._open_feed()
                continue
            now = time.monotonic()
            if event is not None and self._take(event):
                heard = now
            kinds = {_kind(f) for f in self.files.values()}
            if kinds & {"Importing", "ImportQueued", "Imported"}:
                retry = False
            waiting = retry and now - began < self.timing.retry_patience
            if "Imported" in kinds:
                return "imported"
            if "ImportSkipped" in kinds and not waiting:
                return "skipped"
            if kinds and kinds <= {"Failed", "Cancelled"} and not waiting:
                if self._kept() is not None:
                    return "import_failed"
                return "failed" if "Failed" in kinds else "cancelled"
            if waiting or kinds & {"Importing", "ImportQueued"}:
                self._set("importing")
            elif kinds and kinds <= {"Completed", "Failed", "Cancelled"}:
                self._set("importing")  # All here; the import starts next.
            else:
                self._set("downloading")
            started = any(_kind(f) != "Queued" or _number(f.get("transferred")) > 0 for f in self.files.values())
            if answer is not None and not started and now - began > answer:
                return "silent"
            if now - heard > self.timing.idle:
                raise SoulbeetError("Soulbeet stopped reporting on it.")

    def _reimport(self, file: dict, choice) -> str:
        self.soulbeet.call("POST", "/api/downloads/retry-import", {"item": file.get("item"), "choice": choice})
        return self._follow(None, retry=True)

    def _see_import_through(self, outcome: str) -> None:
        """Acts on how the import went, until it's settled or the user's to say."""
        while True:
            if outcome == "imported":
                self._set("imported", error=None)
                self.owner.arrived()
                return
            if outcome == "skipped":
                skipped = next(f for f in self.files.values() if _kind(f) == "ImportSkipped")
                if self.other_music or self.retried_release or not self.release:
                    note = OTHER_MUSIC if self.other_music else skipped.get("error")
                    self._set("needsMatch", error=note)
                    return
                # beets couldn't decide between pressings: it's the one the
                # user picked, if it's that album at all.
                try:
                    choices = self.soulbeet.call(
                        "POST", "/api/downloads/import-choices", {"item": skipped.get("item")}
                    )
                    found = choices.get("candidates") if isinstance(choices, dict) else None
                    matches = [m for m in found or [] if isinstance(m, dict)]
                    if not any(m.get("id") == self.release or match_is_album(m, self.album) for m in matches):
                        self._set("needsMatch", other_music=True, error=OTHER_MUSIC)
                        return
                    self._set("importing", retried_release=True)
                    outcome = self._reimport(skipped, {"MusicBrainz": self.release})
                except SoulbeetError:
                    self._set("needsMatch", error=skipped.get("error"))
                    return
                continue
            if outcome == "import_failed":
                kept = self._kept()
                if self.retried_lookup or not self._why().startswith("Lookup failed"):
                    self._set("failed", error=self._why())
                    return
                # MusicBrainz says "busy" when asked too fast: once more, later.
                self._set("importing", retried_lookup=True)
                end = time.monotonic() + self.timing.lookup_retry
                while time.monotonic() < end and not self.cancelled:
                    time.sleep(min(self.timing.tick, self.timing.lookup_retry))
                if self.cancelled:
                    return
                outcome = self._reimport(kept, "Auto")
                continue
            if outcome == "failed":
                self._set("failed", error=self._why())
            else:
                self._set("cancelled")
            return

    def _stop_files(self) -> None:
        for f in list(self.files.values()):
            if _kind(f) not in ("Queued", "InProgress"):
                continue
            try:
                self.soulbeet.call(
                    "POST",
                    "/api/downloads/cancel",
                    {"req": {k: f.get(k) for k in ("id", "source", "item", "backend")}},
                )
            except SoulbeetError:
                pass  # Already gone.


# ---- All of them -----------------------------------------------------------------


def _dicts(v, most: int = 500) -> list[dict]:
    return [d for d in v if isinstance(d, dict)][:most] if isinstance(v, list) else []


class GetMusic:
    """Every account's downloads. [tell_devices](account, event, data) sends
    to an account's apps; [scan]() has Navidrome scan (relay.make_scanner)."""

    def __init__(self, url: str, tell_devices, scan=lambda: "off", log=lambda _: None, timing: Timing | None = None):
        self.url = url
        self.tell_devices = tell_devices
        self.scan = scan
        self.log = log
        self.timing = timing or Timing()
        self.lock = threading.RLock()
        self._jobs: dict[str, Job] = {}
        self._searches: dict[tuple[str, str], Search] = {}
        self._looks: dict[str, list[float]] = {}
        self._silent: dict[str, float] = {}

    # --- what the relay calls

    def list(self, account: str) -> list[dict]:
        with self.lock:
            self._tidy()
            return [j.public() for j in self._jobs.values() if j.account == account]

    def start(self, account: str, body: dict) -> dict | None:
        """Starts a download and says how it looks, or None if [body] makes
        no sense. The app picks the id, so asking twice starts one."""
        ask = self._ask(body)
        job_id = body.get("id")
        if ask is None or not isinstance(job_id, str) or not re.fullmatch(r"[A-Za-z0-9-]{8,64}", job_id):
            return None
        songs = {s.get("id") for s in ask["songs"]}
        with self.lock:
            mine = [j for j in self._jobs.values() if j.account == account]
            known = self._jobs.get(job_id)
            if known is not None:
                return known.public() if known.account == account else None
            for j in mine:
                if j.active and j.album.get("id") == ask["album"]["id"] and {s.get("id") for s in j.songs} == songs:
                    return j.public()
            if sum(j.active for j in mine) >= MAX_ACTIVE:
                return None
            job = Job(self, account, job_id, Soulbeet(self.url, body["token"]), ask)
            self._jobs[job_id] = job
        self.log("getmusic: started")
        job.start()
        self.tell(job)
        return job.public()

    def look(self, account: str, body: dict) -> bool:
        """Searches for an album someone has just opened, so Download can
        start at once. False when that's been done a lot lately."""
        ask = self._ask(body)
        if ask is None:
            return False
        with self.lock:
            known = self._searches.get((account, ask["album"]["id"]))
            if known is not None and not known.stale:
                return True
            now = time.monotonic()
            looks = [t for t in self._looks.get(account, []) if now - t < LOOK_WINDOW]
            if len(looks) >= MAX_LOOKS:
                return False
            self._looks[account] = [*looks, now]
            self._new_search(account, Soulbeet(self.url, body["token"]), ask["album"], ask["names"])
            return True

    def cancel(self, account: str, job_id) -> bool:
        job = self._job(account, job_id)
        if job is None:
            return False
        job._set("cancelled")
        return True

    def import_again(self, account: str, body: dict) -> bool:
        job = self._job(account, body.get("id"))
        choice = body.get("choice")
        fine = choice in ("Auto", "AsIs") or (isinstance(choice, dict) and len(choice) == 1)
        if job is None or not fine:
            return False
        if valid_token(body.get("token")):
            job.soulbeet.token = body["token"]  # A newer login.
        return job.import_again(choice)

    def clear(self, account: str) -> None:
        """Forgets the finished ones."""
        with self.lock:
            for k, j in list(self._jobs.items()):
                if j.account == account and not j.active and j.phase != "needsMatch":
                    del self._jobs[k]
            left = self.list(account)
        self.tell_devices(account, "getmusic", left)

    # --- what jobs call

    def tell(self, job: Job) -> None:
        with self.lock:
            if self._jobs.get(job.id) is not job:
                return
            self.tell_devices(job.account, "getmusic_job", job.public())

    def search(self, job: Job, songs: bool, only_if_known: bool = False) -> Search | None:
        with self.lock:
            if songs:
                return Search(job.soulbeet, job.album, job.names, job.songs, self.timing)
            known = self._searches.get((job.account, job.album["id"]))
            if known is not None and not known.stale:
                return known
            if only_if_known:
                return None
            return self._new_search(job.account, job.soulbeet, job.album, job.names)

    def silent(self, user: str) -> None:
        self.log("getmusic: no answer, asking someone else")
        with self.lock:
            self._silent[user] = time.monotonic()

    def was_silent(self, user: str) -> bool:
        with self.lock:
            at = self._silent.get(user)
            return at is not None and time.monotonic() - at < self.timing.silent_kept

    def arrived(self) -> None:
        self.log("getmusic: imported")
        if self.scan() == "recent":
            # The scan just before this album was filed may have missed it.
            time.sleep(self.timing.scan_again)
            self.scan()

    # --- plumbing

    def _job(self, account: str, job_id) -> Job | None:
        with self.lock:
            job = self._jobs.get(job_id) if isinstance(job_id, str) else None
            return job if job is not None and job.account == account else None

    def _new_search(self, account: str, soulbeet: Soulbeet, album: dict, names: list[str]) -> Search:
        for k, s in list(self._searches.items()):
            if s.stale:
                del self._searches[k]
        search = Search(soulbeet, album, names, [], self.timing)
        self._searches[(account, album["id"])] = search
        return search

    def _tidy(self) -> None:
        now = time.monotonic()
        done = [(j.ended, k) for k, j in self._jobs.items() if j.ended is not None]
        for i, (ended, k) in enumerate(sorted(done, reverse=True)):
            if i >= MAX_KEPT or now - ended > self.timing.finished_kept:
                del self._jobs[k]

    @staticmethod
    def _ask(body: dict) -> dict | None:
        album = body.get("album")
        if not valid_token(body.get("token")) or not isinstance(album, dict):
            return None
        if not isinstance(album.get("id"), str) or not album["id"]:
            return None
        chosen = body.get("chosen")
        if chosen is not None and not (isinstance(chosen, dict) and _dicts(chosen.get("items"))):
            return None
        names = body.get("names")
        release = body.get("release")
        return {
            "album": album,
            "names": [n for n in names if isinstance(n, str) and n][:6] if isinstance(names, list) else [],
            "tracks": _dicts(body.get("tracks")),
            "songs": _dicts(body.get("songs")),
            "chosen": chosen,
            "release": release if isinstance(release, str) and release else None,
            "show": body.get("show") if isinstance(body.get("show"), dict) else album,
        }


def from_env(tell_devices, scan, log) -> GetMusic | None:
    url = os.environ.get("SOULBEET_URL", "").strip()
    return GetMusic(url, tell_devices, scan, log) if url else None
