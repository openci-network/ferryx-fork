#!/usr/bin/env bash
# 러너가 도는 환경에서 실행. 값은 출력하지 않는다(지니 채팅 #19).
a=${HTTPS_PROXY-}; b=${https_proxy-}; p=${a:-$b}; if [ -z "$p" ]; then echo "ok: no proxy"; elif [ -n "$a" ] && [ -n "$b" ] && [ "$a" != "$b" ]; then echo "check: the two differ"; elif [[ ! $p =~ ^https?://([^/?#@:]+:[^/?#@:]+@)?[A-Za-z0-9.-]+(:[0-9]+)?/?$ ]]; then echo "check: unusual address"; else echo ok; fi
