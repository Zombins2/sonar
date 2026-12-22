"""Get music downloads against a fake Soulbeet that speaks real HTTP and
WebSocket.

    python -m unittest -v test_getmusic.py      (from server/sonar_connect)
"""

from __future__ import annotations

import base64
import contextlib
import hashlib
import io
import json
import struct
import threading
import time
import unittest
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

import getmusic
import relay
import test_relay
from getmusic import GetMusic, Timing

TOKEN = "test.token-1"
ALBUM = {"id": "rel-1", "title": "Legalize It", "artist": "Peter Tosh", "mbid": "rel-1"}
TRACKS = [
    {"id": "t1", "title": "Legalize It", "duration": "04:41"},
    {"id": "t2", "title": "Burial", "duration": "03:54"},
]


def group(user, quality="flac", titles=("Legalize It", "Burial"), seconds=(281, 234), free=True, queue=0, speed=100, **k):
    about = json.dumps({"hasFreeUploadSlot": free, "queueLength": queue, "uploadSpeed": speed})
    return {
        "source": user,
        "title": "Legalize It",
        "artist": "Peter Tosh",
        "item_count": len(titles),
        "quality": quality,
        "score": 0.98,
        "items": [
            {"id": f"{user}\\{t}.{quality}", "source": user, "title": t, "duration": s, "size": 1000, "backend_data": about}
            for t, s in zip(titles, seconds)
        ],
        **k,
    }


class FakeSoulbeet:
    """Who shares what is [groups]; [answers] says how each sharer behaves:
    "sends" (then beets does [imports]), "silent", or "fails"."""

    def __init__(self):
        self.lock = threading.Lock()
        self.calls: list[tuple[str, object]] = []
        self.groups = [group("ann")]
        self.answers: dict[str, str] = {}
        self.imports = ["Imported"]
        self.candidates = [{"data_source": "MusicBrainz", "id": "x", "title": "Legalize It", "artist": "Peter Tosh"}]
        self.search_for: dict[str, list] = {}
        self.search_seconds = 0.0
        self.sockets: list = []
        self.batches = 0
        self.files: dict[str, list[dict]] = {}
        fake = self

        class Handler(BaseHTTPRequestHandler):
            protocol_version = "HTTP/1.1"

            def log_message(self, *args):
                pass

            def reply(self, status, body):
                raw = json.dumps(body).encode()
                self.send_response(status)
                self.send_header("Content-Type", "application/json")
                self.send_header("Content-Length", str(len(raw)))
                self.end_headers()
                self.wfile.write(raw)

            def handle_any(self):
                raw = self.rfile.read(int(self.headers.get("Content-Length") or 0))
                body = json.loads(raw) if raw else None
                if self.headers.get("Cookie") != f"auth_token={TOKEN}":
                    return self.reply(401, "No auth token")
                if self.path == "/api/downloads/updates":
                    accept = hashlib.sha1(
                        (self.headers["Sec-WebSocket-Key"] + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11").encode()
                    ).digest()
                    self.send_response(101)
                    self.send_header("Upgrade", "websocket")
                    self.send_header("Connection", "Upgrade")
                    self.send_header("Sec-WebSocket-Accept", base64.b64encode(accept).decode())
                    self.end_headers()
                    with fake.lock:
                        fake.sockets.append(self.connection)
                    with contextlib.suppress(OSError):
                        while self.connection.recv(1024):
                            pass
                    self.close_connection = True
                    return None
                with fake.lock:
                    fake.calls.append((self.path, body))
                return self.reply(*fake.answer(self.path, body))

            do_GET = do_POST = handle_any

        self.server = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
        self.server.daemon_threads = True
        self.url = f"http://127.0.0.1:{test_relay.start(self.server)}"

    def close(self):
        for s in self.sockets:
            with contextlib.suppress(OSError):
                s.close()
        self.server.shutdown()
        self.server.server_close()

    def bodies(self, path):
        with self.lock:
            return [b for p, b in self.calls if p == path]

    def queued(self):
        """Whom each request to download went to, in order."""
        return [b["req"]["items"][0]["source"] for b in self.bodies("/api/downloads/queue")]

    # --- the feed

    def send_raw(self, data: bytes):
        with self.lock:
            for s in list(self.sockets):
                try:
                    s.sendall(data)
                except OSError:
                    self.sockets.remove(s)

    @staticmethod
    def frame(payload: bytes, kind=2, last=True) -> bytes:
        n = len(payload)
        size = bytes([n]) if n < 126 else b"\x7e" + struct.pack(">H", n) if n < 65536 else b"\x7f" + struct.pack(">Q", n)
        return bytes([(0x80 if last else 0) | kind]) + size + payload

    def push(self, event):
        self.send_raw(self.frame(json.dumps(event).encode()))

    def rows(self, batch, state, sent=0, **k):
        self.push(
            {
                "Progress": [
                    {**f, "state": state, "transferred": sent, "speed": 5.0, "batch_id": batch, "backend": "slskd", **k}
                    for f in self.files[batch]
                ]
            }
        )

    # --- the answers

    def answer(self, path, body):
        if path == "/api/folders":
            return 200, [{"id": "d", "path": "/music-discover"}, {"id": "f1", "path": "/music"}]
        if path == "/api/download/search/start":
            data = body["data"]
            key = data["tracks"][0]["title"] if data["tracks"] else data["album"]["artist"]
            time.sleep(self.search_seconds)
            return 200, f"search:{key}"
        if path == "/api/download/search/poll":
            key = body["input"]["search_id"].removeprefix("search:")
            return 200, {"search_id": key, "groups": self.search_for.get(key, self.groups), "state": "Completed"}
        if path == "/api/downloads/queue":
            items = body["req"]["items"]
            user = items[0]["source"]
            if self.answers.get(user) == "refuses":
                return 500, "User appears to be offline"
            return 200, self.begin(items, self.answers.get(user, "sends"))
        if path == "/api/auto-download":
            items = [{"id": "auto.m4a", "source": "zed", "size": 5}]
            batch = self.begin(items, "sends", wait=0.05, batch="auto-1") and "auto-1"
            return 200, {"Accepted": {"batch_id": batch}}
        if path == "/api/downloads/import-choices":
            return 200, {"kind": "Album", "candidates": self.candidates}
        if path == "/api/downloads/retry-import":
            batch = next(b for b, fs in self.files.items() if any(f["item"] == body["item"] for f in fs))

            def again():
                # Until beets starts, how the last import ended is still said.
                time.sleep(0.15)
                self.rows(batch, "ImportSkipped", sent=1000, error="No close match (8 candidates)")
                self.importing(batch)

            threading.Thread(target=again, daemon=True).start()
            return 200, None
        return 200, None

    def begin(self, items, how, wait=0.0, batch=None):
        with self.lock:
            self.batches += 1
            batch = batch or f"b{self.batches}"
        files = [
            {"id": f"{batch}-{i}", "source": it["source"], "item": it["id"], "size": it["size"]}
            for i, it in enumerate(items)
        ]
        self.files[batch] = files

        def run():
            time.sleep(wait)
            self.rows(batch, "Queued")
            if how == "silent":
                return
            if how == "fails":
                return self.rows(batch, {"Failed": "Transfer rejected: Banned"}, error="Transfer rejected: Banned")
            self.rows(batch, "InProgress", sent=500)
            self.rows(batch, "Completed", sent=1000)
            self.importing(batch)

        threading.Thread(target=run, daemon=True).start()
        return [{**f, "status": "Enqueued"} for f in files]

    def importing(self, batch):
        time.sleep(0.02)
        state = self.imports.pop(0) if len(self.imports) > 1 else self.imports[0]
        self.rows(batch, "Importing", sent=1000)
        why = {"ImportSkipped": "No close match (8 candidates)"}.get(state) if isinstance(state, str) else state["Failed"]
        self.rows(
            batch, state, sent=1000, error=why, retryable=state != "Imported",
            local_path=None if state == "Imported" else "/downloads/x",
        )


class GetMusicTest(unittest.TestCase):
    def setUp(self):
        self.soulbeet = FakeSoulbeet()
        self.addCleanup(self.soulbeet.close)
        self.told: list[tuple[str, str, object]] = []
        self.scans: list[str] = []
        self.scan_says = ["started"]
        self.logged: list[str] = []
        self.timing = Timing(
            answer=0.4, search=2, poll=0.02, lookup_retry=0.1, retry_patience=0.5, reconnect=0.05, reconnect_for=1,
            tell_every=0, scan_again=0.05, tick=0.03,
        )
        self.music = self.make()
        self.count = 0

    def make(self):
        def scan():
            self.scans.append("scan")
            return self.scan_says.pop(0) if len(self.scan_says) > 1 else self.scan_says[0]

        return GetMusic(
            self.soulbeet.url, lambda *a: self.told.append(a), scan, self.logged.append, self.timing
        )

    def ask(self, **k):
        self.count += 1
        return {
            "id": f"job-{self.count:06}",
            "token": TOKEN,
            "album": ALBUM,
            "names": ["Peter Tosh"],
            "tracks": TRACKS,
            "release": "rel-1",
            **k,
        }

    def start(self, **k) -> str:
        job = self.music.start("alice", self.ask(**k))
        self.assertIsNotNone(job)
        return job["id"]

    def job(self, job_id):
        return next(j for j in self.music.list("alice") if j["id"] == job_id)

    def until(self, job_id, *phases, timeout=6):
        end = time.monotonic() + timeout
        while time.monotonic() < end:
            job = self.job(job_id)
            if job["phase"] in phases:
                return job
            time.sleep(0.01)
        self.fail(f"still {self.job(job_id)}, wanted {phases}")

    # --- from the album to the library

    def test_an_album_goes_all_the_way_with_no_app_there(self):
        job = self.until(self.start(), "imported", "failed")
        self.assertEqual((job["phase"], job["source"], job["quality"]), ("imported", "ann", "flac"))
        time.sleep(0.05)
        self.assertEqual(self.scans, ["scan"])
        req = self.soulbeet.bodies("/api/downloads/queue")[0]["req"]
        self.assertEqual((req["target_folder"], len(req["items"])), ("/music", 2), "never Discover's folder")
        phases = [d["phase"] for _, e, d in self.told if e == "getmusic_job"]
        self.assertEqual(list(dict.fromkeys(phases)), ["finding", "downloading", "importing", "imported"])
        self.assertTrue(all(a == "alice" for a, _, _ in self.told))
        half = [d for _, e, d in self.told if e == "getmusic_job" and any(f["transferred"] == 500 for f in d["files"])]
        self.assertTrue(half, "progress is passed on")

    def test_a_scan_that_ran_just_before_is_run_again(self):
        self.scan_says = ["recent", "started"]
        self.until(self.start(), "imported")
        time.sleep(0.2)
        self.assertEqual(self.scans, ["scan", "scan"])

    def test_nothing_private_is_logged_or_shown(self):
        self.soulbeet.answers["ann"] = "silent"
        self.soulbeet.groups = [group("ann", speed=900), group("bob")]
        self.until(self.start(), "imported")
        text = " ".join(self.logged) + json.dumps([d for _, _, d in self.told])
        self.assertNotIn(TOKEN, text)
        self.assertNotIn("ann", " ".join(self.logged))
        self.assertNotIn("Legalize", " ".join(self.logged))

    # --- sharers who don't answer

    def test_a_silent_sharer_is_left_for_the_next(self):
        self.soulbeet.groups = [group("ann", speed=900), group("bob")]
        self.soulbeet.answers["ann"] = "silent"
        began = time.monotonic()
        job = self.until(self.start(), "imported", "failed")
        self.assertEqual((job["phase"], job["source"], job["no_answer"]), ("imported", "bob", 1))
        self.assertGreater(time.monotonic() - began, 0.4)
        self.assertEqual(self.soulbeet.queued(), ["ann", "bob"])
        cancels = [b["req"]["source"] for b in self.soulbeet.bodies("/api/downloads/cancel")]
        self.assertEqual(cancels, ["ann", "ann"], "both files, and only those")

    def test_who_was_silent_is_asked_last_next_time(self):
        self.soulbeet.groups = [group("ann", speed=900), group("bob")]
        self.soulbeet.answers["ann"] = "silent"
        self.until(self.start(), "imported")
        self.until(self.start(album={**ALBUM, "id": "rel-2"}), "imported")
        self.assertEqual(self.soulbeet.queued(), ["ann", "bob", "bob"])

    def test_who_is_sending_is_never_left(self):
        self.soulbeet.groups = [group("ann", speed=900), group("bob")]
        self.soulbeet.answers["ann"] = "silent"
        job_id = self.start()
        self.until(job_id, "downloading")
        end = time.monotonic() + 1.0
        while time.monotonic() < end:
            if "b1" in self.soulbeet.files:
                self.soulbeet.rows("b1", "InProgress", sent=10)
            time.sleep(0.05)
        self.assertEqual(self.soulbeet.queued(), ["ann"])
        self.assertEqual(self.job(job_id)["source"], "ann")

    def test_the_only_sharer_is_waited_for(self):
        self.soulbeet.answers["ann"] = "silent"
        job_id = self.start()
        time.sleep(1.0)
        self.assertEqual(self.job(job_id)["phase"], "downloading")
        self.assertEqual(self.soulbeet.bodies("/api/downloads/cancel"), [])

    def test_someone_with_a_queue_is_waited_for(self):
        self.soulbeet.groups = [group("ann", free=False, queue=3), group("bob", free=False, queue=9)]
        self.soulbeet.answers["ann"] = "silent"
        job_id = self.start()
        time.sleep(1.0)
        self.assertEqual((self.job(job_id)["phase"], self.soulbeet.queued()), ("downloading", ["ann"]))

    def test_one_the_user_chose_is_waited_for(self):
        self.soulbeet.answers["ann"] = "silent"
        job_id = self.start(chosen=group("ann"))
        time.sleep(1.0)
        self.assertEqual(self.job(job_id)["phase"], "downloading")
        self.assertEqual(self.soulbeet.bodies("/api/download/search/start"), [])

    def test_failing_and_refusing_sharers_are_passed_over(self):
        self.soulbeet.groups = [group("ann", speed=900), group("bob", speed=800), group("cat")]
        self.soulbeet.answers.update(ann="fails", bob="refuses")
        job = self.until(self.start(), "imported", "failed")
        self.assertEqual((job["phase"], self.soulbeet.queued()), ("imported", ["ann", "bob", "cat"]))

    def test_nobody_sending_fails_and_says_so(self):
        self.soulbeet.groups = [group("ann", speed=900), group("bob")]
        self.soulbeet.answers.update(ann="fails", bob="fails")
        job = self.until(self.start(), "failed")
        self.assertIn("2 people share it, but none of them sent it", job["error"])

    # --- which copy

    def test_lossless_first_then_free_then_fast(self):
        groups = [
            group("mp3", quality="mp3", speed=999),
            group("busy", free=False, queue=4),
            group("slow", speed=5),
            group("fast", speed=50),
        ]
        order = [c.user for c, _ in getmusic.album_copies(groups, TRACKS)]
        self.assertEqual(order, ["fast", "slow", "busy", "mp3"])

    def test_copies_that_arent_the_album_are_out(self):
        short = group("ann", titles=("Legalize It",), seconds=(281,))
        guess = group("bob", score=0.5)
        other = group("cat", seconds=(900, 234))
        self.assertEqual(getmusic.album_copies([short, guess, other], TRACKS), [])

    def test_a_song_comes_from_its_own_album_before_a_compilation(self):
        hits = group("ann", speed=900, title="Reggae Hits")
        own = group("bob")
        without = group("cat", titles=("Burial",), seconds=(234,))
        picks = getmusic.song_copies([hits, own, without], TRACKS[:1], "Legalize It")
        self.assertEqual([(c.user, [f["title"] for f in fs]) for c, fs in picks],
                         [("bob", ["Legalize It"]), ("ann", ["Legalize It"])])

    def test_no_sure_copy_leaves_the_pick_to_soulbeet(self):
        self.soulbeet.groups = [group("ann", score=0.8)]
        job = self.until(self.start(), "imported", "failed")
        self.assertEqual((job["phase"], job["source"]), ("imported", "zed"))
        self.assertEqual(self.soulbeet.queued(), [])

    def test_nobody_sharing_is_said(self):
        self.soulbeet.groups = []
        job = self.until(self.start(), "failed")
        self.assertEqual(job["error"], "Nobody on Soulseek is sharing this album right now. Try again later.")
        self.assertEqual(self.soulbeet.bodies("/api/auto-download"), [])

    def test_an_unanswered_search_is_tried_under_a_shorter_name(self):
        self.soulbeet.groups = []
        self.soulbeet.search_for["Peter"] = [group("ann")]
        self.until(self.start(names=["Peter Tosh", "Peter"]), "imported")
        asked = [b["data"]["album"]["artist"] for b in self.soulbeet.bodies("/api/download/search/start")]
        self.assertEqual(asked, ["Peter Tosh", "Peter"])

    # --- some songs

    def test_a_song_alone_is_searched_by_name_and_only_it_is_queued(self):
        self.until(self.start(songs=TRACKS[1:]), "imported")
        self.assertEqual(self.soulbeet.bodies("/api/download/search/start")[0]["data"]["tracks"], TRACKS[1:])
        items = self.soulbeet.bodies("/api/downloads/queue")[0]["req"]["items"]
        self.assertEqual([i["title"] for i in items], ["Burial"])

    # --- looking ahead

    def test_looking_ahead_means_no_search_after_download(self):
        self.soulbeet.search_seconds = 0.3
        self.assertTrue(self.music.look("alice", self.ask()))
        self.assertTrue(self.music.look("alice", self.ask()), "once is enough")
        time.sleep(0.6)
        began = time.monotonic()
        job_id = self.start()
        self.until(job_id, "downloading", "importing", "imported")
        self.assertLess(time.monotonic() - began, 0.25)
        self.until(job_id, "imported")
        self.until(self.start(songs=TRACKS[1:]), "imported")
        self.assertEqual(len(self.soulbeet.bodies("/api/download/search/start")), 1, "its songs too")

    def test_what_was_found_long_ago_isnt_used(self):
        self.timing.results_kept = 0.1
        self.music.look("alice", self.ask())
        time.sleep(0.4)
        self.until(self.start(), "imported")
        self.assertEqual(len(self.soulbeet.bodies("/api/download/search/start")), 2)

    def test_opening_many_albums_doesnt_use_up_the_searches(self):
        said = [self.music.look("alice", self.ask(album={**ALBUM, "id": f"r{i}"})) for i in range(14)]
        self.assertEqual(said, [True] * 12 + [False] * 2)
        self.assertTrue(self.music.look("bob", self.ask()))

    # --- when beets isn't sure

    def test_a_skipped_import_is_filed_as_the_release_picked(self):
        self.soulbeet.imports = ["ImportSkipped", "Imported"]
        job = self.until(self.start(), "imported", "needsMatch")
        self.assertEqual((job["phase"], job["retried_release"]), ("imported", True))
        self.assertEqual(
            [b["choice"] for b in self.soulbeet.bodies("/api/downloads/retry-import")], [{"MusicBrainz": "rel-1"}]
        )

    def test_skipped_twice_is_the_users_to_say(self):
        self.soulbeet.imports = ["ImportSkipped", "ImportSkipped", "Imported"]
        job_id = self.start()
        job = self.until(job_id, "needsMatch", "imported")
        self.assertEqual((job["phase"], job["error"]), ("needsMatch", "No close match (8 candidates)"))
        self.assertEqual(len(self.soulbeet.bodies("/api/downloads/retry-import")), 1)
        self.assertTrue(self.music.import_again("alice", {"id": job_id, "choice": "AsIs", "token": TOKEN}))
        self.until(job_id, "imported")
        self.assertEqual(self.soulbeet.bodies("/api/downloads/retry-import")[-1]["choice"], "AsIs")

    def test_other_music_with_the_name_isnt_filed(self):
        self.soulbeet.imports = ["ImportSkipped"]
        self.soulbeet.candidates = [{"id": "y", "title": "Legalize It", "artist": "John Mayer Trio"}]
        job = self.until(self.start(), "needsMatch", "imported")
        self.assertEqual((job["other_music"], job["error"]), (True, getmusic.OTHER_MUSIC))
        self.assertEqual(self.soulbeet.bodies("/api/downloads/retry-import"), [])

    def test_a_failed_lookup_is_tried_once_more_without_downloading(self):
        self.soulbeet.imports = [{"Failed": "Lookup failed: 503"}, {"Failed": "Lookup failed: 503"}, "Imported"]
        job_id = self.start()
        job = self.until(job_id, "failed", "imported")
        self.assertEqual((job["phase"], job["error"]), ("failed", "Lookup failed: 503"))
        self.assertEqual([b["choice"] for b in self.soulbeet.bodies("/api/downloads/retry-import")], ["Auto"])
        self.assertTrue(job["files"][0]["local_path"], "the app offers the import again")
        self.assertTrue(self.music.import_again("alice", {"id": job_id, "choice": "Auto"}))
        self.until(job_id, "imported")
        self.assertEqual(len(self.soulbeet.queued()), 1)

    # --- the feed

    def test_a_dropped_feed_is_opened_again(self):
        self.soulbeet.answers["ann"] = "silent"
        job_id = self.start()
        end = time.monotonic() + 3
        while not self.soulbeet.files and time.monotonic() < end:
            time.sleep(0.01)
        time.sleep(0.1)
        first = self.soulbeet.sockets[0]
        first.shutdown(2)
        time.sleep(0.3)
        self.soulbeet.rows("b1", "Imported", sent=1000)
        self.until(job_id, "imported")

    def test_frames_in_pieces_pings_and_long_ones_are_read(self):
        feed = getmusic.Feed(self.soulbeet.url, TOKEN)
        self.addCleanup(feed.close)
        time.sleep(0.05)
        whole = self.soulbeet.frame(b"hi", kind=9) + self.soulbeet.frame(b'{"a":', last=False)
        whole += self.soulbeet.frame(b"1}", kind=0) + self.soulbeet.frame(json.dumps({"b": "x" * 70000}).encode())
        whole += self.soulbeet.frame(json.dumps({"c": "y" * 300}).encode())
        for i in range(0, len(whole), 20001):
            self.soulbeet.send_raw(whole[i : i + 20001])
            time.sleep(0.01)
        self.assertEqual(feed.next(2), {"a": 1})
        self.assertEqual(len(feed.next(2)["b"]), 70000)
        self.assertEqual(len(feed.next(2)["c"]), 300)
        self.assertIsNone(feed.next(0.05))

    def test_other_downloads_on_the_feed_are_left_alone(self):
        self.soulbeet.answers["ann"] = "silent"
        job_id = self.start()
        self.until(job_id, "downloading")
        time.sleep(0.1)
        self.soulbeet.push(
            {"Progress": [{"id": "theirs", "batch_id": "zz", "source": "q", "item": "i", "state": "Imported"}]}
        )
        time.sleep(0.2)
        job = self.job(job_id)
        self.assertEqual((job["phase"], len(job["files"])), ("downloading", 2))

    def test_waiting_in_a_queue_says_nothing_new(self):
        self.soulbeet.answers["ann"] = "silent"
        self.until(self.start(), "downloading")
        time.sleep(0.3)
        said = len(self.told)
        time.sleep(0.4)
        self.assertEqual(len(self.told), said)

    # --- acting on one

    def test_cancel_stops_the_files_and_stays_cancelled(self):
        self.soulbeet.answers["ann"] = "silent"
        job_id = self.start()
        self.until(job_id, "downloading")
        time.sleep(0.2)
        self.assertTrue(self.music.cancel("alice", job_id))
        time.sleep(0.3)
        self.assertEqual(len(self.soulbeet.bodies("/api/downloads/cancel")), 2)
        self.assertEqual(self.job(job_id)["phase"], "cancelled")

    def test_cancelled_while_searching_downloads_nothing(self):
        self.soulbeet.search_seconds = 0.3
        job_id = self.start()
        self.music.cancel("alice", job_id)
        time.sleep(0.7)
        self.assertEqual((self.soulbeet.queued(), self.job(job_id)["phase"]), ([], "cancelled"))
        self.assertEqual(self.soulbeet.bodies("/api/auto-download"), [], "nor has Soulbeet pick")

    def test_asking_twice_starts_one(self):
        self.soulbeet.answers["ann"] = "silent"
        ask = self.ask()
        a = self.music.start("alice", ask)
        self.assertEqual(self.music.start("alice", ask)["id"], a["id"])
        self.assertEqual(self.music.start("alice", self.ask())["id"], a["id"], "the same album, from another device")
        self.assertNotEqual(self.music.start("alice", self.ask(songs=TRACKS[:1]))["id"], a["id"])

    def test_accounts_never_see_or_touch_each_others(self):
        self.soulbeet.answers["ann"] = "silent"
        ask = self.ask()
        self.music.start("alice", ask)
        self.assertEqual(self.music.list("bob"), [])
        self.assertIsNone(self.music.start("bob", ask))
        self.assertFalse(self.music.cancel("bob", ask["id"]))
        self.assertFalse(self.music.import_again("bob", {"id": ask["id"], "choice": "Auto"}))

    def test_clearing_forgets_only_the_finished(self):
        done = self.start()
        self.until(done, "imported")
        self.soulbeet.answers["ann"] = "silent"
        going = self.start(album={**ALBUM, "id": "rel-2"})
        self.music.clear("alice")
        self.assertEqual([j["id"] for j in self.music.list("alice")], [going])
        self.assertEqual([d for _, e, d in self.told if e == "getmusic"][-1][0]["id"], going)

    def test_nonsense_is_refused(self):
        for bad in (
            {"token": "a\r\nX: y"}, {"token": None}, {"album": []}, {"album": {"title": "x"}}, {"id": "../x"},
            {"chosen": {"items": []}},
        ):
            self.assertIsNone(self.music.start("alice", self.ask(**bad)), bad)

    def test_an_expired_login_says_so(self):
        job = self.until(self.start(token="old"), "failed")
        self.assertEqual(job["error"], "Soulbeet logged you out. Try again.")


class RelayGetMusicTest(unittest.TestCase):
    """The same, through the relay."""

    def setUp(self):
        self.soulbeet = FakeSoulbeet()
        self.addCleanup(self.soulbeet.close)
        navidrome = ThreadingHTTPServer(("127.0.0.1", 0), test_relay.FakeNavidrome)
        nav = test_relay.start(navidrome)
        quiet = contextlib.redirect_stderr(io.StringIO())
        quiet.__enter__()
        self.addCleanup(quiet.__exit__, None, None, None)
        self.servers = [navidrome]
        self.nav = f"http://127.0.0.1:{nav}"
        self.addCleanup(lambda: [s.shutdown() for s in self.servers])

    def relay(self, **k):
        server = relay.serve(0, self.nav, host="127.0.0.1", **k)
        self.servers.append(server)
        return test_relay.start(server)

    def client(self, port, user, device):
        c = test_relay.Client(port, user, device)
        self.addCleanup(c.close)
        return c

    def test_every_device_follows_and_the_starter_can_leave(self):
        port = self.relay(
            admin_user="admin",
            admin_password=test_relay.PASSWORDS["admin"],
            make_getmusic=lambda tell, scan: GetMusic(self.soulbeet.url, tell, scan, timing=Timing(poll=0.02, tick=0.03)),
        )
        test_relay.SCANS.clear()
        self.soulbeet.search_seconds = 0.4
        phone, pc, bob = (self.client(port, u, d) for u, d in (("alice", "phone"), ("alice", "pc"), ("bob", "b")))
        self.assertEqual(pc.next("getmusic"), [])
        ask = {"id": "job-000001", "token": TOKEN, "album": ALBUM, "tracks": TRACKS, "release": "rel-1"}
        status, reply = phone.post("/getmusic/start", ask)
        self.assertEqual((status, reply["job"]["phase"]), (200, "finding"))
        phone.close()
        pc.next("getmusic_job", lambda j: j["phase"] == "imported")
        time.sleep(0.1)
        self.assertEqual(test_relay.SCANS, ["admin"])
        back = self.client(port, "alice", "phone")
        self.assertEqual([j["phase"] for j in back.next("getmusic")], ["imported"])
        self.assertEqual(bob.next("getmusic"), [])
        self.assertTrue(bob.events.empty() or all(e != "getmusic_job" for e, _ in list(bob.events.queue)))
        self.assertEqual(pc.post("/getmusic/cancel", {"id": "nope"})[0], 404)
        self.assertEqual(pc.post("/getmusic/start", {"id": "x"})[0], 400)
        self.assertEqual(pc.post("/getmusic/import", {"id": "job-000001", "choice": "Auto"})[0], 409)
        self.assertEqual(pc.post("/getmusic/look", ask)[1], {"looking": True})
        self.assertEqual(pc.post("/getmusic/clear", {})[0], 200)
        self.assertEqual(back.next("getmusic"), [])

    def test_a_session_is_needed(self):
        port = self.relay(make_getmusic=lambda tell, scan: GetMusic(self.soulbeet.url, tell, scan))
        c = self.client(port, "alice", "pc")
        self.assertEqual(c.post("/getmusic/start", {"id": "job-000001"}, session="wrong")[0], 401)

    def test_without_soulbeet_its_off(self):
        c = self.client(self.relay(), "alice", "pc")
        self.assertEqual(c.post("/getmusic/start", {"id": "x"}), (503, {"getmusic": "off"}))
        c.next("devices")
        time.sleep(0.1)
        self.assertTrue(all(e != "getmusic" for e, _ in list(c.events.queue)))


if __name__ == "__main__":
    unittest.main()
