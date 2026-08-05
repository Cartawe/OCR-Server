#!/usr/bin/env python3
"""Envía una imagen al pipeline PaddleOCRVL residente y devuelve JSON por stdout."""

from __future__ import annotations

import argparse
import json
import socket
import sys
from typing import Any

# Obtiene los argumentos del script
def parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser()
    parser.add_argument("--socket", required=True)
    parser.add_argument("--image", required=True)
    return parser.parse_args()

# Esta función recibe la respuesta enviada por paddle_pipeline_server.py.
def receive_response(connection: socket.socket) -> dict[str, Any]:
    chunks: list[bytes] = []

    while True:
        chunk = connection.recv(65536)
        if not chunk:
            break
        chunks.append(chunk)
        if b"\n" in chunk:
            break

    raw = b"".join(chunks).split(b"\n", 1)[0]
    return json.loads(raw.decode("utf-8")) # Entrega un dic de python con la respuesta


def main() -> int:
    args = parse_args()
    # Se genera la consulta al servicio pipeline
    request = json.dumps(
        {"command": "predict", "image": args.image},
        ensure_ascii=False,
    ).encode("utf-8") + b"\n"

    # Se conescta al socket del servicio del pipeline
    with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as connection:
        connection.connect(args.socket)
        connection.sendall(request)
        connection.shutdown(socket.SHUT_WR)
        response = receive_response(connection)

    if "error" in response:
        print(
            f"{response['error']}: {response.get('error_detail', '')}",
            file=sys.stderr,
        )
        return 1

    print(json.dumps(response, ensure_ascii=False))
    return 0


if __name__ == "__main__":
    try:
        raise SystemExit(main())
    except Exception as exc:
        print(f"{type(exc).__name__}: {exc}", file=sys.stderr)
        raise SystemExit(1)
