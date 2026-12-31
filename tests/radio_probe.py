"""Проверка с ПК. Требуются Python 3, curl и PyAV. Нет записи файлов и вывода подписанных URL."""
import json
import re
import subprocess
import sys
from io import BytesIO
from urllib.parse import urljoin, urlsplit

import av


def get(url):
    cmd = ["curl", "--proto", "=https", "--proto-redir", "=https", "-fsL",
           "--retry", "1", "--retry-all-errors", "--max-time", "6", "--max-filesize", "3000000", "--max-redirs", "5",
           "-w", r"\n%{url_effective}", url]
    response = subprocess.run(cmd, stdout=subprocess.PIPE, timeout=15)
    if response.returncode:
        raise ConnectionError(f"{urlsplit(url).hostname} curl={response.returncode}")
    data, final = response.stdout.rsplit(b"\n", 1)
    return data, final.decode()


def playlist(url):
    data, base = get(url)
    text = data.decode("utf-8-sig")
    if not text.startswith("#EXTM3U") or "#EXT-X-KEY" in text:
        raise ValueError("Ожидался открытый HLS")
    urls = [urljoin(base, s.strip()) for s in text.splitlines()
            if s.strip() and not s.startswith("#")]
    return text, urls


def probe(slug):
    if not re.fullmatch("[a-z0-9-]+", slug):
        raise ValueError("Укажите идентификатор со страницы станции")
    page = get("https://radio.yandex.ru/station/" + slug)[0].decode()
    title = re.search(r'"slug":"' + slug + r'","name":"([^"]+)"', page)[1]
    # Совпадение slug с radioId после замены разделителя — гипотеза.
    # Проверяем и название, и доступность, не запускаем произвольный результат.
    key = slug.replace("-", "_")
    api = "https://api.music.yandex.net/radio-stream/" + key
    station = json.loads(get(api)[0])["result"]
    if not (station["radioId"] == key and station["available"] and station["active"]
            and station["title"].casefold() == title.casefold()):
        raise ValueError("Не подтверждено совпадение станции")
    text, urls = playlist(station["streamUrl"])
    if "#EXT-X-STREAM-INF" in text:
        text, urls = playlist(urls[0])
    data, _ = get(urls[-1])
    with av.open(BytesIO(data)) as media:
        track = media.streams.audio[0]
        seconds = sum(frame.samples / frame.sample_rate for frame in media.decode(audio=0))
        if seconds <= 0:
            raise ValueError("Нет звука")
        print(title, key, "HLS", media.format.name, track.codec_context.name,
              track.rate, "Hz", round(seconds, 2), "s")


if __name__ == "__main__":
    failed = False
    for name in sys.argv[1:] or ["rusradio", "new-radio"]:
        try:
            probe(name)
        except Exception as error:
            failed = True
            print(name, "Проверка не пройдена", str(error) if type(error) is ConnectionError else type(error).__name__)
    sys.exit(int(failed))
