"""Regression tests for provider availability, file selection, and fallback."""

import io
import json
import sys
import unittest
from contextlib import redirect_stderr, redirect_stdout
from pathlib import Path
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import lobster_sources as src


class SourcesTest(unittest.TestCase):
    def test_archive_derivatives_share_an_episode(self):
        metadata = {"files": [
            {"name": "Show S01E02.mp4", "height": "1080"},
            {"name": "Show S01E02_512kb.mp4", "height": "360", "original": "Show S01E02.mp4"},
            {"name": "Show S01E02.en.srt", "language": "eng"},
            {"name": "Show S01E03.mp4", "height": "1080"},
            {"name": "Show S01E03.es.srt", "language": "spa"},
            {"name": "Private S01E04.mp4", "private": "true"},
        ]}
        with patch.object(src, "cached_json", return_value=metadata), patch.object(src, "video_probe", return_value=True):
            episodes = src.available_episodes("ia-series", ".")
            self.assertEqual(list(episodes[1]), ["s1e2", "s1e3"])
            result = src.archive_result("ia-series", "tv", "s1e2", "480", ".")
        self.assertTrue(result["sources"][0]["file"].endswith("Show%20S01E02_512kb.mp4"))
        self.assertEqual([t["label"] for t in result["tracks"]], ["english"])

    def test_hls_selects_working_rendition_and_keeps_separate_audio(self):
        master = ("#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=10,RESOLUTION=1920x1080\n1080.m3u8\n"
                  "#EXT-X-STREAM-INF:BANDWIDTH=5,RESOLUTION=1280x720\n720.m3u8")
        media = "#EXTM3U\n#EXTINF:5.1,\nclip.ts\n#EXT-X-ENDLIST"
        root = "https://example.org/hls/"
        for has_audio in (False, True):
            first = master + ('\n#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="audio",URI="en.m3u8"' if has_audio else "")
            with patch.object(src, "fetch", side_effect=[first, media]) as fetch, patch.object(src, "video_probe", return_value=True) as probe:
                selected = src.verified_hls(root + "main.m3u8", 720)
            self.assertEqual(selected, root + ("main.m3u8" if has_audio else "720.m3u8"))
            self.assertEqual(fetch.call_args.args[0], root + "720.m3u8")
            self.assertEqual(probe.call_args.args[0], root + "clip.ts")

    def test_bad_cdn_is_skipped_and_wrong_episodes_are_rejected(self):
        meta = {"meta": {"moviedb_id": 123, "name": "Test"}}
        data = {"title": "Test", "success": True, "season": 1, "episode": 2,
                "primarySources": [{"url": src.CINERUV + "/api/proxy/" + n, "quality": "720p", "type": "hls"}
                                   for n in ("first", "second")]}
        with patch.object(src, "cached_json", return_value=meta), patch.object(src, "fetch", return_value=json.dumps(data)):
            with patch.object(src, "verified_hls", side_effect=[None, "https://media.example/video.m3u8"]):
                result = src.cineruv_result("tt123", "tv", "1", "2", "", ".")
            self.assertEqual(result["sources"][0]["file"], "https://media.example/video.m3u8")
            with self.assertRaisesRegex(ValueError, "different episode"):
                src.cineruv_result("tt123", "tv", "1", "3", "", ".")

    def test_browser_fallback_is_distinct_from_downloadable_media(self):
        browser = {"provider": "VidSrc", "embed_url": "https://vidsrc.sh/embed/movie/tt123", "sources": [], "tracks": []}
        args = ["resolve", ".", "tt123", "movie", "", "", "", "auto"]
        with patch.object(src, "cineruv_result", side_effect=ValueError("No stream")), patch.object(src, "browser_result", return_value=browser) as fallback:
            with redirect_stdout(io.StringIO()) as output, redirect_stderr(io.StringIO()):
                src.main([*args, "false", "false"])
            self.assertEqual(json.loads(output.getvalue()), browser)
            with self.assertRaisesRegex(ValueError, "No stream"):
                src.main([*args, "true", "false"])
            fallback.assert_called_once()

    def test_subtitle_outage_keeps_streams(self):
        result = {"sources": [{"file": "https://example.org/test.mp4"}], "tracks": []}
        with patch.object(src, "fetch", side_effect=ValueError("Network unavailable")):
            src.add_subtitles(result, "tt123", "movie", "", "")
        self.assertEqual(result["tracks"], [])

    def test_cinemeta_specials_follow_numbered_seasons_and_future_episodes_are_hidden(self):
        data = {"meta": {"videos": [
            {"season": 0, "episode": 1, "name": "Bonus"}, {"season": 1, "episode": 1, "name": "Pilot"},
            {"season": 2, "episode": 1, "name": "Future", "released": "2999-01-01T00:00:00Z"},
        ]}}
        with patch.object(src, "cached_json", return_value=data), redirect_stdout(io.StringIO()) as output:
            src.main(["seasons", ".", "tt123", ""])
        self.assertEqual(output.getvalue().splitlines(), ["Season 1\t1", "Specials\t0"])


if __name__ == "__main__":
    unittest.main()
