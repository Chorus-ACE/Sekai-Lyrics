"""Check the recognition endpoint without providing music or publishing a fixture."""
import asyncio
import io
import random
import wave

from shazamio import Shazam
from update import recognized


async def check():
    data = io.BytesIO()
    with wave.open(data, "wb") as audio:
        audio.setparams((1, 2, 44100, 0, "NONE", ""))
        audio.writeframes(random.Random(77).randbytes(2 * 44100 * 12))
    async with Shazam(language="ja-JP", endpoint_country="JP") as client:
        answer = await asyncio.wait_for(client.recognize(data.getvalue()), 45)
        if recognized(answer) is not None:
            raise RuntimeError("Unexpected match for noise")
    print("Shazam accepted a test fingerprint and returned no match")


if __name__ == "__main__":
    asyncio.run(check())
