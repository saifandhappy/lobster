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
from scripts.manifest import manifest


class SourcesTest(unittest.TestCase):
    def test_release_manifest_current(self):
        root = Path(__file__).resolve().parents[1]
        self.assertEqual((root / "release.sha256").read_bytes(), manifest(root),
                         "Refresh with python3 scripts/manifest.py")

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

    def test_clean_web_url_and_header_options_reject_unsafe_values(self):
        self.assertEqual(src.clean("  A &amp;  B\n C "), "A & B C")
        self.assertEqual(src.clean(None), "")
        self.assertEqual(src.web_url("https://example.org/path?x=1"), "https://example.org/path?x=1")
        for value in ("javascript:alert(1)", "https://example.org/a b", "https://example.org/\n", "http://[::1", None):
            self.assertEqual(src.web_url(value), "")
        self.assertEqual(src.header_options({"Referer": "https://ref.example/", "Origin": "https://ref.example"}),
                         ("-H", "Referer: https://ref.example/", "-H", "Origin: https://ref.example"))
        self.assertEqual(src.header_options({"X-Bad": "a\r\nb", "X-Num": 5, 3: "x", "X-Ok": "yes"}),
                         ("-H", "X-Ok: yes"))
        self.assertEqual(src.header_options(None), ())

    def test_playlist_variants_and_audio_rendition_selection(self):
        master = [
            "#EXTM3U",
            "#EXT-X-STREAM-INF:BANDWIDTH=10,RESOLUTION=1920x1080",
            "1080.m3u8",
            "#EXT-X-STREAM-INF:BANDWIDTH=5,RESOLUTION=1280x720",
            "https://other.example/720.m3u8",
            "#EXT-X-STREAM-INF:BANDWIDTH=1,RESOLUTION=640x360",
            "# comment",
            "#EXT-X-STREAM-INF:BANDWIDTH=1",
            "480.m3u8",
            "#EXT-X-STREAM-INF:RESOLUTION=640x360",
            "javascript:alert(1)",
        ]
        self.assertEqual(src.playlist_variants("https://cdn.example/video/master.m3u8", master), [
            (1080, "https://cdn.example/video/1080.m3u8"),
            (720, "https://other.example/720.m3u8"),
        ])
        audio = [
            "#EXTM3U",
            '#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="aac",NAME="Japanese",LANGUAGE="ja",DEFAULT=YES,URI="audio/ja.m3u8"',
            '#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="aac",NAME="English",LANGUAGE="en",DEFAULT=NO,URI="audio/en.m3u8"',
        ]
        url = "https://cdn.example/video/master.m3u8"
        self.assertEqual(src.audio_rendition(url, audio, "en"), ("https://cdn.example/video/audio/en.m3u8", True, True))
        self.assertEqual(src.audio_rendition(url, audio, "ja"), ("https://cdn.example/video/audio/ja.m3u8", True, True))
        self.assertEqual(src.audio_rendition(url, audio, "fr"), ("https://cdn.example/video/audio/ja.m3u8", True, True))
        self.assertEqual(src.audio_rendition(url, audio[:2], "en"), ("", True, False))
        self.assertEqual(src.audio_rendition(url, ["#EXTM3U"], "en"), ("", False, True))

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

    def test_bad_subtitle_data_is_optional(self):
        for value in [None, [], {"subtitles": None}, {"subtitles": [None, {"lang": "en", "url": "https://["}]}]:
            with self.subTest(value=value), patch.object(src, "fetch", return_value=json.dumps(value)):
                result = {"sources": [{"file": "https://example.org/video"}], "tracks": []}
                src.add_subtitles(result, "tt123", "movie", "", "")
                self.assertEqual(result["tracks"], [])

    def test_archive_subtitle_episode_boundary(self):
        data = {"files": [{"name": name} for name in
                          ("S01E1.mp4", "S01E10.mp4", "S01E1.en.srt", "S01E10.en.srt")]}
        with patch.object(src, "cached_json", return_value=data), patch.object(src, "video_probe", return_value=True):
            result = src.archive_result("ia-example", "tv", "s1e1", "720", ".")
            self.assertEqual(len(result["tracks"]), 1)
            self.assertTrue(result["tracks"][0]["file"].endswith("/S01E1.en.srt"))

    def test_episode_counts_without_a_list(self):
        with patch.object(src, "miruro_load", return_value={"media": {"episodeCounts": {"sub": 12, "dub": 5}}}):
            episodes = src.available_episodes("mr-test", ".")
            self.assertEqual({k: len(v) for k, v in episodes.items()}, {"sub": 12, "dub": 5})

    def test_provider_mismatch_before_network(self):
        with patch.object(src, "fetch") as fetch, self.assertRaisesRegex(ValueError, "incompatible"):
            src.main(["resolve", ".", "tt123", "tv", "1", "1", "", "archive", "false", "false"])
        fetch.assert_not_called()

    def test_cinemeta_specials_follow_numbered_seasons_and_future_episodes_are_hidden(self):
        data = {"meta": {"videos": [
            {"season": 0, "episode": 1, "name": "Bonus"}, {"season": 1, "episode": 1, "name": "Pilot"},
            {"season": 2, "episode": 1, "name": "Future", "released": "2999-01-01T00:00:00Z"},
        ]}}
        with patch.object(src, "cached_json", return_value=data), redirect_stdout(io.StringIO()) as output:
            src.main(["seasons", ".", "tt123", ""])
        self.assertEqual(output.getvalue().splitlines(), ["Season 1\t1", "Specials\t0"])

    def test_devalue_decoding_and_miruro_catalog(self):
        pool = [{"items": 1}, [2, 8], {"id": 3, "title": 4, "format": 5, "episode_counts": 6, "season_year": 7},
                "abc_123", {"english": 9, "romaji": 9}, "TV", {"sub": 10, "dub": 11}, 1998,
                {"id": 12, "title": 13, "format": 14, "episode_counts": 15, "season_year": 16},
                "Cowboy Bebop", 26, 26, "mov_456", {"english": 17}, "MOVIE", {"sub": 18, "dub": 18}, 2001,
                "Spirited Away", 1]
        decoded = src.decode_devalue(pool)
        rows = src.miruro_catalog_rows(decoded["items"])
        self.assertEqual(len(rows), 2)
        self.assertEqual(rows[0][1:4], ("mr-abc_123", "tv", "Cowboy Bebop [anime · 1998 · sub 26 / dub 26 · Miruro]"))
        self.assertEqual(rows[1][1:4], ("mr-mov_456", "movie", "Spirited Away [anime movie · 2001 · sub / dub · Miruro]"))

    def test_miruro_tracks_order_and_dub_episode_cap(self):
        payload = {
            "media": {"episodeCounts": {"sub": 3, "dub": 2}},
            "episodesData": {"episodes": [
                {"number": 1, "title": "First"},
                {"number": 2, "title": "Second"},
                {"number": 3, "title": "Third"},
            ]},
            "sourcesData": {"tracks": [{"track": "ssub", "providers": [{}]}, {"track": "dub", "providers": [{}]}]},
        }
        with patch.object(src, "miruro_load", return_value=payload):
            with redirect_stdout(io.StringIO()) as out_sub:
                src.main(["seasons", ".", "mr-show1", "sub"])
            self.assertEqual(out_sub.getvalue().splitlines(), ["Sub (3 episodes)\tsub", "Dub (2 episodes)\tdub"])
            with redirect_stdout(io.StringIO()) as out_dub:
                src.main(["seasons", ".", "mr-show1", "dub"])
            self.assertEqual(out_dub.getvalue().splitlines(), ["Dub (2 episodes)\tdub", "Sub (3 episodes)\tsub"])
            with redirect_stdout(io.StringIO()) as eps_dub:
                src.main(["episodes", ".", "mr-show1", "dub"])
            self.assertEqual(eps_dub.getvalue().splitlines(), ["1. First\t1", "2. Second\t2"])

    def test_miruro_resolve_sub_dub_and_missing_track(self):
        payload = {
            "sourcesData": {"tracks": [
                {"track": "ssub", "providers": [{"provider": "sun", "subtitles": [
                    {"language": "en", "label": "English (Forced)", "file": "https://cdn.example/forced.vtt", "default": False},
                    {"language": "en", "label": "English", "file": "https://cdn.example/full.vtt", "default": True},
                ], "servers": [{"server": "s1", "headers": {"Referer": "https://ref.example/", "Origin": "https://ref.example"},
                                "streams": [{"url": "https://cdn.example/sub.m3u8", "format": "hls"}]}]}]},
                {"track": "dub", "providers": [{"provider": "sun", "subtitles": [], "servers": [
                    {"server": "s2", "headers": {"Referer": "https://ref.example/"},
                     "streams": [{"url": "https://cdn.example/dub.m3u8", "format": "hls"}]}]}]},
            ]}
        }
        with patch.object(src, "miruro_load", return_value=payload), \
             patch.object(src, "verified_anime_hls", side_effect=lambda u, *_: (u, "", 1080)):
            sub_res = src.miruro_result("mr-show1", "tv", "sub", "1", "1080", ".")
            dub_res = src.miruro_result("mr-show1", "tv", "dub", "1", "1080", ".")
        self.assertEqual(sub_res["audio"], "sub")
        self.assertEqual(sub_res["sources"][0]["file"], "https://cdn.example/sub.m3u8")
        self.assertEqual(sub_res["tracks"][0]["file"], "https://cdn.example/full.vtt")
        self.assertEqual(dub_res["audio"], "dub")
        self.assertEqual(dub_res["sources"][0]["file"], "https://cdn.example/dub.m3u8")
        self.assertEqual(dub_res["origin"], "https://ref.example")

        sub_only = {"sourcesData": {"tracks": [{"track": "ssub", "providers": [{"provider": "sun", "servers": []}]}]}}
        with patch.object(src, "miruro_load", return_value=sub_only):
            with self.assertRaisesRegex(ValueError, r"no dub stream for episode 5 \(available: sub\)"):
                src.miruro_result("mr-show1", "tv", "dub", "5", "1080", ".")

    def test_miruro_multiaudio_hls_picks_requested_language(self):
        master = (
            "#EXTM3U\n"
            '#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="aac",NAME="Japanese",DEFAULT=YES,LANGUAGE="ja",URI="audio/ja/index.m3u8"\n'
            '#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="aac",NAME="English",DEFAULT=NO,LANGUAGE="en",URI="audio/en/index.m3u8"\n'
            "#EXT-X-STREAM-INF:BANDWIDTH=5000000,RESOLUTION=1920x1080\n1080.m3u8\n"
        )
        media = "#EXTM3U\n#EXTINF:4.0,\nseg0.ts\n#EXT-X-ENDLIST"
        root = "https://cdn.example/anime/"
        with patch.object(src, "fetch", side_effect=[master, media, media]), patch.object(src, "video_probe", return_value=True):
            video, audio, height = src.verified_anime_hls(root + "master.m3u8", 1080, {}, "en")
        self.assertEqual((video, audio, height), (root + "1080.m3u8", root + "audio/en/index.m3u8", 1080))
        ja_only = master.replace('LANGUAGE="en"', 'LANGUAGE="de"').replace('NAME="English"', 'NAME="German"')
        with patch.object(src, "fetch", return_value=ja_only):
            self.assertIsNone(src.verified_anime_hls(root + "master.m3u8", 1080, {}, "en"))

    def test_playback_outputs_origin_audio_file_and_language_code_match(self):
        payload = {
            "provider": "Miruro",
            "referer": "https://ref.example/",
            "origin": "https://ref.example",
            "audio_file": "https://cdn.example/audio/en.m3u8",
            "sources": [{"file": "https://cdn.example/video.m3u8"}],
            "tracks": [{"file": "https://cdn.example/es.vtt", "label": "Español", "language": "es"}],
        }
        with patch.object(sys, "stdin", io.StringIO(json.dumps(payload))), redirect_stdout(io.StringIO()) as out:
            src.main(["playback", ".", "spanish", "false", "1080"])
        self.assertEqual(out.getvalue().splitlines(), [
            "https://cdn.example/video.m3u8",
            "",
            "https://ref.example/",
            "https://ref.example",
            "https://cdn.example/audio/en.m3u8",
            "https://cdn.example/es.vtt",
        ])


if __name__ == "__main__":
    unittest.main()
