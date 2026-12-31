"""Cross-reference all regional vocal rows against release metadata. No audio is requested."""
import asyncio
from collections import Counter, defaultdict
import json
import re
import time
import unicodedata
from urllib.parse import urlencode
from urllib.request import urlopen

from update import REGIONS, ROOT, key_of, number

UNITS = {1569779644: "Leo/need", 1572829361: "MORE MORE JUMP!", 1574121417: "Vivid BAD SQUAD",
         1576287048: "ワンダーランズ×ショウタイム", 1578872800: "25時、ナイトコードで。"}
ALTERNATES = {1803081640, 1803086050, 1803088772, 1803091148, 1803096074, 1804832489}
ENSEMBLES = {1856463780, 6847523806}
EXCLUDE = re.compile(r"karaoke|instrumental|remix|ライ[ヴブ]音源|ライブ盤|\blive\b|オルゴール|カラオケ|歌ってみた|\bcover\b", re.I)


def norm(text):
    return "".join(unicodedata.normalize("NFKC", text).casefold().split())


def people(text):
    return frozenset(norm(x) for x in re.split(r",| & |、| × ", text) if x.strip())


def split_title(text):
    text = unicodedata.normalize("NFKC", text)
    feat = re.search(r"\s*\(feat\.\s*(.+?)\)$", text, flags=re.I)
    if feat:
        return norm(text[:feat.start()]), people(feat[1])
    return norm(text), frozenset()


def by_title(tracks):
    result = defaultdict(list)
    for track in tracks:
        title, featured = split_title(track["trackName"])
        if title and track.get("trackTimeMillis", 0) > 45000 and not EXCLUDE.search(track["collectionName"]):
            result[title].append((track, featured))
    return result


def choose(version, credits, names, releases):
    cast = frozenset(names.get((c["characterType"], c["characterId"])) for c in version["characters"])
    if not cast or None in cast or "" in cast:
        return None
    kind = version["musicVocalType"]
    candidates = {}
    for title, author in credits:
        for track, featured in releases.get(title, ()):
            artist = track["artistName"]
            album = track["collectionId"]
            if kind == "sekai":
                ok = ((track.get("artistId") in UNITS and norm(artist) == norm(UNITS[track["artistId"]])
                       and featured == cast)
                      or (album in ENSEMBLES and people(artist) | featured == cast))
            elif kind == "another_vocal":
                ok = album in ALTERNATES and people(artist) | featured == cast
            elif kind in ("original_song", "virtual_singer"):
                ok = author and ((norm(artist) == author and featured == cast)
                                 or (not featured and people(artist) == cast | {author}))
            else:
                continue
            if ok:
                candidates[track["trackId"]] = track
    # Reissues may share credits. Never pick between competing performers or different edits.
    if len({(norm(x["artistName"]), norm(x["trackName"])) for x in candidates.values()}) != 1:
        return None
    durations = [x["trackTimeMillis"] for x in candidates.values()]
    if max(durations) - min(durations) > 3500:
        return None
    return candidates[min(candidates)]


def master(read):
    versions = defaultdict(list)
    songs = defaultdict(set)
    names = {}
    for region in REGIONS:
        creators = {r["id"]: r["name"] for r in read(region, "musicArtists")}
        for row in read(region, "musics"):
            info = (row.get("infos") or [row])[0]
            artist = info.get("creator") or creators.get(row.get("creatorArtistId"), "")
            songs[row["id"]].add((norm(info["title"]), norm(artist)))
        for row in read(region, "musicVocals"):
            key = (number(row["musicId"]), number(row["id"]), row["assetbundleName"])
            versions[key].append((region, row))
        for row in read(region, "gameCharacters"):
            names.setdefault(("game_character", row["id"]), norm(row.get("firstName", "") + row["givenName"]))
        for row in read(region, "outsideCharacters"):
            names.setdefault(("outside_character", row["id"]), norm(row["name"]))
    return songs, versions, names


def scan(data, tracks):
    songs, versions, names = data
    releases = by_title(tracks)
    found = {}
    for key, rows in versions.items():
        # Avoid sharing a release when the same asset identifier has conflicting regional casts.
        casts = {frozenset((c["characterType"], c["characterId"]) for c in v["characters"]) for _, v in rows}
        if len(casts) != 1:
            continue
        track = choose(rows[0][1], songs[key[0]], names, releases)
        if track:
            found[key] = track
    counts = Counter(t["trackId"] for t in found.values())
    return {k: t for k, t in found.items() if counts[t["trackId"]] == 1}


def request(url):
    for attempt in range(3):
        try:
            with urlopen(url, timeout=40) as response:
                return json.load(response)
        except (OSError, ValueError):
            if attempt == 2:
                raise
            time.sleep(5 * (attempt + 1))


def upstream(region, table):
    repo = f"sekai-master-db{REGIONS[region]}-diff"
    return request(f"https://raw.githubusercontent.com/Sekai-World/{repo}/main/{table}.json")


def releases(data):
    # Limit Apple catalog calls and keep only metadata used for matching.
    tracks = {}
    def query(action, **options):
        url = "https://itunes.apple.com/" + action + "?" + urlencode(
            {"country": "jp", "entity": "song", "limit": 200, **options})
        for item in request(url)["results"]:
            if item.get("kind") == "song":
                tracks[item["trackId"]] = {k: item[k] for k in (
                    "trackId", "trackName", "artistName", "artistId", "collectionId",
                    "collectionName", "trackTimeMillis") if k in item}
        time.sleep(3.2)

    for ids in (UNITS, sorted(ALTERNATES), sorted(ENSEMBLES)):
        query("lookup", id=",".join(map(str, ids)))
    for term in [*UNITS.values(), "プロジェクトセカイ", "初音ミク", "鏡音リン", "鏡音レン", "巡音ルカ", "KAITO", "MEIKO"]:
        query("search", term=term)
    # Discover creator identifiers from exact names, then look up their releases in batches.
    artists = defaultdict(set)
    for track in tracks.values():
        if track.get("artistId"):
            artists[norm(track["artistName"])].add(track["artistId"])
    composers = {creator for credits in data[0].values() for _, creator in credits if creator}
    ids = sorted({next(iter(artists[name])) for name in composers if len(artists[name]) == 1})
    for i in range(0, len(ids), 5):
        query("lookup", id=",".join(map(str, ids[i:i+5])))
    return tracks.values()


async def shazam_ids(client, ids):
    # Shazam sometimes substitutes a different release ID in a batch response.
    # Only accept exact requested IDs and unambiguous Shazam keys.
    keys = {}
    for offset in range(0, len(ids), 25):
        batch = ids[offset:offset+25]
        answer = await asyncio.wait_for(client.track_keys_from_apple_ids(batch), 45)
        for i in batch:
            if str(i) in answer:
                keys[i] = number(answer[str(i)])
        await asyncio.sleep(1)
    counts = Counter(keys.values())
    return {i: k for i, k in keys.items() if counts[k] == 1}


def merge(previous, versions, found, keys):
    if previous["version"] != 1:
        raise ValueError("Unknown schema")
    results = {key_of(r): r for r in previous["matches"]}
    if len(results) != len(previous["matches"]):
        raise ValueError("Duplicate vocal match")
    for key, track in found.items():
        song, vocal, bundle = key
        region = versions[key][0][0]
        apple = number(track["trackId"])
        if apple not in keys:
            continue
        index = region, song, vocal
        existing = results.get(index)
        if existing and existing["source"] != "catalog-credits":
            continue
        results[index] = dict(region=region, songID=song, vocalID=vocal, assetBundleName=bundle,
                              shazamID=keys[apple], appleMusicID=apple, title=track["trackName"],
                              artist=track["artistName"], source="catalog-credits")
    return {"version": 1, "matches": [results[k] for k in sorted(results)]}


async def main():
    from shazamio import Shazam
    data = master(upstream)
    found = scan(data, releases(data))
    async with Shazam(language="ja-JP", endpoint_country="JP") as client:
        keys = await shazam_ids(client, sorted({t["trackId"] for t in found.values()}))
    target = ROOT / "matches.json"
    document = merge(json.loads(target.read_text()), data[1], found, keys)
    print(f"Scanned {len(data[0])} songs, {len(data[1])} versions, {len(found)} exact credits, {len(keys)} Shazam IDs")
    # An automatic scan produces a review file only. Audio recognition is separate.
    (ROOT / "candidates.json").write_text(json.dumps(document, ensure_ascii=False, indent=2) + "\n")


if __name__ == "__main__":
    asyncio.run(main())
