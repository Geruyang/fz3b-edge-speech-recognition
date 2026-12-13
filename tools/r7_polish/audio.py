"""R7 PCM boundaries and per-reply checks, shared by recording and WAV import."""
import audioop
import re

from host.edge_speech.sanm_r7 import R7Connection, MAX_PCM_BYTES

FRAME = 640  # 20 ms, mono PCM16 at 16 kHz
SHORT = re.compile(r"(?:yeah|okay|ok|the|i|oh|一夜|嗯[一1]{0,2}|呃)[.!?。！？,，]*", re.I)
SINGLE_WORD = re.compile(r"[A-Za-z]{1,12}[.!?。！？,，]*")


def levels(pcm):
    return [audioop.rms(pcm[i:i+FRAME], 2) for i in range(0, len(pcm), FRAME)]


def clean_reply(text, pcm):
    if not text or not any(c.isalnum() for c in text):
        return ""
    fragment = SHORT.fullmatch(text.strip())
    if fragment or SINGLE_WORD.fullmatch(text.strip()):
        energy = levels(pcm)
        if not energy:
            return ""
        # A high 20 ms click alone cannot establish speech. Look for at
        # least 60 ms of activity within a local 100 ms window.
        def sustained(threshold):
            return any(sum(x >= threshold for x in energy[i:i+5]) >= 3
                       for i in range(len(energy)-2))

        if fragment:
            if not sustained(160):
                return ""
            width = min(10, len(energy))
            if (max(energy) < 360 and
                    max(sum(energy[i:i+width]) for i in range(len(energy)-width+1)) < 210*width):
                return ""
        elif (len(energy) >= 30 and sum(x < 16 for x in energy) >= .9 * len(energy)
              and not sustained(80)):
            # Unknown English words require stronger evidence of silence.
            return ""
    return text


def pause_cut(pcm):
    """Prefer a pause before the tensor limit, keeping 200 ms of onset context."""
    energy = levels(pcm)
    longest = 15
    cut = MAX_PCM_BYTES
    silence = 0
    for i, value in enumerate(energy):
        if value <= 100:
            silence += 1
            continue
        if 210 <= i <= len(energy)-10 and silence > longest:
            cut = (i-10)*FRAME
            longest = silence
        silence = 0
    # Already in a pause at the cap. Keep the adjacent sentences together
    # and leave a short pre-roll for the next packet.
    return MAX_PCM_BYTES - 15*FRAME if max(energy[-25:]) < 180 else cut


def speech_requests(segments):
    for segment in segments:
        pending = bytearray()
        for block in segment:
            if len(block) % 2:
                raise ValueError("PCM 样本不完整")
            pending.extend(block)
            while len(pending) >= MAX_PCM_BYTES:
                cut = pause_cut(pending[:MAX_PCM_BYTES])
                yield bytes(pending[:cut])
                del pending[:cut]
        if pending:
            yield bytes(pending)


class SpeechConnection(R7Connection):
    def run(self, host, username, password, pin, engine, segments, partial=None, ready=None):
        # The transport reads one bounded request and delivers its cumulative
        # transcript synchronously before advancing to the next request.
        current = b""
        accepted = []
        offset = 0

        def requests():
            nonlocal current
            for current in speech_requests(segments):
                yield (current,)

        def receive(cumulative):
            nonlocal offset
            text = clean_reply(cumulative[offset:], current)
            offset = len(cumulative) + 1
            if text:
                accepted.append(text)
                if partial:
                    partial("\n".join(accepted))

        _, samples = super().run(host, username, password, pin, engine, requests(), receive, ready)
        return "\n".join(accepted), samples
