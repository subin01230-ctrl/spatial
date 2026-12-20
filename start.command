#!/bin/bash
# 더블클릭하면 서버를 띄우고 기본 브라우저로 페이지를 엽니다. 이 창을 닫으면 서버도 끝납니다.
cd "$(dirname "$0")" || exit 1
PORT=8766
( sleep 1; open "http://localhost:$PORT/" ) &
exec python3 server.py --port "$PORT"
