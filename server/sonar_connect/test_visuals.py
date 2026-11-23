"""Loops (visuals.py) through a real relay, with real ffmpeg on made-up clips.

    python -m unittest -v test_visuals.py      (from server/sonar_connect;
                                              needs ffmpeg and ffprobe)
"""

from __future__ import annotations

import http.client
import json
import os
import shutil
import subprocess
import tempfile
import unittest
from http.server import ThreadingHTTPServer
from pathlib import Path

import relay
import visuals as visuals_mod
from test_relay import FakeNavidrome, start, token

FFMPEG = shutil.which("ffmpeg")


def make(path: Path, *args: str) -> Path:
    subprocess.run([FFMPEG, "-nostdin", "-y", "-v", "error", *args, str(path)], check=True)
    return path


def probe(path: Path) -> dict:
    r = subprocess.run(
        ["ffprobe", "-v", "error", "-show_streams", "-show_format", "-of", "json", str(path)],
        capture_output=True,
        check=True,
    )
    return json.loads(r.stdout)


@unittest.skipUnless(FFMPEG and shutil.which("ffprobe"), "needs ffmpeg and ffprobe")
class VisualsTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.clips = Path(tempfile.mkdtemp(prefix="sonar-visuals-clips-"))
        c = cls.clips
        cls.with_sound = make(
            c / "sound.mp4",
            "-f", "lavfi", "-i", "testsrc2=size=640x360:rate=25:duration=3",
            "-f", "lavfi", "-i", "sine=frequency=440:duration=3",
            "-shortest", "-c:v", "libx264", "-pix_fmt", "yuv420p", "-c:a", "aac",
        )
        cls.long = make(c / "long.mp4", "-f", "lavfi", "-i", "testsrc2=size=320x180:rate=10:duration=40", "-c:v", "libx264")
        cls.uhd = make(c / "uhd.mp4", "-f", "lavfi", "-i", "testsrc2=size=3840x2160:rate=60:duration=1", "-c:v", "libx264")
        cls.gif = make(c / "anim.gif", "-f", "lavfi", "-i", "testsrc2=size=160x120:rate=10:duration=1")
        cls.junk = c / "junk.mp4"
        cls.junk.write_bytes(os.urandom(4096))

    @classmethod
    def tearDownClass(cls):
        shutil.rmtree(cls.clips, ignore_errors=True)

    def setUp(self):
        self.state = Path(tempfile.mkdtemp(prefix="sonar-visuals-state-"))
        self.navidrome = ThreadingHTTPServer(("127.0.0.1", 0), FakeNavidrome)
        nd = start(self.navidrome)
        self.vis = visuals_mod.Visuals(self.state / "visuals", max_upload=20 * 1024 * 1024)
        self.server = relay.serve(0, f"http://127.0.0.1:{nd}", host="127.0.0.1", visuals=self.vis)
        self.port = start(self.server)

    def tearDown(self):
        self.server.shutdown()
        self.server.server_close()
        self.navidrome.shutdown()
        self.navidrome.server_close()
        shutil.rmtree(self.state, ignore_errors=True)

    # --- a tiny client
    def session(self, user: str = "alice", device: str = "d1") -> str:
        salt = f"salt-{device}"
        status, body = self.call(
            "POST",
            "/hello",
            json.dumps({"u": user, "t": token(user, salt), "s": salt, "device": {"id": device, "kind": "pc"}}).encode(),
        )
        self.assertEqual(status, 200)
        return body["session"]

    def call(self, method, path, body=None, session=None, headers=None):
        conn = http.client.HTTPConnection("127.0.0.1", self.port, timeout=120)
        h = dict(headers or {})
        if session:
            h["Authorization"] = f"Bearer {session}"
        if body is not None and "Content-Type" not in h:
            h["Content-Type"] = "application/json"
        conn.request(method, path, body, h)
        r = conn.getresponse()
        data = r.read()
        conn.close()
        try:
            parsed = json.loads(data) if data and r.getheader("Content-Type") == "application/json" else data
        except ValueError:
            parsed = data
        self._last_headers = dict(r.getheaders())
        return r.status, parsed

    def upload(self, session, file: Path, kind="album", target="al-1"):
        return self.call(
            "POST",
            f"/visuals/upload?kind={kind}&target={target}",
            file.read_bytes(),
            session,
            {"Content-Type": "application/octet-stream"},
        )

    def listed(self, session):
        status, body = self.call("GET", "/visuals", session=session)
        self.assertEqual(status, 200)
        return body["visuals"]

    # --- the tests
    def test_upload_converts_lists_and_serves(self):
        s = self.session()
        status, body = self.upload(s, self.with_sound)
        self.assertEqual(status, 200, body)
        v = body["visual"]
        self.assertEqual((v["kind"], v["target"]), ("album", "al-1"))
        self.assertAlmostEqual(v["seconds"], 3, delta=0.3)
        self.assertNotIn("account", v)
        self.assertEqual([x["id"] for x in self.listed(s)], [v["id"]])
        # A player without headers: the session in the URL, and a Range.
        status, part = self.call("GET", f"/visuals/{v['id']}.mp4?session={s}", headers={"Range": "bytes=0-99"})
        self.assertEqual(status, 206)
        self.assertEqual(len(part), 100)
        self.assertTrue(self._last_headers["Content-Range"].startswith("bytes 0-99/"))
        status, whole = self.call("GET", f"/visuals/{v['id']}.mp4", session=s)
        self.assertEqual(status, 200)
        out = self.state / "check.mp4"
        out.write_bytes(whole)
        streams = probe(out)["streams"]
        self.assertEqual([x["codec_type"] for x in streams], ["video"], "no sound")
        self.assertEqual(streams[0]["codec_name"], "h264")
        self.assertEqual(streams[0]["pix_fmt"], "yuv420p")
        status, still = self.call("GET", f"/visuals/{v['id']}.jpg", session=s)
        self.assertEqual(status, 200)
        self.assertEqual(still[:2], b"\xff\xd8", "a JPEG")

    def test_long_clips_are_cut_and_big_ones_scaled(self):
        s = self.session()
        status, body = self.upload(s, self.long)
        self.assertEqual(status, 200, body)
        self.assertLessEqual(body["visual"]["seconds"], 30.1)
        self.assertGreater(body["visual"]["seconds"], 29)
        status, body = self.upload(s, self.uhd)
        self.assertEqual(status, 200, body)
        video = probe(self.vis.file("alice", body["visual"]["id"], "mp4"))["streams"][0]
        self.assertEqual((video["width"], video["height"]), (1920, 1080))
        num, den = video["avg_frame_rate"].split("/")
        self.assertLessEqual(int(num) / int(den), 30.01, "at most 30 fps")

    def test_small_clips_are_not_enlarged_and_gifs_work(self):
        s = self.session()
        status, body = self.upload(s, self.gif, kind="artist", target="ar-9")
        self.assertEqual(status, 200, body)
        video = probe(self.vis.file("alice", body["visual"]["id"], "mp4"))["streams"][0]
        self.assertEqual((video["width"], video["height"]), (160, 120))

    def test_refusals_leave_nothing_behind(self):
        s = self.session()
        self.assertEqual(self.upload(s, self.junk)[0], 415)
        self.assertEqual(self.upload(s, self.with_sound, kind="playlist")[0], 400)
        self.assertEqual(self.upload(s, self.with_sound, target="../x")[0], 400)
        self.assertEqual(self.listed(s), [])
        self.assertEqual(sorted(p.name for p in (self.state / "visuals").iterdir()), [], "no stray files")

    def test_too_big_and_out_of_space(self):
        s = self.session()
        self.vis.max_upload = 1000
        status, body = self.upload(s, self.with_sound)
        self.assertEqual(status, 413)
        self.vis.max_upload = 20 * 1024 * 1024
        self.vis.max_total = 1000
        status, body = self.upload(s, self.with_sound)
        self.assertEqual(status, 507)
        self.assertEqual(self.listed(s), [])
        self.assertEqual([p.name for p in (self.state / "visuals").iterdir()], [], "the converted file went too")

    def test_each_account_sees_only_its_own(self):
        alice, bob = self.session("alice"), self.session("bob", "d2")
        v = self.upload(alice, self.gif)[1]["visual"]
        self.assertEqual(self.listed(bob), [])
        self.assertEqual(self.call("GET", f"/visuals/{v['id']}.mp4", session=bob)[0], 404)
        self.assertEqual(self.call("POST", "/visuals/delete", json.dumps({"id": v["id"]}).encode(), bob)[0], 404)
        self.assertEqual(len(self.listed(alice)), 1)

    def test_delete_removes_the_files(self):
        s = self.session()
        v = self.upload(s, self.gif)[1]["visual"]
        self.assertEqual(self.call("POST", "/visuals/delete", json.dumps({"id": v["id"]}).encode(), s)[0], 200)
        self.assertEqual(self.listed(s), [])
        self.assertEqual(self.call("GET", f"/visuals/{v['id']}.mp4", session=s)[0], 404)
        self.assertEqual([p.name for p in (self.state / "visuals").iterdir() if p.suffix != ".json"], [])

    def test_needs_a_session_and_survives_a_restart(self):
        self.assertEqual(self.call("GET", "/visuals")[0], 401)
        self.assertEqual(self.upload(None, self.gif)[0], 401)
        s = self.session()
        v = self.upload(s, self.gif)[1]["visual"]
        self.assertEqual(self.call("GET", f"/visuals/{v['id']}.mp4?session=wrong")[0], 401)
        # The session in the URL is only for the files, not the list.
        self.assertEqual(self.call("GET", f"/visuals?session={s}")[0], 401)
        again = visuals_mod.Visuals(self.state / "visuals")
        self.assertEqual([x["id"] for x in again.list("alice")], [v["id"]])
        self.assertIsNotNone(again.file("alice", v["id"], "mp4"))
        self.assertIsNone(again.file("alice", "../visuals", "json"))


if __name__ == "__main__":
    unittest.main()
