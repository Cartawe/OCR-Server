#!/usr/bin/env python3
"""Mantiene una única instancia de PaddleOCRVL y atiende imágenes por Unix socket."""

from __future__ import annotations

import argparse
import contextlib
import gc
import json
import os
import signal
import socket
import sys
import tempfile
from pathlib import Path
from typing import Any


# Se leen los argumentos del script
def parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser()
    parser.add_argument("--config", required=True)
    parser.add_argument("--socket", required=True)
    return parser.parse_args()

# Lee todos los markdown desde una carpeta padre
# Los ordena y los une utilizando dos saltos de línea:
def read_markdown_files(directory: Path) -> str:
    files = sorted(directory.rglob("*.md"))
    return "\n\n".join(
        path.read_text(encoding="utf-8").strip() for path in files
    ).strip()

# Crea un carpeta temporal para los resultados de paddle
def extract_markdown(results: Any) -> str:
    with tempfile.TemporaryDirectory(prefix="ocr-paddle-") as temporary:
        output_dir = Path(temporary)

        for index, result in enumerate(results):
            # Guarda los resultado en md usando la libreria Paddle
            result.save_to_markdown(save_path=str(output_dir / f"result_{index}"))

        # los une
        markdown = read_markdown_files(output_dir)
        if not markdown:
            raise RuntimeError("Paddle no generó contenido Markdown.")
        return markdown

# Crea el pipeline de paddle con la configuraciones del 
# archivo config.json ["pipeline"]
def create_pipeline(configuration: dict[str, Any]) -> Any:
    try:
        payload = configuration["payload"]
        pipeline_options = dict(configuration.get("pipeline", {}))

        model_name = payload["name"]
        server_url = payload["url"]

        # Parámetros obligatorios para conectar PaddleOCRVL
        # con el servidor de reconocimiento visual.
        pipeline_options.update(
            {
                "vl_rec_backend": "llama-cpp-server",
                "vl_rec_server_url": server_url,
                "vl_rec_api_model_name": model_name,
            }
        )

        with contextlib.redirect_stdout(sys.stderr):
            from paddleocr import PaddleOCRVL

            pipeline = PaddleOCRVL(**pipeline_options)

        print(
            (
                "Pipeline PaddleOCRVL iniciado correctamente. "
                f"Backend=llama-cpp-server, "
                f"URL={server_url}, "
                f"modelo={model_name}"
            ),
            file=sys.stderr,
            flush=True,
        )

        return pipeline

    except KeyError as error:
        missing_key = error.args[0]

        raise RuntimeError(
            f"Falta la clave obligatoria '{missing_key}' "
            "en la configuración del pipeline Paddle."
        ) from error

    except TypeError as error:
        raise RuntimeError(
            "La configuración de Paddle tiene una estructura inválida. "
            "Las secciones 'payload' y 'pipeline' deben ser objetos JSON."
        ) from error

    except ValueError as error:
        raise RuntimeError(
            f"PaddleOCRVL rechazó uno de los parámetros configurados: {error}"
        ) from error

    except ImportError as error:
        raise RuntimeError(
            "No se pudo importar PaddleOCRVL. "
            "Verifica que paddleocr esté instalado en el entorno Python."
        ) from error

    except Exception as error:
        raise RuntimeError(
            f"No se pudo crear el pipeline PaddleOCRVL: {error}"
        ) from error

# Recibe una solicitud desde un cliente conectado al socket.
def receive_request(connection: socket.socket) -> dict[str, Any]:
    chunks: list[bytes] = []

    while True:
        chunk = connection.recv(65536) # Lee por bloques
        if not chunk:
            break
        chunks.append(chunk)
        if b"\n" in chunk:
            break

    raw = b"".join(chunks).split(b"\n", 1)[0]
    return json.loads(raw.decode("utf-8")) # lo transforma a un diccionario.

# Envia la respuesta al cliente
def send_response(connection: socket.socket, response: dict[str, Any]) -> None:
    body = json.dumps(response, ensure_ascii=False).encode("utf-8") + b"\n"
    # Convierte el diccionario a JSON
    # Envía todo el contenido
    connection.sendall(body)


# Procesa una solicitud usando el pipeline
def process_request(pipeline: Any, request: dict[str, Any]) -> dict[str, Any]:
    # Request de salud
    if request["command"] == "ping":
        return {"status": "ready"}

    results = None
    try:
        # redirige temporalmente todo lo que Paddle escriba en stdout hacia stderr
        with contextlib.redirect_stdout(sys.stderr):
            # Envia al pipeline la imagen.
            results = pipeline.predict(str(Path(request["image"])))
            markdown = extract_markdown(results) # Los resultados condensados
        return {"md": markdown}
    finally:
        # Libera los resultados por imagen sin descargar el pipeline residente.
        del results
        gc.collect() # solicita al recolector de basura que libere objetos Python que ya no estén siendo utilizados.

# Elimina el archivo del Unix Socket.
def remove_socket(path: str) -> None:
    try:
        os.unlink(path)
    except FileNotFoundError:
        pass

# Es el servidor que mantiene el pipeline de paddle
def serve(pipeline: Any, socket_path: str) -> None:
    # Limpia si habia un socket antiguo
    remove_socket(socket_path)
    # Crea un nuevo socket
    server = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    try:
        server.bind(socket_path) # Asocia el socket a una ruta
        os.chmod(socket_path, 0o660) # Asigna permisos
        server.listen(8) # Lo deja en modo escucha hasta 8 conexiones

        while True:
            connection, _ = server.accept() # Acepta culaquier conexión 
            with connection:
                # Recibe el json y procesa la solicitud
                try:
                    request = receive_request(connection) 
                    response = process_request(pipeline, request)
                except Exception as exc:
                    response = {
                        "error": type(exc).__name__,
                        "error_detail": str(exc),
                    }
                # Envia la respuesta
                try:
                    send_response(connection, response)
                except OSError:
                    # El cliente pudo cancelar mientras Paddle seguía procesando.
                    pass
    finally:
        server.close() # Al finalizar el servidor
        remove_socket(socket_path)

# Cuando el daemon envia SIGTERM se acaba el servidor.
def terminate(_signum: int, _frame: Any) -> None:
    raise SystemExit(0)

#Proceso principal
def main() -> int:
    args = parse_args()
    configuration = json.loads(Path(args.config).read_text(encoding="utf-8"))

    signal.signal(signal.SIGTERM, terminate)
    signal.signal(signal.SIGINT, terminate)

    pipeline = create_pipeline(configuration)
    print("PaddleOCRVL pipeline ready", file=sys.stderr, flush=True)
    serve(pipeline, args.socket)
    return 0


if __name__ == "__main__":
    try:
        raise SystemExit(main()) # Ejecuta main() y usa su resultado como código de salida.
    except SystemExit:
        raise
    except Exception as exc:
        print(f"{type(exc).__name__}: {exc}", file=sys.stderr, flush=True)
        raise SystemExit(1)
