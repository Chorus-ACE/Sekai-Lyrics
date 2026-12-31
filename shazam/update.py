"""Publish version-specific metadata only. Audio inputs stay in an authorized library."""
import argparse
import asyncio
import hashlib
import json
import re
import time
from pathlib import Path
from types import SimpleNamespace
from urllib.request import urlopen

ROOT = Path(__file__).resolve().parent
REGIONS = {"jp": "", "en": "-en", "tw": "-tc", "cn": "-cn", "kr": "-kr"}
FORMATS = {".mp3", ".wav", ".flac", ".ogg", ".m4a", ".signature"}


def number(value):
    if not re.fullmatch(r"[1-9][0-9]{0,17}", str(value)):
        raise ValueError("Invalid identifier")
    return int(value)


def track_fields(track):
    # hub actions contain the song ID. artists[].adamid identifies an artist.
    apple = next((number(action["id"]) for action in track.get("hub", {}).get("actions", [])
                  if action.get("type") == "applemusicplay" and action.get("id")), None)
    if not track.get("title") or not track.get("subtitle"):
        raise ValueError("Incomplete track")
    return dict(shazamID=number(track["key"]), appleMusicID=apple,
                title=track["title"], artist=track["subtitle"])


def recognized(response):
    if response.get("matches") == []:
        return None
    if not response.get("matches"):
        raise ValueError("Invalid recognition response")
    return track_fields(response["track"])


def vocals(region):
    repo = f"sekai-master-db{REGIONS[region]}-diff"
    url = f"https://raw.githubusercontent.com/Sekai-World/{repo}/main/musicVocals.json"
    with urlopen(url, timeout=30) as response:
        rows = json.load(response)
    return {(number(v["musicId"]), number(v["id"])): v["assetbundleName"] for v in rows}


def library_files(library):
    if not library:
        return {}
    found = {}
    for path in sorted(library.glob("*/*/*")):
        if path.suffix.lower() not in FORMATS:
            continue
        if not path.is_file() or not path.resolve().is_relative_to(library.resolve()):
            raise ValueError("Invalid library path")
        region, song, _ = path.relative_to(library).parts
        key = region, number(song), number(path.stem)
        if region not in REGIONS or key in found:
            raise ValueError("Unknown region or duplicate recording")
        found[key] = path
    if not found:
        raise ValueError("Configured library contains no recordings")
    return found


async def identify(client, path):
    if path.suffix.lower() == ".signature":
        data = json.loads(path.read_text())
        if not re.fullmatch(r"data:audio/vnd.shazam.sig;base64,[A-Za-z0-9+/=]{1,131072}", data["uri"]):
            raise ValueError("Invalid signature")
        signature = SimpleNamespace(signature=SimpleNamespace(uri=data["uri"], samples=number(data["samples"])),
                                    timezone="Asia/Tokyo", timestamp=int(time.time() * 1000))
        response = await client.send_recognize_request_v2(signature)
    else:
        response = await client.recognize(path)
    return recognized(response)


def key_of(row):
    return row["region"], number(row["songID"]), number(row["vocalID"])


async def update(client, library, previous, reviewed, limit, refresh):
    files = library_files(library)
    if previous["version"] != 1:
        raise ValueError("Unknown index schema")
    results = {key_of(row): row for row in previous["matches"]}
    if len(results) != len(previous["matches"]):
        raise ValueError("Duplicate match")
    catalog = {key_of(row): row for row in reviewed}
    tables = {region: vocals(region) for region in sorted({k[0] for k in files.keys() | catalog.keys()})}
    failures = attempts = 0
    # Rotate batches so earlier unresolved songs cannot starve later vocal IDs.
    queue = sorted(files)
    if queue:
        offset = (int(time.time() // 86400) * limit) % len(queue)
        queue = queue[offset:] + queue[:offset]
    for key in queue + sorted(catalog.keys() - files.keys()):
        region, song, vocal = key
        bundle = tables[region][song, vocal]
        base = dict(region=region, songID=song, vocalID=vocal, assetBundleName=bundle)
        old = results.get(key, {})
        try:
            if key in files:
                path = files[key]
                with path.open("rb") as stream:
                    digest = hashlib.file_digest(stream, "sha256").hexdigest()
                if not refresh and old.get("fingerprint") == digest and old.get("assetBundleName") == bundle:
                    continue
                if attempts >= limit:
                    continue
                attempts += 1
                track = await asyncio.wait_for(identify(client, path), 45)
                if track:
                    results[key] = dict(base, **track, source="recognition", fingerprint=digest)
                # A transient miss never erases a previously confirmed result.
                await asyncio.sleep(1)
            elif old.get("source") != "recognition":
                entry = catalog[key]
                if (not refresh and old.get("assetBundleName") == bundle
                        and all(old.get(k) == v for k, v in entry.items())):
                    continue
                track = track_fields(await asyncio.wait_for(client.track_about(number(entry["shazamID"])), 30))
                if any(track[k] != entry[k] for k in track):
                    raise ValueError("Reviewed metadata changed")
                results[key] = dict(base, **track, source="catalog")
                await asyncio.sleep(1)
        except Exception as error:
            failures += 1
            print(f"{region}/{song}/{vocal}: {type(error).__name__}")
    print(f"Recognition attempts: {attempts}, published matches: {len(results)}, failures: {failures}")
    return {"version": 1, "matches": [results[k] for k in sorted(results)]}, failures


async def main():
    from shazamio import Shazam
    parser = argparse.ArgumentParser()
    parser.add_argument("--library", type=Path)
    parser.add_argument("--refresh", action="store_true")
    parser.add_argument("--limit", type=int, default=150)
    args = parser.parse_args()
    output = ROOT / "matches.json"
    previous = json.loads(output.read_text()) if output.exists() else {"version": 1, "matches": []}
    reviewed = json.loads((ROOT / "reviewed.json").read_text())
    async with Shazam(language="ja-JP", endpoint_country="JP") as client:
        result, failures = await update(client, args.library, previous, reviewed, args.limit, args.refresh)
    if failures:
        raise SystemExit("Keeping last published index because a request failed")
    output.write_text(json.dumps(result, ensure_ascii=False, indent=2) + "\n")


if __name__ == "__main__":
    asyncio.run(main())
