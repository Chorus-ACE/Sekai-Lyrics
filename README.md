# Sekai Lyrics

Song-ID-addressed lyrics for SekaiKit and GreatSekai. This mirrors the **published JSON** used by [Moesekai](https://pjsk.moe/zh-cn/lyrics/788/), from `https://translation.exmeaning.com/files/translation/lyrics`. It does not crawl website pages. Requests are sequential, rate limited, and retried with backoff.

## Contents

- `lyrics/music_<Song.id>.json`: the complete upstream document, with all fields preserved, including Japanese text, available Chinese/English translations, stanza breaks, performer segments, ruby readings, full/game renditions, translation editions, credits, component provenance, source revision links, and license links. JSON whitespace is normalized; lyric text is unchanged.
- `index.json`: the union of the five regional master-data song catalogs, upstream lyrics index, and previously known song IDs. `regionalTitles` uses SekaiLocale region codes (`jp`, `en`, `tw`, `cn`, `kr`). Translation languages describe text, not game regions. `sourceState` and `hasLyrics` distinguish unavailable/instrumental songs from downloadable lyrics. `revision` describes the locally mirrored document.
- `state.json`: last successfully completed full-refresh UTC calendar month.

An absent translation is **not** generated or relabeled. Older schemas contain inline `zh-CN` / `en-US` translations. Upstream v4 translation editions currently contain Chinese only, as documented by the site's public client. Segments are the source's performer/text spans, not inferred linguistic tokenization.

## Update

Requires Python 3.10+, with no third-party dependencies:

```sh
python3 -m unittest discover -s tests -v
python3 scripts/update_lyrics.py                 # daily missing; full if this month has not succeeded
python3 scripts/update_lyrics.py --mode full    # refresh every available song
python3 scripts/update_lyrics.py --mode missing
python3 scripts/update_lyrics.py --song-id 788  # fetch by Song ID; does not mark full month complete
```

The workflow runs daily at 03:23 UTC (13:23 Brisbane). Each run reads all five regional `musics.json` catalogs and the public lyrics index. Missing records and game-only records are revisited daily; complete records are fetched monthly. Songs not yet published in the lyrics index are checked again on the next daily index read. A failed full refresh is retried on the following run, and the workflow publishes only after the entire run succeeds. Individual failed downloads never overwrite previous good documents. Unsupported schemas, wrong song IDs, inconsistent revisions, invalid segmentation, missing attribution, and misaligned translations fail validation. No-change runs create no commit.

Before writing any lyric document, the updater checks the license name **and** canonical HTTPS URL against this allowlist:

| License | Accepted URL |
| --- | --- |
| CC BY-SA 3.0 | `https://creativecommons.org/licenses/by-sa/3.0/` |
| CC BY-SA 4.0 | `https://creativecommons.org/licenses/by-sa/4.0/` |
| CC BY-NC-SA 3.0 | `https://creativecommons.org/licenses/by-nc-sa/3.0/` |

Every rendition must have a nonempty structured attribution list, and every component's license must match an allowed name/URL pair. Additional nested license records are checked too. An unapproved, missing, or mismatched license causes the **entire song document** to be skipped. Legacy free-text attribution alone cannot establish an allowed license. Approved existing revisions are retained when a new revision is skipped. Policy skips are logged and recorded separately under `skipped` in the Actions update-report artifact; they do not fail the run or prevent other songs from updating. New skipped songs remain missing and are checked again daily.

The upstream index contains no license metadata, so the updater must read the detail JSON to verify its licenses. Rejected detail documents are not written to the repository. This check applies to the supplied source metadata and does not infer licenses for text without its own explicit license record.

GitHub's scheduled runs may be delayed. Scheduled workflows in inactive public repositories may be disabled by GitHub after 60 days; [GitHub's schedule documentation](https://docs.github.com/en/actions/reference/workflows-and-actions/events-that-trigger-workflows#schedule) describes these platform limits. `workflow_dispatch` can run any mode manually. No external token is needed: publishing uses this repository's scoped `GITHUB_TOKEN`.

## Attribution and licensing

Data is **not relicensed under the code license**. Every mirrored document retains its original attribution and component-specific `licenseName`, `licenseUrl`, `revisionUrl`, and translator/proofreader credits. Sources can have different terms, including CC BY-SA 3.0, CC BY-SA 4.0, and CC BY-NC-SA 3.0. Consult each component's metadata; do not assume one repository-wide data license. Mirroring and JSON formatting are the only changes made here. Rights in the underlying musical works remain with their respective owners.

The updater is independently implemented from the published data contract. Its code and tests are licensed under [MIT](LICENSE).

## Shazam and Apple Music

[Update Shazam matches](https://github.com/Chorus-ACE/Sekai-Lyrics/actions/workflows/update-shazam.yml) runs daily at 05:37 UTC. [The published index](shazam/matches.json) contains catalog matches, acoustic matches and completed acoustic no-match records. Each entry carries the regional song ID, vocal ID, asset bundle, Shazam track ID, artist, title and optional Apple Music ID and artwork URL. A file digest detects changes and is never used to identify the music.

Each run checks the regional song ID, vocal ID and asset bundle against current master data. The 599 previously reviewed Apple Music editions from commit `7e3f02f` are stored in [reviewed-releases.json](shazam/reviewed-releases.json) without Shazam IDs. New Japanese unit releases require a unique title and full cast match in the Apple Music catalog. Shazam resolves Apple IDs in batches of 25. Missing IDs get a separate lookup with an additional artist and full title check. Substituted IDs and ambiguous mappings are ignored. A zero-result lookup fails. The workflow checks the published file against the remote main branch after pushing.

Sources `catalog` and `catalog-credits` describe release metadata. Only `recognition` indicates a fingerprint match. Catalog checks never replace acoustic results or prevent a later fingerprint attempt. Previously saved rows remain available if a release is temporarily absent from the catalog.

The GitHub-hosted macOS runner builds with `SHAZAM_LIBRARY_ONLY=true`. Each run compares Japanese vocal metadata with the last successful Actions cache and lists new or changed versions in the job summary. A missing cache starts a new baseline. No recordings are fetched by the hosted matcher. Other regions are preserved in the index.

Set the Actions variable `SHAZAM_LIBRARY` to a private library repository (owner/repo) and `SHAZAM_LIBRARY_TOKEN` to a read-only secret for that repository. Supported layouts include:

- `jp/<songID>/<vocalID>.signature` for Japan. The JSON contains `uri` and `samples` (duration in milliseconds). The Swift export command produces this layout.
- `jp/<songID>/<vocalID>.wav` or the equivalent local SekaiKit asset tree, e.g. `sekai-jp-assets/music/long/0003_01/0003_01.mp3`. The runner generates the acoustic fingerprint locally. WAV, MP3, M4A, OGG and FLAC are supported.

Use only authorized inputs. The workflow sends fingerprints to Shazam and commits only the match index. Without a private library the workflow still runs catalog matching, inventory and the synthetic service check. FFmpeg is installed only for audio files. A configured library with no usable Japanese inputs fails the run. The summary counts recognition attempts and hits for the current run separately from the cumulative index. Every run verifies the service with synthetic noise. Select refresh to scan all inputs. The first run processes every available recording. Later runs process all new or changed inputs without a count limit. The Actions job commits and pushes only `shazam/matches.json` every 100 completed recognitions and at the end if changed. Failed pushes stop the run after three attempts. A normal rerun resumes from the last successful push. Local runs only write the index. A completed no-match response is stored in `unmatched` and skipped on later runs. Unavailable files and failed requests remain eligible for retry. The workflow publishes completed results even if another request fails. A manual refresh rechecks every recording.

The matcher requires macOS 15+, Swift 6.2+ and FFmpeg on PATH for audio decoding. Check out SekaiKit beside Sekai-Lyrics or set `SEKAIKIT_PATH` to its absolute path. Swift uses FFmpeg for decoding and ShazamKit for fingerprinting. URLSession sends the signature to the same discovery endpoint as the previous updater. Its wire format is undocumented. If the service or signature format changes, check the manual smoke test before publishing.

```sh
swift test --package-path shazam
swift build --package-path shazam -c release
shazam/.build/release/Matcher --catalog shazam/reviewed-releases.json shazam/matches.json
shazam/.build/release/Matcher --check-service
shazam/.build/release/Matcher --export /path/to/library /path/to/signatures
shazam/.build/release/Matcher private-input shazam/matches.json
```

Append `--refresh` to the last command for a full scan. Export reads Japanese vocal metadata but sends no fingerprints. For offline export, replace the library argument with the JSON file generated by SekaiKit's `sekai-vocal-index`.
