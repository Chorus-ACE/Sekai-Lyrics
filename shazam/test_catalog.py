import unittest
from unittest.mock import AsyncMock, patch

import catalog


class CatalogTests(unittest.IsolatedAsyncioTestCase):
    def setUp(self):
        self.track = dict(trackId=11, trackName="Title (feat. A & B)", artistName="Leo/need",
                          artistId=1569779644, collectionId=20, collectionName="Album", trackTimeMillis=160000)
        self.version = dict(musicVocalType="sekai", characters=[
            dict(characterType="game_character", characterId=i) for i in [1, 2]])
        self.data = ({1: {("title", "producer")}}, {(1, 9, "asset"): [("jp", self.version)]},
                     {("game_character", 1): "a", ("game_character", 2): "b"})

    def test_cast_and_edition(self):
        self.assertEqual(list(catalog.scan(self.data, [self.track])), [(1, 9, "asset")])
        for change in (dict(trackName="Title (feat. A)"), dict(artistId=4), dict(collectionName="Remix"),
                       dict(trackName="Title (Live) (feat. A & B)")):
            self.assertFalse(catalog.scan(self.data, [dict(self.track, **change)]))
        alternate = dict(self.track, trackId=12, trackTimeMillis=180000)
        self.assertFalse(catalog.scan(self.data, [self.track, alternate]))
        self.data[1][1, 9, "asset"].append(("en", dict(self.version, characters=[])))
        self.assertFalse(catalog.scan(self.data, [self.track]))

    def test_keep_fingerprint(self):
        row = dict(region="jp", songID=1, vocalID=9, source="recognition")
        previous = dict(version=1, matches=[row])
        self.assertEqual(catalog.merge(previous, self.data[1], {(1, 9, "asset"): self.track}, {11: 22}), previous)

    @patch("catalog.asyncio.sleep", new_callable=AsyncMock)
    async def test_substitutions_and_shared_keys(self, _sleep):
        client = AsyncMock()
        client.track_keys_from_apple_ids.return_value = {"11": "200", "12": "200", "13": "300", "99": "400"}
        self.assertEqual(await catalog.shazam_ids(client, [11, 12, 13, 14]), {13: 300})
