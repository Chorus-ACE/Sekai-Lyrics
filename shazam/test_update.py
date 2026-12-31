import tempfile
import unittest
from pathlib import Path
from unittest.mock import AsyncMock, patch

import update

TRACK = {"key": "456", "title": "Title", "subtitle": "Artist", "artists": [{"adamid": "999"}],
         "hub": {"actions": [{"type": "applemusicplay", "id": "123"}]}}


class Tests(unittest.IsolatedAsyncioTestCase):
    def test_ids(self):
        self.assertEqual(update.track_fields(TRACK)["appleMusicID"], 123)
        self.assertIsNone(update.track_fields(dict(TRACK, hub={}))["appleMusicID"])
        self.assertIsNone(update.recognized({"matches": []}))
        with self.assertRaises(ValueError):
            update.recognized({"error": "offline"})
        with self.assertRaises(ValueError):
            update.track_fields(dict(TRACK, key="https://example.com"))

    @patch("update.asyncio.sleep", new_callable=AsyncMock)
    @patch("update.vocals", return_value={(3, 5): "0003_01", (3, 6): "0003_02"})
    async def test_incremental(self, _vocals, _sleep):
        with tempfile.TemporaryDirectory() as tmp:
            library = Path(tmp)
            folder = library / "jp/3"
            folder.mkdir(parents=True)
            (folder / "5.wav").write_bytes(b"fixture")
            client = AsyncMock()
            client.recognize.return_value = {"matches": [{}], "track": TRACK}
            client.track_about.return_value = TRACK
            reviewed = [dict(region="jp", songID=3, vocalID=6, **update.track_fields(TRACK))]
            async def run(previous, refresh=False):
                return await update.update(client, library, previous, reviewed, 10, refresh)
            first, failed = await run({"version": 1, "matches": []})
            self.assertEqual(failed, 0)
            self.assertEqual([m["source"] for m in first["matches"]], ["recognition", "catalog"])
            self.assertEqual(await run(first), (first, 0))
            client.recognize.assert_awaited_once()
            client.recognize.return_value = {"matches": []}
            self.assertEqual(await run(first, True), (first, 0))
            client.recognize.side_effect = TimeoutError()
            self.assertEqual(await run(first, True), (first, 1))
            (folder / "5.mp3").write_bytes(b"fixture")
            with self.assertRaises(ValueError):
                update.library_files(library)
