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

[Update Shazam matches](https://github.com/Chorus-ACE/Sekai-Lyrics/actions/workflows/update-shazam.yml) runs daily at 05:37 UTC and on manual dispatch. [The published index](shazam/matches.json) uses regional song IDs, vocal IDs and bundle names. A recording can have a Shazam ID without an Apple Music ID. The app links directly to the Japanese Apple Music storefront when available. The index distinguishes three sources.

- `recognition` comes from a Shazam audio fingerprint. The updater skips unchanged successes and rotates through up to 150 new or unresolved inputs daily. A miss keeps the previous match.
- `catalog-credits` records a reviewed metadata match between regional game records and Apple Music, with the exact release ID returned by Shazam's batch lookup. This does not verify the audio. The manual `catalog` option compares all five regional vocal tables against a subset of the Japanese storefront. It saves candidates for review separately from the published index. Candidate selection checks titles, lineup and edition, excluding conflicting casts, ambiguous edits and substituted IDs. The release pool may change between runs. Missing links do not imply the recording is unavailable.
- `catalog` comes from reviewed track IDs in `shazam/reviewed.json`. Shazam must return the same title, artist and Apple Music song ID. Manual dispatch with refresh revalidates these entries. A catalog lookup does not establish an audio match.

Configure the optional private GitHub library with the Actions variable `SHAZAM_LIBRARY` (owner/repo) and the read-only secret `SHAZAM_LIBRARY_TOKEN`. The library layout is `<region>/<songID>/<vocalID>.signature` for jp, en, tw, cn or kr. Each signature is a JSON object with the ShazamIO signature's `uri` and `samples` fields. A user-provided WAV, MP3, M4A, OGG or FLAC file with the same stem also works. Use only authorized inputs. Never put audio, signatures or credentials in this public repo.

With Python 3.12 and `shazamio==0.9.0`, run `python -m unittest discover -s shazam -v` and `python shazam/update.py --library /path/to/library`. Omit the library for reviewed metadata only. Manual Actions runs also check the live recognition endpoint with random noise. The workflow commits only the JSON index and preserves the previous publication on failure.
