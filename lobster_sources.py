"""Lobster catalog and playback adapters. Only curl and the Python standard library are used."""

import concurrent.futures
import datetime
import hashlib
import html
import json
import re
import subprocess
import sys
import webbrowser
from pathlib import Path
from urllib.parse import quote, urlencode, urljoin, urlsplit


ARCHIVE = "https://archive.org"
CINEMETA = "https://v3-cinemeta.strem.io"
VIDSRC = "https://vidsrc.sh"
CINERUV = "https://api.cineruv.website"
MOVIES = "(collection:feature_films OR collection:short_films OR collection:animationandcartoons)"
TELEVISION = "(collection:classic_tv AND NOT collection:classic_tv_commercials)"
VIDEO_EXTENSIONS = {".mp4", ".m4v", ".webm", ".mkv", ".avi", ".mpg", ".mpeg", ".ogv", ".mov", ".m2ts"}
LANGUAGES = {
    "en": "english", "eng": "english", "es": "spanish", "spa": "spanish",
    "fr": "french", "fra": "french", "de": "german", "deu": "german",
    "it": "italian", "pt": "portuguese", "ja": "japanese", "ar": "arabic",
    "fre": "french", "ger": "german", "ita": "italian", "por": "portuguese",
    "pob": "brazilian portuguese", "jpn": "japanese", "ara": "arabic", "hin": "hindi",
    "kor": "korean", "chi": "chinese", "zho": "chinese", "rus": "russian", "ukr": "ukrainian",
    "pol": "polish", "dut": "dutch", "nld": "dutch", "tur": "turkish", "heb": "hebrew",
    "swe": "swedish", "nor": "norwegian", "dan": "danish", "fin": "finnish", "ell": "greek",
    "ind": "indonesian", "vie": "vietnamese", "tha": "thai", "tam": "tamil", "tel": "telugu",
    "ben": "bengali", "rum": "romanian", "hun": "hungarian", "cze": "czech", "gre": "greek",
}


def clean(value):
    return " ".join(html.unescape(str(value or "")).split())


def already_released(date):
    value = str(date or "")[:10]
    today = datetime.datetime.now(datetime.timezone.utc).date().isoformat()
    return not re.fullmatch(r"\d{4}-\d{2}-\d{2}", value) or value <= today


def web_url(value):
    if isinstance(value, str) and not re.search(r"[\x00-\x20\x7f]", value):
        parts = urlsplit(value)
        if parts.scheme in ("http", "https") and parts.hostname:
            return value
    return ""


def fetch(url, options=()):
    command = ["curl", "-q", "--fail", "--silent", "--location", "--globoff",
               "--proto", "=https,http", "--proto-redir", "=https,http",
               "--connect-timeout", "5", "--max-time", "16", "--max-filesize", "33554432", *options, "--", url]
    response = subprocess.run(command, stdout=subprocess.PIPE)
    if response.returncode:
        raise ValueError(f"{urlsplit(url).hostname} request failed (curl {response.returncode})")
    return response.stdout.decode("utf-8-sig")


def cached_json(url, directory):
    # Metadata is reused as the user moves through seasons/episodes within this run.
    path = Path(directory, hashlib.sha256(url.encode()).hexdigest() + ".json")
    if path.exists():
        return json.loads(path.read_text(encoding="utf-8"))
    body = fetch(url)
    data = json.loads(body)
    path.write_text(body, encoding="utf-8")
    return data


def archive_search(mode, query):
    collection = {"movie": MOVIES, "tv-show": TELEVISION}.get(mode, f"({MOVIES} OR {TELEVISION})")
    terms = ["mediatype:movies", collection, "NOT access-restricted-item:true",
             'format:("h.264" OR MPEG4 OR "512Kb MPEG4" OR "h.264 MPEG4" OR "WebM")']
    if query:
        # Lucene punctuation in a title must stay literal.
        words = re.findall(r"[^\W_]+", query, re.UNICODE)
        if not words:
            return []
        terms.append("title:(" + " AND ".join(f'"{w}"' for w in words) + ")")
    parameters = {"q": " AND ".join(terms), "fl[]": "identifier,title,year,date,collection",
                  "rows": "26", "output": "json",
                  "sort[]": "publicdate desc" if mode in ("movie", "tv-show") else "downloads desc"}
    docs = json.loads(fetch(ARCHIVE + "/advancedsearch.php?" + urlencode(parameters)))["response"]["docs"]
    rows = []
    for doc in docs:
        identifier = doc["identifier"]
        if not re.fullmatch(r"[A-Za-z0-9_][A-Za-z0-9._-]*", identifier):
            continue
        kind = "tv" if "classic_tv" in doc.get("collection", []) else "movie"
        year = str(doc.get("year") or doc.get("date") or "")[:4]
        title = clean(doc.get("title") or identifier)
        rows.append((f"{ARCHIVE}/services/img/{identifier}", "ia-" + identifier, kind,
                     f"{title} [{kind} · {year + ' · ' if year else ''}Archive]", identifier))
    return rows


def cinemeta_search(mode, kind, query, label):
    catalog = "year" if mode in ("movie", "tv-show") else "top"
    suffix = "/search=" + quote(query, safe="") if query else ""
    metas = json.loads(fetch(f"{CINEMETA}/catalog/{kind}/{catalog}{suffix}.json"))["metas"]
    metas = [m for m in metas if already_released(m.get("released"))]
    if mode in ("movie", "tv-show"):
        metas.sort(key=lambda m: str(m.get("released") or ""), reverse=True)
    kind = "tv" if kind == "series" else "movie"
    rows = []
    for meta in metas[:26]:
        identifier = meta.get("id", "")
        if re.fullmatch(r"tt[0-9]+", identifier):
            title = clean(meta.get("name"))
            year = clean(meta.get("releaseInfo"))
            rows.append((web_url(meta.get("poster")) or "-", identifier, kind,
                         f"{title} [{kind} · {year + ' · ' if year else ''}{label}]", identifier))
    return rows


def catalog(provider, mode, query):
    jobs = []
    with concurrent.futures.ThreadPoolExecutor(max_workers=3) as pool:
        if provider in ("archive", "auto"):
            jobs.append(pool.submit(archive_search, mode, query))
        if provider in ("cineruv", "vidsrc", "auto"):
            label = "VidSrc browser" if provider == "vidsrc" else "Cineruv"
            if mode != "tv-show":
                jobs.append(pool.submit(cinemeta_search, mode, "movie", query, label))
            if mode != "movie":
                jobs.append(pool.submit(cinemeta_search, mode, "series", query, label))
        if not jobs:
            raise ValueError(f"Unknown provider {provider!r}. Choose auto, cineruv, archive, vidsrc, Vidcloud or UpCloud.")
        groups = []
        failed = []
        for job in jobs:
            try:
                groups.append(job.result())
            except (ValueError, KeyError, TypeError) as exc:
                failed.append(str(exc))
    if not groups:
        raise ValueError("Catalog unavailable: " + ", ".join(failed))
    # Interleave services so the first screen includes both local-player and browser choices.
    rows = [group[i] for i in range(max(map(len, groups))) for group in groups if i < len(group)]
    if query:
        def match(row):
            name = row[3].rsplit(" [", 1)[0].casefold()
            return 0 if name == query.casefold() else 1 if name.startswith(query.casefold()) else 2
        rows.sort(key=match)
    return rows


def archive_files(data):
    files = {f["name"]: f for f in data.get("files", []) if f.get("name")}
    groups = {}
    for name, info in files.items():
        if Path(name).suffix.lower() not in VIDEO_EXTENSIONS or str(info.get("private", "")).lower() == "true":
            continue
        original = name
        visited = set()
        while original in files and original not in visited:
            visited.add(original)
            parent = files[original].get("original")
            if not parent:
                break
            original = parent
        groups.setdefault(original, []).append(info)
    return groups


def archive_episodes(data):
    entries = []
    for original, versions in archive_files(data).items():
        stem = Path(original).stem
        display = clean(stem.replace("_", " "))
        tag = re.search(r"(?:\b|_)(?:s(?:eason)?[ ._-]*(\d+)[ ._-]*e(?:p(?:isode)?)?[ ._-]*(\d+)|(\d+)x(\d+))", stem, re.I)
        if tag:
            season, episode = int(tag[1] or tag[3]), int(tag[2] or tag[4])
            # Different originals sometimes provide another encoding of the same episode.
            identity = f"s{season}e{episode}"
        else:
            season, episode = 0, 0
            identity = hashlib.sha256(original.encode()).hexdigest()[:20]
        entries.append((season, episode, display, identity, versions))
    entries.sort(key=lambda e: (e[0], e[1], e[2].casefold()))
    return entries


def available_episodes(media, cache):
    if media.startswith("ia-"):
        data = cached_json(f"{ARCHIVE}/metadata/{quote(media[3:], safe='')}", cache)
        seasons = {}
        for season, _, display, identity, _ in archive_episodes(data):
            seasons.setdefault(season, {})[identity] = display
        return seasons
    if not re.fullmatch(r"tt[0-9]+", media):
        raise ValueError("Unknown series identifier")
    data = cached_json(f"{CINEMETA}/meta/series/{media}.json", cache)
    seasons = {}
    for item in data["meta"].get("videos", []):
        season, episode = item.get("season"), item.get("episode", item.get("number"))
        if not already_released(item.get("released") or item.get("firstAired")):
            continue
        if isinstance(season, int) and isinstance(episode, int) and episode >= 0:
            seasons.setdefault(season, {})[str(episode)] = f"{episode}. {clean(item.get('name') or item.get('title') or 'Episode')}"
    return {s: dict(sorted(rows.items(), key=lambda pair: int(pair[0]))) for s, rows in seasons.items()}


def numeric(value):
    try:
        return float(value or 0)
    except (ValueError, TypeError):
        return 0


def archive_result(media, kind, episode, quality, cache):
    identifier = media[3:]
    data = cached_json(f"{ARCHIVE}/metadata/{quote(identifier, safe='')}", cache)
    files = []
    single_episode = True
    if kind == "tv":
        entries = archive_episodes(data)
        single_episode = len({entry[3] for entry in entries}) == 1
        for _, _, _, identity, versions in entries:
            if identity == episode:
                files.extend(versions)
    else:
        all_files = [f for versions in archive_files(data).values() for f in versions]
        # Prefer the feature over short bonus clips and sample files.
        length = max((numeric(f.get("length")) for f in all_files), default=0)
        files = [f for f in all_files if length == 0 or numeric(f.get("length")) >= length * 0.9]
    if not files:
        raise ValueError("No publicly playable video file for this Archive selection")
    desired = int(quality or 1080)

    def rank(f):
        height = int(numeric(f.get("height")))
        return (height > desired, abs(desired - height), Path(f["name"]).suffix.lower() != ".mp4",
                -numeric(f.get("size")))

    def file_url(name):
        return f"{ARCHIVE}/download/{quote(identifier, safe='')}/{quote(name)}"

    files.sort(key=rank)
    info = next((f for f in files[:4] if video_probe(file_url(f["name"]))), None)
    if info is None:
        raise ValueError("Archive listed this title but its video files are currently unavailable")
    tracks = []
    for track in data.get("files", []):
        name = track.get("name", "")
        if Path(name).suffix.lower() not in (".srt", ".vtt") or str(track.get("private", "")).lower() == "true":
            continue
        if kind == "tv" and not single_episode:
            stem = Path(info.get("original") or info["name"]).stem
            if not Path(name).stem.startswith(stem):
                continue
        # Archive sometimes has no language tag. Expose unlabelled tracks in the JSON.
        match = re.search(r"[._-]([a-z]{2,3})(?:\.asr)?\.(?:vtt|srt)$", name, re.I)
        label = clean(track.get("language") or (match[1] if match else "und"))
        tracks.append({"file": file_url(name), "label": LANGUAGES.get(label.lower(), label), "kind": "captions"})
    return {"provider": "Internet Archive", "sources": [{"file": file_url(info["name"]),
            "type": Path(info["name"]).suffix.lstrip("."), "height": int(numeric(info.get("height")))}],
            "tracks": tracks, "duration": numeric(info.get("length"))}


def browser_result(media, kind, season, episode):
    if not re.fullmatch(r"tt[0-9]+", media):
        raise ValueError("Unknown title identifier")
    route = f"movie/{media}"
    if kind == "tv":
        if not (season.isdecimal() and episode.isdecimal()):
            raise ValueError("Invalid episode selection")
        route = f"tv/{media}/{season}/{episode}"
    data = json.loads(fetch(f"{VIDSRC}/info/{route}.json"))
    if data.get("status_code") != 200 or data.get("imdb_id") != media:
        raise ValueError("VidSrc has no browser player for this title")
    if kind == "tv" and (str(data.get("season")), str(data.get("episode"))) != (season, episode):
        raise ValueError("VidSrc returned a different episode")
    # The actual embed is intended for an iframe and clears a top-level tab.
    # VidSrc's standalone wrapper embeds that same title in a normal browser tab.
    return {"provider": "VidSrc", "sources": [], "tracks": [], "embed_url": f"{VIDSRC}/embed/{route}",
            "browser_url": f"https://vidsrc.to/embed/{route}"}


def playlist_variants(url, lines):
    variants = []
    for i, line in enumerate(lines[:-1]):
        resolution = re.search(r"RESOLUTION=[0-9]+x([0-9]+)", line)
        if line.startswith("#EXT-X-STREAM-INF:") and resolution and not lines[i + 1].startswith("#"):
            target = web_url(urljoin(url, lines[i + 1].strip()))
            if target:
                variants.append((int(resolution[1]), target))
    return variants


def video_probe(url, encrypted=False):
    # Some CDNs ignore Range. Close the pipe after a small read instead of buffering a segment.
    with subprocess.Popen(["curl", "-qfsSL", "--proto", "=http,https", "--proto-redir", "=http,https",
                           "--connect-timeout", "3", "--max-time", "6", "--range", "0-1023", "--", url],
                          stdout=subprocess.PIPE, stderr=subprocess.DEVNULL) as process:
        try:
            head = process.stdout.read(1024)
        finally:
            process.kill()
    if len(head) < 16 or head.lstrip().startswith((b"<", b"{")):
        return False
    return (encrypted or head[:1] == b"G" or head[4:8] in (b"ftyp", b"moof", b"styp", b"sidx", b"mdat", b"moov")
            or head.startswith((b"ID3", b"\x1aE\xdf\xa3", b"RIFF", b"OggS", b"\0\0\1\xba", b"\0\0\1\xb3"))
            or (len(head) >= 198 and head[4] == head[196] == 0x47))  # Blu-ray M2TS


def verified_hls(url, target):
    if not web_url(url):
        return None
    first = fetch(url, ("--max-time", "6")).splitlines()
    if not first or first[0].strip() != "#EXTM3U":
        return None
    variants = playlist_variants(url, first)
    media_url, media = url, first
    if variants:
        _, media_url = min(variants, key=lambda v: (v[0] > target, abs(v[0] - target)))
        media = fetch(media_url, ("--max-time", "6")).splitlines()
    if not any(line.startswith("#EXTINF:") for line in media):
        return None
    segment = next((line for line in media if line and not line.startswith("#")), "")
    if not segment or not video_probe(urljoin(media_url, segment), any(
            line.startswith("#EXT-X-KEY:") and "METHOD=AES-128" in line for line in media)):
        return None
    # Preserve audio/subtitle rendition groups in a multitrack master.
    return url if any(line.startswith("#EXT-X-MEDIA:") for line in first) else media_url


def cineruv_result(media, kind, season, episode, quality, cache):
    catalog_kind = "series" if kind == "tv" else "movie"
    meta = cached_json(f"{CINEMETA}/meta/{catalog_kind}/{media}.json", cache)["meta"]
    tmdb = str(meta.get("moviedb_id") or "")
    if not tmdb.isdecimal():
        raise ValueError("Cinemeta does not list a TMDB ID for this title")
    params = {"tmdbId": tmdb, "type": kind}
    if kind == "tv":
        params.update(season=season, episode=episode)
    data = json.loads(fetch(CINERUV + "/api/stream?" + urlencode(params)))
    if not data.get("success") or clean(data.get("title")).casefold() != clean(meta["name"]).casefold():
        raise ValueError("Cineruv has no matching title")
    if kind == "movie" and str(meta.get("year") or "")[:4] != str(data.get("year") or "")[:4]:
        raise ValueError("Cineruv returned a different release")
    if kind == "tv" and (str(data.get("season")), str(data.get("episode"))) != (season, episode):
        raise ValueError("Cineruv returned a different episode")
    target = int(quality or 1080)
    candidates = []
    for source in data.get("primarySources", []):
        # Use the same server-provided, header-aware playlist URLs as the web player.
        url = web_url(source.get("url"))
        if url and source.get("type") == "hls" and url.startswith(CINERUV + "/api/proxy/"):
            height = re.search(r"\b(\d{3,4})p\b", str(source.get("quality") or ""))
            candidates.append((int(height[1]) if height else 0, url))
    candidates.sort(key=lambda c: (c[0] > target, abs(c[0] - target)))
    failures = []
    for height, url in candidates[:5]:
        try:
            selected = verified_hls(url, target)
            if selected:
                tracks = []
                for track in data.get("subtitles") or []:
                    sub = web_url(track.get("url") or track.get("file"))
                    if sub:
                        tracks.append({"file": sub, "label": clean(track.get("label") or track.get("language")), "kind": "captions"})
                return {"provider": "Cineruv", "sources": [{"file": selected, "type": "hls", "height": height}],
                        "tracks": tracks}
        except (OSError, ValueError) as exc:
            failures.append(str(exc))
    raise ValueError("Cineruv has no playable stream for this selection" + (f" ({failures[-1]})" if failures else ""))


def add_subtitles(result, media, kind, season, episode):
    video_id = media if kind == "movie" else f"{media}:{season}:{episode}"
    media_type = "movie" if kind == "movie" else "series"
    url = f"https://opensubtitles-v3.strem.io/subtitles/{media_type}/{video_id}.json"
    # Subtitle outages should not interrupt playback. Prefer captions from the
    # same provider, then keep the first matching release for each extra language.
    try:
        alternatives = json.loads(fetch(url, ("--max-time", "5"))).get("subtitles", [])
    except (ValueError, OSError):
        return
    existing = {t["label"].casefold() for t in result["tracks"]}
    for sub in alternatives:
        code = clean(sub.get("lang")).lower()
        label = LANGUAGES.get(code, code)
        link = web_url(sub.get("url"))
        if label and link and label not in existing:
            result["tracks"].append({"file": link, "label": label, "language": code, "kind": "captions",
                                     "release": clean(sub.get("movieReleaseName"))})
            existing.add(label)


def main(args):
    command, cache, *args = args
    if command == "catalog":
        rows = catalog(*args)
    elif command in ("seasons", "episodes"):
        media, season = args
        seasons = available_episodes(media, cache)
        if command == "seasons":
            rows = []
            for number in sorted(seasons, key=lambda n: (n == 0, n)):
                label = f"Season {number}" if number else ("Episodes" if media.startswith("ia-") else "Specials")
                rows.append((label, number))
        else:
            rows = [(title, episode) for episode, title in seasons.get(int(season), {}).items()]
    elif command == "resolve":
        media, kind, season, episode, quality, provider, native_only, no_subs = args
        if quality and not quality.isdecimal():
            raise ValueError("Quality must be a height in pixels (for example 720)")
        if media.startswith("ia-"):
            result = archive_result(media, kind, episode, quality, cache)
        elif provider == "vidsrc":
            result = browser_result(media, kind, season, episode)
        else:
            if not re.fullmatch(r"tt[0-9]+", media):
                raise ValueError("Invalid catalog identifier")
            try:
                result = cineruv_result(media, kind, season, episode, quality, cache)
            except (KeyError, ValueError, OSError, TypeError) as exc:
                if provider == "cineruv" or native_only == "true":
                    raise ValueError(str(exc)) from exc
                print(f"Lobster: {exc}. Checking the VidSrc browser player.", file=sys.stderr)
                result = browser_result(media, kind, season, episode)
            if result["sources"] and no_subs != "true":
                add_subtitles(result, media, kind, season, episode)
        print(json.dumps(result, ensure_ascii=False))
        return
    elif command == "playback":
        language, no_subs, quality = args
        data = json.load(sys.stdin)
        sources = data.get("sources", [])
        if isinstance(sources, dict):
            sources = [sources]
        links = [web_url(s.get("file")) for s in sources if isinstance(s, dict)]
        direct = next(filter(None, links), "")
        embed = web_url(data.get("browser_url")) or web_url(data.get("embed_url"))
        referer = web_url(data.get("referer") or data.get("referrer"))
        if not direct and not embed:
            raise ValueError("Provider returned no playable sources")
        if quality and direct and not data.get("provider") and urlsplit(direct).path.endswith(".m3u8"):
            master = fetch(direct, ("--referer", referer) if referer else ()).splitlines()
            variants = playlist_variants(direct, master)
            if variants and not any(line.startswith("#EXT-X-MEDIA:") for line in master):
                target = int(quality)
                direct = min(variants, key=lambda v: (v[0] > target, abs(v[0] - target)))[1]
        print(direct)
        print(embed)
        print(referer)
        if no_subs != "true":
            wanted = LANGUAGES.get(language.casefold(), language.casefold())
            for track in data.get("tracks", []):
                label = clean(track.get("label")).casefold()
                link = web_url(track.get("file"))
                if link and (wanted == LANGUAGES.get(label, label) or wanted in label):
                    print(link)
        return
    elif command == "open":
        if not webbrowser.open(args[0]):
            raise ValueError(f"Open this link in your browser: {args[0]}")
        return
    elif command == "legacy-link":
        link = web_url(json.load(sys.stdin).get("link"))
        if not link:
            raise ValueError("Legacy service returned no embed URL")
        print(link)
        return
    elif command == "legacy-request":
        print(json.dumps({"url": args[0], "mediaId": args[1]}))
        return
    elif command == "slug":
        print(quote("-".join(args[0].strip().split()), safe="-"))
        return
    else:
        raise ValueError("Unknown source command")
    if not rows:
        raise ValueError("No matches in this catalog" if command == "catalog" else "No episodes available")
    for row in rows:
        print("\t".join(str(field) for field in row))


if __name__ == "__main__":
    sys.stdout.reconfigure(encoding="utf-8", newline="\n")
    sys.stdin.reconfigure(encoding="utf-8")
    try:
        main(sys.argv[1:])
    except (KeyError, TypeError, ValueError, OSError) as error:
        sys.exit("Lobster: " + str(error))
